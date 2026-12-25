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

class BrowserClient : public CefClient,
                      public CefRenderHandler,
                      public CefDisplayHandler,
                      public CefLoadHandler,
                      public CefLifeSpanHandler,
                      public CefRequestHandler,
                      public CefDownloadHandler,
                      public CefFindHandler,
                      public CefKeyboardHandler,
                      public CefJSDialogHandler,
                      public CefDialogHandler,
                      public CefPermissionHandler,
                      public CefContextMenuHandler,
                      public CefDevToolsMessageObserver {
 public:
  BrowserClient(uint64_t view_id, double width, double height, double scale, bool visible);

  bool StartPresenter(std::string* error);
  bool HasBrowser() const { return browser_ != nullptr; }
  void Close();

  void Navigate(const std::string& url);
  void GoBack();
  void GoForward();
  void Reload(bool ignore_cache);
  void Stop();
  void Resize(double width, double height, double scale, double screen_x, double screen_y);
  void SetVisible(bool visible);
  void SetFocused(bool focused);
  void SetZoom(double level);
  void Evaluate(uint64_t request, const std::string& script);
  void DevToolsMethod(uint64_t request, const std::string& method, const std::string& params);
  void Snapshot(uint64_t request);
  void Find(const std::string& text, bool forward, bool match_case, bool find_next);
  void StopFind();
  void ShowDevTools();
  static bool IsInputCommand(uint16_t kind);
  void ReplayInput(uint16_t kind, const Decoder& fields);
  void AcknowledgeFrame(uint32_t surface_id) { presenter_.AcknowledgeFrame(surface_id); }
  void ProbeRenderer(bool quiet, uint64_t frames_after_nanos);

  // 1.1-1.6 commands (OWLBrowserPrompts, OWLBrowserPopups, OWLBrowserInput, OWLBrowserBrowsing, OWLBrowserSignIn).
  static bool IsBrowserUICommand(uint16_t kind);
  void HandleBrowserUICommand(uint16_t kind, const Decoder& fields);
  void SetOpener(uint64_t opener_id) { opener_id_ = opener_id; }
  void ApplyInitialPolicies(const Decoder& fields);
  void SetAudioMuted(bool muted);
  bool ClientHandlesSignIn() const;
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
  void GetViewRect(CefRefPtr<CefBrowser> browser, CefRect& rect) override;
  bool GetScreenPoint(CefRefPtr<CefBrowser> browser, int view_x, int view_y, int& screen_x,
                      int& screen_y) override;
  bool GetScreenInfo(CefRefPtr<CefBrowser> browser, CefScreenInfo& screen_info) override;
  void OnPopupShow(CefRefPtr<CefBrowser> browser, bool show) override;
  void OnPopupSize(CefRefPtr<CefBrowser> browser, const CefRect& rect) override;
  void OnPaint(CefRefPtr<CefBrowser> browser, PaintElementType type, const RectList& dirty_rects,
               const void* buffer, int width, int height) override;
  void OnAcceleratedPaint(CefRefPtr<CefBrowser> browser, PaintElementType type,
                          const RectList& dirty_rects,
                          const CefAcceleratedPaintInfo& info) override;
  bool StartDragging(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDragData> drag_data,
                     DragOperationsMask allowed_ops, int x, int y) override;
  void UpdateDragCursor(CefRefPtr<CefBrowser> browser, DragOperation operation) override;
  void OnImeCompositionRangeChanged(CefRefPtr<CefBrowser> browser, const CefRange& selected_range,
                                    const RectList& character_bounds) override;
  void OnTextSelectionChanged(CefRefPtr<CefBrowser> browser, const CefString& selected_text,
                              const CefRange& selected_range) override;

  // CefDisplayHandler
  void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                       const CefString& url) override;
  void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) override;
  void OnFaviconURLChange(CefRefPtr<CefBrowser> browser,
                          const std::vector<CefString>& icon_urls) override;
  void OnLoadingProgressChange(CefRefPtr<CefBrowser> browser, double progress) override;
  bool OnCursorChange(CefRefPtr<CefBrowser> browser, CefCursorHandle cursor,
                      cef_cursor_type_t type, const CefCursorInfo& custom_cursor_info) override;

  // CefLoadHandler
  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool is_loading, bool can_go_back,
                            bool can_go_forward) override;
  void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode error_code,
                   const CefString& error_text, const CefString& failed_url) override;

  // CefLifeSpanHandler
  bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
                     const CefString& target_url, const CefString& target_frame_name,
                     WindowOpenDisposition target_disposition, bool user_gesture,
                     const CefPopupFeatures& popup_features, CefWindowInfo& window_info,
                     CefRefPtr<CefClient>& client, CefBrowserSettings& settings,
                     CefRefPtr<CefDictionaryValue>& extra_info,
                     bool* no_javascript_access) override;
  void OnBeforePopupAborted(CefRefPtr<CefBrowser> browser, int popup_id) override;
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override;
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override;

  // CefRequestHandler
  bool OnRenderProcessUnresponsive(CefRefPtr<CefBrowser> browser,
                                   CefRefPtr<CefUnresponsiveProcessCallback> callback) override;
  void OnRenderProcessResponsive(CefRefPtr<CefBrowser> browser) override;
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus status,
                                 int error_code, const CefString& error_string) override;
  bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                      CefRefPtr<CefRequest> request, bool user_gesture, bool is_redirect) override;
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                        const CefString& target_url, WindowOpenDisposition target_disposition,
                        bool user_gesture) override;
  bool GetAuthCredentials(CefRefPtr<CefBrowser> browser, const CefString& origin_url, bool is_proxy,
                          const CefString& host, int port, const CefString& realm,
                          const CefString& scheme, CefRefPtr<CefAuthCallback> callback) override;
  bool OnCertificateError(CefRefPtr<CefBrowser> browser, cef_errorcode_t cert_error,
                          const CefString& request_url, CefRefPtr<CefSSLInfo> ssl_info,
                          CefRefPtr<CefCallback> callback) override;

  // CefDownloadHandler
  bool CanDownload(CefRefPtr<CefBrowser> browser, const CefString& url,
                   const CefString& request_method) override;
  bool OnBeforeDownload(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> download_item,
                        const CefString& suggested_name,
                        CefRefPtr<CefBeforeDownloadCallback> callback) override;
  void OnDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> download_item,
                         CefRefPtr<CefDownloadItemCallback> callback) override;

  // CefFindHandler & CefKeyboardHandler
  void OnFindResult(CefRefPtr<CefBrowser> browser, int identifier, int count,
                    const CefRect& selection_rect, int active_match_ordinal,
                    bool final_update) override;
  bool OnKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent& event,
                  CefEventHandle os_event) override;

  // CefJSDialogHandler, CefDialogHandler, CefPermissionHandler, CefContextMenuHandler
  bool OnJSDialog(CefRefPtr<CefBrowser> browser, const CefString& origin_url,
                  JSDialogType dialog_type, const CefString& message_text,
                  const CefString& default_prompt_text, CefRefPtr<CefJSDialogCallback> callback,
                  bool& suppress_message) override;
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString& message_text,
                            bool is_reload, CefRefPtr<CefJSDialogCallback> callback) override;
  void OnResetDialogState(CefRefPtr<CefBrowser> browser) override;
  bool OnFileDialog(CefRefPtr<CefBrowser> browser, FileDialogMode mode, const CefString& title,
                    const CefString& default_file_path,
                    const std::vector<CefString>& accept_filters,
                    const std::vector<CefString>& accept_extensions,
                    const std::vector<CefString>& accept_descriptions,
                    CefRefPtr<CefFileDialogCallback> callback) override;
  bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                      const CefString& requesting_origin,
                                      uint32_t requested_permissions,
                                      CefRefPtr<CefMediaAccessCallback> callback) override;
  bool OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
                              const CefString& requesting_origin, uint32_t requested_permissions,
                              CefRefPtr<CefPermissionPromptCallback> callback) override;
  void OnDismissPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
                                 cef_permission_request_result_t result) override;
  void OnBeforeContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                           CefRefPtr<CefContextMenuParams> params,
                           CefRefPtr<CefMenuModel> model) override;
  bool RunContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                      CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model,
                      CefRefPtr<CefRunContextMenuCallback> callback) override;

  // CefDevToolsMessageObserver
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message_id, bool success,
                              const void* result, size_t result_size) override;
  void OnDevToolsEvent(CefRefPtr<CefBrowser> browser, const CefString& method, const void* params,
                       size_t params_size) override;

 private:
  struct PendingDevTools {
    uint64_t request;
    OWLMessageKind reply;
  };
  struct SentKey {
    int type;
    int native_key_code;
    OWLInputOrigin origin;
    std::chrono::steady_clock::time_point sent;
  };
  template <typename Callback>
  using Pending = std::map<uint64_t, CefRefPtr<Callback>>;
  struct PendingMedia {
    CefRefPtr<CefMediaAccessCallback> callback;
    uint32_t requested;
  };
  struct PendingColor {
    int context_id;
    int64_t element_id;
  };
  struct RendererProbe {
    enum class Stage { kIdle, kAnswer, kFrame };
    Stage stage = Stage::kIdle;
    int message_id = 0;
    uint64_t serial = 0;
    uint64_t started_nanos = 0;
    bool timed_out = false;
    bool quiet = false;
    uint64_t frames_after_nanos = 0;
    uint64_t answer_milliseconds = 0;
    std::string page_state;
  };

  template <typename Map>
  std::optional<typename Map::mapped_type> TakePrompt(Map& map, uint16_t kind,
                                                      const Decoder& fields) {
    const uint64_t prompt_id = fields.U64(OWLFieldPromptID).value_or(0);
    auto found = map.find(prompt_id);
    if (found == map.end()) {
      UnknownPrompt(kind, prompt_id);
      return std::nullopt;
    }
    auto value = std::move(found->second);
    map.erase(found);
    return value;
  }

  void Emit(OWLMessageKind kind, const Encoder& fields);
  void Blocked(const std::string& feature, const std::string& detail);
  bool ClientHandlesPrompts() const;
  uint64_t NextPromptID() { return ++next_prompt_id_; }
  void PromptCancelled(uint64_t prompt_id, const std::string& reason);
  void UnknownPrompt(uint16_t kind, uint64_t prompt_id);
  void CancelPendingPrompts(const std::string& reason);
  void RequestAuth(std::string origin, bool is_proxy, std::string host, int port, std::string realm,
                   std::string scheme, CefRefPtr<CefAuthCallback> callback);
  uint64_t OpenPopup(const std::string& url, cef_window_open_disposition_t disposition,
                     bool user_gesture, const std::string& frame_name,
                     const CefPopupFeatures* features, CefWindowInfo* window_info,
                     CefRefPtr<CefClient>* client, CefBrowserSettings* settings);
  void HandleDialogReply(const Decoder& fields);
  void HandlePermissionReply(const Decoder& fields);
  void HandleFileChooserReply(const Decoder& fields);
  void HandleDownloadReply(const Decoder& fields);
  void HandleDownloadControl(const Decoder& fields);
  void HandleContextMenuReply(const Decoder& fields);
  void HandleAuthReply(const Decoder& fields);
  void HandleCertificateReply(const Decoder& fields);
  void HandlePolicyCommand(uint16_t kind, const Decoder& fields);
  void HandleImeCommand(uint16_t kind, const Decoder& fields);
  void HandleDragCommand(uint16_t kind, const Decoder& fields);
  void HandleColorReply(const Decoder& fields);
  void AddBridgeScript(const char* binding_name, const char* source);
  void InstallPageBridge();
  bool ClientHandlesBrowsing() const;
  void InstallMediaBridge();
  void EmitNavigationHistory();
  bool HandleMediaEvent(const std::string& method, CefRefPtr<CefDictionaryValue> event);
  void EmitAudioState();
  void RunInternalDevTools(const std::string& method, CefRefPtr<CefDictionaryValue> params);
  void FocusForAgent(OWLInputOrigin origin);
  void InputMouse(const Decoder& fields);
  void InputKey(const Decoder& fields);
  void RepaintAfterDrop(PaintElementType type);
  void NotePresentResult(PaintElementType type, bool kept, uint64_t delivered_before);
  void StartProbeStage(RendererProbe::Stage stage, const char* script, bool await_promise,
                       int64_t timeout_milliseconds);
  void ProbeTimedOut(uint64_t serial);
  bool HandleProbeResult(int message_id, bool success, const std::string& json);
  void ReportProbe(const std::string& verdict, uint64_t elapsed_milliseconds);
  std::string PresentationState() const;
  size_t PendingPromptCount() const;
  void ReplyWithScreenshot(uint64_t request, bool success, const std::string& json);
  void RunDevTools(uint64_t request, OWLMessageKind reply, const std::string& method,
                   CefRefPtr<CefDictionaryValue> params);
  void UpdateDisplayLink();
  void StopDisplayLink();

  CADisplayLink* display_link_ = nil;
  NSScreen* display_screen_ = nil;
  uint64_t view_id_;
  double width_, height_, scale_;
  double screen_x_ = 0, screen_y_ = 0;
  bool visible_;
  bool close_requested_ = false;
  bool focused_ = false;
  Presenter presenter_;
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<CefRegistration> devtools_registration_;
  std::map<int, PendingDevTools> pending_devtools_;
  std::deque<SentKey> sent_keys_;
  double earliest_input_time_ = 0;
  bool repaint_after_drop_pending_ = false;
  std::shared_ptr<ViewHealth> health_;
  RendererProbe probe_;
  uint64_t probe_serial_ = 0;
  uint64_t unresponsive_since_nanos_ = 0;
  int next_message_id_ = 0;
  std::string last_find_text_;

  uint64_t opener_id_ = 0;
  uint64_t next_prompt_id_ = 0;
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
  bool audible_ = false;
  bool muted_ = false;
  std::string last_history_json_;

  IMPLEMENT_REFCOUNTING(BrowserClient);
};

}  // namespace owl
