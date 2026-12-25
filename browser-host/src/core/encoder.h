// H.264 encoder backends: subprocess x264 or ffmpeg -c:v libx264 over pipes.
#pragma once

#include <sys/types.h>

#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "core/h264.h"
#include "core/yuv.h"

namespace rb {

struct EncoderSettings {
  int width = 1280;
  int height = 800;
  int fps = 15;
  int bitrate_kbps = 1500;
  double vbv_frames = 2;
  int crf = 24;
  std::string preset = "ultrafast";
  int threads = 1;
};

struct EncodedFrame {
  std::vector<uint8_t> annexb;
  bool keyframe = false;
  uint64_t frame_number = 0;
  uint64_t pts_us = 0;
  uint64_t submit_us = 0;
  uint64_t output_us = 0;
  bool keyframe_requested = false;
};

class EncoderBackend {
 public:
  using OutputCallback = std::function<void(EncodedFrame)>;
  using ErrorCallback = std::function<void(const std::string&)>;

  virtual ~EncoderBackend() = default;
  virtual const char* name() const = 0;
  virtual bool Start(const EncoderSettings& settings, OutputCallback on_frame,
                     ErrorCallback on_error, std::string* error) = 0;
  virtual bool Submit(const I420Frame& frame, uint64_t pts_us, bool keyframe,
                      std::string* error) = 0;
  virtual void Stop() = 0;
  virtual bool running() const = 0;
  virtual int pending() const = 0;
  virtual double CpuSeconds() const = 0;
  virtual std::string keyframe_mode() const = 0;
};

enum class EncoderKind { kX264, kFfmpeg };

struct EncoderInfo {
  std::string path;
  EncoderKind kind = EncoderKind::kX264;
  std::string version;
};

const char* EncoderKindName(EncoderKind kind);
bool ResolveEncoder(const std::string& requested, EncoderInfo* info, std::string* error);

class SubprocessEncoder : public EncoderBackend {
 public:
  SubprocessEncoder(EncoderInfo info, std::string shim_library, std::string work_dir);
  ~SubprocessEncoder() override;

  const char* name() const override;
  bool Start(const EncoderSettings& settings, OutputCallback on_frame, ErrorCallback on_error,
             std::string* error) override;
  bool Submit(const I420Frame& frame, uint64_t pts_us, bool keyframe, std::string* error) override;
  void Stop() override;
  bool running() const override;
  int pending() const override;
  double CpuSeconds() const override;
  std::string keyframe_mode() const override;
  std::vector<std::string> CommandLine(const EncoderSettings& settings) const;

 private:
  struct Pending {
    uint64_t frame_number;
    uint64_t pts_us;
    uint64_t submit_us;
    bool keyframe;
    bool request_visible;
  };

  bool SpawnLocked(std::string* error);
  void KillLocked(std::thread* reader_out, pid_t* pid_out);
  void JoinAndReap(std::thread* reader, pid_t pid);
  void ReaderLoop(pid_t pid, int stdout_fd, int stderr_fd, uint64_t generation);
  bool RequestInStreamIdr(uint64_t frame_number, std::string* error);
  std::string StderrTail() const;

  const EncoderInfo info_;
  const std::string shim_library_;
  const std::string work_dir_;
  EncoderSettings settings_;
  OutputCallback on_frame_;
  ErrorCallback on_error_;

  mutable std::mutex mutex_;
  pid_t pid_ = -1;
  int stdin_fd_ = -1;
  std::thread reader_;
  uint64_t generation_ = 0;
  uint64_t next_frame_number_ = 0;
  std::deque<Pending> pending_;
  std::string stderr_tail_;
  bool in_stream_idr_ = true;
  int qpfile_fd_ = -1;
  std::string qpfile_path_;
  off_t qpfile_sentinel_offset_ = 0;
  std::optional<uint64_t> last_idr_request_;
  double finished_cpu_seconds_ = 0;
  bool stopping_ = false;
};

}  // namespace rb
