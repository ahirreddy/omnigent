// One remote tab: windowless CEF browser, FrameSink, TabStreamer, state, and attached viewers.
#pragma once

#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "core/frame_sink.h"
#include "core/json.h"
#include "core/protocol.h"
#include "core/stream.h"
#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"

namespace rb {

class BrowserHost;

class Tab : public CefClient,
            public CefRenderHandler,
            public CefDisplayHandler,
            public CefLoadHandler,
            public CefLifeSpanHandler,
            public CefRequestHandler,
            public CefJSDialogHandler,
            public CefDialogHandler,
            public CefDevToolsMessageObserver,
            public MediaSender {
 public:
  Tab(BrowserHost* host, std::string id, std::string session_id, std::string created_by,
      protocol::Viewport viewport);
  ~Tab() override;

  const std::string& id() const { return id_; }
  const std::string& session_id() const { return session_id_; }
  protocol::TabRecord Record() const;
  void SetHandoff(const std::string& id, const std::optional<std::string>& reason);
  void SetAgentState(const std::string& state);
  bool has_browser() const { return browser_ != nullptr; }
  bool target_known() const { return !target_id_.empty(); }
  void WhenTargetKnown(std::function<void()> callback);

  bool Create(const std::string& url, CefRefPtr<CefRequestContext> context);
  void ExpectBrowser() { browser_requested_ = true; }
  void Navigate(const std::string& url);
  void Close(const std::string& reason);
  bool closing() const { return closing_; }

  void Attach(uint64_t connection, const std::string& mode);
  void OnClientMessage(uint64_t connection, const Json& message);
  void Detach(uint64_t connection);
  size_t viewer_count() const { return viewers_.size(); }

  bool StartRecording(const std::string& path, int max_frames, std::string* error);
  int StopRecording();
  TabStreamer* streamer() { return streamer_.get(); }

  // MediaSender
  void SendMedia(uint64_t connection, std::vector<uint8_t> message) override;
  void CloseStalled(uint64_t connection) override;
  void Log(const std::string& message) override;
  void ReportError(const std::string& code, const std::string& message) override;

  // CefClient
  CefRefPtr<CefRenderHandler> GetRenderHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
  CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }

  // CefRenderHandler
  void GetViewRect(CefRefPtr<CefBrowser> browser, CefRect& rect) override;
  bool GetScreenInfo(CefRefPtr<CefBrowser> browser, CefScreenInfo& screen_info) override;
  void OnPopupShow(CefRefPtr<CefBrowser> browser, bool show) override;
  void OnPopupSize(CefRefPtr<CefBrowser> browser, const CefRect& rect) override;
  void OnPaint(CefRefPtr<CefBrowser> browser, PaintElementType type, const RectList& dirty_rects,
               const void* buffer, int width, int height) override;
  void OnImeCompositionRangeChanged(CefRefPtr<CefBrowser> browser, const CefRange& selected_range,
                                    const RectList& character_bounds) override;
  void OnScrollOffsetChanged(CefRefPtr<CefBrowser> browser, double x, double y) override;
  void OnTextSelectionChanged(CefRefPtr<CefBrowser> browser, const CefString& selected_text,
                              const CefRange& selected_range) override;
  void OnVirtualKeyboardRequested(CefRefPtr<CefBrowser> browser, TextInputMode input_mode) override;

  // CefDisplayHandler
  void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                       const CefString& url) override;
  void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString& title) override;
  void OnFaviconURLChange(CefRefPtr<CefBrowser> browser,
                          const std::vector<CefString>& icon_urls) override;
  void OnLoadingProgressChange(CefRefPtr<CefBrowser> browser, double progress) override;
  bool OnCursorChange(CefRefPtr<CefBrowser> browser, CefCursorHandle cursor, cef_cursor_type_t type,
                      const CefCursorInfo& custom_cursor_info) override;

  // CefLoadHandler
  void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool is_loading, bool can_go_back,
                            bool can_go_forward) override;
  void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode error_code,
                   const CefString& error_text, const CefString& failed_url) override;

  // CefLifeSpanHandler
  bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
                     const CefString& target_url, const CefString& target_frame_name,
                     cef_window_open_disposition_t target_disposition, bool user_gesture,
                     const CefPopupFeatures& popup_features, CefWindowInfo& window_info,
                     CefRefPtr<CefClient>& client, CefBrowserSettings& settings,
                     CefRefPtr<CefDictionaryValue>& extra_info,
                     bool* no_javascript_access) override;
  void OnBeforePopupAborted(CefRefPtr<CefBrowser> browser, int popup_id) override;
  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override;
  bool DoClose(CefRefPtr<CefBrowser> browser) override;
  void OnBeforeClose(CefRefPtr<CefBrowser> browser) override;

  // CefRequestHandler
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus status,
                                 int error_code, const CefString& error_string) override;
  bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                        const CefString& target_url,
                        cef_window_open_disposition_t target_disposition,
                        bool user_gesture) override;

  // CefJSDialogHandler
  bool OnJSDialog(CefRefPtr<CefBrowser> browser, const CefString& origin_url,
                  JSDialogType dialog_type, const CefString& message_text,
                  const CefString& default_prompt_text, CefRefPtr<CefJSDialogCallback> callback,
                  bool& suppress_message) override;
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser, const CefString& message_text,
                            bool is_reload, CefRefPtr<CefJSDialogCallback> callback) override;
  void OnResetDialogState(CefRefPtr<CefBrowser> browser) override;

  // CefDialogHandler
  bool OnFileDialog(CefRefPtr<CefBrowser> browser, FileDialogMode mode, const CefString& title,
                    const CefString& default_file_path,
                    const std::vector<CefString>& accept_filters,
                    const std::vector<CefString>& accept_extensions,
                    const std::vector<CefString>& accept_descriptions,
                    CefRefPtr<CefFileDialogCallback> callback) override;

  // CefDevToolsMessageObserver
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message_id, bool success,
                              const void* result, size_t result_size) override;

  static void ConfigureWindowless(CefWindowInfo* window_info, CefBrowserSettings* settings);

 private:
  struct Viewer {
    std::string mode;
    bool hello = false;
    bool stats = false;
    bool wants_selection = false;
    bool wants_scroll = false;
    std::map<std::string, uint64_t> last_refusal_us;
  };
  struct ReportThrottle {
    uint64_t last_us = 0;
    bool scheduled = false;
    bool in_flight = false;
    bool dirty = false;
  };
  using DevToolsCallback = std::function<void(bool ok, const Json& result)>;
  struct OpenDialog {
    protocol::Dialog dialog;
    CefRefPtr<CefJSDialogCallback> callback;
  };

  void EnsureFocus();
  void NotifyTargetWaiters();
  void DismissDialogs();
  void PresentDialog(protocol::Dialog dialog, CefRefPtr<CefJSDialogCallback> callback);
  void Send(uint64_t connection, const Json& message);
  void Broadcast(const Json& message);
  void SendToViewers(const Json& message, bool Viewer::* flag);
  void SendError(uint64_t connection, const std::string& code, const std::string& message,
                 bool fatal);
  void Refuse(uint64_t connection, Viewer* viewer, const std::string& type, const std::string& code,
              const std::string& message);
  void HandleHello(uint64_t connection, Viewer* viewer, const protocol::ClientMessage& hello);
  void HandleSettings(uint64_t connection, Viewer* viewer, const protocol::ClientMessage& message);
  void HandleControl(uint64_t connection, Viewer* viewer, const protocol::ClientMessage& message);
  void InjectMouse(const protocol::ClientMessage& message);
  void FlushPendingInput();
  void InjectKey(const protocol::ClientMessage& message);
  void InjectIme(const protocol::ClientMessage& message);
  void HandleNav(uint64_t connection, const protocol::ClientMessage& message);
  void HandleResize(uint64_t connection, const protocol::ClientMessage& message);
  void HandleDialogReply(uint64_t connection, const protocol::ClientMessage& message);
  void DispatchInput(const protocol::ClientMessage& message);

  // Protocol v1.1 (tab_v11.cc).
  void InjectTouch(const protocol::ClientMessage& message);
  void HandleEdit(uint64_t connection, const protocol::ClientMessage& message);
  void FinishCopy(uint64_t connection, const std::string& op, bool ok, const Json& result);
  void SetViewport(const protocol::Viewport& viewport, const std::string& scope,
                   const std::string& mobile);
  void RestoreAgentViewport();
  protocol::ViewportState CurrentViewport() const;
  void ApplyEmulation(const std::string& mobile);
  void CallDevTools(const std::string& method, Json params, DevToolsCallback done);
  void Evaluate(const std::string& expression, DevToolsCallback done);
  DevToolsCallback ReportFailure(const std::string& what);
  bool AnyViewer(bool Viewer::* wants) const;
  void ScheduleReport(ReportThrottle* throttle, uint64_t interval_us, void (Tab::*send)());
  void SendSelectionReport();
  void SendScrollReport();
  void FinishReport(ReportThrottle* throttle, uint64_t interval_us, void (Tab::*send)());
  void ScheduleSelectionReport();
  void ScheduleScrollReport();
  void SendInitialReports(uint64_t connection, const Viewer& viewer);
  protocol::ControlState ControlFor(uint64_t connection) const;
  void BroadcastControl(const std::string& reason);
  void SetOwner(const std::string& owner, uint64_t holder, const std::string& reason);
  void UpdateFrameRate();
  void BroadcastNav();
  void SendStatsTick(uint64_t generation);
  void CloseViewer(uint64_t connection, uint16_t code, const std::string& reason);

  BrowserHost* const host_;
  const std::string id_;
  const std::string session_id_;
  const std::string created_by_;
  protocol::Viewport viewport_;
  protocol::Viewport agent_viewport_;
  std::string viewport_scope_ = "tab";
  std::string mobile_ = "off";
  uint64_t viewport_holder_ = 0;
  int next_devtools_id_ = 100;
  std::map<int, DevToolsCallback> devtools_calls_;
  std::string selected_text_;
  std::optional<protocol::SelectionState> selection_;
  std::optional<protocol::ScrollMetrics> scroll_;
  std::optional<std::pair<double, double>> scroll_offset_;
  ReportThrottle selection_throttle_;
  ReportThrottle scroll_throttle_;
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<CefRegistration> devtools_registration_;
  std::string target_id_;
  int target_info_message_ = 0;
  std::vector<std::function<void()>> target_waiters_;
  bool closing_ = false;
  bool browser_requested_ = false;
  std::string close_reason_ = "closed";
  bool focused_ = false;
  bool painted_ = false;
  std::vector<protocol::ClientMessage> pending_input_;
  uint32_t pressed_buttons_ = 0;

  FrameSink sink_;
  std::unique_ptr<TabStreamer> streamer_;
  protocol::Settings settings_;
  protocol::NavState nav_;
  protocol::CursorState cursor_;
  protocol::TextInputState text_input_;
  std::string owner_ = "agent";
  std::string agent_state_;
  std::optional<protocol::Handoff> handoff_;
  uint64_t holder_ = 0;
  uint64_t grace_generation_ = 0;
  std::map<std::string, OpenDialog> dialogs_;
  uint64_t next_dialog_ = 0;
  uint64_t stats_generation_ = 0;
  std::map<uint64_t, Viewer> viewers_;
  std::map<int, std::string> pending_popups_;

  IMPLEMENT_REFCOUNTING(Tab);
};

}  // namespace rb
