// One windowless CEF browser per client WebView: translates CEF callbacks and OWL commands.
#pragma once
@class CADisplayLink;
@class NSScreen;
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <deque>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>
#include "OWLNavigationRules.hpp"
#include "OWLPresenter.hpp"
#include "OWLWire.hpp"
#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"

namespace owl {
struct ViewHealth;

class BrowserClient : public CefClient, public CefRenderHandler, public CefDisplayHandler, public CefLoadHandler,
                      public CefLifeSpanHandler, public CefRequestHandler, public CefDownloadHandler, public CefFindHandler,
                      public CefKeyboardHandler, public CefJSDialogHandler, public CefDialogHandler,
                      public CefPermissionHandler, public CefContextMenuHandler, public CefDevToolsMessageObserver {
 public:
  BrowserClient(uint64_t view_id, double width, double height, double scale, bool visible);

  bool StartPresenter(std::string* error) { return presenter_.Start(error); }
  void Close() { close_requested_ = true; if (browser_) browser_->GetHost()->CloseBrowser(true); }
  void Navigate(const std::string& url) { if (browser_) browser_->GetMainFrame()->LoadURL(url); }
  void GoBack() { if (browser_) browser_->GoBack(); }
  void GoForward() { if (browser_) browser_->GoForward(); }
  void Reload(bool ignore_cache) { if (browser_) { if (ignore_cache) browser_->ReloadIgnoreCache(); else browser_->Reload(); } }
  void Stop() { if (browser_) browser_->StopLoad(); }
  void SetZoom(double level) { if (browser_) browser_->GetHost()->SetZoomLevel(level); }
  void Find(const std::string& t, bool fwd, bool mc, bool next) { if (browser_) browser_->GetHost()->Find(t, fwd, mc, next); }
  void StopFind() { if (browser_) browser_->GetHost()->StopFinding(true); }
  void AcknowledgeFrame(uint32_t id) { presenter_.AcknowledgeFrame(id); }
  void Resize(double width, double height, double scale, double screen_x, double screen_y);
  void SetVisible(bool visible);
  void SetFocused(bool focused);
  void Evaluate(uint64_t request, const std::string& script);
  void DevToolsMethod(uint64_t request, const std::string& method, const std::string& params);
  void Snapshot(uint64_t request);
  void ShowDevTools();
  static bool IsInputCommand(uint16_t kind);
  void ReplayInput(uint16_t kind, const Decoder& fields);
  void ProbeRenderer(bool quiet, uint64_t frames_after_nanos);

  static bool IsBrowserUICommand(uint16_t kind);
  void HandleBrowserUICommand(uint16_t kind, const Decoder& fields);
  void ApplyInitialPolicies(const Decoder& fields);
  void SetAudioMuted(bool muted);
  bool HandOffExternalNavigation(CefRefPtr<CefFrame> frame, const std::string& url);
  void RunEditCommand(const Decoder& fields);

  // CefClient
  CefRefPtr<CefRenderHandler> GetRenderHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
  CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }
  CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }

  // CefRenderHandler
  void GetViewRect(CefRefPtr<CefBrowser>, CefRect& r) override { r = CefRect(0, 0, std::max(1, static_cast<int>(width_)), std::max(1, static_cast<int>(height_))); }
  bool GetScreenPoint(CefRefPtr<CefBrowser>, int vx, int vy, int& sx, int& sy) override { sx = static_cast<int>(screen_x_) + vx; sy = static_cast<int>(screen_y_) + vy; return true; }
  bool GetScreenInfo(CefRefPtr<CefBrowser> b, CefScreenInfo& i) override { CefRect v; GetViewRect(b, v); i.device_scale_factor = static_cast<float>(scale_); i.rect = i.available_rect = v; return true; }
  void OnPopupShow(CefRefPtr<CefBrowser>, bool show) override;
  void OnPopupSize(CefRefPtr<CefBrowser>, const CefRect& r) override { presenter_.SetPopupRect(r.x, r.y, r.width, r.height); }
  void OnPaint(CefRefPtr<CefBrowser>, PaintElementType, const RectList&, const void*, int, int) override;
  void OnAcceleratedPaint(CefRefPtr<CefBrowser>, PaintElementType, const RectList&, const CefAcceleratedPaintInfo&) override;
  bool StartDragging(CefRefPtr<CefBrowser>, CefRefPtr<CefDragData>, DragOperationsMask, int, int) override;
  void UpdateDragCursor(CefRefPtr<CefBrowser>, DragOperation) override;
  void OnImeCompositionRangeChanged(CefRefPtr<CefBrowser>, const CefRange&, const RectList&) override;
  void OnTextSelectionChanged(CefRefPtr<CefBrowser>, const CefString&, const CefRange&) override;

  // Display, Load, LifeSpan, Request, Download, Find, Keyboard, Dialogs, Permissions, Menus, DevTools
  void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString&) override;
  void OnTitleChange(CefRefPtr<CefBrowser>, const CefString&) override;
  void OnFaviconURLChange(CefRefPtr<CefBrowser>, const std::vector<CefString>&) override;
  void OnLoadingProgressChange(CefRefPtr<CefBrowser>, double) override;
  bool OnCursorChange(CefRefPtr<CefBrowser>, CefCursorHandle, cef_cursor_type_t, const CefCursorInfo&) override;
  void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool, bool, bool) override;
  void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, ErrorCode, const CefString&, const CefString&) override;
  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString&, const CefString&, WindowOpenDisposition, bool, const CefPopupFeatures&, CefWindowInfo&, CefRefPtr<CefClient>&, CefBrowserSettings&, CefRefPtr<CefDictionaryValue>&, bool*) override;
  void OnBeforePopupAborted(CefRefPtr<CefBrowser>, int) override;
  void OnAfterCreated(CefRefPtr<CefBrowser>) override;
  void OnBeforeClose(CefRefPtr<CefBrowser>) override;
  bool OnRenderProcessUnresponsive(CefRefPtr<CefBrowser>, CefRefPtr<CefUnresponsiveProcessCallback>) override;
  void OnRenderProcessResponsive(CefRefPtr<CefBrowser>) override;
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus, int, const CefString&) override;
  bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefRequest>, bool, bool) override;
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString&, WindowOpenDisposition, bool) override;
  bool GetAuthCredentials(CefRefPtr<CefBrowser>, const CefString&, bool, const CefString&, int, const CefString&, const CefString&, CefRefPtr<CefAuthCallback>) override;
  bool OnCertificateError(CefRefPtr<CefBrowser>, cef_errorcode_t, const CefString&, CefRefPtr<CefSSLInfo>, CefRefPtr<CefCallback>) override;
  bool CanDownload(CefRefPtr<CefBrowser>, const CefString&, const CefString&) override;
  bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem>, const CefString&, CefRefPtr<CefBeforeDownloadCallback>) override;
  void OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem>, CefRefPtr<CefDownloadItemCallback>) override;
  void OnFindResult(CefRefPtr<CefBrowser>, int, int, const CefRect&, int, bool) override;
  bool OnKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent&, CefEventHandle) override;
  bool OnJSDialog(CefRefPtr<CefBrowser>, const CefString&, JSDialogType, const CefString&, const CefString&, CefRefPtr<CefJSDialogCallback>, bool&) override;
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser>, const CefString&, bool, CefRefPtr<CefJSDialogCallback>) override;
  void OnResetDialogState(CefRefPtr<CefBrowser>) override;
  bool OnFileDialog(CefRefPtr<CefBrowser>, FileDialogMode, const CefString&, const CefString&, const std::vector<CefString>&, const std::vector<CefString>&, const std::vector<CefString>&, CefRefPtr<CefFileDialogCallback>) override;
  bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString&, uint32_t, CefRefPtr<CefMediaAccessCallback>) override;
  bool OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t, const CefString&, uint32_t, CefRefPtr<CefPermissionPromptCallback>) override;
  void OnDismissPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t, cef_permission_request_result_t) override;
  void OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams>, CefRefPtr<CefMenuModel>) override;
  bool RunContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams>, CefRefPtr<CefMenuModel>, CefRefPtr<CefRunContextMenuCallback>) override;
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int, bool, const void*, size_t) override;
  void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString&, const void*, size_t) override;

 private:
  struct PendingDevTools { uint64_t request; OWLMessageKind reply; };
  struct SentKey { int type, native_key_code; OWLInputOrigin origin; std::chrono::steady_clock::time_point sent; };
  template <typename T> using Pending = std::map<uint64_t, CefRefPtr<T>>;
  struct PendingMedia { CefRefPtr<CefMediaAccessCallback> callback; uint32_t requested; };
  struct PendingColor { int context_id; int64_t element_id; };
  struct RendererProbe {
    enum class Stage { kIdle, kAnswer, kFrame } stage = Stage::kIdle;
    int message_id = 0;
    uint64_t serial = 0, started_nanos = 0, frames_after_nanos = 0, answer_milliseconds = 0;
    bool timed_out = false, quiet = false;
    std::string page_state;
  };

  template <typename Map, typename Value>
  uint64_t RegisterPrompt(Map& m, Value v) { const uint64_t id = ++next_prompt_id_; m[id] = std::move(v); return id; }
  template <typename Map>
  std::optional<typename Map::mapped_type> TakePrompt(Map& m, uint16_t kind, const Decoder& f) {
    const uint64_t id = f.U64(OWLFieldPromptID).value_or(0);
    auto it = m.find(id);
    if (it == m.end()) { UnknownPrompt(kind, id); return std::nullopt; }
    auto v = std::move(it->second); m.erase(it); return v;
  }

  void Emit(OWLMessageKind kind, const Encoder& fields = Encoder(), uint64_t request = 0);
  void Error(OWLHostErrorCode code, const std::string& message);
  void Blocked(const std::string& feature, const std::string& detail);
  bool ClientAtLeast(uint64_t minor) const;
  bool ClientHandlesPrompts() const { return ClientAtLeast(OWL_PROTOCOL_MINOR_PROMPTS); }
  bool ClientHandlesBrowsing() const { return ClientAtLeast(OWL_PROTOCOL_MINOR_BROWSING); }
  void PromptCancelled(uint64_t id, const std::string& reason);
  void UnknownPrompt(uint16_t kind, uint64_t id);
  void CancelPendingPrompts(const std::string& reason);
  void RequestAuth(std::string origin, bool is_proxy, std::string host, int port, std::string realm, std::string scheme, CefRefPtr<CefAuthCallback> cb);
  uint64_t OpenPopup(const std::string& url, cef_window_open_disposition_t disp, bool gesture, const std::string& name, const CefPopupFeatures* f, CefWindowInfo* wi, CefRefPtr<CefClient>* c, CefBrowserSettings* s);
  void HandleDialogReply(const Decoder& f);
  void HandlePermissionReply(const Decoder& f);
  void HandleFileChooserReply(const Decoder& f);
  void HandleDownloadReply(const Decoder& f);
  void HandleDownloadControl(const Decoder& f);
  void HandleContextMenuReply(const Decoder& f);
  void HandleAuthReply(const Decoder& f);
  void HandleCertificateReply(const Decoder& f);
  void HandlePolicyCommand(uint16_t kind, const Decoder& f);
  void HandleImeCommand(uint16_t kind, const Decoder& f);
  void HandleDragCommand(uint16_t kind, const Decoder& f);
  void HandleColorReply(const Decoder& f);
  void AddBridgeScript(const char* binding_name, const char* source);
  void InstallPageBridge();
  void InstallMediaBridge();
  void EmitNavigationHistory();
  bool HandleMediaEvent(const std::string& method, CefRefPtr<CefDictionaryValue> event);
  void EmitAudioState();
  void RunInternalDevTools(const std::string& method, CefRefPtr<CefDictionaryValue> params);
  void FocusForAgent(OWLInputOrigin o) { if (o == OWLInputOriginAgent && !focused_) SetFocused(true); }
  void InputMouse(const Decoder& f);
  void InputKey(const Decoder& f);
  void RepaintAfterDrop(PaintElementType type);
  void NotePresentResult(PaintElementType type, bool kept, uint64_t delivered_before);
  void StartProbeStage(RendererProbe::Stage stage, const char* script, bool await_promise, int64_t timeout_ms);
  void ProbeTimedOut(uint64_t serial);
  bool HandleProbeResult(int message_id, bool success, const std::string& json);
  void ReportProbe(const std::string& verdict, uint64_t elapsed_ms);
  std::string PresentationState() const;
  size_t PendingPromptCount() const;
  void ReplyWithScreenshot(uint64_t request, bool success, const std::string& json);
  void RunDevTools(uint64_t request, OWLMessageKind reply, const std::string& method, CefRefPtr<CefDictionaryValue> params);
  void UpdateDisplayLink();
  void StopDisplayLink();

  CADisplayLink* display_link_ = nil;
  NSScreen* display_screen_ = nil;
  uint64_t view_id_;
  double width_, height_, scale_, screen_x_ = 0, screen_y_ = 0, earliest_input_time_ = 0;
  bool visible_, close_requested_ = false, focused_ = false, repaint_after_drop_pending_ = false, audible_ = false, muted_ = false;
  Presenter presenter_;
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<CefRegistration> devtools_registration_;
  std::map<int, PendingDevTools> pending_devtools_;
  std::deque<SentKey> sent_keys_;
  std::shared_ptr<ViewHealth> health_;
  RendererProbe probe_;
  uint64_t probe_serial_ = 0, unresponsive_since_nanos_ = 0, next_prompt_id_ = 0;
  int next_message_id_ = 0;
  Pending<CefJSDialogCallback> dialogs_;
  Pending<CefPermissionPromptCallback> permission_prompts_;
  std::map<uint64_t, uint64_t> cef_permission_prompts_;
  std::map<uint64_t, PendingMedia> media_requests_;
  Pending<CefFileDialogCallback> file_dialogs_;
  Pending<CefBeforeDownloadCallback> download_requests_;
  std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> download_controls_;
  Pending<CefRunContextMenuCallback> context_menus_;
  Pending<CefAuthCallback> auth_requests_;
  Pending<CefCallback> certificate_errors_;
  std::map<int, uint64_t> pending_popups_;
  std::map<uint64_t, PendingColor> color_requests_;
  OWLPopupPolicy popup_policy_ = OWLPopupPolicyRequireGesture;
  NavigationRules rules_;
  OWLInputOrigin last_pointer_origin_ = OWLInputOriginUser;
  std::map<int, bool> audible_contexts_;
  std::string last_history_json_;
  IMPLEMENT_REFCOUNTING(BrowserClient);
};

}  // namespace owl
