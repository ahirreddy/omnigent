#include "core/socket_server.h"

#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#include <cerrno>
#include <chrono>
#include <cstring>

#include "core/protocol.h"

namespace rb {

namespace {

constexpr int64_t kCloseLingerMs = 2000;

bool SetNonBlocking(int fd) {
  const int flags = fcntl(fd, F_GETFL, 0);
  return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 &&
         fcntl(fd, F_SETFD, FD_CLOEXEC) == 0;
}

int64_t NowMs() {
  return std::chrono::duration_cast<std::chrono::milliseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

bool PeerIsSameUser(int fd) {
#if defined(__APPLE__)
  uid_t uid = 0;
  gid_t gid = 0;
  return getpeereid(fd, &uid, &gid) == 0 && uid == geteuid();
#else
  ucred cred{};
  socklen_t len = sizeof(cred);
  return getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) == 0 && cred.uid == geteuid();
#endif
}

}  // namespace

SocketServer::~SocketServer() { Stop(); }

bool SocketServer::Listen(const std::string& path, std::string* error) {
  sockaddr_un address{};
  if (path.size() >= sizeof(address.sun_path)) {
    *error = "socket path is longer than " + std::to_string(sizeof(address.sun_path) - 1) +
             " bytes: " + path;
    return false;
  }
  address.sun_family = AF_UNIX;
  std::memcpy(address.sun_path, path.c_str(), path.size() + 1);
  const int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) {
    *error = std::string("socket failed: ") + std::strerror(errno);
    return false;
  }
  auto fail = [&](const std::string& msg) {
    *error = msg + std::strerror(errno);
    close(fd);
    return false;
  };
  if (unlink(path.c_str()) != 0 && errno != ENOENT) return fail("cannot remove the stale socket " + path + ": ");
  const mode_t previous = umask(0177);
  const int bound = bind(fd, reinterpret_cast<sockaddr*>(&address), sizeof(address));
  umask(previous);
  if (bound != 0) return fail("cannot bind " + path + ": ");
  if (chmod(path.c_str(), 0600) != 0 || listen(fd, 64) != 0 || !SetNonBlocking(fd)) {
    return fail("cannot listen on " + path + ": ");
  }
  int pipe_fds[2];
  if (pipe(pipe_fds) != 0 || !SetNonBlocking(pipe_fds[0]) || !SetNonBlocking(pipe_fds[1])) {
    return fail("cannot create the wake pipe: ");
  }
  listen_fd_ = fd;
  wake_read_ = pipe_fds[0];
  wake_write_ = pipe_fds[1];
  path_ = path;
  return true;
}

void SocketServer::Start(Callbacks callbacks) {
  callbacks_ = std::move(callbacks);
  thread_ = std::thread(&SocketServer::Loop, this);
}

void SocketServer::Stop() {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (stopping_ && !thread_.joinable()) return;
    stopping_ = true;
  }
  Wake();
  if (thread_.joinable()) thread_.join();
  std::lock_guard<std::mutex> lock(mutex_);
  for (auto& [id, conn] : connections_) close(conn->fd);
  connections_.clear();
  if (listen_fd_ >= 0) {
    close(listen_fd_);
    listen_fd_ = -1;
    unlink(path_.c_str());
  }
  if (wake_read_ >= 0) {
    close(wake_read_);
    close(wake_write_);
    wake_read_ = wake_write_ = -1;
  }
}

void SocketServer::Wake() {
  if (wake_write_ < 0) return;
  const char byte = 1;
  if (write(wake_write_, &byte, 1) < 0 && errno != EAGAIN && callbacks_.log) {
    callbacks_.log(std::string("wake pipe write failed: ") + std::strerror(errno));
  }
}

bool SocketServer::Send(uint64_t id, std::vector<uint8_t> bytes) {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    auto found = connections_.find(id);
    if (found == connections_.end() || found->second->closing) return false;
    found->second->queued_bytes += bytes.size();
    found->second->outbound.push_back(std::move(bytes));
  }
  Wake();
  return true;
}

bool SocketServer::SendText(uint64_t id, const std::string& text) {
  return Send(id, EncodeTextFrame(text));
}

void SocketServer::Close(uint64_t id, uint16_t code, const std::string& reason) {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    auto found = connections_.find(id);
    if (found == connections_.end() || found->second->closing) return;
    Connection& conn = *found->second;
    std::vector<uint8_t> frame = EncodeCloseFrame(code, reason.substr(0, 123));
    conn.queued_bytes += frame.size();
    conn.outbound.push_back(std::move(frame));
    conn.closing = true;
    conn.close_code = code;
    conn.close_reason = reason;
  }
  Wake();
}

size_t SocketServer::connection_count() {
  std::lock_guard<std::mutex> lock(mutex_);
  return connections_.size();
}

size_t SocketServer::QueuedBytes(uint64_t id) {
  std::lock_guard<std::mutex> lock(mutex_);
  auto found = connections_.find(id);
  return found == connections_.end() ? 0 : found->second->queued_bytes;
}

void SocketServer::Accept() {
  while (true) {
    const int fd = accept(listen_fd_, nullptr, nullptr);
    if (fd < 0) {
      if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR && callbacks_.log) {
        callbacks_.log(std::string("accept failed: ") + std::strerror(errno));
      }
      return;
    }
    if (!PeerIsSameUser(fd) || !SetNonBlocking(fd)) {
      if (callbacks_.log) {
        callbacks_.log(PeerIsSameUser(fd) ? std::string("cannot configure a connection: ") + std::strerror(errno)
                                          : "refused a host.sock connection from another user");
      }
      close(fd);
      continue;
    }
#if defined(__APPLE__)
    const int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
    uint64_t id = 0;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      id = next_id_++;
      auto conn = std::make_unique<Connection>();
      conn->fd = fd;
      connections_[id] = std::move(conn);
    }
    if (callbacks_.on_open) callbacks_.on_open(id);
  }
}

bool SocketServer::ReadFrom(uint64_t id, Connection* conn) {
  uint8_t buffer[65536];
  while (true) {
    const ssize_t n = read(conn->fd, buffer, sizeof(buffer));
    if (n < 0) {
      if (errno == EINTR) continue;
      if (errno == EAGAIN || errno == EWOULDBLOCK) return true;
      conn->close_code = protocol::kCloseInternal;
      conn->close_reason = std::string("read failed: ") + std::strerror(errno);
      return false;
    }
    if (n == 0) {
      if (!conn->half_closed && conn->close_code == 0) {
        conn->close_code = protocol::kCloseInternal;
        conn->close_reason = "EOF without a close frame";
      }
      return false;
    }
    if (conn->half_closed) continue;
    conn->reader.Append(buffer, static_cast<size_t>(n));
    while (auto frame = conn->reader.Next()) {
      if (frame->kind == FrameKind::kClose) {
        uint16_t code = protocol::kCloseNormal;
        std::string reason;
        if (!DecodeClosePayload(frame->payload, &code, &reason)) {
          code = protocol::kCloseProtocolError;
          reason = "malformed close frame";
        }
        conn->close_code = code;
        conn->close_reason = reason;
        return false;
      }
      if (callbacks_.on_frame) callbacks_.on_frame(id, std::move(*frame));
    }
    if (!conn->reader.error().empty()) {
      const bool too_large = conn->reader.error().find("exceeds") != std::string::npos;
      Close(id, too_large ? protocol::kCloseTooLarge : protocol::kCloseProtocolError,
            conn->reader.error());
      return true;
    }
  }
}

bool SocketServer::WriteTo(Connection* conn) {
  while (!conn->outbound.empty()) {
    std::vector<uint8_t>& front = conn->outbound.front();
    const size_t remaining = front.size() - conn->outbound_offset;
#if defined(__APPLE__)
    const ssize_t n = write(conn->fd, front.data() + conn->outbound_offset, remaining);
#else
    const ssize_t n = send(conn->fd, front.data() + conn->outbound_offset, remaining, MSG_NOSIGNAL);
#endif
    if (n < 0) {
      if (errno == EINTR) continue;
      if (errno == EAGAIN || errno == EWOULDBLOCK) return true;
      if (conn->close_code == 0) {
        conn->close_code = protocol::kCloseInternal;
        conn->close_reason = std::string("write failed: ") + std::strerror(errno);
      }
      return false;
    }
    conn->outbound_offset += static_cast<size_t>(n);
    conn->queued_bytes -= static_cast<size_t>(n);
    if (conn->outbound_offset == front.size()) {
      conn->outbound.pop_front();
      conn->outbound_offset = 0;
    }
  }
  if (conn->closing && !conn->half_closed) {
    shutdown(conn->fd, SHUT_WR);
    conn->half_closed = true;
    conn->drop_deadline_ms = NowMs() + kCloseLingerMs;
  }
  return true;
}

void SocketServer::Drop(uint64_t id, uint16_t code, const std::string& reason) {
  int fd = -1;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    auto found = connections_.find(id);
    if (found == connections_.end()) return;
    fd = found->second->fd;
    connections_.erase(found);
  }
  close(fd);
  if (callbacks_.on_closed) callbacks_.on_closed(id, code, reason);
}

void SocketServer::Loop() {
  std::vector<pollfd> fds;
  std::vector<uint64_t> ids;
  while (true) {
    fds.clear();
    ids.clear();
    {
      std::lock_guard<std::mutex> lock(mutex_);
      if (stopping_) break;
      fds.push_back({wake_read_, POLLIN, 0});
      fds.push_back({listen_fd_, POLLIN, 0});
      for (auto& [id, conn] : connections_) {
        fds.push_back({conn->fd, static_cast<short>(POLLIN | (conn->outbound.empty() ? 0 : POLLOUT)), 0});
        ids.push_back(id);
      }
    }
    if (poll(fds.data(), fds.size(), 500) < 0) {
      if (errno == EINTR) continue;
      if (callbacks_.log) callbacks_.log(std::string("poll failed: ") + std::strerror(errno));
      break;
    }
    if ((fds[0].revents & POLLIN) != 0) {
      char drain[256];
      while (read(wake_read_, drain, sizeof(drain)) > 0) {}
    }
    if ((fds[1].revents & POLLIN) != 0) Accept();
    const int64_t now = NowMs();
    for (size_t i = 0; i < ids.size(); ++i) {
      const short revents = fds[i + 2].revents;
      const uint64_t id = ids[i];
      Connection* conn = nullptr;
      {
        std::lock_guard<std::mutex> lock(mutex_);
        auto found = connections_.find(id);
        if (found == connections_.end()) continue;
        conn = found->second.get();
      }
      if (revents == 0) {
        if (conn->half_closed && now > conn->drop_deadline_ms) {
          Drop(id, conn->close_code, conn->close_reason);
        }
        continue;
      }
      bool keep = true;
      if ((revents & (POLLIN | POLLHUP | POLLERR)) != 0) keep = ReadFrom(id, conn);
      if (keep && (revents & POLLOUT) != 0) {
        std::lock_guard<std::mutex> lock(mutex_);
        keep = WriteTo(conn);
      }
      if (!keep) {
        Drop(id,
             conn->close_code == 0 ? static_cast<uint16_t>(protocol::kCloseInternal) : conn->close_code,
             conn->close_reason);
      }
    }
  }
}

}  // namespace rb
