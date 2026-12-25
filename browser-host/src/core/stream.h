// Damage-driven per-viewer media streaming with ack windows, IDR management, and stats.
#pragma once

#include <condition_variable>
#include <cstdint>
#include <deque>
#include <fstream>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "core/encoder.h"
#include "core/frame_sink.h"
#include "core/media_header.h"
#include "core/protocol.h"

namespace rb {

class MediaSender {
 public:
  virtual ~MediaSender() = default;
  virtual void SendMedia(uint64_t connection, std::vector<uint8_t> message) = 0;
  virtual void CloseStalled(uint64_t connection) = 0;
  virtual void Log(const std::string& message) = 0;
  virtual void ReportError(const std::string& code, const std::string& message) = 0;
};

struct StreamConfig {
  int fps_agent = 15;
  int fps_user = 30;
  int encoder_threads = 1;
  std::string preset = "ultrafast";
  int stall_ms = 10000;
  int encoder_idle_ms = 5000;
  std::vector<int> refine_after_ms = {150, 400, 800};
};

int DefaultBitrateKbps(int width, int height, const std::string& quality);

class TabStreamer {
 public:
  using EncoderFactory = std::function<std::unique_ptr<EncoderBackend>()>;

  TabStreamer(FrameSink* sink, EncoderFactory make_encoder, MediaSender* sender,
              StreamConfig config);
  ~TabStreamer();

  void AddViewer(uint64_t connection, bool visible);
  void RemoveViewer(uint64_t connection);
  void SetVisible(uint64_t connection, bool visible);
  void Ack(uint64_t connection, uint32_t seq);
  void RequestKeyframe();
  void ApplySettings(const protocol::Settings& settings);
  void SetUserInControl(bool user);
  void OnCanvasResized();
  void NotifyDamage();
  bool SendStill(uint64_t connection, bool thumbnail, std::string* error);
  protocol::Stats Stats(uint64_t connection);
  bool StartRecording(const std::string& path, int max_frames, std::string* error);
  int StopRecording();
  int recorded_frames();
  uint64_t frames_encoded();
  double encoder_cpu_seconds();
  std::string encoder_keyframe_mode();
  void Shutdown();

 private:
  struct Unacked {
    uint32_t seq;
    size_t bytes;
    uint64_t sent_us;
  };
  struct Viewer {
    bool visible = true;
    bool has_idr = false;
    uint32_t next_seq = 1;
    std::deque<Unacked> unacked;
    size_t unacked_bytes = 0;
    std::deque<std::pair<uint64_t, size_t>> sent;
  };

  void Loop();
  void RetireEncoderLocked(std::unique_lock<std::mutex>* lock);
  bool AnyVisibleLocked() const;
  bool WindowOpenLocked() const;
  int EffectiveFpsLocked() const;
  void OnEncoded(uint64_t generation, EncodedFrame frame);
  void OnEncoderError(uint64_t generation, const std::string& message);
  void SendToViewerLocked(uint64_t connection, Viewer* viewer, MediaKind kind, uint16_t flags,
                          uint32_t stream_id, uint64_t pts_us, const std::vector<uint8_t>& payload);
  void CheckStallsLocked(uint64_t now_us);
  bool EncodeJpegFrameLocked(std::unique_lock<std::mutex>* lock);
  void RecordFrame(uint64_t pts_us);

  FrameSink* const sink_;
  EncoderFactory make_encoder_;
  MediaSender* const sender_;
  const StreamConfig config_;

  std::mutex mutex_;
  std::condition_variable wake_;
  std::thread thread_;
  bool shutdown_ = false;
  std::map<uint64_t, Viewer> viewers_;
  protocol::Settings settings_;
  bool user_in_control_ = false;
  bool keyframe_pending_ = true;
  bool encoder_restart_pending_ = false;
  uint32_t stream_id_ = 0;
  uint64_t last_submit_us_ = 0;
  uint64_t last_change_submit_us_ = 0;
  size_t refine_done_ = 0;
  uint64_t last_visible_us_ = 0;
  uint64_t frames_encoded_ = 0;
  uint64_t encoder_generation_ = 0;
  std::deque<double> encode_ms_;
  std::deque<std::pair<uint64_t, double>> encode_times_;

  std::unique_ptr<EncoderBackend> encoder_;
  EncoderSettings encoder_settings_;
  double retired_encoder_cpu_ = 0;
  I420Frame frame_;

  std::ofstream recording_;
  int recording_max_frames_ = 0;
  int recorded_frames_ = 0;
};

}  // namespace rb
