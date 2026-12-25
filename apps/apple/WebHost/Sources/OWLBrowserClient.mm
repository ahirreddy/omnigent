#include "OWLBrowserClient.hpp"
#import <AppKit/AppKit.h>
#import <QuartzCore/CADisplayLink.h>
#include "OWLFreezeWatch.hpp"
#include "OWLHost.hpp"
#include "OWLJSON.hpp"
#include "include/base/cef_callback.h"
#include "include/cef_parser.h"
#include "include/cef_task.h"
#include "include/wrapper/cef_closure_task.h"

@interface OWLBrowserFrameTarget : NSObject
@property(nonatomic, copy) void (^frame)(void);
- (void)tick:(CADisplayLink*)link;
@end
@implementation OWLBrowserFrameTarget
- (void)tick:(CADisplayLink*)link { (void)link; self.frame(); }
@end

namespace owl {
namespace {
constexpr auto kSentKeyLifetime = std::chrono::seconds(5);
constexpr int64_t kRepaintAfterDropMs = 16, kProbeAnswerMs = 3000, kProbeFrameMs = 2000;
constexpr uint64_t kProbeForgetNanos = 60 * NSEC_PER_SEC;
constexpr char kProbeStateScript[] = "document.visibilityState + '/' + (document.hasFocus() ? 'focused' : 'blurred')";
constexpr char kProbeFrameScript[] = "new Promise((resolve) => requestAnimationFrame(() => resolve(true)))";

double UptimeSeconds() { return static_cast<double>(NowNanos()) / 1e9; }
uint64_t MsSince(uint64_t since) { const uint64_t now = NowNanos(); return now > since ? (now - since) / NSEC_PER_MSEC : 0; }

std::string ProbeState(bool ok, const std::string& json) {
  auto parsed = ok ? ParseObject(json) : nullptr;
  auto res = parsed ? parsed->GetDictionary("result") : nullptr;
  const std::string state = res ? res->GetString("value").ToString() : "";
  for (const char* k : {"visible/focused", "visible/blurred", "hidden/focused", "hidden/blurred", "prerender/blurred"}) if (state == k) return state;
  return "unreadable";
}

std::string SiteOf(const CefString& url) {
  CefURLParts p;
  if (!CefParseURL(url, p)) return "";
  const std::string host = CefString(&p.host).ToString();
  return host.empty() ? CefString(&p.scheme).ToString() + ":" : host;
}

OWLCursor CursorFor(cef_cursor_type_t type) {
  switch (type) {
    case CT_CROSS: return OWLCursorCross;
    case CT_HAND: return OWLCursorHand;
    case CT_IBEAM: case CT_VERTICALTEXT: return OWLCursorIBeam;
    case CT_WAIT: case CT_PROGRESS: return OWLCursorWait;
    case CT_HELP: return OWLCursorHelp;
    case CT_EASTRESIZE: case CT_WESTRESIZE: case CT_EASTWESTRESIZE: case CT_COLUMNRESIZE: return OWLCursorResizeEastWest;
    case CT_NORTHRESIZE: case CT_SOUTHRESIZE: case CT_NORTHSOUTHRESIZE: case CT_ROWRESIZE: return OWLCursorResizeNorthSouth;
    case CT_NOTALLOWED: case CT_NODROP: return OWLCursorNotAllowed;
    case CT_GRAB: return OWLCursorGrab;
    case CT_GRABBING: return OWLCursorGrabbing;
    case CT_NONE: return OWLCursorNone;
    default: return OWLCursorPointer;
  }
}

CefRefPtr<CefDictionaryValue> EvalParams(const std::string& script, bool await_promise, bool user_gesture) {
  auto p = CefDictionaryValue::Create();
  p->SetString("expression", script); p->SetBool("returnByValue", true); p->SetBool("awaitPromise", await_promise);
  if (user_gesture) p->SetBool("userGesture", true);
  return p;
}
}  // namespace

BrowserClient::BrowserClient(uint64_t view_id, double width, double height, double scale, bool visible)
    : view_id_(view_id), width_(width), height_(height), scale_(scale), visible_(visible),
      presenter_(view_id, Host::Get().config().render_mode), health_(FreezeWatch::Get().AddView(view_id)) {
  presenter_.SetGeometry(width, height, scale);
  health_->width.store(width); health_->height.store(height); health_->scale.store(scale); health_->visible.store(visible);
}

void BrowserClient::Emit(OWLMessageKind kind, const Encoder& fields, uint64_t req) { Host::Get().Send(kind, req, view_id_, fields); }
void BrowserClient::Error(OWLHostErrorCode code, const std::string& msg) { Host::Get().ReportError(view_id_, code, msg); }
void BrowserClient::Blocked(const std::string& feat, const std::string& detail) { Emit(OWLMessageKindFeatureBlocked, Encoder().String(OWLFieldFeature, feat).String(OWLFieldMessage, detail)); }
bool BrowserClient::ClientAtLeast(uint64_t minor) const { return Host::Get().config().client_minor >= minor; }

void BrowserClient::Resize(double w, double h, double s, double sx, double sy) {
  const bool scale_changed = s != scale_;
  width_ = w; height_ = h; scale_ = s; screen_x_ = sx; screen_y_ = sy;
  presenter_.SetGeometry(w, h, s);
  health_->width.store(w); health_->height.store(h); health_->scale.store(s);
  if (!browser_) return;
  if (scale_changed) browser_->GetHost()->NotifyScreenInfoChanged();
  browser_->GetHost()->WasResized();
  UpdateDisplayLink();
}

void BrowserClient::StopDisplayLink() { [display_link_ invalidate]; display_link_ = nil; display_screen_ = nil; }

void BrowserClient::UpdateDisplayLink() {
  NSArray<NSScreen*>* screens = NSScreen.screens;
  NSScreen* primary = screens.firstObject;
  if (!visible_ || !browser_ || close_requested_ || !primary) return StopDisplayLink();
  NSRect view = NSMakeRect(screen_x_, NSMaxY(primary.frame) - screen_y_ - height_, width_, height_);
  NSScreen* selected = primary; CGFloat largest = 0;
  for (NSScreen* screen in screens) {
    NSRect o = NSIntersectionRect(view, screen.frame);
    if (const CGFloat area = NSWidth(o) * NSHeight(o); area > largest) { largest = area; selected = screen; }
  }
  if (display_screen_ == selected && display_link_) return;
  StopDisplayLink();
  display_screen_ = selected;
  OWLBrowserFrameTarget* target = [OWLBrowserFrameTarget new];
  auto host = browser_->GetHost();
  target.frame = ^{ host->SendExternalBeginFrame(); };
  display_link_ = [selected displayLinkWithTarget:target selector:@selector(tick:)];
  const int max_fps = static_cast<int>(std::max<NSInteger>(1, selected.maximumFramesPerSecond));
  host->SetWindowlessFrameRate(max_fps);
  display_link_.preferredFrameRateRange = CAFrameRateRangeMake(std::min(max_fps, 60), max_fps, max_fps);
  [display_link_ addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

void BrowserClient::SetVisible(bool visible) {
  if (visible != visible_) {
    FreezeWatch::Get().Note("kind=view-visibility view=" + std::to_string(view_id_) +
                            " visible=" + std::to_string(visible) + " browser=" + std::to_string(browser_ != nullptr));
  }
  const bool shown = visible && !visible_;
  visible_ = visible; health_->visible.store(visible);
  if (!browser_) return;
  browser_->GetHost()->WasHidden(!visible);
  UpdateDisplayLink();
  if (shown) browser_->GetHost()->NotifyScreenInfoChanged();
}

void BrowserClient::SetFocused(bool focused) {
  if (focused != focused_) {
    FreezeWatch::Get().Note("kind=view-focus view=" + std::to_string(view_id_) +
                            " focused=" + std::to_string(focused) + " visible=" + std::to_string(visible_));
  }
  focused_ = focused; health_->focused.store(focused);
  if (browser_) browser_->GetHost()->SetFocus(focused);
}

void BrowserClient::RunDevTools(uint64_t req, OWLMessageKind reply, const std::string& method, CefRefPtr<CefDictionaryValue> params) {
  auto fail = [&](const char* json) { Emit(reply, Encoder().Bool(OWLFieldSuccess, false).String(OWLFieldJSON, json), req); };
  if (!browser_) return fail("{\"message\":\"The view is not ready.\"}");
  const int id = ++next_message_id_;
  pending_devtools_[id] = PendingDevTools{req, reply};
  if (browser_->GetHost()->ExecuteDevToolsMethod(id, method, params) == 0) { pending_devtools_.erase(id); fail("{\"message\":\"CEF rejected the DevTools call.\"}"); }
}

void BrowserClient::Evaluate(uint64_t req, const std::string& script) {
  RunDevTools(req, OWLMessageKindEvaluateResult, "Runtime.evaluate", EvalParams(script, false, true));
}

void BrowserClient::DevToolsMethod(uint64_t req, const std::string& method, const std::string& params_json) {
  CefRefPtr<CefDictionaryValue> params;
  if (!params_json.empty() && !(params = ParseObject(params_json))) {
    return Emit(OWLMessageKindDevToolsResult, Encoder().Bool(OWLFieldSuccess, false).String(OWLFieldJSON, "{\"message\":\"DevTools params must be a JSON object.\"}"), req);
  }
  RunDevTools(req, OWLMessageKindDevToolsResult, method, params);
}

void BrowserClient::Snapshot(uint64_t req) {
  if (!visible_ || !presenter_.HasFrame()) {
    auto p = CefDictionaryValue::Create(); p->SetString("format", "png");
    return RunDevTools(req, OWLMessageKindSnapshotResult, "Page.captureScreenshot", p);
  }
  std::vector<uint8_t> png; std::string err;
  if (presenter_.Snapshot(&png, &err)) Emit(OWLMessageKindSnapshotResult, Encoder().Bool(OWLFieldSuccess, true).Bytes(OWLFieldPNG, png.data(), png.size()), req);
  else Emit(OWLMessageKindSnapshotResult, Encoder().Bool(OWLFieldSuccess, false).String(OWLFieldMessage, err), req);
}

void BrowserClient::ShowDevTools() {
  if (!browser_) return Error(OWLHostErrorDevToolsFailed, "The view is not ready.");
  CefWindowInfo wi; wi.runtime_style = CEF_RUNTIME_STYLE_ALLOY; CefBrowserSettings bs;
  browser_->GetHost()->ShowDevTools(wi, nullptr, bs, CefPoint());
  [NSApp activate];
}

bool BrowserClient::IsInputCommand(uint16_t k) {
  return k == OWLMessageKindInputMouse || k == OWLMessageKindInputKey || (k >= OWLMessageKindImeSetComposition && k <= OWLMessageKindDragSourceEnded);
}

void BrowserClient::ReplayInput(uint16_t kind, const Decoder& f) {
  health_->NoteInput(owl_input_class(kind, f.U64(OWLFieldMouseKind).value_or(0), f.U64(OWLFieldKeyKind).value_or(0), f.U64(OWLFieldNativeKeyCode).value_or(0)), NowNanos());
  earliest_input_time_ = owl_input_event_time(f.Double(OWLFieldEventTime).value_or(0), UptimeSeconds(), earliest_input_time_);
  const ScopedInputEvent ev(earliest_input_time_);
  if (!ev.IsInstalled()) { health_->input_failures.fetch_add(1); return Error(OWLHostErrorInputFailed, "Input " + std::to_string(kind) + " could not be given a time."); }
  if (kind == OWLMessageKindInputMouse) return InputMouse(f);
  if (kind == OWLMessageKindInputKey) return InputKey(f);
  HandleBrowserUICommand(kind, f);
}

void BrowserClient::InputMouse(const Decoder& f) {
  auto origin = f.U64(OWLFieldInputOrigin), kind = f.U64(OWLFieldMouseKind);
  auto x = f.Double(OWLFieldX), y = f.Double(OWLFieldY);
  if (!origin || !kind || !x || !y) return Error(OWLHostErrorMalformedMessage, "InputMouse needs InputOrigin, MouseKind, X and Y.");
  if (!browser_) return;
  FocusForAgent(static_cast<OWLInputOrigin>(*origin));
  if (*kind == OWLMouseKindDown) last_pointer_origin_ = static_cast<OWLInputOrigin>(*origin);
  CefMouseEvent ev; ev.x = static_cast<int>(*x); ev.y = static_cast<int>(*y);
  ev.modifiers = static_cast<uint32_t>(f.U64(OWLFieldModifiers).value_or(0));
  auto host = browser_->GetHost();
  switch (*kind) {
    case OWLMouseKindMove: case OWLMouseKindLeave: host->SendMouseMoveEvent(ev, *kind == OWLMouseKindLeave); break;
    case OWLMouseKindDown: case OWLMouseKindUp:
      host->SendMouseClickEvent(ev, static_cast<cef_mouse_button_type_t>(f.U64(OWLFieldButton).value_or(OWLMouseButtonLeft)),
                                *kind == OWLMouseKindUp, static_cast<int>(f.U64(OWLFieldClickCount).value_or(1)));
      break;
    case OWLMouseKindWheel:
      host->SendMouseWheelEvent(ev, static_cast<int>(f.Double(OWLFieldDeltaX).value_or(0)), static_cast<int>(f.Double(OWLFieldDeltaY).value_or(0)));
      break;
    default: Error(OWLHostErrorMalformedMessage, "Unknown MouseKind."); break;
  }
}

void BrowserClient::InputKey(const Decoder& f) {
  auto origin = f.U64(OWLFieldInputOrigin), kind = f.U64(OWLFieldKeyKind), code = f.U64(OWLFieldNativeKeyCode);
  if (!origin || !kind || !code || *kind > OWLKeyKindChar) return Error(OWLHostErrorMalformedMessage, "InputKey needs InputOrigin, a valid KeyKind and NativeKeyCode.");
  if (!browser_) return;
  FocusForAgent(static_cast<OWLInputOrigin>(*origin));
  CefKeyEvent ev;
  ev.type = static_cast<cef_key_event_type_t>(*kind); ev.native_key_code = static_cast<int>(*code);
  ev.modifiers = static_cast<uint32_t>(f.U64(OWLFieldModifiers).value_or(0));
  ev.character = static_cast<char16_t>(f.U64(OWLFieldCharacter).value_or(0));
  ev.unmodified_character = static_cast<char16_t>(f.U64(OWLFieldUnmodifiedCharacter).value_or(0));
  const auto now = std::chrono::steady_clock::now();
  while (!sent_keys_.empty() && now - sent_keys_.front().sent > kSentKeyLifetime) sent_keys_.pop_front();
  sent_keys_.push_back(SentKey{ev.type, ev.native_key_code, static_cast<OWLInputOrigin>(*origin), now});
  browser_->GetHost()->SendKeyEvent(ev);
}

void BrowserClient::OnPopupShow(CefRefPtr<CefBrowser>, bool show) { health_->popup_open.store(show); presenter_.SetPopupVisible(show); }

void BrowserClient::OnPaint(CefRefPtr<CefBrowser>, PaintElementType type, const RectList&, const void* buf, int w, int h) {
  const uint64_t now = NowNanos(), delivered = presenter_.FramesDelivered();
  health_->NotePaint(now);
  NotePresentResult(type, presenter_.PresentPixels(type == PET_POPUP ? OWLLayerPopup : OWLLayerPage, buf, w, h, now), delivered);
}

void BrowserClient::NotePresentResult(PaintElementType type, bool kept, uint64_t delivered_before) {
  const uint64_t now = NowNanos();
  StoreRelaxed(health_->ring_slots, static_cast<uint32_t>(presenter_.PageRingSlots()));
  StoreRelaxed(health_->ring_busy_peak, static_cast<uint32_t>(presenter_.PageRingBusyPeak()));
  if (!kept) { health_->NoteDrop(now); RepaintAfterDrop(type); }
  else if (presenter_.FramesDelivered() != delivered_before) health_->NoteFrame(now);
  else IncRelaxed(health_->present_errors);
}

void BrowserClient::RepaintAfterDrop(PaintElementType type) {
  if (repaint_after_drop_pending_) return;
  repaint_after_drop_pending_ = true;
  CefPostDelayedTask(TID_UI, base::BindOnce([](CefRefPtr<BrowserClient> c, PaintElementType el) {
    c->repaint_after_drop_pending_ = false;
    if (c->browser_) c->browser_->GetHost()->Invalidate(el);
  }, CefRefPtr<BrowserClient>(this), type), kRepaintAfterDropMs);
}

void BrowserClient::OnAcceleratedPaint(CefRefPtr<CefBrowser>, PaintElementType type, const RectList&, const CefAcceleratedPaintInfo& info) {
  const uint64_t now = NowNanos(); health_->NotePaint(now);
  auto surface = static_cast<IOSurfaceRef>(info.shared_texture_io_surface);
  if (!surface) { IncRelaxed(health_->present_errors); return Error(OWLHostErrorRenderFailed, "OnAcceleratedPaint delivered no IOSurface."); }
  int x = 0, y = 0, w = static_cast<int>(IOSurfaceGetWidth(surface)), h = static_cast<int>(IOSurfaceGetHeight(surface));
  if (const cef_rect_t& v = info.extra.visible_rect; v.width > 0 && v.height > 0 && v.x + v.width <= w && v.y + v.height <= h) { x = v.x; y = v.y; w = v.width; h = v.height; }
  const uint64_t delivered = presenter_.FramesDelivered();
  NotePresentResult(type, presenter_.PresentAccelerated(type == PET_POPUP ? OWLLayerPopup : OWLLayerPage, surface, x, y, w, h, now), delivered);
}

void BrowserClient::OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString& url) {
  if (!frame->IsMain()) return;
  earliest_input_time_ = std::max(earliest_input_time_, UptimeSeconds());
  health_->SetSite(SiteOf(url)); health_->NoteNavigation();
  Emit(OWLMessageKindURLChanged, Encoder().String(OWLFieldURL, url.ToString()));
}
void BrowserClient::OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) { Emit(OWLMessageKindTitleChanged, Encoder().String(OWLFieldTitle, title.ToString())); EmitNavigationHistory(); }
void BrowserClient::OnLoadingProgressChange(CefRefPtr<CefBrowser>, double progress) { Emit(OWLMessageKindLoadProgress, Encoder().Double(OWLFieldProgress, progress)); }
bool BrowserClient::OnCursorChange(CefRefPtr<CefBrowser>, CefCursorHandle, cef_cursor_type_t type, const CefCursorInfo&) { Emit(OWLMessageKindCursorChanged, Encoder().U64(OWLFieldCursor, CursorFor(type))); return true; }

void BrowserClient::OnLoadingStateChange(CefRefPtr<CefBrowser>, bool loading, bool back, bool fwd) {
  health_->SetLoading(loading, NowNanos());
  Emit(OWLMessageKindLoadingState, Encoder().Bool(OWLFieldIsLoading, loading).Bool(OWLFieldCanGoBack, back).Bool(OWLFieldCanGoForward, fwd));
  EmitNavigationHistory();
}

void BrowserClient::OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode code, const CefString& text, const CefString& url) {
  if (frame->IsMain()) Emit(OWLMessageKindLoadError, Encoder().I64(OWLFieldErrorCode, code).String(OWLFieldText, text.ToString()).String(OWLFieldURL, url.ToString()));
}

void BrowserClient::OnAfterCreated(CefRefPtr<CefBrowser> browser) {
  browser_ = browser; health_->has_browser.store(true);
  devtools_registration_ = browser->GetHost()->AddDevToolsMessageObserver(this);
  if (close_requested_) return browser->GetHost()->CloseBrowser(true);
  UpdateDisplayLink();
  if (!visible_) browser->GetHost()->WasHidden(true);
  if (ClientHandlesPrompts()) InstallPageBridge();
  if (ClientHandlesBrowsing()) InstallMediaBridge();
  Emit(OWLMessageKindViewCreated);
}

void BrowserClient::OnBeforeClose(CefRefPtr<CefBrowser>) {
  StopDisplayLink();
  devtools_registration_ = nullptr; browser_ = nullptr; health_->has_browser.store(false); probe_ = RendererProbe();
  CancelPendingPrompts("The view was closed.");
  for (const auto& [id, p] : pending_devtools_) if (p.request != 0) Emit(p.reply, Encoder().Bool(OWLFieldSuccess, false).String(OWLFieldJSON, "{\"message\":\"The view was closed.\"}"), p.request);
  pending_devtools_.clear();
  Host::Get().OnBrowserClosed(view_id_);
}

void BrowserClient::OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus status, int code, const CefString& err) {
  probe_ = RendererProbe(); health_->unresponsive.store(false);
  FreezeWatch::Get().Note("kind=renderer-gone view=" + std::to_string(view_id_) + " status=" + std::to_string(status) + " code=" + std::to_string(code));
  Emit(OWLMessageKindRendererGone, Encoder().I64(OWLFieldStatus, status).I64(OWLFieldErrorCode, code).String(OWLFieldMessage, err.ToString()));
}

void BrowserClient::OnFindResult(CefRefPtr<CefBrowser>, int, int count, const CefRect&, int active, bool final_update) {
  Emit(OWLMessageKindFindResult, Encoder().I64(OWLFieldCount, count).I64(OWLFieldActiveMatch, active).Bool(OWLFieldFinalUpdate, final_update));
}

bool BrowserClient::OnKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent& ev, CefEventHandle) {
  IncRelaxed(health_->keys_returned);
  OWLInputOrigin origin = OWLInputOriginUser; bool matched = false;
  while (!sent_keys_.empty()) {
    SentKey sent = sent_keys_.front(); sent_keys_.pop_front();
    if (sent.type == ev.type && sent.native_key_code == ev.native_key_code) { origin = sent.origin; matched = true; break; }
  }
  if (matched && origin == OWLInputOriginUser && (ev.type == KEYEVENT_RAWKEYDOWN || ev.type == KEYEVENT_KEYDOWN)) {
    Emit(OWLMessageKindKeyUnhandled, Encoder().U64(OWLFieldKeyKind, static_cast<uint64_t>(ev.type))
         .U64(OWLFieldNativeKeyCode, static_cast<uint64_t>(ev.native_key_code)).U64(OWLFieldModifiers, ev.modifiers)
         .U64(OWLFieldCharacter, ev.character).U64(OWLFieldUnmodifiedCharacter, ev.unmodified_character));
  }
  return true;
}

void BrowserClient::ReplyWithScreenshot(uint64_t req, bool ok, const std::string& json) {
  auto parsed = ok ? ParseObject(json) : nullptr;
  auto bytes = parsed ? BinaryBytes(CefBase64Decode(parsed->GetString("data"))) : std::vector<uint8_t>{};
  if (bytes.empty()) return Emit(OWLMessageKindSnapshotResult, Encoder().Bool(OWLFieldSuccess, false).String(OWLFieldMessage, "Page.captureScreenshot failed: " + json), req);
  Emit(OWLMessageKindSnapshotResult, Encoder().Bool(OWLFieldSuccess, true).Bytes(OWLFieldPNG, bytes.data(), bytes.size()), req);
}

void BrowserClient::OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int id, bool ok, const void* res, size_t size) {
  const std::string json(static_cast<const char*>(res), size);
  if (HandleProbeResult(id, ok, json)) return;
  auto found = pending_devtools_.find(id);
  if (found == pending_devtools_.end()) return;
  PendingDevTools p = found->second; pending_devtools_.erase(found);
  if (p.request == 0) { if (!ok) Error(OWLHostErrorDevToolsFailed, "Internal DevTools call failed: " + json); return; }
  if (p.reply == OWLMessageKindSnapshotResult) return ReplyWithScreenshot(p.request, ok, json);
  Emit(p.reply, Encoder().Bool(OWLFieldSuccess, ok).String(OWLFieldJSON, json), p.request);
}

// MARK: Freeze diagnostics

bool BrowserClient::OnRenderProcessUnresponsive(CefRefPtr<CefBrowser>, CefRefPtr<CefUnresponsiveProcessCallback>) {
  unresponsive_since_nanos_ = NowNanos(); health_->unresponsive.store(true);
  FreezeWatch::Get().Report(OWLHealthKindRendererUnresponsive, view_id_, 0,
                            "kind=renderer-unresponsive view=" + std::to_string(view_id_) + " " +
                            health_->Line(unresponsive_since_nanos_, 0) + " " + PresentationState());
  return false;
}

void BrowserClient::OnRenderProcessResponsive(CefRefPtr<CefBrowser>) {
  const bool started = unresponsive_since_nanos_ != 0;
  const uint64_t lasted = started ? MsSince(unresponsive_since_nanos_) : 0;
  unresponsive_since_nanos_ = 0; health_->unresponsive.store(false);
  FreezeWatch::Get().Report(OWLHealthKindRendererResponsive, view_id_, lasted,
                            "kind=renderer-responsive view=" + std::to_string(view_id_) + " unresponsive_ms=" + (started ? std::to_string(lasted) : "unreported"));
}

size_t BrowserClient::PendingPromptCount() const {
  return dialogs_.size() + permission_prompts_.size() + media_requests_.size() + file_dialogs_.size() +
         download_requests_.size() + context_menus_.size() + auth_requests_.size() + certificate_errors_.size() + color_requests_.size();
}

std::string BrowserClient::PresentationState() const {
  const Presenter::RingState r = presenter_.PageRing();
  return "ring=slots:" + std::to_string(r.slots) + ",in_use:" + std::to_string(r.in_use) +
         ",unacked:" + std::to_string(r.awaiting_ack) + ",dropped:" + std::to_string(r.dropped) +
         " prompts=" + std::to_string(PendingPromptCount()) + " dialogs=" + std::to_string(dialogs_.size()) +
         " devtools_pending=" + std::to_string(pending_devtools_.size());
}

void BrowserClient::ReportProbe(const std::string& verdict, uint64_t elapsed_ms) {
  FreezeWatch::Get().Report(OWLHealthKindRendererProbe, view_id_, elapsed_ms,
                            "kind=renderer-probe view=" + std::to_string(view_id_) + " " + verdict + " " + PresentationState());
}

void BrowserClient::ProbeRenderer(bool quiet, uint64_t frames_after_nanos) {
  if (probe_.stage != RendererProbe::Stage::kIdle) {
    const uint64_t waited = MsSince(probe_.started_nanos);
    if (waited * NSEC_PER_MSEC < kProbeForgetNanos) {
      if (frames_after_nanos != 0) {
        if (probe_.timed_out) health_->frames_stopped_after.store(frames_after_nanos); else probe_.frames_after_nanos = frames_after_nanos;
        return;
      }
      if (quiet || (probe_.quiet && !probe_.timed_out)) { probe_.quiet = probe_.quiet && quiet; return; }
      return ReportProbe(std::string(probe_.stage == RendererProbe::Stage::kAnswer ? "renderer=hung" : "renderer=alive frames=stopped") +
                         " asked=earlier waiting_ms=" + std::to_string(waited), waited);
    }
    probe_ = RendererProbe();
  }
  if (!browser_) { if (!quiet) ReportProbe("renderer=unknown why=no-browser", 0); return; }
  probe_.quiet = quiet; probe_.frames_after_nanos = frames_after_nanos;
  StartProbeStage(RendererProbe::Stage::kAnswer, kProbeStateScript, false, kProbeAnswerMs);
}

void BrowserClient::StartProbeStage(RendererProbe::Stage stage, const char* script, bool await_promise, int64_t timeout_ms) {
  const int id = ++next_message_id_;
  if (browser_->GetHost()->ExecuteDevToolsMethod(id, "Runtime.evaluate", EvalParams(script, await_promise, false)) == 0) {
    probe_ = RendererProbe();
    return ReportProbe("renderer=unknown why=devtools-rejected", 0);
  }
  probe_.stage = stage; probe_.message_id = id; probe_.serial = ++probe_serial_; probe_.started_nanos = NowNanos(); probe_.timed_out = false;
  CefPostDelayedTask(TID_UI, base::BindOnce([](CefRefPtr<BrowserClient> c, uint64_t s) { c->ProbeTimedOut(s); },
                                            CefRefPtr<BrowserClient>(this), probe_.serial), timeout_ms);
}

void BrowserClient::ProbeTimedOut(uint64_t serial) {
  if (probe_.stage == RendererProbe::Stage::kIdle || probe_.serial != serial || probe_.timed_out) return;
  probe_.timed_out = true;
  if (probe_.frames_after_nanos != 0) health_->frames_stopped_after.store(probe_.frames_after_nanos);
  const uint64_t waited = MsSince(probe_.started_nanos);
  if (probe_.stage == RendererProbe::Stage::kAnswer) {
    const char* asked = !probe_.quiet ? "" : probe_.frames_after_nanos != 0 ? " asked=frames-stopped" : " asked=while-in-use";
    ReportProbe("renderer=hung waited_ms=" + std::to_string(waited) + asked, waited);
  } else {
    ReportProbe("renderer=alive answer_ms=" + std::to_string(probe_.answer_milliseconds) + " page=" + probe_.page_state +
                " frames=stopped waited_ms=" + std::to_string(waited), waited);
  }
}

bool BrowserClient::HandleProbeResult(int id, bool ok, const std::string& json) {
  if (probe_.stage == RendererProbe::Stage::kIdle || id != probe_.message_id) return false;
  const uint64_t took = MsSince(probe_.started_nanos);
  const bool late = probe_.timed_out, write = !probe_.quiet || late;
  if (probe_.stage == RendererProbe::Stage::kFrame) {
    if (write) {
      ReportProbe(late ? "renderer=alive frames=resumed answered_after_ms=" + std::to_string(took)
                       : "renderer=alive answer_ms=" + std::to_string(probe_.answer_milliseconds) + " page=" +
                             probe_.page_state + " frames=alive frame_ms=" + std::to_string(took), took);
    }
    probe_ = RendererProbe();
    return true;
  }
  probe_.answer_milliseconds = took;
  probe_.page_state = ProbeState(ok, json);
  const bool hidden = probe_.page_state.rfind("hidden", 0) == 0;
  if (probe_.quiet && probe_.frames_after_nanos == 0 && !late) { probe_ = RendererProbe(); return true; }
  if (late || hidden || !browser_) {
    if (write) {
      ReportProbe(late ? "renderer=recovered answered_after_ms=" + std::to_string(took) + " page=" + probe_.page_state
                       : "renderer=alive answer_ms=" + std::to_string(took) + " page=" + probe_.page_state + " frames=not-asked", took);
    }
    probe_ = RendererProbe();
    return true;
  }
  StartProbeStage(RendererProbe::Stage::kFrame, kProbeFrameScript, true, kProbeFrameMs);
  return true;
}

}  // namespace owl
