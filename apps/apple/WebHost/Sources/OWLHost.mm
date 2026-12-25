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

- (NSEvent*)currentEvent {
  NSEvent* replayed = _replayedInputEvents.lastObject;
  return replayed != nil ? replayed : [super currentEvent];
}

- (void)beginReplayingInputWithEvent:(NSEvent*)event {
  if (!_replayedInputEvents) _replayedInputEvents = [NSMutableArray array];
  [_replayedInputEvents addObject:event];
}

- (void)endReplayingInput { [_replayedInputEvents removeLastObject]; }
- (BOOL)isHandlingSendEvent { return _handlingSendEvent; }
- (void)setHandlingSendEvent:(BOOL)handlingSendEvent { _handlingSendEvent = handlingSendEvent; }

- (void)sendEvent:(NSEvent*)event {
  CefScopedSendingEvent sending_event_scoper;
  [super sendEvent:event];
}

- (void)terminate:(id)sender {
  (void)sender;
  owl::Host::Get().BeginShutdown("terminate: was sent to the host application");
}

@end

namespace owl {

namespace {

constexpr uint32_t kSendTimeoutMs = 250;
constexpr int64_t kAckTimeoutSeconds = 10;
constexpr int64_t kShutdownWatchdogSeconds = 5;

void Log(const char* format, ...) __attribute__((format(printf, 1, 2)));
void Log(const char* format, ...) {
  va_list args;
  va_start(args, format);
  std::fprintf(stderr, "owl-host[%d]: ", getpid());
  std::vfprintf(stderr, format, args);
  std::fputc('\n', stderr);
  va_end(args);
}

void OnMessageThunk(void*, owl_message* m) { Host::Get().OnChannelMessage(m); }
void OnEventThunk(void*, owl_channel_event e, int64_t d) { Host::Get().OnChannelEvent(e, d); }

bool IsValidStorageKey(const std::string& key) {
  if (key.empty() || key.size() > 64) return false;
  for (char c : key) {
    if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return false;
  }
  return true;
}

class PopupSettingHandler : public CefRequestContextHandler {
 public:
  void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
    context->SetContentSetting(CefString(), CefString(), CEF_CONTENT_SETTING_TYPE_POPUPS,
                               CEF_CONTENT_SETTING_VALUE_ALLOW);
  }

 private:
  IMPLEMENT_REFCOUNTING(PopupSettingHandler);
};

class HostApp : public CefApp, public CefBrowserProcessHandler {
 public:
  HostApp(bool use_mock_keychain, bool devtools_pipe, std::string load_extension)
      : use_mock_keychain_(use_mock_keychain),
        devtools_pipe_(devtools_pipe),
        load_extension_(std::move(load_extension)) {}

  CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }

  void OnBeforeCommandLineProcessing(const CefString& process_type,
                                     CefRefPtr<CefCommandLine> cmd) override {
    if (!process_type.empty()) return;
    if (use_mock_keychain_) cmd->AppendSwitch("use-mock-keychain");
    cmd->AppendSwitchWithValue("disable-features", OWL_CHROMIUM_DISABLED_FEATURES);
    cmd->AppendSwitch("disable-chrome-login-prompt");
    if (devtools_pipe_) cmd->AppendSwitch("remote-debugging-pipe");
    if (!load_extension_.empty()) cmd->AppendSwitchWithValue("load-extension", load_extension_);
  }

  void OnContextInitialized() override { Host::Get().OnContextInitialized(); }

 private:
  bool use_mock_keychain_;
  bool devtools_pipe_;
  std::string load_extension_;
  IMPLEMENT_REFCOUNTING(HostApp);
};

bool RemoteLayerAvailable() {
  return NSClassFromString(@"CAContext") != Nil &&
         [NSClassFromString(@"CAContext")
             respondsToSelector:NSSelectorFromString(@"contextWithCGSConnection:options:")];
}

OWLHostApplication* HostApplication() {
  return [NSApp isKindOfClass:[OWLHostApplication class]] ? (OWLHostApplication*)NSApp : nil;
}

}  // namespace

std::string LoadExtensionSwitch(const std::vector<std::string>& paths,
                                std::vector<std::string>* rejected) {
  std::string joined;
  NSFileManager* fm = NSFileManager.defaultManager;
  for (const std::string& path : paths) {
    BOOL is_dir = NO;
    NSString* ns_path = [NSString stringWithUTF8String:path.c_str()];
    if (path.empty() || path[0] != '/') {
      rejected->push_back(path + ": not an absolute path");
    } else if (path.find(',') != std::string::npos) {
      rejected->push_back(path + ": Chromium splits the switch on commas");
    } else if (![fm fileExistsAtPath:ns_path isDirectory:&is_dir] || !is_dir) {
      rejected->push_back(path + ": not a folder");
    } else if (![fm fileExistsAtPath:[ns_path stringByAppendingPathComponent:@"manifest.json"]]) {
      rejected->push_back(path + ": no manifest.json");
    } else {
      joined += (joined.empty() ? "" : ",") + path;
    }
  }
  return joined;
}

int DisplayFrameRate() {
  NSInteger rate = 60;
  for (NSScreen* screen in NSScreen.screens) rate = std::max(rate, screen.maximumFramesPerSecond);
  return static_cast<int>(rate);
}

void ConfigureWindowless(CefWindowInfo* window_info, CefBrowserSettings* settings) {
  window_info->SetAsWindowless(nullptr);
  window_info->shared_texture_enabled = true;
  window_info->external_begin_frame_enabled = true;
  window_info->runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  settings->windowless_frame_rate = DisplayFrameRate();
  settings->background_color = CefColorSetARGB(255, 255, 255, 255);
}

ScopedInputEvent::ScopedInputEvent(double event_time) {
  OWLHostApplication* app = HostApplication();
  NSEvent* event = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                      location:NSZeroPoint
                                 modifierFlags:0
                                     timestamp:event_time
                                  windowNumber:0
                                       context:nil
                                       subtype:0
                                         data1:0
                                         data2:0];
  if (!app || !event) return;
  [app beginReplayingInputWithEvent:event];
  installed_ = true;
}

ScopedInputEvent::~ScopedInputEvent() {
  if (installed_) [HostApplication() endReplayingInput];
}

Host& Host::Get() {
  static Host* host = new Host();
  return *host;
}

bool Host::ParseOptions(int argc, char* argv[]) {
  for (int i = 1; i < argc; ++i) {
    const std::string arg = argv[i];
    auto val = [&](const char* prefix) -> std::optional<std::string> {
      const size_t len = std::strlen(prefix);
      return arg.compare(0, len, prefix) == 0 ? std::optional(arg.substr(len)) : std::nullopt;
    };
    if (auto s = val("--owl-service=")) options_.service = *s;
    else if (auto t = val("--owl-token=")) options_.token = *t;
    else if (auto p = val("--owl-parent-pid=")) {
      options_.parent_pid = static_cast<pid_t>(std::strtol(p->c_str(), nullptr, 10));
    } else if (arg == "--owl-devtools-pipe") {
      options_.devtools_pipe = true;
    }
  }
  return !options_.service.empty() && !options_.token.empty() && options_.parent_pid > 0;
}

bool Host::Connect() {
  owl_channel* channel = nullptr;
  kern_return_t kr = owl_channel_connect(options_.service.c_str(), &channel);
  if (kr != KERN_SUCCESS || !channel) {
    Log("cannot connect to %s: %s (%d)", options_.service.c_str(), owl_error_string(kr), kr);
    return false;
  }
  channel_ = channel;
  owl_channel_set_expected_pid(channel_, options_.parent_pid);
  owl_channel_start(channel_, dispatch_get_main_queue(), nullptr, OnMessageThunk, OnEventThunk);
  char chromium_version[64];
  std::snprintf(chromium_version, sizeof(chromium_version), "%d.%d.%d.%d", CHROME_VERSION_MAJOR,
                CHROME_VERSION_MINOR, CHROME_VERSION_BUILD, CHROME_VERSION_PATCH);
  Send(OWLMessageKindHello, 0, 0,
       Encoder()
           .U64(OWLFieldProtocolMajor, OWL_PROTOCOL_MAJOR)
           .U64(OWLFieldProtocolMinor, OWL_PROTOCOL_MINOR)
           .String(OWLFieldToken, options_.token)
           .U64(OWLFieldHostPID, static_cast<uint64_t>(getpid()))
           .String(OWLFieldCEFVersion, CEF_VERSION)
           .String(OWLFieldChromiumVersion, chromium_version),
       owl_channel_receive_port(channel_), MACH_MSG_TYPE_MAKE_SEND);
  return true;
}

bool Host::WaitForAck() {
  NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:kAckTimeoutSeconds];
  while (!ack_received_ && !shutting_down_ && deadline.timeIntervalSinceNow > 0) {
    @autoreleasepool {
      [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode
                          beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
  }
  if (!ack_received_) {
    Log("no HelloAck from the client within %llds", static_cast<long long>(kAckTimeoutSeconds));
    return false;
  }
  return ack_accepted_;
}

void Host::HandleHelloAck(const Decoder& fields) {
  ack_received_ = true;
  if (!fields.Bool(OWLFieldAccepted).value_or(false)) {
    Log("client rejected the handshake: %s",
        fields.String(OWLFieldReason).value_or("no reason").c_str());
    return;
  }
  auto root = fields.String(OWLFieldRootCachePath);
  if (!root || root->empty()) {
    Log("HelloAck has no RootCachePath");
    return;
  }
  config_.root_cache_path = *root;
  config_.locale = fields.String(OWLFieldLocale).value_or("");
  config_.keychain_service = fields.String(OWLFieldKeychainService).value_or("");
  config_.remote_debugging_port = static_cast<int>(fields.U64(OWLFieldRemoteDebuggingPort).value_or(0));
  config_.use_mock_keychain = fields.Bool(OWLFieldUseMockKeychain).value_or(false);
  config_.disable_sandbox = fields.Bool(OWLFieldDisableSandbox).value_or(false);
  const uint64_t mode = fields.U64(OWLFieldRenderMode).value_or(OWLRenderModeRemoteLayer);
  config_.render_mode =
      mode == OWLRenderModeIOSurface ? OWLRenderModeIOSurface : OWLRenderModeRemoteLayer;
  config_.client_minor = fields.U64(OWLFieldProtocolMinor).value_or(0);
  config_.extension_paths_json = fields.String(OWLFieldExtensionPaths).value_or("");
  ack_accepted_ = true;
}

bool Host::InitializeCef(int argc, char* argv[]) {
  auto fail = [&](const std::string& reason) {
    Send(OWLMessageKindInitFailed, 0, 0, Encoder().String(OWLFieldReason, reason));
    return false;
  };
  NSBundle* bundle = NSBundle.mainBundle;
  NSString *frameworks = bundle.privateFrameworksPath, *exec = bundle.executablePath.lastPathComponent;
  if (!frameworks || !exec) return fail("The host is not running from its app bundle.");
  NSString* helper_name = [exec stringByAppendingString:@" Helper"];
  NSString* helper = [frameworks
      stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.app/Contents/MacOS/%@",
                                                                helper_name, helper_name]];
  NSString* framework =
      [frameworks stringByAppendingPathComponent:@"Chromium Embedded Framework.framework"];
  NSError* dir_err = nil;
  if (![NSFileManager.defaultManager
                createDirectoryAtPath:[NSString stringWithUTF8String:config_.root_cache_path.c_str()]
          withIntermediateDirectories:YES
                           attributes:nil
                                error:&dir_err]) {
    const char* detail = dir_err.localizedDescription.UTF8String;
    return fail(std::string("Cannot create the Chromium profile directory: ") +
                (detail ? detail : "unknown error"));
  }
  CefMainArgs main_args(argc, argv);
  CefSettings settings;
  settings.no_sandbox = config_.disable_sandbox;
  settings.windowless_rendering_enabled = true;
  settings.command_line_args_disabled = true;
  settings.persist_session_cookies = true;
  settings.remote_debugging_port = config_.remote_debugging_port;
  settings.log_severity = LOGSEVERITY_WARNING;
  CefString(&settings.browser_subprocess_path) = helper.UTF8String;
  CefString(&settings.framework_dir_path) = framework.UTF8String;
  CefString(&settings.main_bundle_path) = bundle.bundlePath.UTF8String;
  CefString(&settings.root_cache_path) = config_.root_cache_path;
  CefString(&settings.log_file) = config_.root_cache_path + "/chromium-host.log";
  if (!config_.locale.empty()) CefString(&settings.locale) = config_.locale;
  if (!config_.keychain_service.empty()) {
    CefString(&settings.keychain_service_name) = config_.keychain_service;
  }
  const bool devtools_pipe =
      options_.devtools_pipe && fcntl(3, F_GETFD) != -1 && fcntl(4, F_GETFD) != -1;
  if (options_.devtools_pipe && !devtools_pipe) {
    Log("--owl-devtools-pipe without fds 3 and 4; DevTools stays closed");
  }
  std::string load_extension;
  if (!config_.extension_paths_json.empty()) {
    std::vector<std::string> paths, rejected;
    const auto& json = config_.extension_paths_json;
    id decoded = [NSJSONSerialization
        JSONObjectWithData:[NSData dataWithBytes:json.data() length:json.size()]
                   options:0
                     error:nil];
    if ([decoded isKindOfClass:NSArray.class]) {
      for (id value in (NSArray*)decoded) {
        if (![value isKindOfClass:NSString.class]) {
          paths.clear();
          rejected.push_back("ExtensionPaths contains a non-string entry");
          break;
        }
        paths.emplace_back([(NSString*)value UTF8String]);
      }
    } else {
      rejected.push_back("ExtensionPaths is not a JSON list of strings");
    }
    load_extension = LoadExtensionSwitch(paths, &rejected);
    for (const std::string& reason : rejected) {
      ReportError(0, OWLHostErrorMalformedMessage, "Extension not loaded: " + reason + ".");
    }
  }
  CefRefPtr<HostApp> app(
      new HostApp(config_.use_mock_keychain, devtools_pipe, std::move(load_extension)));
  if (!CefInitialize(main_args, settings, app.get(), nullptr)) {
    return fail("CefInitialize failed with exit code " + std::to_string(CefGetExitCode()) +
                ". Another process may be using " + config_.root_cache_path + ".");
  }
  cef_initialized_ = true;
  return true;
}

int Host::Run(int argc, char* argv[]) {
  start_nanos_ = NowNanos();
  if (!ParseOptions(argc, argv)) {
    Log("usage: %s --owl-service=<name> --owl-token=<token> --owl-parent-pid=<pid>", argv[0]);
    return 64;
  }
  if (getppid() != options_.parent_pid) {
    Log("parent %d is gone (getppid=%d); exiting", options_.parent_pid, getppid());
    return 0;
  }
  [OWLHostApplication sharedApplication];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
  dispatch_source_t parent_watch = dispatch_source_create(
      DISPATCH_SOURCE_TYPE_PROC, static_cast<uintptr_t>(options_.parent_pid), DISPATCH_PROC_EXIT,
      dispatch_get_main_queue());
  dispatch_source_set_event_handler(parent_watch, ^{ BeginShutdown("the client process exited"); });
  dispatch_activate(parent_watch);
  if (!Connect()) return 69;
  if (!WaitForAck()) return shutting_down_ ? 0 : 65;
  if (config_.render_mode == OWLRenderModeRemoteLayer && !RemoteLayerAvailable()) {
    Log("CAContext is unavailable; falling back to iosurface mode");
    config_.render_mode = OWLRenderModeIOSurface;
  }
  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInMain()) {
    Send(OWLMessageKindInitFailed, 0, 0,
         Encoder().String(OWLFieldReason, "Could not load Chromium Embedded Framework."));
    return 70;
  }
  if (!InitializeCef(argc, argv)) return 70;
  CefRunMessageLoop();
  views_.clear();
  profiles_.clear();
  const uint64_t shutdown_start = NowNanos();
  CefShutdown();
  Log("CefShutdown finished in %llu ms",
      static_cast<unsigned long long>((NowNanos() - shutdown_start) / 1000000));
  return 0;
}

void Host::OnContextInitialized() {
  context_ready_ = true;
  const uint64_t elapsed = (NowNanos() - start_nanos_) / 1000000;
  Log("CEF %s ready in %llu ms (render mode %llu, client protocol minor %llu)", CEF_VERSION,
      static_cast<unsigned long long>(elapsed), static_cast<unsigned long long>(config_.render_mode),
      static_cast<unsigned long long>(config_.client_minor));
  Send(OWLMessageKindReady, 0, 0,
       Encoder()
           .U64(OWLFieldElapsedMilliseconds, elapsed)
           .U64(OWLFieldRenderMode, config_.render_mode));
  FreezeWatch::Get().Start(channel_, config_.client_minor >= OWL_PROTOCOL_MINOR_HEALTH,
                           [](uint64_t id, bool quiet, uint64_t after) {
                             Host::Get().ProbeView(id, quiet, after);
                           });
  FreezeWatch::Get().Note("kind=host-ready pid=" + std::to_string(getpid()) +
                          " init_ms=" + std::to_string(elapsed) +
                          " frame_rate=" + std::to_string(DisplayFrameRate()));
  if (shutting_down_ && views_.empty()) QuitLoop();
}

void Host::Send(OWLMessageKind kind, uint64_t request, uint64_t target, const Encoder& payload,
                mach_port_t port, mach_msg_type_name_t disposition) {
  if (!channel_) return;
  const auto& data = payload.data();
  const uint64_t send_start = NowNanos();
  kern_return_t kr = owl_channel_send(channel_, kind, request, target, data.data(), data.size(),
                                      port, disposition, kSendTimeoutMs);
  if (kr == KERN_SUCCESS) return;
  if (kr == MACH_SEND_TIMED_OUT) {
    const uint64_t send_end = NowNanos();
    FreezeWatch::Get().NoteSendFailure(send_end, send_end - send_start);
  }
  if (kr == MACH_SEND_INVALID_DEST && shutting_down_) return;
  Log("send of message %u failed: %s (%d)", kind, owl_error_string(kr), kr);
  if (kr == MACH_SEND_INVALID_DEST) BeginShutdown("the client channel is gone");
}

void Host::ReportError(uint64_t target, OWLHostErrorCode code, const std::string& message) {
  Log("error %llu for target %llu: %s", static_cast<unsigned long long>(code),
      static_cast<unsigned long long>(target), message.c_str());
  Send(OWLMessageKindHostError, 0, target,
       Encoder().U64(OWLFieldErrorCode, code).String(OWLFieldMessage, message));
}

void Host::QuitLoop() {
  if (!quit_posted_ && cef_initialized_) {
    quit_posted_ = true;
    CefQuitMessageLoop();
  }
}

void Host::BeginShutdown(const char* reason) {
  if (shutting_down_) return;
  shutting_down_ = true;
  Log("shutting down: %s", reason);
  FreezeWatch::Get().Note(std::string("kind=host-shutdown reason=\"") + reason + "\"");
  FreezeWatch::Get().Stop();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kShutdownWatchdogSeconds * NSEC_PER_SEC),
                 dispatch_get_main_queue(), ^{
                   Log("shutdown did not finish in %llds; exiting",
                       static_cast<long long>(kShutdownWatchdogSeconds));
                   _exit(3);
                 });
  if (!cef_initialized_) return;
  if (views_.empty()) return QuitLoop();
  std::vector<CefRefPtr<BrowserClient>> closing;
  closing.reserve(views_.size());
  for (const auto& entry : views_) closing.push_back(entry.second);
  for (const auto& view : closing) view->Close();
}

void Host::OnBrowserClosed(uint64_t view_id) {
  Send(OWLMessageKindViewClosed, 0, view_id, Encoder());
  views_.erase(view_id);
  if (shutting_down_ && views_.empty()) QuitLoop();
}

void Host::ProbeView(uint64_t view_id, bool quiet, uint64_t frames_after_nanos) {
  auto found = views_.find(view_id);
  if (found != views_.end() && !shutting_down_) {
    CefRefPtr<BrowserClient> view = found->second;
    view->ProbeRenderer(quiet, frames_after_nanos);
  }
}

uint64_t Host::AllocateHostViewID() {
  while (views_.count(next_host_view_id_) != 0) ++next_host_view_id_;
  return next_host_view_id_++;
}

void Host::AdoptView(uint64_t view_id, CefRefPtr<BrowserClient> client) { views_[view_id] = client; }

void Host::AbandonView(uint64_t view_id) {
  if (views_.erase(view_id) != 0) Send(OWLMessageKindViewClosed, 0, view_id, Encoder());
  if (shutting_down_ && views_.empty()) QuitLoop();
}

void Host::OnChannelEvent(owl_channel_event event, int64_t detail) {
  switch (event) {
    case OWL_CHANNEL_EVENT_PEER_DIED: BeginShutdown("the client channel closed"); break;
    case OWL_CHANNEL_EVENT_RECEIVE_FAILED:
      Log("receive failed: %s (%lld)", owl_error_string(static_cast<kern_return_t>(detail)),
          static_cast<long long>(detail));
      break;
    case OWL_CHANNEL_EVENT_SENDER_REJECTED:
      Log("rejected a message from pid %lld", static_cast<long long>(detail));
      break;
    case OWL_CHANNEL_EVENT_MALFORMED:
      Log("dropped a malformed message of %lld bytes", static_cast<long long>(detail));
      break;
    case OWL_CHANNEL_EVENT_TOO_LARGE:
      Log("dropped a message of %lld bytes, more than the channel takes",
          static_cast<long long>(detail));
      break;
    case OWL_CHANNEL_EVENT_CANCELLED: break;
  }
}

void Host::OnChannelMessage(owl_message* message) {
  if (message->protocol_major != OWL_PROTOCOL_MAJOR) {
    return ReportError(message->target, OWLHostErrorMalformedMessage,
                       "Protocol major " + std::to_string(message->protocol_major) +
                           " is not supported.");
  }
  auto fields = Decoder::Parse(message->payload, message->payload_length);
  if (!fields) {
    return ReportError(message->target, OWLHostErrorMalformedMessage,
                       "Message " + std::to_string(message->kind) + " has a malformed payload.");
  }
  if (message->kind < OWLMessageKindProfileCreate) HandleSessionMessage(message, *fields);
  else if (message->kind < OWLMessageKindViewCreate) HandleProfileMessage(message, *fields);
  else HandleViewMessage(message, *fields);
}

void Host::HandleSessionMessage(owl_message* message, const Decoder& fields) {
  switch (message->kind) {
    case OWLMessageKindHelloAck: HandleHelloAck(fields); break;
    case OWLMessageKindPing: Send(OWLMessageKindPong, message->request, 0, Encoder()); break;
    case OWLMessageKindShutdown: BeginShutdown("the client requested it"); break;
    default:
      ReportError(0, OWLHostErrorUnknownMessage,
                  "Unknown session message " + std::to_string(message->kind) + ".");
      break;
  }
}

void Host::HandleProfileMessage(owl_message* message, const Decoder& fields) {
  const uint64_t profile_id = message->target;
  if (!context_ready_) {
    return ReportError(profile_id, OWLHostErrorProfileCreateFailed, "Chromium is not ready yet.");
  }
  if (message->kind == OWLMessageKindProfileDestroy) {
    profiles_.erase(profile_id);
    return;
  }
  if (message->kind != OWLMessageKindProfileCreate) {
    return ReportError(profile_id, OWLHostErrorUnknownMessage,
                       "Unknown profile message " + std::to_string(message->kind) + ".");
  }
  auto key = fields.String(OWLFieldStorageKey);
  auto persistent = fields.Bool(OWLFieldPersistent);
  if (!key || !persistent || !IsValidStorageKey(*key)) {
    return ReportError(profile_id, OWLHostErrorProfileCreateFailed,
                       "ProfileCreate needs a hex StorageKey and Persistent.");
  }
  CefRequestContextSettings settings;
  if (*persistent) {
    CefString(&settings.cache_path) = config_.root_cache_path + "/Profile-" + *key;
    settings.persist_session_cookies = true;
  }
  CefRefPtr<CefRequestContextHandler> handler;
  if (*persistent && config_.client_minor >= OWL_PROTOCOL_MINOR_PROMPTS) {
    handler = new PopupSettingHandler();
  }
  CefRefPtr<CefRequestContext> context = CefRequestContext::CreateContext(settings, handler);
  if (!context) {
    return ReportError(profile_id, OWLHostErrorProfileCreateFailed,
                       "CefRequestContext::CreateContext failed for profile " + *key + ".");
  }
  profiles_[profile_id] = context;
}

void Host::CreateView(uint64_t view_id, const Decoder& fields) {
  if (shutting_down_) return;
  auto profile_id = fields.U64(OWLFieldProfileID);
  auto found = profile_id ? profiles_.find(*profile_id) : profiles_.end();
  if (found == profiles_.end()) {
    return ReportError(view_id, OWLHostErrorUnknownProfile, "ViewCreate names an unknown profile.");
  }
  if (views_.count(view_id) != 0) {
    return ReportError(view_id, OWLHostErrorViewCreateFailed, "The view already exists.");
  }
  CefRefPtr<BrowserClient> client(new BrowserClient(
      view_id, std::max(1.0, fields.Double(OWLFieldWidth).value_or(800)),
      std::max(1.0, fields.Double(OWLFieldHeight).value_or(600)),
      std::max(1.0, fields.Double(OWLFieldScale).value_or(2)),
      fields.Bool(OWLFieldVisible).value_or(true)));
  client->ApplyInitialPolicies(fields);
  std::string error;
  if (!client->StartPresenter(&error)) {
    return ReportError(view_id, OWLHostErrorViewCreateFailed, error);
  }
  CefWindowInfo window_info;
  CefBrowserSettings browser_settings;
  ConfigureWindowless(&window_info, &browser_settings);
  if (!CefBrowserHost::CreateBrowser(window_info, client,
                                     fields.String(OWLFieldURL).value_or("about:blank"),
                                     browser_settings, nullptr, found->second)) {
    return ReportError(view_id, OWLHostErrorViewCreateFailed,
                       "CefBrowserHost::CreateBrowser failed.");
  }
  views_[view_id] = client;
}

void Host::HandleViewMessage(owl_message* message, const Decoder& fields) {
  const uint64_t view_id = message->target;
  if (message->kind == OWLMessageKindViewCreate) {
    if (!context_ready_) {
      return ReportError(view_id, OWLHostErrorViewCreateFailed, "Chromium is not ready yet.");
    }
    return CreateView(view_id, fields);
  }
  auto found = views_.find(view_id);
  if (found == views_.end()) {
    return ReportError(view_id, OWLHostErrorUnknownView,
                       "Message " + std::to_string(message->kind) + " names an unknown view.");
  }
  CefRefPtr<BrowserClient> view = found->second;
  if (BrowserClient::IsInputCommand(message->kind)) return view->ReplayInput(message->kind, fields);
  if (BrowserClient::IsBrowserUICommand(message->kind)) {
    return view->HandleBrowserUICommand(message->kind, fields);
  }
  switch (message->kind) {
    case OWLMessageKindViewClose: view->Close(); break;
    case OWLMessageKindViewResize:
      view->Resize(fields.Double(OWLFieldWidth).value_or(1), fields.Double(OWLFieldHeight).value_or(1),
                   fields.Double(OWLFieldScale).value_or(1), fields.Double(OWLFieldScreenX).value_or(0),
                   fields.Double(OWLFieldScreenY).value_or(0));
      break;
    case OWLMessageKindViewVisibility: view->SetVisible(fields.Bool(OWLFieldVisible).value_or(true)); break;
    case OWLMessageKindViewFocus: view->SetFocused(fields.Bool(OWLFieldFocused).value_or(false)); break;
    case OWLMessageKindNavigate: view->Navigate(fields.String(OWLFieldURL).value_or("about:blank")); break;
    case OWLMessageKindGoBack: view->GoBack(); break;
    case OWLMessageKindGoForward: view->GoForward(); break;
    case OWLMessageKindReload: view->Reload(fields.Bool(OWLFieldIgnoreCache).value_or(false)); break;
    case OWLMessageKindSetAudioMuted: view->SetAudioMuted(fields.Bool(OWLFieldMuted).value_or(false)); break;
    case OWLMessageKindEditCommand: view->RunEditCommand(fields); break;
    case OWLMessageKindStop: view->Stop(); break;
    case OWLMessageKindSetZoom: view->SetZoom(fields.Double(OWLFieldZoomLevel).value_or(0)); break;
    case OWLMessageKindEvaluate: view->Evaluate(message->request, fields.String(OWLFieldScript).value_or("")); break;
    case OWLMessageKindSnapshot: view->Snapshot(message->request); break;
    case OWLMessageKindFind:
      view->Find(fields.String(OWLFieldText).value_or(""), fields.Bool(OWLFieldForward).value_or(true),
                 fields.Bool(OWLFieldMatchCase).value_or(false),
                 fields.Bool(OWLFieldFindNext).value_or(false));
      break;
    case OWLMessageKindStopFind: view->StopFind(); break;
    case OWLMessageKindShowDevTools: view->ShowDevTools(); break;
    case OWLMessageKindDevToolsMethod:
      view->DevToolsMethod(message->request, fields.String(OWLFieldMethod).value_or(""),
                           fields.String(OWLFieldJSON).value_or(""));
      break;
    case OWLMessageKindFrameAck:
      view->AcknowledgeFrame(static_cast<uint32_t>(fields.U64(OWLFieldSurfaceIndex).value_or(0)));
      break;
    default:
      ReportError(view_id, OWLHostErrorUnknownMessage,
                  "Unknown view message " + std::to_string(message->kind) + ".");
      break;
  }
}

}  // namespace owl
