#include "OWLHost.hpp"
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <unistd.h>
#include <algorithm>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <optional>
#include <utility>
#include <vector>
#include "OWLBrowserClient.hpp"
#include "OWLFreezeWatch.hpp"
#include "OWLPresenter.hpp"
#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_version.h"
#include "include/wrapper/cef_library_loader.h"

@interface OWLHostApplication : NSApplication <CefAppProtocol> {
  BOOL _handlingSendEvent;
  NSMutableArray<NSEvent*>* _replayedInputEvents;
}
- (void)beginReplayingInputWithEvent:(NSEvent*)event;
- (void)endReplayingInput;
@end

@implementation OWLHostApplication
- (NSEvent*)currentEvent { NSEvent* r = _replayedInputEvents.lastObject; return r != nil ? r : [super currentEvent]; }
- (void)beginReplayingInputWithEvent:(NSEvent*)event { if (!_replayedInputEvents) _replayedInputEvents = [NSMutableArray array]; [_replayedInputEvents addObject:event]; }
- (void)endReplayingInput { [_replayedInputEvents removeLastObject]; }
- (BOOL)isHandlingSendEvent { return _handlingSendEvent; }
- (void)setHandlingSendEvent:(BOOL)v { _handlingSendEvent = v; }
- (void)sendEvent:(NSEvent*)event { CefScopedSendingEvent scoper; [super sendEvent:event]; }
- (void)terminate:(id)sender { (void)sender; owl::Host::Get().BeginShutdown("terminate: was sent to the host application"); }
@end

namespace owl {
namespace {
constexpr uint32_t kSendTimeoutMs = 250;
constexpr int64_t kAckTimeoutSeconds = 10, kShutdownWatchdogSeconds = 5;

void Log(const char* format, ...) __attribute__((format(printf, 1, 2)));
void Log(const char* format, ...) {
  va_list args; va_start(args, format);
  std::fprintf(stderr, "owl-host[%d]: ", getpid()); std::vfprintf(stderr, format, args); std::fputc('\n', stderr);
  va_end(args);
}

unsigned long long ULL(auto v) { return static_cast<unsigned long long>(v); }
long long LL(auto v) { return static_cast<long long>(v); }
void OnMessageThunk(void*, owl_message* m) { Host::Get().OnChannelMessage(m); }
void OnEventThunk(void*, owl_channel_event e, int64_t d) { Host::Get().OnChannelEvent(e, d); }

bool IsValidStorageKey(const std::string& k) {
  return !k.empty() && k.size() <= 64 && std::all_of(k.begin(), k.end(), [](char c) { return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'); });
}

class PopupSettingHandler : public CefRequestContextHandler {
 public:
  void OnRequestContextInitialized(CefRefPtr<CefRequestContext> ctx) override {
    ctx->SetContentSetting(CefString(), CefString(), CEF_CONTENT_SETTING_TYPE_POPUPS, CEF_CONTENT_SETTING_VALUE_ALLOW);
  }
 private:
  IMPLEMENT_REFCOUNTING(PopupSettingHandler);
};

class HostApp : public CefApp, public CefBrowserProcessHandler {
 public:
  HostApp(bool mock_kc, bool dp, std::string ext) : use_mock_keychain_(mock_kc), devtools_pipe_(dp), load_extension_(std::move(ext)) {}
  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
  void OnBeforeCommandLineProcessing(const CefString& proc, CefRefPtr<CefCommandLine> cmd) override {
    if (!proc.empty()) return;
    if (use_mock_keychain_) cmd->AppendSwitch("use-mock-keychain");
    cmd->AppendSwitchWithValue("disable-features", OWL_CHROMIUM_DISABLED_FEATURES);
    cmd->AppendSwitch("disable-chrome-login-prompt");
    if (devtools_pipe_) cmd->AppendSwitch("remote-debugging-pipe");
    if (!load_extension_.empty()) cmd->AppendSwitchWithValue("load-extension", load_extension_);
  }
  void OnContextInitialized() override { Host::Get().OnContextInitialized(); }
 private:
  bool use_mock_keychain_, devtools_pipe_;
  std::string load_extension_;
  IMPLEMENT_REFCOUNTING(HostApp);
};

bool RemoteLayerAvailable() {
  Class cls = NSClassFromString(@"CAContext");
  return cls != Nil && [cls respondsToSelector:NSSelectorFromString(@"contextWithCGSConnection:options:")];
}
OWLHostApplication* HostApplication() { return [NSApp isKindOfClass:[OWLHostApplication class]] ? (OWLHostApplication*)NSApp : nil; }
}  // namespace

std::string LoadExtensionSwitch(const std::vector<std::string>& paths, std::vector<std::string>* rejected) {
  std::string joined; NSFileManager* fm = NSFileManager.defaultManager;
  for (const std::string& p : paths) {
    BOOL is_dir = NO; NSString* ns = [NSString stringWithUTF8String:p.c_str()];
    if (p.empty() || p[0] != '/') rejected->push_back(p + ": not an absolute path");
    else if (p.find(',') != std::string::npos) rejected->push_back(p + ": Chromium splits the switch on commas");
    else if (![fm fileExistsAtPath:ns isDirectory:&is_dir] || !is_dir) rejected->push_back(p + ": not a folder");
    else if (![fm fileExistsAtPath:[ns stringByAppendingPathComponent:@"manifest.json"]]) rejected->push_back(p + ": no manifest.json");
    else joined += (joined.empty() ? "" : ",") + p;
  }
  return joined;
}

int DisplayFrameRate() {
  NSInteger rate = 60;
  for (NSScreen* s in NSScreen.screens) rate = std::max(rate, s.maximumFramesPerSecond);
  return static_cast<int>(rate);
}

void ConfigureWindowless(CefWindowInfo* wi, CefBrowserSettings* bs) {
  wi->SetAsWindowless(nullptr); wi->shared_texture_enabled = true; wi->external_begin_frame_enabled = true; wi->runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  bs->windowless_frame_rate = DisplayFrameRate(); bs->background_color = CefColorSetARGB(255, 255, 255, 255);
}

ScopedInputEvent::ScopedInputEvent(double event_time) {
  OWLHostApplication* app = HostApplication();
  NSEvent* ev = [NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:event_time windowNumber:0 context:nil subtype:0 data1:0 data2:0];
  if (!app || !ev) return;
  [app beginReplayingInputWithEvent:ev]; installed_ = true;
}
ScopedInputEvent::~ScopedInputEvent() { if (installed_) [HostApplication() endReplayingInput]; }

Host& Host::Get() { static Host* host = new Host(); return *host; }

bool Host::ParseOptions(int argc, char* argv[]) {
  for (int i = 1; i < argc; ++i) {
    const std::string arg = argv[i];
    auto val = [&](const char* p) -> std::optional<std::string> { const size_t n = std::strlen(p); return arg.compare(0, n, p) == 0 ? std::optional(arg.substr(n)) : std::nullopt; };
    if (auto s = val("--owl-service=")) options_.service = *s;
    else if (auto t = val("--owl-token=")) options_.token = *t;
    else if (auto p = val("--owl-parent-pid=")) options_.parent_pid = static_cast<pid_t>(std::strtol(p->c_str(), nullptr, 10));
    else if (arg == "--owl-devtools-pipe") options_.devtools_pipe = true;
  }
  return !options_.service.empty() && !options_.token.empty() && options_.parent_pid > 0;
}

bool Host::Connect() {
  owl_channel* ch = nullptr;
  if (kern_return_t kr = owl_channel_connect(options_.service.c_str(), &ch); kr != KERN_SUCCESS || !ch) {
    Log("cannot connect to %s: %s (%d)", options_.service.c_str(), owl_error_string(kr), kr);
    return false;
  }
  channel_ = ch;
  owl_channel_set_expected_pid(channel_, options_.parent_pid);
  owl_channel_start(channel_, dispatch_get_main_queue(), nullptr, OnMessageThunk, OnEventThunk);
  char ver[64];
  std::snprintf(ver, sizeof(ver), "%d.%d.%d.%d", CHROME_VERSION_MAJOR, CHROME_VERSION_MINOR, CHROME_VERSION_BUILD, CHROME_VERSION_PATCH);
  Send(OWLMessageKindHello, 0, 0, Encoder().U64(OWLFieldProtocolMajor, OWL_PROTOCOL_MAJOR).U64(OWLFieldProtocolMinor, OWL_PROTOCOL_MINOR)
       .String(OWLFieldToken, options_.token).U64(OWLFieldHostPID, static_cast<uint64_t>(getpid()))
       .String(OWLFieldCEFVersion, CEF_VERSION).String(OWLFieldChromiumVersion, ver), owl_channel_receive_port(channel_), MACH_MSG_TYPE_MAKE_SEND);
  return true;
}

bool Host::WaitForAck() {
  NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:kAckTimeoutSeconds];
  while (!ack_received_ && !shutting_down_ && deadline.timeIntervalSinceNow > 0) {
    @autoreleasepool { [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]]; }
  }
  if (!ack_received_) { Log("no HelloAck from the client within %llds", LL(kAckTimeoutSeconds)); return false; }
  return ack_accepted_;
}

void Host::HandleHelloAck(const Decoder& f) {
  ack_received_ = true;
  if (!f.Bool(OWLFieldAccepted).value_or(false)) { Log("client rejected the handshake: %s", f.String(OWLFieldReason).value_or("no reason").c_str()); return; }
  auto root = f.String(OWLFieldRootCachePath);
  if (!root || root->empty()) { Log("HelloAck has no RootCachePath"); return; }
  config_.root_cache_path = *root; config_.locale = f.String(OWLFieldLocale).value_or("");
  config_.keychain_service = f.String(OWLFieldKeychainService).value_or("");
  config_.remote_debugging_port = static_cast<int>(f.U64(OWLFieldRemoteDebuggingPort).value_or(0));
  config_.use_mock_keychain = f.Bool(OWLFieldUseMockKeychain).value_or(false);
  config_.disable_sandbox = f.Bool(OWLFieldDisableSandbox).value_or(false);
  config_.render_mode = f.U64(OWLFieldRenderMode).value_or(OWLRenderModeRemoteLayer) == OWLRenderModeIOSurface ? OWLRenderModeIOSurface : OWLRenderModeRemoteLayer;
  config_.client_minor = f.U64(OWLFieldProtocolMinor).value_or(0);
  config_.extension_paths_json = f.String(OWLFieldExtensionPaths).value_or("");
  ack_accepted_ = true;
}

bool Host::InitializeCef(int argc, char* argv[]) {
  auto fail = [&](const std::string& r) { Send(OWLMessageKindInitFailed, 0, 0, Encoder().String(OWLFieldReason, r)); return false; };
  NSBundle* bundle = NSBundle.mainBundle;
  NSString *frameworks = bundle.privateFrameworksPath, *exec = bundle.executablePath.lastPathComponent;
  if (!frameworks || !exec) return fail("The host is not running from its app bundle.");
  NSString* helper_name = [exec stringByAppendingString:@" Helper"];
  NSString* helper = [frameworks stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.app/Contents/MacOS/%@", helper_name, helper_name]];
  NSString* framework = [frameworks stringByAppendingPathComponent:@"Chromium Embedded Framework.framework"];
  NSError* dir_err = nil;
  if (![NSFileManager.defaultManager createDirectoryAtPath:[NSString stringWithUTF8String:config_.root_cache_path.c_str()] withIntermediateDirectories:YES attributes:nil error:&dir_err]) {
    const char* d = dir_err.localizedDescription.UTF8String;
    return fail(std::string("Cannot create the Chromium profile directory: ") + (d ? d : "unknown error"));
  }
  CefMainArgs main_args(argc, argv); CefSettings s;
  s.no_sandbox = config_.disable_sandbox; s.windowless_rendering_enabled = true; s.command_line_args_disabled = true;
  s.persist_session_cookies = true; s.remote_debugging_port = config_.remote_debugging_port; s.log_severity = LOGSEVERITY_WARNING;
  CefString(&s.browser_subprocess_path) = helper.UTF8String; CefString(&s.framework_dir_path) = framework.UTF8String;
  CefString(&s.main_bundle_path) = bundle.bundlePath.UTF8String; CefString(&s.root_cache_path) = config_.root_cache_path;
  CefString(&s.log_file) = config_.root_cache_path + "/chromium-host.log";
  if (!config_.locale.empty()) CefString(&s.locale) = config_.locale;
  if (!config_.keychain_service.empty()) CefString(&s.keychain_service_name) = config_.keychain_service;
  const bool devtools_pipe = options_.devtools_pipe && fcntl(3, F_GETFD) != -1 && fcntl(4, F_GETFD) != -1;
  if (options_.devtools_pipe && !devtools_pipe) Log("--owl-devtools-pipe without fds 3 and 4; DevTools stays closed");
  std::string load_extension;
  if (!config_.extension_paths_json.empty()) {
    std::vector<std::string> paths, rejected;
    const auto& json = config_.extension_paths_json;
    id decoded = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json.data() length:json.size()] options:0 error:nil];
    if ([decoded isKindOfClass:NSArray.class]) {
      for (id v in (NSArray*)decoded) {
        if (![v isKindOfClass:NSString.class]) { paths.clear(); rejected.push_back("ExtensionPaths contains a non-string entry"); break; }
        paths.emplace_back([(NSString*)v UTF8String]);
      }
    } else rejected.push_back("ExtensionPaths is not a JSON list of strings");
    load_extension = LoadExtensionSwitch(paths, &rejected);
    for (const std::string& r : rejected) ReportError(0, OWLHostErrorMalformedMessage, "Extension not loaded: " + r + ".");
  }
  CefRefPtr<HostApp> app(new HostApp(config_.use_mock_keychain, devtools_pipe, std::move(load_extension)));
  if (!CefInitialize(main_args, s, app.get(), nullptr)) {
    return fail("CefInitialize failed with exit code " + std::to_string(CefGetExitCode()) + ". Another process may be using " + config_.root_cache_path + ".");
  }
  cef_initialized_ = true;
  return true;
}

int Host::Run(int argc, char* argv[]) {
  start_nanos_ = NowNanos();
  if (!ParseOptions(argc, argv)) { Log("usage: %s --owl-service=<name> --owl-token=<token> --owl-parent-pid=<pid>", argv[0]); return 64; }
  if (getppid() != options_.parent_pid) { Log("parent %d is gone (getppid=%d); exiting", options_.parent_pid, getppid()); return 0; }
  [OWLHostApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  dispatch_source_t watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, static_cast<uintptr_t>(options_.parent_pid), DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  dispatch_source_set_event_handler(watch, ^{ BeginShutdown("the client process exited"); });
  dispatch_activate(watch);
  if (!Connect()) return 69;
  if (!WaitForAck()) return shutting_down_ ? 0 : 65;
  if (config_.render_mode == OWLRenderModeRemoteLayer && !RemoteLayerAvailable()) { Log("CAContext is unavailable; falling back to iosurface mode"); config_.render_mode = OWLRenderModeIOSurface; }
  CefScopedLibraryLoader loader;
  if (!loader.LoadInMain()) { Send(OWLMessageKindInitFailed, 0, 0, Encoder().String(OWLFieldReason, "Could not load Chromium Embedded Framework.")); return 70; }
  if (!InitializeCef(argc, argv)) return 70;
  CefRunMessageLoop();
  views_.clear(); profiles_.clear();
  const uint64_t t0 = NowNanos();
  CefShutdown();
  Log("CefShutdown finished in %llu ms", ULL((NowNanos() - t0) / 1000000));
  return 0;
}

void Host::OnContextInitialized() {
  context_ready_ = true;
  const uint64_t elapsed = (NowNanos() - start_nanos_) / 1000000;
  Log("CEF %s ready in %llu ms (render mode %llu, client protocol minor %llu)", CEF_VERSION, ULL(elapsed), ULL(config_.render_mode), ULL(config_.client_minor));
  Send(OWLMessageKindReady, 0, 0, Encoder().U64(OWLFieldElapsedMilliseconds, elapsed).U64(OWLFieldRenderMode, config_.render_mode));
  FreezeWatch::Get().Start(channel_, config_.client_minor >= OWL_PROTOCOL_MINOR_HEALTH, [](uint64_t id, bool q, uint64_t after) { Host::Get().ProbeView(id, q, after); });
  FreezeWatch::Get().Note("kind=host-ready pid=" + std::to_string(getpid()) + " init_ms=" + std::to_string(elapsed) + " frame_rate=" + std::to_string(DisplayFrameRate()));
  if (shutting_down_ && views_.empty()) QuitLoop();
}

void Host::Send(OWLMessageKind kind, uint64_t req, uint64_t target, const Encoder& payload, mach_port_t port, mach_msg_type_name_t disp) {
  if (!channel_) return;
  const auto& data = payload.data();
  const uint64_t start = NowNanos();
  const kern_return_t kr = owl_channel_send(channel_, kind, req, target, data.data(), data.size(), port, disp, kSendTimeoutMs);
  if (kr == KERN_SUCCESS) return;
  if (kr == MACH_SEND_TIMED_OUT) { const uint64_t end = NowNanos(); FreezeWatch::Get().NoteSendFailure(end, end - start); }
  if (kr == MACH_SEND_INVALID_DEST && shutting_down_) return;
  Log("send of message %u failed: %s (%d)", kind, owl_error_string(kr), kr);
  if (kr == MACH_SEND_INVALID_DEST) BeginShutdown("the client channel is gone");
}

void Host::ReportError(uint64_t target, OWLHostErrorCode code, const std::string& msg) {
  Log("error %llu for target %llu: %s", ULL(code), ULL(target), msg.c_str());
  Send(OWLMessageKindHostError, 0, target, Encoder().U64(OWLFieldErrorCode, code).String(OWLFieldMessage, msg));
}

void Host::QuitLoop() { if (!quit_posted_ && cef_initialized_) { quit_posted_ = true; CefQuitMessageLoop(); } }

void Host::BeginShutdown(const char* reason) {
  if (shutting_down_) return;
  shutting_down_ = true;
  Log("shutting down: %s", reason);
  FreezeWatch::Get().Note(std::string("kind=host-shutdown reason=\"") + reason + "\""); FreezeWatch::Get().Stop();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kShutdownWatchdogSeconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    Log("shutdown did not finish in %llds; exiting", LL(kShutdownWatchdogSeconds)); _exit(3);
  });
  if (!cef_initialized_) return;
  if (views_.empty()) return QuitLoop();
  std::vector<CefRefPtr<BrowserClient>> closing; closing.reserve(views_.size());
  for (const auto& [id, v] : views_) closing.push_back(v);
  for (const auto& v : closing) v->Close();
}

void Host::OnBrowserClosed(uint64_t id) { Send(OWLMessageKindViewClosed, 0, id, Encoder()); views_.erase(id); if (shutting_down_ && views_.empty()) QuitLoop(); }
void Host::ProbeView(uint64_t id, bool q, uint64_t after) { if (auto it = views_.find(id); it != views_.end() && !shutting_down_) { CefRefPtr<BrowserClient> v = it->second; v->ProbeRenderer(q, after); } }
uint64_t Host::AllocateHostViewID() { while (views_.count(next_host_view_id_) != 0) ++next_host_view_id_; return next_host_view_id_++; }
void Host::AdoptView(uint64_t id, CefRefPtr<BrowserClient> c) { views_[id] = c; }
void Host::AbandonView(uint64_t id) { if (views_.erase(id) != 0) Send(OWLMessageKindViewClosed, 0, id, Encoder()); if (shutting_down_ && views_.empty()) QuitLoop(); }

void Host::OnChannelEvent(owl_channel_event ev, int64_t d) {
  switch (ev) {
    case OWL_CHANNEL_EVENT_PEER_DIED: BeginShutdown("the client channel closed"); break;
    case OWL_CHANNEL_EVENT_RECEIVE_FAILED: Log("receive failed: %s (%lld)", owl_error_string(static_cast<kern_return_t>(d)), LL(d)); break;
    case OWL_CHANNEL_EVENT_SENDER_REJECTED: Log("rejected a message from pid %lld", LL(d)); break;
    case OWL_CHANNEL_EVENT_MALFORMED: Log("dropped a malformed message of %lld bytes", LL(d)); break;
    case OWL_CHANNEL_EVENT_TOO_LARGE: Log("dropped a message of %lld bytes, more than the channel takes", LL(d)); break;
    case OWL_CHANNEL_EVENT_CANCELLED: break;
  }
}

void Host::OnChannelMessage(owl_message* m) {
  if (m->protocol_major != OWL_PROTOCOL_MAJOR) return ReportError(m->target, OWLHostErrorMalformedMessage, "Protocol major " + std::to_string(m->protocol_major) + " is not supported.");
  auto f = Decoder::Parse(m->payload, m->payload_length);
  if (!f) return ReportError(m->target, OWLHostErrorMalformedMessage, "Message " + std::to_string(m->kind) + " has a malformed payload.");
  if (m->kind < OWLMessageKindProfileCreate) HandleSessionMessage(m, *f);
  else if (m->kind < OWLMessageKindViewCreate) HandleProfileMessage(m, *f);
  else HandleViewMessage(m, *f);
}

void Host::HandleSessionMessage(owl_message* m, const Decoder& f) {
  switch (m->kind) {
    case OWLMessageKindHelloAck: HandleHelloAck(f); break;
    case OWLMessageKindPing: Send(OWLMessageKindPong, m->request, 0, Encoder()); break;
    case OWLMessageKindShutdown: BeginShutdown("the client requested it"); break;
    default: ReportError(0, OWLHostErrorUnknownMessage, "Unknown session message " + std::to_string(m->kind) + "."); break;
  }
}

void Host::HandleProfileMessage(owl_message* m, const Decoder& f) {
  const uint64_t id = m->target;
  if (!context_ready_) return ReportError(id, OWLHostErrorProfileCreateFailed, "Chromium is not ready yet.");
  if (m->kind == OWLMessageKindProfileDestroy) { profiles_.erase(id); return; }
  if (m->kind != OWLMessageKindProfileCreate) return ReportError(id, OWLHostErrorUnknownMessage, "Unknown profile message " + std::to_string(m->kind) + ".");
  auto key = f.String(OWLFieldStorageKey); auto persistent = f.Bool(OWLFieldPersistent);
  if (!key || !persistent || !IsValidStorageKey(*key)) return ReportError(id, OWLHostErrorProfileCreateFailed, "ProfileCreate needs a hex StorageKey and Persistent.");
  CefRequestContextSettings s;
  if (*persistent) { CefString(&s.cache_path) = config_.root_cache_path + "/Profile-" + *key; s.persist_session_cookies = true; }
  CefRefPtr<CefRequestContextHandler> h = (*persistent && config_.client_minor >= OWL_PROTOCOL_MINOR_PROMPTS) ? new PopupSettingHandler() : nullptr;
  auto ctx = CefRequestContext::CreateContext(s, h);
  if (!ctx) return ReportError(id, OWLHostErrorProfileCreateFailed, "CefRequestContext::CreateContext failed for profile " + *key + ".");
  profiles_[id] = ctx;
}

void Host::CreateView(uint64_t id, const Decoder& f) {
  if (shutting_down_) return;
  auto pid = f.U64(OWLFieldProfileID); auto found = pid ? profiles_.find(*pid) : profiles_.end();
  if (found == profiles_.end()) return ReportError(id, OWLHostErrorUnknownProfile, "ViewCreate names an unknown profile.");
  if (views_.count(id) != 0) return ReportError(id, OWLHostErrorViewCreateFailed, "The view already exists.");
  CefRefPtr<BrowserClient> c(new BrowserClient(id, std::max(1.0, f.Double(OWLFieldWidth).value_or(800)), std::max(1.0, f.Double(OWLFieldHeight).value_or(600)),
                                               std::max(1.0, f.Double(OWLFieldScale).value_or(2)), f.Bool(OWLFieldVisible).value_or(true)));
  c->ApplyInitialPolicies(f);
  std::string err;
  if (!c->StartPresenter(&err)) return ReportError(id, OWLHostErrorViewCreateFailed, err);
  CefWindowInfo wi; CefBrowserSettings bs; ConfigureWindowless(&wi, &bs);
  if (!CefBrowserHost::CreateBrowser(wi, c, f.String(OWLFieldURL).value_or("about:blank"), bs, nullptr, found->second)) return ReportError(id, OWLHostErrorViewCreateFailed, "CefBrowserHost::CreateBrowser failed.");
  views_[id] = c;
}

void Host::HandleViewMessage(owl_message* m, const Decoder& f) {
  const uint64_t id = m->target;
  if (m->kind == OWLMessageKindViewCreate) {
    if (!context_ready_) return ReportError(id, OWLHostErrorViewCreateFailed, "Chromium is not ready yet.");
    return CreateView(id, f);
  }
  auto found = views_.find(id);
  if (found == views_.end()) return ReportError(id, OWLHostErrorUnknownView, "Message " + std::to_string(m->kind) + " names an unknown view.");
  CefRefPtr<BrowserClient> v = found->second;
  if (BrowserClient::IsInputCommand(m->kind)) return v->ReplayInput(m->kind, f);
  if (BrowserClient::IsBrowserUICommand(m->kind)) return v->HandleBrowserUICommand(m->kind, f);
  switch (m->kind) {
    case OWLMessageKindViewClose: v->Close(); break;
    case OWLMessageKindViewResize: v->Resize(f.Double(OWLFieldWidth).value_or(1), f.Double(OWLFieldHeight).value_or(1), f.Double(OWLFieldScale).value_or(1), f.Double(OWLFieldScreenX).value_or(0), f.Double(OWLFieldScreenY).value_or(0)); break;
    case OWLMessageKindViewVisibility: v->SetVisible(f.Bool(OWLFieldVisible).value_or(true)); break;
    case OWLMessageKindViewFocus: v->SetFocused(f.Bool(OWLFieldFocused).value_or(false)); break;
    case OWLMessageKindNavigate: v->Navigate(f.String(OWLFieldURL).value_or("about:blank")); break;
    case OWLMessageKindGoBack: v->GoBack(); break;
    case OWLMessageKindGoForward: v->GoForward(); break;
    case OWLMessageKindReload: v->Reload(f.Bool(OWLFieldIgnoreCache).value_or(false)); break;
    case OWLMessageKindSetAudioMuted: v->SetAudioMuted(f.Bool(OWLFieldMuted).value_or(false)); break;
    case OWLMessageKindEditCommand: v->RunEditCommand(f); break;
    case OWLMessageKindStop: v->Stop(); break;
    case OWLMessageKindSetZoom: v->SetZoom(f.Double(OWLFieldZoomLevel).value_or(0)); break;
    case OWLMessageKindEvaluate: v->Evaluate(m->request, f.String(OWLFieldScript).value_or("")); break;
    case OWLMessageKindSnapshot: v->Snapshot(m->request); break;
    case OWLMessageKindFind: v->Find(f.String(OWLFieldText).value_or(""), f.Bool(OWLFieldForward).value_or(true), f.Bool(OWLFieldMatchCase).value_or(false), f.Bool(OWLFieldFindNext).value_or(false)); break;
    case OWLMessageKindStopFind: v->StopFind(); break;
    case OWLMessageKindShowDevTools: v->ShowDevTools(); break;
    case OWLMessageKindDevToolsMethod: v->DevToolsMethod(m->request, f.String(OWLFieldMethod).value_or(""), f.String(OWLFieldJSON).value_or("")); break;
    case OWLMessageKindFrameAck: v->AcknowledgeFrame(static_cast<uint32_t>(f.U64(OWLFieldSurfaceIndex).value_or(0))); break;
    default: ReportError(id, OWLHostErrorUnknownMessage, "Unknown view message " + std::to_string(m->kind) + "."); break;
  }
}

}  // namespace owl
