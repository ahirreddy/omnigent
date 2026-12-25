#include "core/protocol.h"

#include <cmath>

namespace rb::protocol {

namespace {

bool OneOf(const std::string& value, std::initializer_list<const char*> options) {
  for (const char* option : options) {
    if (value == option) return true;
  }
  return false;
}

class Fields {
 public:
  Fields(const Json& json, std::string* error) : json_(json), error_(error) {
    if (!json.is_object()) Fail("", "expected a JSON object");
  }

  bool ok() const { return ok_; }

  std::optional<std::string> OptionalString(const char* key) {
    return OptTyped(key, &Json::is_string, &Json::as_string, "must be a string");
  }
  std::optional<double> OptionalNumber(const char* key) {
    return OptTyped(key, &Json::is_number, &Json::as_double, "must be a number");
  }
  std::optional<bool> OptionalBool(const char* key) {
    return OptTyped(key, &Json::is_bool, &Json::as_bool, "must be a boolean");
  }
  std::optional<int64_t> OptionalInteger(const char* key) {
    const Json* value = Present(key);
    if (!value) return std::nullopt;
    auto integer = value->as_integer();
    if (!integer) Fail(key, "must be an integer");
    return integer;
  }

  std::string String(const char* key) { return Required(OptionalString(key), key, std::string{}); }
  double Number(const char* key) { return Required(OptionalNumber(key), key, 0.0); }
  int64_t Integer(const char* key) { return Required(OptionalInteger(key), key, int64_t{0}); }
  bool Bool(const char* key) { return Required(OptionalBool(key), key, false); }

  uint32_t Unsigned(const char* key) {
    const int64_t value = Integer(key);
    if (value < 0 || value > 0xFFFFFFFFLL) {
      Fail(key, "is out of range");
      return 0;
    }
    return static_cast<uint32_t>(value);
  }

  std::vector<std::string> StringList(const char* key) {
    std::vector<std::string> out;
    const Json* value = Present(key);
    if (!value) {
      Missing(key);
      return out;
    }
    if (!value->is_array()) {
      Fail(key, "must be an array");
      return out;
    }
    for (const Json& item : value->as_array()) {
      if (!item.is_string()) {
        Fail(key, "must contain only strings");
        return out;
      }
      out.push_back(item.as_string());
    }
    return out;
  }

  const Json* OptionalObject(const char* key) {
    const Json* value = Present(key);
    if (value && !value->is_object()) {
      Fail(key, "must be an object");
      return nullptr;
    }
    return value;
  }

  const Json* Object(const char* key) {
    const Json* value = OptionalObject(key);
    if (!value) Missing(key);
    return value;
  }

  template <typename T, typename Fn>
  void OptParsed(const char* key, Fn parse, std::optional<T>* out) {
    if (const Json* obj = OptionalObject(key)) {
      T value;
      Require(parse(*obj, &value, error_));
      *out = std::move(value);
    }
  }

  void Check(bool cond, const char* key, const char* message) {
    if (ok_ && !cond) Fail(key, message);
  }

  void CheckOneOf(const char* key, const std::string& val,
                  std::initializer_list<const char*> opts, const char* message) {
    Check(OneOf(val, opts), key, message);
  }

  void Fail(const std::string& key, const std::string& message) {
    if (ok_ && error_) *error_ = key.empty() ? message : "`" + key + "` " + message;
    ok_ = false;
  }

  void Require(bool nested_ok) {
    if (!nested_ok) ok_ = false;
  }

 private:
  const Json* Present(const char* key) const {
    const Json* value = json_.Find(key);
    return !value || value->is_null() ? nullptr : value;
  }

  template <typename CheckFn, typename GetFn>
  auto OptTyped(const char* key, CheckFn check, GetFn get, const char* msg)
      -> std::optional<std::decay_t<decltype((std::declval<const Json&>().*get)())>> {
    const Json* value = Present(key);
    if (!value) return std::nullopt;
    if (!(value->*check)()) {
      Fail(key, msg);
      return std::nullopt;
    }
    return (value->*get)();
  }

  template <typename T>
  T Required(std::optional<T> value, const char* key, T fallback) {
    if (value) return std::move(*value);
    Missing(key);
    return fallback;
  }

  void Missing(const char* key) {
    if (ok_) Fail(key, "is required");
  }

  const Json& json_;
  std::string* error_;
  bool ok_ = true;
};

Json StringArray(const std::vector<std::string>& values) {
  Json::Array array;
  array.reserve(values.size());
  for (const std::string& value : values) array.emplace_back(value);
  return Json(std::move(array));
}

Json Merge(Json into, const Json& from) {
  for (const auto& [key, value] : from.as_object()) into.Set(key, value);
  return into;
}

bool ParseRect(const Json& json, Rect* out, std::string* error) {
  Fields f(json, error);
  out->x = f.Number("x");
  out->y = f.Number("y");
  out->w = f.Number("w");
  out->h = f.Number("h");
  return f.ok();
}

bool ParseRange(const Json& json, Range* out, std::string* error) {
  Fields f(json, error);
  out->start = f.Integer("start");
  out->end = f.Integer("end");
  return f.ok();
}

Json RangeJson(const Range& range) {
  return Json::Object{{"start", range.start}, {"end", range.end}};
}

}  // namespace

std::vector<std::string> HostFeatures() {
  return {kFeatureViewportScope, kFeatureMobileEmulation, kFeatureEdit,
          kFeatureSelection,     kFeatureScrollMetrics,   kFeatureTouch};
}

bool IsValidTabId(const std::string& id) {
  if (id.empty() || id.size() > 128) return false;
  for (char c : id) {
    const bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '_' || c == '-';
    if (!ok) return false;
  }
  return true;
}

bool IsValidProfileName(const std::string& name) {
  if (name.empty() || name.size() > 32) return false;
  for (size_t i = 0; i < name.size(); ++i) {
    const char c = name[i];
    const bool alnum = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9');
    if (!alnum && (i == 0 || (c != '_' && c != '-'))) return false;
  }
  return true;
}

// MARK: Host -> client

Json ToJson(const Viewport& v) { return Json::Object{{"w", v.w}, {"h", v.h}, {"dpr", v.dpr}}; }
Json ToJson(const Rect& r) { return Json::Object{{"x", r.x}, {"y", r.y}, {"w", r.w}, {"h", r.h}}; }
Json ToJson(const Settings& s) {
  return Json::Object{{"max_fps", s.max_fps}, {"quality", s.quality}, {"scale", s.scale},
                      {"codec", s.codec}};
}

Json ToJson(const ControlState& v) {
  Json json(Json::Object{{"owner", v.owner}, {"holder", v.holder ? Json(*v.holder) : Json(nullptr)}});
  json.SetOpt("user_id", v.user_id).SetOpt("agent", v.agent);
  if (v.handoff) json.Set("handoff", Json::Object{{"id", v.handoff->id}, {"reason", v.handoff->reason}});
  return json;
}

Json HelloMessage(const HostHello& h) {
  return Json::Object{
      {"type", "hello"},
      {"protocol", kProtocolVersion},
      {"tab_id", h.tab_id},
      {"profile", h.profile},
      {"host_version", h.host_version},
      {"mode", h.mode},
      {"codecs", StringArray(h.codecs)},
      {"viewport", ToJson(h.viewport)},
      {"control", ToJson(h.control)},
      {"settings", ToJson(h.settings)},
      {"window", Json::Object{{"max_frames", h.window_max_frames}, {"max_bytes", h.window_max_bytes}}},
      {"features", StringArray(h.features)},
  };
}

Json NavMessage(const NavState& n) {
  return Json(Json::Object{{"type", "nav"}, {"url", n.url}, {"title", n.title},
                           {"loading", n.loading}, {"progress", n.progress},
                           {"can_go_back", n.can_go_back}, {"can_go_forward", n.can_go_forward}})
      .SetOpt("favicon_url", n.favicon_url);
}

Json CursorMessage(const CursorState& c) {
  Json json(Json::Object{{"type", "cursor"}, {"cursor", c.cursor}});
  if (c.custom) {
    json.Set("custom", Json::Object{{"png_base64", c.custom->png_base64},
                                    {"hotspot_x", c.custom->hotspot_x},
                                    {"hotspot_y", c.custom->hotspot_y},
                                    {"scale", c.custom->scale}});
  }
  return json;
}

Json TextInputMessage(const TextInputState& ti) {
  Json json(Json::Object{{"type", "text_input"}, {"mode", ti.mode}});
  if (ti.caret_rect) json.Set("caret_rect", ToJson(*ti.caret_rect));
  return json;
}

Json ControlMessage(const ControlState& state, const std::optional<std::string>& reason) {
  return Merge(Json::Object{{"type", "control"}}, ToJson(state)).SetOpt("reason", reason);
}

Json DialogMessage(const Dialog& d) {
  return Json(Json::Object{{"type", "dialog"}, {"id", d.id}, {"kind", d.kind}, {"message", d.message}})
      .SetOpt("default_text", d.default_text)
      .SetOpt("origin", d.origin);
}

Json DialogClosedMessage(const std::string& id) {
  return Json::Object{{"type", "dialog_closed"}, {"id", id}};
}

Json ViewportMessage(const Viewport& viewport) {
  return Merge(Json::Object{{"type", "viewport"}}, ToJson(viewport));
}

Json ViewportMessage(const ViewportState& state) {
  Json json = ViewportMessage(state.viewport);
  if (state.scope != "tab" || state.mobile != "off") {
    json.Set("scope", state.scope).Set("mobile", state.mobile);
    if (state.agent) json.Set("agent", ToJson(*state.agent));
  }
  return json;
}

Json ClipboardMessage(const std::string& op, const std::string& text) {
  return Json::Object{{"type", "clipboard"}, {"op", op}, {"text", text}};
}

Json SelectionMessage(const SelectionState& s) {
  Json json(Json::Object{{"type", "selection"}, {"editable", s.editable},
                         {"collapsed", s.collapsed}, {"length", s.length}});
  if (s.rect) json.Set("rect", ToJson(*s.rect));
  return json;
}

Json ScrollMessage(const ScrollMetrics& s) {
  return Json::Object{{"type", "scroll"}, {"x", s.x}, {"y", s.y},
                      {"content_w", s.content_w}, {"content_h", s.content_h},
                      {"viewport_w", s.viewport_w}, {"viewport_h", s.viewport_h}};
}

Json SettingsMessage(const Settings& settings) {
  return Merge(Json::Object{{"type", "settings"}}, ToJson(settings));
}

Json StatsMessage(const Stats& s) {
  return Json::Object{{"type", "stats"}, {"fps", s.fps}, {"kbps", s.kbps},
                      {"encode_ms_p50", s.encode_ms_p50}, {"encode_ms_p95", s.encode_ms_p95},
                      {"in_flight_frames", s.in_flight_frames},
                      {"in_flight_bytes", s.in_flight_bytes}, {"host_cpu", s.host_cpu}};
}

Json PongMessage(const std::string& nonce) { return Json::Object{{"type", "pong"}, {"nonce", nonce}}; }

Json ErrorMessage(const ErrorInfo& e) {
  return Json::Object{{"type", "error"}, {"code", e.code}, {"message", e.message}, {"fatal", e.fatal}};
}

Json TabClosedMessage(const std::string& reason) {
  return Json::Object{{"type", "tab_closed"}, {"reason", reason}};
}

bool ParseViewport(const Json& json, Viewport* out, std::string* error) {
  Fields f(json, error);
  out->w = static_cast<int>(f.Integer("w"));
  out->h = static_cast<int>(f.Integer("h"));
  out->dpr = f.Number("dpr");
  return f.ok();
}

bool ParseViewportState(const Json& json, ViewportState* out, std::string* error) {
  Fields f(json, error);
  f.Require(ParseViewport(json, &out->viewport, error));
  out->scope = f.OptionalString("scope").value_or("tab");
  out->mobile = f.OptionalString("mobile").value_or("off");
  f.OptParsed("agent", ParseViewport, &out->agent);
  return f.ok();
}

bool ParseSelection(const Json& json, SelectionState* out, std::string* error) {
  Fields f(json, error);
  out->editable = f.Bool("editable");
  out->collapsed = f.Bool("collapsed");
  out->length = f.Unsigned("length");
  f.OptParsed("rect", ParseRect, &out->rect);
  return f.ok();
}

bool ParseScroll(const Json& json, ScrollMetrics* out, std::string* error) {
  Fields f(json, error);
  out->x = f.Number("x");
  out->y = f.Number("y");
  out->content_w = f.Number("content_w");
  out->content_h = f.Number("content_h");
  out->viewport_w = f.Number("viewport_w");
  out->viewport_h = f.Number("viewport_h");
  return f.ok();
}

bool ParseSettings(const Json& json, Settings* out, std::string* error) {
  Fields f(json, error);
  out->max_fps = f.Unsigned("max_fps");
  out->quality = f.String("quality");
  out->scale = f.Number("scale");
  out->codec = f.String("codec");
  return f.ok();
}

bool ParseControlState(const Json& json, ControlState* out, std::string* error) {
  Fields f(json, error);
  out->owner = f.String("owner");
  out->holder = f.OptionalString("holder");
  out->user_id = f.OptionalString("user_id");
  if (const Json* handoff = f.OptionalObject("handoff")) {
    Fields n(*handoff, error);
    out->handoff = Handoff{n.String("id"), n.String("reason")};
    f.Require(n.ok());
  }
  out->agent = f.OptionalString("agent");
  return f.ok();
}

bool ParseHostHello(const Json& json, HostHello* out, std::string* error) {
  Fields f(json, error);
  if (f.Integer("protocol") != kProtocolVersion) f.Fail("protocol", "is not 1");
  out->tab_id = f.String("tab_id");
  out->profile = f.String("profile");
  out->host_version = f.String("host_version");
  out->mode = f.String("mode");
  out->codecs = f.StringList("codecs");
  if (const Json* v = f.Object("viewport")) f.Require(ParseViewport(*v, &out->viewport, error));
  if (const Json* c = f.Object("control")) f.Require(ParseControlState(*c, &out->control, error));
  if (const Json* s = f.Object("settings")) f.Require(ParseSettings(*s, &out->settings, error));
  if (const Json* w = f.Object("window")) {
    Fields n(*w, error);
    out->window_max_frames = n.Unsigned("max_frames");
    out->window_max_bytes = n.Unsigned("max_bytes");
    f.Require(n.ok());
  }
  out->features = f.StringList("features");
  return f.ok();
}

bool ParseNav(const Json& json, NavState* out, std::string* error) {
  Fields f(json, error);
  out->url = f.String("url");
  out->title = f.String("title");
  out->loading = f.Bool("loading");
  out->progress = f.Number("progress");
  out->can_go_back = f.Bool("can_go_back");
  out->can_go_forward = f.Bool("can_go_forward");
  out->favicon_url = f.OptionalString("favicon_url");
  return f.ok();
}

bool ParseCursor(const Json& json, CursorState* out, std::string* error) {
  Fields f(json, error);
  out->cursor = f.String("cursor");
  if (const Json* custom = f.OptionalObject("custom")) {
    Fields n(*custom, error);
    out->custom = CustomCursor{n.String("png_base64"), n.Number("hotspot_x"),
                               n.Number("hotspot_y"), n.Number("scale")};
    f.Require(n.ok());
  }
  return f.ok();
}

bool ParseTextInput(const Json& json, TextInputState* out, std::string* error) {
  Fields f(json, error);
  out->mode = f.String("mode");
  f.OptParsed("caret_rect", ParseRect, &out->caret_rect);
  return f.ok();
}

bool ParseDialog(const Json& json, Dialog* out, std::string* error) {
  Fields f(json, error);
  out->id = f.String("id");
  out->kind = f.String("kind");
  out->message = f.String("message");
  out->default_text = f.OptionalString("default_text");
  out->origin = f.OptionalString("origin");
  return f.ok();
}

bool ParseStats(const Json& json, Stats* out, std::string* error) {
  Fields f(json, error);
  out->fps = f.Number("fps");
  out->kbps = f.Number("kbps");
  out->encode_ms_p50 = f.Number("encode_ms_p50");
  out->encode_ms_p95 = f.Number("encode_ms_p95");
  out->in_flight_frames = f.Unsigned("in_flight_frames");
  out->in_flight_bytes = f.Unsigned("in_flight_bytes");
  out->host_cpu = f.Number("host_cpu");
  return f.ok();
}

bool ParseError(const Json& json, ErrorInfo* out, std::string* error) {
  Fields f(json, error);
  out->code = f.String("code");
  out->message = f.String("message");
  out->fatal = f.Bool("fatal");
  return f.ok();
}

// MARK: Client -> host

bool ParseClientMessage(const Json& json, ClientMessage* out, std::string* error) {
  Fields f(json, error);
  out->type_name = f.String("type");
  if (!f.ok()) return false;
  const std::string& type = out->type_name;
  if (type == "hello") {
    out->type = ClientType::kHello;
    out->protocol = static_cast<int>(f.Integer("protocol"));
    out->client = f.String("client");
    out->decoders = f.StringList("decoders");
    out->mode = f.String("mode");
    out->visible = f.OptionalBool("visible").value_or(true);
    if (const Json* feat = json.Find("features"); feat && !feat->is_null()) {
      out->features = f.StringList("features");
    }
  } else if (type == "ack") {
    out->type = ClientType::kAck;
    out->seq = f.Unsigned("seq");
  } else if (type == "keyframe_request") {
    out->type = ClientType::kKeyframeRequest;
    out->reason = f.OptionalString("reason").value_or("");
  } else if (type == "visibility") {
    out->type = ClientType::kVisibility;
    out->visible = f.Bool("visible");
  } else if (type == "still_request") {
    out->type = ClientType::kStillRequest;
    out->kind = f.String("kind");
    f.CheckOneOf("kind", out->kind, {"still", "thumbnail"}, "must be still or thumbnail");
  } else if (type == "mouse") {
    out->type = ClientType::kMouse;
    out->kind = f.String("kind");
    out->x = f.Number("x");
    out->y = f.Number("y");
    out->button = f.OptionalString("button");
    if (auto clicks = f.OptionalInteger("clicks")) out->clicks = static_cast<int>(*clicks);
    out->modifiers = static_cast<uint32_t>(f.OptionalInteger("modifiers").value_or(0));
    out->dx = f.OptionalNumber("dx");
    out->dy = f.OptionalNumber("dy");
    f.CheckOneOf("kind", out->kind, {"move", "down", "up", "wheel", "leave"},
                 "is not a mouse event kind");
    const bool press = out->kind == "down" || out->kind == "up";
    f.Check(!press || (out->button && OneOf(*out->button, {"left", "middle", "right"})),
            "button", "must be left, middle or right for down and up");
    f.Check(!out->clicks || (*out->clicks >= 1 && *out->clicks <= 3), "clicks", "must be 1 to 3");
  } else if (type == "key") {
    out->type = ClientType::kKey;
    out->kind = f.String("kind");
    out->code = f.String("code");
    out->key = f.OptionalString("key").value_or("");
    out->text = f.OptionalString("text");
    out->modifiers = static_cast<uint32_t>(f.OptionalInteger("modifiers").value_or(0));
    out->repeat = f.OptionalBool("repeat").value_or(false);
    f.CheckOneOf("kind", out->kind, {"rawkeydown", "keyup", "char"},
                 "must be rawkeydown, keyup or char");
  } else if (type == "ime") {
    out->type = ClientType::kIme;
    out->op = f.String("op");
    out->text = f.OptionalString("text");
    f.OptParsed("selection", ParseRange, &out->selection);
    f.OptParsed("replacement", ParseRange, &out->replacement);
    f.CheckOneOf("op", out->op, {"set_composition", "commit", "finish", "cancel"},
                 "is not an IME operation");
  } else if (type == "nav") {
    out->type = ClientType::kNav;
    out->op = f.String("op");
    out->url = f.OptionalString("url");
    f.CheckOneOf("op", out->op, {"navigate", "back", "forward", "reload", "stop"},
                 "is not a navigation operation");
    f.Check(out->op != "navigate" || out->url.has_value(), "url", "is required for navigate");
  } else if (type == "resize") {
    out->type = ClientType::kResize;
    f.Require(ParseViewport(json, &out->viewport, error));
    out->scope = f.OptionalString("scope");
    out->mobile = f.OptionalString("mobile");
    if (out->scope) f.CheckOneOf("scope", *out->scope, {"tab", "control"}, "must be tab or control");
    if (out->mobile) {
      f.CheckOneOf("mobile", *out->mobile, {"off", "layout", "site"},
                   "must be off, layout or site");
    }
  } else if (type == "edit") {
    out->type = ClientType::kEdit;
    out->op = f.String("op");
    out->text = f.OptionalString("text");
    f.CheckOneOf("op", out->op, {"copy", "cut", "paste", "select_all", "undo", "redo", "delete"},
                 "is not an edit operation");
    f.Check(out->op != "paste" || out->text.has_value(), "text", "is required for paste");
    f.Check(!out->text || out->text->size() <= kMaxPasteBytes, "text", "is longer than 512 KiB");
  } else if (type == "touch") {
    out->type = ClientType::kTouch;
    out->kind = f.String("kind");
    out->touch_id = f.Integer("id");
    out->x = f.Number("x");
    out->y = f.Number("y");
    out->radius = f.OptionalNumber("radius");
    out->pressure = f.OptionalNumber("pressure");
    out->modifiers = static_cast<uint32_t>(f.OptionalInteger("modifiers").value_or(0));
    f.CheckOneOf("kind", out->kind, {"start", "move", "end", "cancel"},
                 "must be start, move, end or cancel");
    f.Check(out->touch_id >= 0 && out->touch_id <= 0x7FFFFFFF, "id", "is out of range");
    f.Check(!out->pressure || (*out->pressure >= 0 && *out->pressure <= 1),
            "pressure", "must be 0 to 1");
    f.Check(!out->radius || *out->radius >= 0, "radius", "must not be negative");
  } else if (type == "control") {
    out->type = ClientType::kControl;
    out->op = f.String("op");
    f.CheckOneOf("op", out->op, {"take", "release"}, "must be take or release");
  } else if (type == "dialog_reply") {
    out->type = ClientType::kDialogReply;
    out->id = f.String("id");
    out->accept = f.Bool("accept");
    out->text = f.OptionalString("text");
  } else if (type == "settings") {
    out->type = ClientType::kSettings;
    if (auto max_fps = f.OptionalInteger("max_fps")) {
      if (*max_fps < 1 || *max_fps > 60) f.Fail("max_fps", "must be 1 to 60");
      out->max_fps = static_cast<uint32_t>(*max_fps);
    }
    out->quality = f.OptionalString("quality");
    out->scale = f.OptionalNumber("scale");
    out->codec = f.OptionalString("codec");
    out->stats = f.OptionalBool("stats");
    if (out->quality) {
      f.CheckOneOf("quality", *out->quality, {"low", "medium", "high"},
                   "must be low, medium or high");
    }
    if (out->codec) {
      f.CheckOneOf("codec", *out->codec, {"auto", "h264", "jpeg"}, "must be auto, h264 or jpeg");
    }
    f.Check(!out->scale || (*out->scale >= 0.25 && *out->scale <= 1), "scale", "must be 0.25 to 1");
  } else if (type == "ping") {
    out->type = ClientType::kPing;
    out->nonce = f.String("nonce");
  } else {
    out->type = ClientType::kUnknown;
  }
  return f.ok();
}

Json ToJson(const ClientMessage& m) {
  Json json(Json::Object{{"type", m.type_name}});
  switch (m.type) {
    case ClientType::kHello:
      json.Set("protocol", m.protocol).Set("client", m.client)
          .Set("decoders", StringArray(m.decoders)).Set("mode", m.mode)
          .Set("visible", m.visible).Set("features", StringArray(m.features));
      break;
    case ClientType::kAck: json.Set("seq", m.seq); break;
    case ClientType::kKeyframeRequest: json.Set("reason", m.reason); break;
    case ClientType::kVisibility: json.Set("visible", m.visible); break;
    case ClientType::kStillRequest: json.Set("kind", m.kind); break;
    case ClientType::kMouse:
      json.Set("kind", m.kind).Set("x", m.x).Set("y", m.y).SetOpt("button", m.button)
          .SetOpt("clicks", m.clicks).Set("modifiers", m.modifiers)
          .SetOpt("dx", m.dx).SetOpt("dy", m.dy);
      break;
    case ClientType::kKey:
      json.Set("kind", m.kind).Set("code", m.code).Set("key", m.key).SetOpt("text", m.text)
          .Set("modifiers", m.modifiers).Set("repeat", m.repeat);
      break;
    case ClientType::kIme:
      json.Set("op", m.op).SetOpt("text", m.text);
      if (m.selection) json.Set("selection", RangeJson(*m.selection));
      if (m.replacement) json.Set("replacement", RangeJson(*m.replacement));
      break;
    case ClientType::kNav: json.Set("op", m.op).SetOpt("url", m.url); break;
    case ClientType::kResize:
      json = Merge(std::move(json), ToJson(m.viewport))
                 .SetOpt("scope", m.scope)
                 .SetOpt("mobile", m.mobile);
      break;
    case ClientType::kEdit: json.Set("op", m.op).SetOpt("text", m.text); break;
    case ClientType::kTouch:
      json.Set("kind", m.kind).Set("id", m.touch_id).Set("x", m.x).Set("y", m.y)
          .SetOpt("radius", m.radius).SetOpt("pressure", m.pressure).Set("modifiers", m.modifiers);
      break;
    case ClientType::kControl: json.Set("op", m.op); break;
    case ClientType::kDialogReply:
      json.Set("id", m.id).Set("accept", m.accept).SetOpt("text", m.text);
      break;
    case ClientType::kSettings:
      json.SetOpt("max_fps", m.max_fps).SetOpt("quality", m.quality).SetOpt("scale", m.scale)
          .SetOpt("codec", m.codec).SetOpt("stats", m.stats);
      break;
    case ClientType::kPing: json.Set("nonce", m.nonce); break;
    case ClientType::kUnknown: break;
  }
  return json;
}

// MARK: Runner <-> host

Preamble ParsePreamble(const Json& json, AttachPreamble* attach, std::string* error) {
  Fields f(json, error);
  const std::string type = f.String("type");
  if (!f.ok()) return Preamble::kInvalid;
  if (type == "control") return Preamble::kControl;
  if (type != "attach") {
    f.Fail("type", "must be attach or control");
    return Preamble::kInvalid;
  }
  attach->protocol = static_cast<int>(f.Integer("protocol"));
  attach->tab_id = f.String("tab_id");
  attach->mode = f.String("mode");
  f.CheckOneOf("mode", attach->mode, {"view", "control"}, "must be view or control");
  return f.ok() ? Preamble::kAttach : Preamble::kInvalid;
}

bool ParseControlRequest(const Json& json, ControlRequest* out, std::string* error) {
  Fields f(json, error);
  f.Check(f.String("type") == "request", "type", "must be request");
  out->id = f.String("id");
  out->op = f.String("op");
  const Json* args = f.OptionalObject("args");
  out->args = args ? *args : Json::MakeObject();
  return f.ok();
}

bool ParseTabRecord(const Json& json, TabRecord* out, std::string* error) {
  Fields f(json, error);
  out->id = f.String("id");
  out->session_id = f.String("session_id");
  out->url = f.String("url");
  out->title = f.String("title");
  out->loading = f.Bool("loading");
  out->owner = f.String("owner");
  out->needs_attention = f.Bool("needs_attention");
  out->profile = f.String("profile");
  out->created_by = f.String("created_by");
  out->target_id = f.String("target_id");
  out->can_go_back = f.Bool("can_go_back");
  out->can_go_forward = f.Bool("can_go_forward");
  out->supports_handoff = f.OptionalBool("supports_handoff").value_or(false);
  out->agent_state = f.OptionalString("agent_state").value_or("");
  return f.ok();
}

Json ToJson(const TabRecord& t) {
  Json json(Json::Object{
      {"id", t.id}, {"session_id", t.session_id}, {"url", t.url}, {"title", t.title},
      {"loading", t.loading}, {"owner", t.owner}, {"needs_attention", t.needs_attention},
      {"profile", t.profile}, {"created_by", t.created_by}, {"target_id", t.target_id},
      {"can_go_back", t.can_go_back}, {"can_go_forward", t.can_go_forward},
  });
  if (t.supports_handoff) json.Set("supports_handoff", true);
  if (!t.agent_state.empty()) json.Set("agent_state", t.agent_state);
  return json;
}

Json ResponseOk(const std::string& id, Json result) {
  return Json::Object{{"type", "response"}, {"id", id}, {"ok", true}, {"result", std::move(result)}};
}

Json ResponseError(const std::string& id, const std::string& code, const std::string& message) {
  return Json::Object{{"type", "response"}, {"id", id}, {"ok", false},
                      {"error", Json::Object{{"code", code}, {"message", message}}}};
}

}  // namespace rb::protocol
