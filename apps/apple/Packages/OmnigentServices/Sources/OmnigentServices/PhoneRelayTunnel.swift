#if os(macOS)
  import Foundation
  import Network

  /// One authenticated CONNECT session. Network.framework applies backpressure in each direction.
  @MainActor final class PhoneRelayTunnel {
    private static let queue = DispatchQueue(label: "ai.omnigent.phone-relay", qos: .utility)
    private static let maxHead = 8192
    private let client: NWConnection
    private let target: PhoneRelayTarget
    private let interface: NWInterface?
    private let onRoute: @MainActor (Bool) -> Void
    private let onStop: @MainActor () -> Void
    private var upstream: NWConnection?
    private var deadline: Task<Void, Never>?
    private var head = Data()
    private var stopped = false
    private var finishedDirections = 0

    init(
      client: NWConnection, target: PhoneRelayTarget, interface: NWInterface?,
      onRoute: @escaping @MainActor (Bool) -> Void,
      onStop: @escaping @MainActor () -> Void
    ) {
      self.client = client
      self.target = target
      self.interface = interface
      self.onRoute = onRoute
      self.onStop = onStop
    }

    func start() {
      deadline = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        self?.stop()
      }
      client.stateUpdateHandler = { [weak self] state in
        switch state {
        case .failed, .waiting, .cancelled: Task { @MainActor in self?.stop() }
        default: break
        }
      }
      client.start(queue: Self.queue)
      readHead()
    }

    func stop(gracefully: Bool = false) {
      guard !stopped else { return }
      stopped = true
      deadline?.cancel()
      deadline = nil
      if gracefully { client.cancel() } else { client.forceCancel() }
      upstream?.forceCancel()
      onStop()
    }

    private func readHead() {
      let remaining = Self.maxHead - head.count
      client.receive(
        minimumIncompleteLength: 1, maximumLength: remaining,
        completion: { [weak self] data, _, eof, error in
          Task { @MainActor in
            guard let self, !self.stopped else { return }
            guard error == nil, let data, !data.isEmpty else {
              self.stop()
              return
            }
            let searchStart = max(0, self.head.count - 3)
            self.head.append(data)
            if let separator = self.head.range(
              of: Data("\r\n\r\n".utf8), in: searchStart..<self.head.count)
            {
              guard self.target.permits(head: self.head[..<separator.lowerBound]) else {
                self.reject("403 Forbidden")
                return
              }
              let earlyBytes = Data(self.head[separator.upperBound...])
              self.head = Data()
              self.connect(earlyBytes, eof: eof)
            } else if self.head.count == Self.maxHead || eof {
              self.reject("400 Bad Request")
            } else {
              self.readHead()
            }
          }
        })
    }

    private func reject(_ status: String) {
      upstream?.forceCancel()
      upstream = nil
      client.send(
        content: Data("HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8),
        contentContext: .finalMessage, isComplete: true,
        completion: .contentProcessed { [weak self] error in
          Task { @MainActor in self?.stop(gracefully: error == nil) }
        })
    }

    private func permits(_ path: NWPath?) -> Bool {
      guard let path, path.status == .satisfied else { return false }
      guard let interface else { return path.usesInterfaceType(.loopback) }
      return path.usesInterfaceType(interface.type) && !path.usesInterfaceType(.other)
        && path.availableInterfaces.first == interface
    }

    private func connect(_ earlyBytes: Data, eof: Bool) {
      // Use the normal route to the configured endpoint, including the system's routing policy.
      let remote = NWConnection(host: target.host, port: target.port, using: .tcp)
      upstream = remote
      remote.pathUpdateHandler = { [weak self] path in
        Task { @MainActor in
          guard let self, !self.stopped, self.deadline == nil else { return }
          if !self.permits(path) {
            self.onRoute(false)
            self.stop()
          }
        }
      }
      remote.stateUpdateHandler = { [weak self, weak remote] state in
        Task { @MainActor in
          guard let self, let remote, self.upstream === remote, !self.stopped else { return }
          switch state {
          case .ready:
            let allowed = self.permits(remote.currentPath)
            self.onRoute(allowed)
            guard allowed else {
              self.reject("502 Bad Gateway")
              return
            }
            self.beginForwarding(remote, earlyBytes: earlyBytes, eof: eof)
          case .waiting:
            // Network.framework can resume a pending connection within the handshake deadline.
            if self.deadline == nil { self.stop() }
          case .failed:
            if self.deadline != nil { self.reject("502 Bad Gateway") } else { self.stop() }
          default: break
          }
        }
      }
      remote.start(queue: Self.queue)
    }

    private func beginForwarding(_ remote: NWConnection, earlyBytes: Data, eof: Bool) {
      let client = self.client
      let finished: @Sendable (Bool) -> Void = { [weak self] succeeded in
        Task { @MainActor in
          guard let self, !self.stopped else { return }
          self.finishedDirections += 1
          if !succeeded || self.finishedDirections == 2 { self.stop(gracefully: succeeded) }
        }
      }
      client.send(
        content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8),
        completion: .contentProcessed { error in
          guard error == nil else {
            finished(false)
            return
          }
          Self.copy(from: remote, to: client, finished: finished)
          if earlyBytes.isEmpty && !eof {
            Self.copy(from: client, to: remote, finished: finished)
          } else {
            Self.forward(earlyBytes, eof: eof, from: client, to: remote, finished: finished)
          }
        })
      deadline?.cancel()
      deadline = nil
    }

    private nonisolated static func copy(
      from source: NWConnection, to destination: NWConnection,
      finished: @escaping @Sendable (Bool) -> Void
    ) {
      source.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { data, _, eof, error in
        guard error == nil, eof || data?.isEmpty == false else {
          finished(false)
          return
        }
        forward(data, eof: eof, from: source, to: destination, finished: finished)
      }
    }

    private nonisolated static func forward(
      _ data: Data?, eof: Bool, from source: NWConnection,
      to destination: NWConnection, finished: @escaping @Sendable (Bool) -> Void
    ) {
      destination.send(
        content: data, contentContext: eof ? .finalMessage : .defaultMessage, isComplete: true,
        completion: .contentProcessed { error in
          if error != nil {
            finished(false)
          } else if eof {
            finished(true)
          } else {
            copy(from: source, to: destination, finished: finished)
          }
        })
    }
  }
#endif
