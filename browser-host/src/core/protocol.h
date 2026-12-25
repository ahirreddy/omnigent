// Typed models of the remote browser protocol v1/v1.1 messages and JSON conversion.
#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "core/json.h"

namespace rb::protocol {

inline constexpr int kProtocolVersion = 1;
inline constexpr uint32_t kWindowMaxFrames = 2;
inline constexpr uint32_t kWindowMaxBytes = 512 * 1024;
inline constexpr size_t kMaxPasteBytes = 512 * 1024;

inline constexpr const char* kFeatureViewportScope = "viewport_scope";
inline constexpr const char* kFeatureMobileEmulation = "mobile_emulation";
inline constexpr const char* kFeatureEdit = "edit";
inline constexpr const char* kFeatureSelection = "selection";
inline constexpr const char* kFeatureScrollMetrics = "scroll_metrics";
inline constexpr const char* kFeatureTouch = "touch";
std::vector<std::string> HostFeatures();

enum CloseCode : uint16_t {
  kCloseNormal = 1000,
  kCloseGoingAway = 1001,
  kCloseProtocolError = 1002,
  kCloseTooLarge = 1009,
  kCloseInternal = 1011,
  kCloseTryAgainLater = 1013,
  kCloseTabGone = 4404,
  kCloseProtocolUnsupported = 4426,
};

enum Modifier : uint32_t {
  kModifierShift = 1u << 0,
  kModifierCtrl = 1u << 1,
  kModifierAlt = 1u << 2,
  kModifierMeta = 1u << 3,
  kModifierCapsLock = 1u << 4,
  kModifierNumLock = 1u << 5,
  kModifierLeftButton = 1u << 6,
  kModifierMiddleButton = 1u << 7,
  kModifierRightButton = 1u << 8,
};

bool IsValidTabId(const std::string& id);
bool IsValidProfileName(const std::string& name);

struct Viewport {
  int w = 1280;
  int h = 800;
  double dpr = 1;
  bool operator==(const Viewport&) const = default;
};

struct Rect {
  double x = 0, y = 0, w = 0, h = 0;
  bool operator==(const Rect&) const = default;
};

struct ViewportState {
  Viewport viewport;
  std::string scope = "tab";
  std::string mobile = "off";
  std::optional<Viewport> agent;
  bool operator==(const ViewportState&) const = default;
};

struct SelectionState {
  bool editable = false;
  bool collapsed = true;
  uint32_t length = 0;
  std::optional<Rect> rect;
  bool operator==(const SelectionState&) const = default;
};

struct ScrollMetrics {
  double x = 0, y = 0, content_w = 0, content_h = 0, viewport_w = 0, viewport_h = 0;
  bool operator==(const ScrollMetrics&) const = default;
};

struct Settings {
  uint32_t max_fps = 15;
  std::string quality = "medium";  // low | medium | high
  double scale = 1;
  std::string codec = "auto";  // auto | h264 | jpeg
};

struct Handoff {
  std::string id;
  std::string reason;
};

struct ControlState {
  std::string owner = "agent";        // agent | user
  std::optional<std::string> holder;  // this | other | absent (null)
  std::optional<std::string> user_id;
  std::optional<Handoff> handoff;
  std::optional<std::string> agent;  // active | idle
};

struct NavState {
  std::string url = "about:blank";
  std::string title;
  bool loading = false;
  double progress = 1;
  bool can_go_back = false;
  bool can_go_forward = false;
  std::optional<std::string> favicon_url;
};

struct CustomCursor {
  std::string png_base64;
  double hotspot_x = 0, hotspot_y = 0, scale = 1;
};

struct CursorState {
  std::string cursor = "default";
  std::optional<CustomCursor> custom;
};

struct TextInputState {
  std::string mode = "none";
  std::optional<Rect> caret_rect;
};

struct HostHello {
  std::string tab_id;
  std::string profile;
  std::string host_version;
  std::string mode;  // view | control
  std::vector<std::string> codecs = {"h264", "jpeg"};
  Viewport viewport;
  ControlState control;
  Settings settings;
  uint32_t window_max_frames = kWindowMaxFrames;
  uint32_t window_max_bytes = kWindowMaxBytes;
  std::vector<std::string> features;
};

struct Dialog {
  std::string id;
  std::string kind;  // alert | confirm | prompt | beforeunload | file_chooser
  std::string message;
  std::optional<std::string> default_text;
  std::optional<std::string> origin;
};

struct Stats {
  double fps = 0, kbps = 0, encode_ms_p50 = 0, encode_ms_p95 = 0;
  uint32_t in_flight_frames = 0, in_flight_bytes = 0;
  double host_cpu = 0;
};

struct ErrorInfo {
  std::string code;
  std::string message;
  bool fatal = false;
};

// Host -> client messages.
Json ToJson(const Viewport& value);
Json ToJson(const Rect& value);
Json ToJson(const Settings& value);
Json ToJson(const ControlState& value);
Json HelloMessage(const HostHello& hello);
Json NavMessage(const NavState& nav);
Json CursorMessage(const CursorState& cursor);
Json TextInputMessage(const TextInputState& text_input);
Json ControlMessage(const ControlState& state, const std::optional<std::string>& reason);
Json DialogMessage(const Dialog& dialog);
Json DialogClosedMessage(const std::string& id);
Json ViewportMessage(const Viewport& viewport);
Json ViewportMessage(const ViewportState& state);
Json ClipboardMessage(const std::string& op, const std::string& text);
Json SelectionMessage(const SelectionState& selection);
Json ScrollMessage(const ScrollMetrics& scroll);
Json SettingsMessage(const Settings& settings);
Json StatsMessage(const Stats& stats);
Json PongMessage(const std::string& nonce);
Json ErrorMessage(const ErrorInfo& error);
Json TabClosedMessage(const std::string& reason);

// Parsers for host -> client messages (tests and tools).
bool ParseViewport(const Json& json, Viewport* out, std::string* error);
bool ParseViewportState(const Json& json, ViewportState* out, std::string* error);
bool ParseSelection(const Json& json, SelectionState* out, std::string* error);
bool ParseScroll(const Json& json, ScrollMetrics* out, std::string* error);
bool ParseSettings(const Json& json, Settings* out, std::string* error);
bool ParseControlState(const Json& json, ControlState* out, std::string* error);
bool ParseHostHello(const Json& json, HostHello* out, std::string* error);
bool ParseNav(const Json& json, NavState* out, std::string* error);
bool ParseCursor(const Json& json, CursorState* out, std::string* error);
bool ParseTextInput(const Json& json, TextInputState* out, std::string* error);
bool ParseDialog(const Json& json, Dialog* out, std::string* error);
bool ParseStats(const Json& json, Stats* out, std::string* error);
bool ParseError(const Json& json, ErrorInfo* out, std::string* error);

enum class ClientType {
  kHello, kAck, kKeyframeRequest, kVisibility, kStillRequest, kMouse, kKey, kIme,
  kNav, kResize, kControl, kDialogReply, kSettings, kPing, kEdit, kTouch, kUnknown,
};

struct Range {
  int64_t start = 0;
  int64_t end = 0;
};

struct ClientMessage {
  ClientType type = ClientType::kUnknown;
  std::string type_name;

  int protocol = 0;
  std::string client;
  std::vector<std::string> decoders;
  std::string mode;
  bool visible = true;
  std::vector<std::string> features;
  uint32_t seq = 0;
  std::string kind;
  std::string reason;
  double x = 0, y = 0;
  std::optional<std::string> button;
  std::optional<int> clicks;
  uint32_t modifiers = 0;
  std::optional<double> dx, dy;
  std::string code;
  std::string key;
  std::optional<std::string> text;
  bool repeat = false;
  std::string op;
  std::optional<Range> selection;
  std::optional<Range> replacement;
  std::optional<std::string> url;
  Viewport viewport;
  std::optional<std::string> scope;
  std::optional<std::string> mobile;
  int64_t touch_id = 0;
  std::optional<double> radius;
  std::optional<double> pressure;
  std::string id;
  bool accept = false;
  std::optional<uint32_t> max_fps;
  std::optional<std::string> quality;
  std::optional<double> scale;
  std::optional<std::string> codec;
  std::optional<bool> stats;
  std::string nonce;
};

bool ParseClientMessage(const Json& json, ClientMessage* out, std::string* error);
Json ToJson(const ClientMessage& message);

// Runner <-> host.
struct AttachPreamble {
  int protocol = 0;
  std::string tab_id;
  std::string mode;
};

struct ControlRequest {
  std::string id;
  std::string op;
  Json args;
};

struct TabRecord {
  std::string id;
  std::string session_id;
  std::string url;
  std::string title;
  bool loading = false;
  std::string owner = "agent";
  bool needs_attention = false;
  std::string profile;
  std::string created_by = "user";
  std::string target_id;
  bool can_go_back = false;
  bool can_go_forward = false;
  std::string agent_state;
  bool supports_handoff = false;
};

enum class Preamble { kAttach, kControl, kInvalid };

Preamble ParsePreamble(const Json& json, AttachPreamble* attach, std::string* error);
bool ParseControlRequest(const Json& json, ControlRequest* out, std::string* error);
bool ParseTabRecord(const Json& json, TabRecord* out, std::string* error);
Json ToJson(const TabRecord& tab);
Json ResponseOk(const std::string& id, Json result);
Json ResponseError(const std::string& id, const std::string& code, const std::string& message);

}  // namespace rb::protocol
