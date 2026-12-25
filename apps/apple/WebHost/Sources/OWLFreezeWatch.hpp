// Freeze watch: per-view health counters and a 1s timer reporting UI/channel/view stalls.
#pragma once
#include <cxxabi.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <os/log.h>
#include <pthread.h>
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <vector>
#include "OWLPresenter.hpp"
#include "OWLWire.hpp"
#include "include/base/cef_callback.h"
#include "include/cef_task.h"
#include "include/wrapper/cef_closure_task.h"
#include "owl_channel.h"
#include "owl_freeze.h"
#include "owl_protocol.h"

namespace owl {
struct TaskSuppressionPolicy {
  integer_t active, lowpri_cpu, timer_throttle, disk_throttle, cpu_limit;
  integer_t suspend, throughput_qos, suppressed_cpu, background_sockets, reserved[7];
};
constexpr task_policy_flavor_t kTaskSuppressionPolicy = 3;

template <typename T> inline T LoadRelaxed(const std::atomic<T>& a) { return a.load(std::memory_order_relaxed); }
template <typename T> inline void StoreRelaxed(std::atomic<T>& a, T v) { a.store(v, std::memory_order_relaxed); }
template <typename T> inline void IncRelaxed(std::atomic<T>& a, T d = 1) { a.fetch_add(d, std::memory_order_relaxed); }

struct ViewHealth {
  explicit ViewHealth(uint64_t id) : view_id(id) {}
  const uint64_t view_id;
  std::atomic<bool> has_browser{false}, visible{false}, focused{false}, loading{false}, popup_open{false}, unresponsive{false};
  std::atomic<double> width{0}, height{0}, scale{0};
  std::atomic<uint64_t> paints{0}, frames{0}, dropped{0}, present_errors{0}, last_paint{0}, last_frame{0}, last_drop{0}, steady_since{0}, loading_since{0};
  std::atomic<uint64_t> inputs{0}, input_failures{0}, last_input{0}, unanswered_input{0}, expectant_inputs{0}, keys_returned{0}, frames_stopped_after{0};
  std::atomic<uint32_t> unanswered_total{0}, ring_slots{0}, ring_busy_peak{0}, unanswered[OWL_INPUT_CLASS_COUNT] = {};

  void NotePaint(uint64_t now) { IncRelaxed(paints); StoreRelaxed(last_paint, now); }
  void NoteDrop(uint64_t now) { IncRelaxed(dropped); StoreRelaxed(last_drop, now); }
  void NoteNavigation() { StoreRelaxed(steady_since, uint64_t{0}); }
  void SetLoading(bool l, uint64_t now) { if (l && !LoadRelaxed(loading)) StoreRelaxed(loading_since, now); StoreRelaxed(loading, l); }
  void NoteFrame(uint64_t now) {
    const uint64_t prev = LoadRelaxed(last_frame);
    if (prev == 0 || now - prev > OWL_STEADY_FRAME_GAP_NANOS || LoadRelaxed(steady_since) == 0) StoreRelaxed(steady_since, now);
    StoreRelaxed(last_frame, now); IncRelaxed(frames);
    if (LoadRelaxed(unanswered_total) == 0) return;
    StoreRelaxed(unanswered_input, uint64_t{0}); StoreRelaxed(unanswered_total, uint32_t{0});
    for (auto& c : unanswered) StoreRelaxed(c, uint32_t{0});
  }
  void NoteInput(OWLInputClass in, uint64_t now) {
    IncRelaxed(inputs); StoreRelaxed(last_input, now); IncRelaxed(unanswered[in]); IncRelaxed(unanswered_total);
    if (!owl_input_expects_frame(in)) return;
    IncRelaxed(expectant_inputs);
    if (LoadRelaxed(unanswered_input) == 0) StoreRelaxed(unanswered_input, now);
  }
  void SetSite(const std::string& host) { std::lock_guard<std::mutex> lock(site_mutex_); owl_site_copy(site_, sizeof(site_), host.c_str()); }
  owl_view_activity Activity() const {
    return {LoadRelaxed(visible), LoadRelaxed(loading), LoadRelaxed(loading_since), LoadRelaxed(last_frame),
            LoadRelaxed(steady_since), LoadRelaxed(unanswered_input), LoadRelaxed(last_input), LoadRelaxed(frames_stopped_after)};
  }
  owl_view_health Snapshot(uint64_t now, uint64_t fls) {
    owl_view_health h = {};
    h.now_nanos = now; h.has_browser = LoadRelaxed(has_browser); h.visible = LoadRelaxed(visible); h.focused = LoadRelaxed(focused);
    h.loading = LoadRelaxed(loading); h.popup_open = LoadRelaxed(popup_open); h.renderer_unresponsive = LoadRelaxed(unresponsive);
    h.width = LoadRelaxed(width); h.height = LoadRelaxed(height); h.scale = LoadRelaxed(scale); h.paints = LoadRelaxed(paints);
    h.frames = LoadRelaxed(frames); h.dropped = LoadRelaxed(dropped); h.present_errors = LoadRelaxed(present_errors);
    h.last_paint_nanos = LoadRelaxed(last_paint); h.last_frame_nanos = LoadRelaxed(last_frame); h.last_drop_nanos = LoadRelaxed(last_drop);
    h.frames_last_second = fls; h.inputs = LoadRelaxed(inputs); h.input_failures = LoadRelaxed(input_failures);
    h.last_input_nanos = LoadRelaxed(last_input); h.keys_returned = LoadRelaxed(keys_returned);
    for (size_t i = 0; i < OWL_INPUT_CLASS_COUNT; ++i) h.unanswered[i] = LoadRelaxed(unanswered[i]);
    std::lock_guard<std::mutex> lock(site_mutex_); std::memcpy(h.site, site_, sizeof(h.site));
    return h;
  }
  std::string Line(uint64_t now, uint64_t fls) {
    const owl_view_health h = Snapshot(now, fls); char buf[640];
    return std::string(buf, owl_view_health_format(&h, buf, sizeof(buf))) +
           " ring_slots=" + std::to_string(LoadRelaxed(ring_slots)) + " ring_busy_peak=" + std::to_string(LoadRelaxed(ring_busy_peak));
  }
  struct Watched {
    owl_stall_episode episode = {};
    OWLStallReason reason = OWLStallReasonNone;
    uint64_t frames_at_stall = 0, frames_at_tick = 0, frames_last_second = 0, counters_at_heartbeat = 0, liveness_asked_nanos = 0, inputs_at_liveness = 0, frames_probe_frame = 0;
  } watched;
 private:
  std::mutex site_mutex_;
  char site_[sizeof(owl_view_health::site)] = {};
};

class FreezeWatch {
 public:
  using ProbeFunction = std::function<void(uint64_t view_id, bool quiet, uint64_t frames_after_nanos)>;
  static FreezeWatch& Get() { static FreezeWatch* w = new FreezeWatch(); return *w; }
  static os_log_t Log() { static os_log_t l = os_log_create("ai.omnigent.weblayer.host", "freeze"); return l; }

  void Start(owl_channel* ch, bool reports, ProbeFunction probe) {
    if (queue_) return;
    channel_ = ch; client_takes_reports_ = reports; probe_ = std::move(probe); main_thread_ = pthread_mach_thread_np(pthread_self());
    queue_ = dispatch_queue_create("ai.omnigent.weblayer.host.freeze-watch", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    timer_ = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue_);
    dispatch_source_set_timer(timer_, dispatch_time(DISPATCH_TIME_NOW, kTickNanos), kTickNanos, kTickNanos / 10);
    dispatch_source_set_event_handler(timer_, ^{ Tick(); });
    running_.store(true); dispatch_activate(timer_);
  }
  void Stop() { if (queue_ && running_.exchange(false)) dispatch_sync(queue_, ^{ dispatch_source_cancel(timer_); }); }
  std::shared_ptr<ViewHealth> AddView(uint64_t id) {
    auto h = std::make_shared<ViewHealth>(id); std::lock_guard<std::mutex> lock(views_mutex_); views_.push_back(h); return h;
  }
  void NoteSendFailure(uint64_t now, uint64_t blocked) {
    IncRelaxed(send_failures_); IncRelaxed(send_blocked_nanos_, blocked);
    uint64_t none = 0; backlog_since_.compare_exchange_strong(none, now, std::memory_order_relaxed);
  }
  void Note(const std::string& line) { os_log(Log(), "freeze %{public}s", line.c_str()); }
  void Report(OWLHealthKind kind, uint64_t view_id, uint64_t elapsed_ms, const std::string& line) {
    Note(line);
    if (!client_takes_reports_ || !channel_ || !running_.load()) return;
    Encoder f; f.U64(OWLFieldHealthKind, kind).U64(OWLFieldElapsedMilliseconds, elapsed_ms).String(OWLFieldText, line);
    const auto& data = f.data();
    if (const kern_return_t kr = owl_channel_send(channel_, OWLMessageKindHealthReport, 0, view_id, data.data(), data.size(), MACH_PORT_NULL, MACH_MSG_TYPE_COPY_SEND, kReportTimeoutMs); kr != KERN_SUCCESS) {
      os_log_error(Log(), "freeze kind=report-undelivered error=%d reason=%{public}s", kr, owl_error_string(kr));
    }
  }

 private:
  static constexpr uint64_t kTickNanos = NSEC_PER_SEC, kLivenessNanos = 5 * NSEC_PER_SEC;
  static constexpr uint32_t kReportTimeoutMs = 20, kHeartbeatTicks = 60;
  static constexpr size_t kMaxFrames = 20;
  FreezeWatch() = default;
  static uint64_t Ms(uint64_t now, uint64_t since) { return now > since ? (now - since) / NSEC_PER_MSEC : 0; }
  void DispatchProbe(uint64_t id, bool q, uint64_t frame) { ProbeFunction p = probe_; dispatch_async(dispatch_get_main_queue(), ^{ p(id, q, frame); }); }

  void Tick() {
    if (!running_.load()) return;
    const uint64_t now = NowNanos(), late = (last_tick_ != 0 && now - last_tick_ > kTickNanos) ? (now - last_tick_ - kTickNanos) / NSEC_PER_MSEC : 0;
    last_tick_ = now; ++tick_count_;
    if (late >= 2000 && now - late_logged_ >= OWL_STALL_QUIET_NANOS) { late_logged_ = now; Report(OWLHealthKindHostStall, 0, late, "kind=host-watch-late late_ms=" + std::to_string(late)); }
    CheckSuppression(); CheckMainThread(now, late); CheckChannel(now);
    if (!host_stalled_.load()) CheckViews(now);
  }
  void CheckSuppression() {
    TaskSuppressionPolicy p = {}; mach_msg_type_number_t cnt = sizeof(p) / sizeof(integer_t); boolean_t def = FALSE;
    if (const kern_return_t kr = task_policy_get(mach_task_self(), kTaskSuppressionPolicy, reinterpret_cast<task_policy_t>(&p), &cnt, &def); kr != KERN_SUCCESS) {
      if (!suppression_unreadable_) { suppression_unreadable_ = true; os_log_error(Log(), "freeze kind=host-suppression-unreadable error=%d", kr); }
      return;
    }
    if (p.active == suppressed_) return;
    suppressed_ = p.active;
    char line[160];
    std::snprintf(line, sizeof(line), "kind=host-suppressed active=%d timer_throttle=%d lowpri_cpu=%d suspend=%d", p.active, p.timer_throttle, p.lowpri_cpu, p.suspend);
    Note(line);
  }
  void CheckMainThread(uint64_t now, uint64_t watch_late_ms) {
    const bool qw = queue_ping_ != 0 && queue_pong_.load() < queue_ping_, tw = task_ping_ != 0 && task_pong_.load() < task_ping_;
    uint64_t since = qw ? queue_ping_ : 0;
    if (tw && (since == 0 || task_ping_ < since)) since = task_ping_;
    const owl_stall_step step = owl_stall_advance(host_episode_, now, since, OWL_STALL_HOST_SECONDS, 0, false);
    host_episode_ = step.episode; host_stalled_.store(since != 0 && now - since >= NSEC_PER_SEC);
    if (step.action == OWLStallActionReport) {
      const uint64_t stalled = Ms(now, step.since_nanos); char line[320];
      std::snprintf(line, sizeof(line), "kind=host-stall stalled_ms=%llu line=%u main_queue_late_ms=%llu cef_task_late_ms=%llu watch_late_ms=%llu recv_queue=%lld send_failures=%llu",
                    static_cast<unsigned long long>(stalled), step.line, static_cast<unsigned long long>(qw ? Ms(now, queue_ping_) : 0),
                    static_cast<unsigned long long>(tw ? Ms(now, task_ping_) : 0), static_cast<unsigned long long>(watch_late_ms),
                    static_cast<long long>(owl_channel_receive_backlog(channel_)), static_cast<unsigned long long>(send_failures_.load()));
      Report(OWLHealthKindHostStall, 0, stalled, line);
      Report(OWLHealthKindHostStall, 0, stalled, "kind=host-stall-stack main_thread=" + MainThreadStack());
    } else if (step.action == OWLStallActionEnded) {
      const uint64_t lasted = Ms(now, step.since_nanos);
      Report(OWLHealthKindHostRecovered, 0, lasted, "kind=host-recovered stalled_ms=" + std::to_string(lasted));
    }
    if (!qw) { queue_ping_ = now; dispatch_async(dispatch_get_main_queue(), ^{ queue_pong_.store(NowNanos()); }); }
    if (!tw) task_ping_ = CefPostTask(TID_UI, base::BindOnce([] { FreezeWatch::Get().task_pong_.store(NowNanos()); })) ? now : 0;
  }
  void CheckChannel(uint64_t now) {
    const uint64_t failures = send_failures_.load();
    if (failures == failures_at_tick_) backlog_since_.store(0);
    const uint64_t added = failures - failures_at_tick_; failures_at_tick_ = failures;
    const owl_stall_step step = owl_stall_advance(channel_episode_, now, backlog_since_.load(), 0, 0, false);
    channel_episode_ = step.episode;
    if (step.action == OWLStallActionReport) {
      const uint64_t stalled = Ms(now, step.since_nanos); char line[240];
      std::snprintf(line, sizeof(line), "kind=channel-backlog stalled_ms=%llu line=%u send_failures=%llu added=%llu blocked_ms=%llu",
                    static_cast<unsigned long long>(stalled), step.line, static_cast<unsigned long long>(failures),
                    static_cast<unsigned long long>(added), static_cast<unsigned long long>(send_blocked_nanos_.load() / NSEC_PER_MSEC));
      Report(OWLHealthKindChannelBacklog, 0, stalled, line);
    } else if (step.action == OWLStallActionEnded) {
      const uint64_t lasted = Ms(now, step.since_nanos);
      Report(OWLHealthKindChannelDrained, 0, lasted, "kind=channel-drained stalled_ms=" + std::to_string(lasted) + " send_failures=" + std::to_string(failures));
    }
  }
  void CheckViews(uint64_t now) {
    std::vector<std::shared_ptr<ViewHealth>> views;
    {
      std::lock_guard<std::mutex> lock(views_mutex_);
      std::erase_if(views_, [](const std::weak_ptr<ViewHealth>& v) { return v.expired(); });
      for (const auto& v : views_) if (auto h = v.lock()) views.push_back(std::move(h));
    }
    for (const auto& h : views) CheckView(*h, now);
  }
  void CheckView(ViewHealth& health, uint64_t now) {
    auto& w = health.watched;
    const uint64_t frames = LoadRelaxed(health.frames);
    w.frames_last_second = frames - w.frames_at_tick; w.frames_at_tick = frames;
    const owl_view_activity act = health.Activity();
    owl_view_stall cur = owl_view_stall_since(act);
    if (!LoadRelaxed(health.has_browser)) cur = {OWLStallReasonNone, 0};
    else if (owl_view_wants_frames_probe(act, now) && w.frames_probe_frame != act.last_frame_nanos) {
      w.frames_probe_frame = act.last_frame_nanos; DispatchProbe(health.view_id, true, act.last_frame_nanos);
    }
    const bool following = w.episode.since_nanos != 0;
    const OWLStallReason followed_reason = w.reason;
    const uint64_t frames_since = frames - w.frames_at_stall;
    const uint64_t since = owl_stall_followed_since(w.episode.since_nanos, following && frames_since != 0, cur);
    if (!following || since != w.episode.since_nanos) { w.reason = cur.reason; w.frames_at_stall = frames; }
    const OWLStallReason reason = w.reason;
    const owl_stall_step step = owl_stall_advance(w.episode, now, since, owl_stall_first_seconds(reason), LoadRelaxed(health.expectant_inputs), reason != OWLStallReasonLoading);
    w.episode = step.episode;
    const uint64_t vid = health.view_id;
    if (step.action == OWLStallActionReport) {
      const uint64_t stalled = Ms(now, step.since_nanos);
      Report(OWLHealthKindViewStall, vid, stalled, "kind=view-stall view=" + std::to_string(vid) + " reason=" + owl_stall_reason_name(reason) +
             " stalled_ms=" + std::to_string(stalled) + " line=" + std::to_string(step.line) + " " + health.Line(now, w.frames_last_second) +
             " recv_queue=" + std::to_string(owl_channel_receive_backlog(channel_)));
      if (reason != OWLStallReasonFramesStopped || step.line != 1) DispatchProbe(vid, false, 0);
    } else if (step.action == OWLStallActionEnded) {
      const uint64_t lasted = Ms(frames_since != 0 ? LoadRelaxed(health.last_frame) : now, step.since_nanos);
      Report(OWLHealthKindViewRecovered, vid, lasted, "kind=view-recovered view=" + std::to_string(vid) + " reason=" + owl_stall_reason_name(followed_reason) +
             " stalled_ms=" + std::to_string(lasted) + " frames_since=" + std::to_string(frames_since) + " visible=" + std::to_string(LoadRelaxed(health.visible)));
    }
    const uint64_t inputs = LoadRelaxed(health.expectant_inputs);
    if (w.episode.since_nanos == 0 && inputs != w.inputs_at_liveness && now - w.liveness_asked_nanos >= kLivenessNanos && LoadRelaxed(health.visible) && LoadRelaxed(health.has_browser)) {
      w.inputs_at_liveness = inputs; w.liveness_asked_nanos = now; DispatchProbe(vid, true, 0);
    }
    if (tick_count_ % kHeartbeatTicks == 0 && LoadRelaxed(health.visible)) {
      if (const uint64_t c = LoadRelaxed(health.frames) + LoadRelaxed(health.inputs) + LoadRelaxed(health.paints); c != w.counters_at_heartbeat) {
        w.counters_at_heartbeat = c; Note("kind=view-health view=" + std::to_string(vid) + " " + health.Line(now, w.frames_last_second));
      }
    }
  }
  std::string MainThreadStack() const {
    uintptr_t frames[kMaxFrames];
    const size_t n = CaptureFrames(main_thread_, frames, kMaxFrames);
    if (n == 0) return "unreadable";
    std::string stack, prev;
    for (size_t i = 0; i < n && stack.size() < 760; ++i) {
      const std::string name = FrameName(frames[i]);
      if (name == prev || name.empty() || name.find("std::__1::") != std::string::npos) continue;
      stack += stack.empty() ? name : "<" + name; prev = name;
    }
    return stack;
  }
  static uintptr_t StripPointer(uintptr_t addr) {
#if defined(__arm64__)
    return addr & UINT64_C(0x00007FFFFFFFFFFF);
#else
    return addr;
#endif
  }
  static size_t CaptureFrames(thread_act_t thread, uintptr_t* frames, size_t cap) {
    if (thread == MACH_PORT_NULL || cap < 2 || thread_suspend(thread) != KERN_SUCCESS) return 0;
    size_t count = 0; uintptr_t fp = 0, link = 0;
#if defined(__arm64__)
    arm_thread_state64_t st; mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
    if (thread_get_state(thread, ARM_THREAD_STATE64, reinterpret_cast<thread_state_t>(&st), &sc) == KERN_SUCCESS) {
      frames[count++] = StripPointer(arm_thread_state64_get_pc(st)); fp = arm_thread_state64_get_fp(st); link = StripPointer(arm_thread_state64_get_lr(st));
    }
#elif defined(__x86_64__)
    x86_thread_state64_t st; mach_msg_type_number_t sc = x86_THREAD_STATE64_COUNT;
    if (thread_get_state(thread, x86_THREAD_STATE64, reinterpret_cast<thread_state_t>(&st), &sc) == KERN_SUCCESS) { frames[count++] = st.__rip; fp = st.__rbp; }
#endif
    while (count > 0 && count < cap && fp != 0) {
      uintptr_t rec[2] = {0, 0}; vm_size_t n = 0;
      if (vm_read_overwrite(mach_task_self(), fp, sizeof(rec), reinterpret_cast<vm_address_t>(rec), &n) != KERN_SUCCESS || n != sizeof(rec)) break;
      const uintptr_t ret = StripPointer(rec[1]);
      if (count == 1 && link != 0 && link != ret && count + 1 < cap) frames[count++] = link;
      if (ret == 0) break;
      frames[count++] = ret;
      if (rec[0] <= fp) break;
      fp = rec[0];
    }
    thread_resume(thread);
    return count;
  }
  static std::string FrameName(uintptr_t addr) {
    Dl_info info = {};
    if (dladdr(reinterpret_cast<const void*>(addr), &info) == 0 || !info.dli_fname) return "?";
    const char* slash = std::strrchr(info.dli_fname, '/');
    const std::string image = slash ? slash + 1 : info.dli_fname;
    const uintptr_t off = addr - reinterpret_cast<uintptr_t>(info.dli_fbase);
    if (!info.dli_sname || image.rfind("Chromium Embedded Framework", 0) == 0) {
      char place[96]; std::snprintf(place, sizeof(place), "%.40s+0x%lx", image.rfind("Chromium", 0) == 0 ? "CEF" : image.c_str(), static_cast<unsigned long>(off));
      return place;
    }
    std::string name = info.dli_sname; int status = -1;
    char* demangled = abi::__cxa_demangle(info.dli_sname, nullptr, nullptr, &status);
    if (status == 0 && demangled) name = demangled;
    std::free(demangled);
    static constexpr char kAnon[] = "(anonymous namespace)::";
    for (size_t at = name.find(kAnon); at != std::string::npos; at = name.find(kAnon)) name.erase(at, sizeof(kAnon) - 1);
    if (const size_t p = name.find('('); p != std::string::npos && name[0] != '-' && name[0] != '+') name.resize(p);
    return name.substr(0, 64);
  }

  owl_channel* channel_ = nullptr;
  bool client_takes_reports_ = false, suppression_unreadable_ = false;
  ProbeFunction probe_;
  thread_act_t main_thread_ = MACH_PORT_NULL;
  dispatch_queue_t queue_ = nullptr;
  dispatch_source_t timer_ = nullptr;
  std::atomic<bool> running_{false}, host_stalled_{false};
  std::mutex views_mutex_;
  std::vector<std::weak_ptr<ViewHealth>> views_;
  std::atomic<uint64_t> queue_pong_{0}, task_pong_{0}, send_failures_{0}, send_blocked_nanos_{0}, backlog_since_{0};
  uint64_t last_tick_ = 0, tick_count_ = 0, late_logged_ = 0, queue_ping_ = 0, task_ping_ = 0, failures_at_tick_ = 0;
  owl_stall_episode host_episode_ = {}, channel_episode_ = {};
  integer_t suppressed_ = -1;
};
}  // namespace owl
