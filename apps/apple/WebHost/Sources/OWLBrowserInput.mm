// IME composition, editing commands, drag and drop, and isolated-world <input type=color> bridge.
#include "OWLBrowserClient.hpp"

#import <Foundation/Foundation.h>

#include <unistd.h>

#include <regex>

#include "OWLHost.hpp"
#include "OWLJSON.hpp"
#include "include/cef_drag_data.h"
#include "include/cef_image.h"
#include "include/cef_stream.h"

namespace owl {

namespace {

constexpr char kBridgeWorld[] = "owl-browser-ui";
constexpr char kColorBinding[] = "owlColorChooser";

constexpr char kBridgeSource[] = R"JS((() => {
  if (globalThis.__owlBridge) return;
  const inputs = new Map();
  let next = 0;
  globalThis.__owlBridge = {
    setColor(id, value) {
      const input = inputs.get(id)?.deref();
      inputs.delete(id);
      if (!input) return false;
      input.value = value;
      input.dispatchEvent(new Event('input', { bubbles: true }));
      input.dispatchEvent(new Event('change', { bubbles: true }));
      return true;
    },
  };
  document.addEventListener('click', (event) => {
    const target = event.composedPath()[0];
    if (!(target instanceof HTMLInputElement) || target.type !== 'color' || target.disabled) {
      return;
    }
    event.preventDefault();
    const id = ++next;
    inputs.set(id, new WeakRef(target));
    globalThis.owlColorChooser(JSON.stringify({ id, value: target.value }));
  }, true);
})())JS";

CefMouseEvent MouseEventFrom(const Decoder& fields) {
  CefMouseEvent event;
  event.x = static_cast<int>(fields.Double(OWLFieldX).value_or(0));
  event.y = static_cast<int>(fields.Double(OWLFieldY).value_or(0));
  event.modifiers = static_cast<uint32_t>(fields.U64(OWLFieldModifiers).value_or(0));
  return event;
}

CefRange RangeFrom(const Decoder& fields, OWLField start, OWLField end) {
  auto lo = fields.I64(start), hi = fields.I64(end);
  if (!lo || !hi || *lo < 0 || *hi < *lo) return CefRange::InvalidRange();
  return CefRange(static_cast<uint32_t>(*lo), static_cast<uint32_t>(*hi));
}

std::string Basename(const std::string& path) {
  const size_t slash = path.find_last_of('/');
  return slash == std::string::npos ? path : path.substr(slash + 1);
}

bool DragDataFromJSON(const std::string& json, CefRefPtr<CefDragData> data) {
  CefRefPtr<CefDictionaryValue> obj = ParseObject(json);
  if (!obj) return false;
  if (obj->HasKey("text")) data->SetFragmentText(obj->GetString("text"));
  if (obj->HasKey("html")) data->SetFragmentHtml(obj->GetString("html"));
  if (obj->HasKey("url")) data->SetLinkURL(obj->GetString("url"));
  if (obj->HasKey("urlTitle")) data->SetLinkTitle(obj->GetString("urlTitle"));
  if (CefRefPtr<CefListValue> paths = obj->GetList("paths")) {
    for (size_t i = 0; i < paths->GetSize(); ++i) {
      const std::string path = paths->GetString(i).ToString();
      data->AddFile(path, Basename(path));
    }
  }
  return true;
}

std::string WriteDraggedFile(CefRefPtr<CefDragData> data, std::string* error) {
  std::string name = Basename(data->GetFileName().ToString());
  if (name.empty() || name == "." || name == "..") name = "dragged-file";
  std::string tmpl = std::string(NSTemporaryDirectory().fileSystemRepresentation) + "/owl-drag-XXXXXX";
  const char* dir = mkdtemp(tmpl.data());
  if (!dir) {
    *error = "Could not create a directory for the dragged file.";
    return "";
  }
  const std::string path = std::string(dir) + "/" + name;
  CefRefPtr<CefStreamWriter> writer = CefStreamWriter::CreateForFile(path);
  if (!writer || data->GetFileContents(writer) == 0) {
    *error = "Could not write the dragged file " + name + ".";
    return "";
  }
  writer->Flush();
  return path;
}

}  // namespace

// MARK: IME

void BrowserClient::HandleImeCommand(uint16_t kind, const Decoder& fields) {
  if (!browser_) return;
  CefRefPtr<CefBrowserHost> host = browser_->GetHost();
  switch (kind) {
    case OWLMessageKindImeSetComposition: {
      const CefString text = fields.String(OWLFieldText).value_or("");
      if (text.empty()) return host->ImeCancelComposition();
      CefCompositionUnderline underline{};
      underline.size = sizeof(underline);
      underline.range = CefRange(0, static_cast<uint32_t>(text.length()));
      underline.color = CefColorSetARGB(255, 0, 0, 0);
      underline.background_color = CefColorSetARGB(0, 0, 0, 0);
      underline.style = CEF_CUS_SOLID;
      host->ImeSetComposition(text, {underline},
                              RangeFrom(fields, OWLFieldReplaceStart, OWLFieldReplaceEnd),
                              RangeFrom(fields, OWLFieldRangeStart, OWLFieldRangeEnd));
      return;
    }
    case OWLMessageKindImeCommitText:
      if (fields.Bool(OWLFieldAgentInput).value_or(false)) FocusForAgent(OWLInputOriginAgent);
      host->ImeCommitText(fields.String(OWLFieldText).value_or(""),
                          RangeFrom(fields, OWLFieldReplaceStart, OWLFieldReplaceEnd),
                          static_cast<int>(fields.I64(OWLFieldCursorPosition).value_or(0)));
      return;
    case OWLMessageKindImeFinishComposing:
      host->ImeFinishComposingText(fields.Bool(OWLFieldKeepSelection).value_or(false));
      return;
    default: host->ImeCancelComposition(); return;
  }
}

void BrowserClient::OnImeCompositionRangeChanged(CefRefPtr<CefBrowser>, const CefRange& selected,
                                                 const RectList& bounds) {
  if (!ClientHandlesPrompts()) return;
  CefRefPtr<CefListValue> rects = CefListValue::Create();
  for (const CefRect& b : bounds) {
    CefRefPtr<CefListValue> rect = CefListValue::Create();
    rect->SetInt(0, b.x);
    rect->SetInt(1, b.y);
    rect->SetInt(2, b.width);
    rect->SetInt(3, b.height);
    rects->SetList(rects->GetSize(), rect);
  }
  Emit(OWLMessageKindImeCompositionChanged, Encoder()
                                                .I64(OWLFieldRangeStart, selected.from)
                                                .I64(OWLFieldRangeEnd, selected.to)
                                                .String(OWLFieldRects, WriteJSON(rects)));
}

void BrowserClient::OnTextSelectionChanged(CefRefPtr<CefBrowser>, const CefString& selected_text,
                                           const CefRange& selected_range) {
  if (!ClientHandlesPrompts()) return;
  Emit(OWLMessageKindTextSelectionChanged, Encoder()
                                               .String(OWLFieldText, selected_text.ToString())
                                               .I64(OWLFieldRangeStart, selected_range.from)
                                               .I64(OWLFieldRangeEnd, selected_range.to));
}

// MARK: Drag and drop

void BrowserClient::HandleDragCommand(uint16_t kind, const Decoder& fields) {
  if (!browser_) return;
  CefRefPtr<CefBrowserHost> host = browser_->GetHost();
  const auto ops = static_cast<cef_drag_operations_mask_t>(
      fields.U64(OWLFieldDragOperations).value_or(DRAG_OPERATION_NONE));
  switch (kind) {
    case OWLMessageKindDragEnter: {
      CefRefPtr<CefDragData> data = CefDragData::Create();
      if (!DragDataFromJSON(fields.String(OWLFieldDragData).value_or(""), data)) {
        return Host::Get().ReportError(view_id_, OWLHostErrorMalformedMessage,
                                       "DragEnter needs a DragData JSON object.");
      }
      host->DragTargetDragEnter(data, MouseEventFrom(fields), ops);
      return;
    }
    case OWLMessageKindDragOver: host->DragTargetDragOver(MouseEventFrom(fields), ops); return;
    case OWLMessageKindDragLeave: host->DragTargetDragLeave(); return;
    case OWLMessageKindDragDrop: host->DragTargetDrop(MouseEventFrom(fields)); return;
    default: {
      const CefMouseEvent ev = MouseEventFrom(fields);
      host->DragSourceEndedAt(ev.x, ev.y, ops);
      host->DragSourceSystemDragEnded();
      return;
    }
  }
}

bool BrowserClient::StartDragging(CefRefPtr<CefBrowser>, CefRefPtr<CefDragData> drag_data,
                                  DragOperationsMask allowed_ops, int x, int y) {
  if (!ClientHandlesPrompts() || last_pointer_origin_ == OWLInputOriginAgent) return false;
  CefRefPtr<CefDictionaryValue> obj = CefDictionaryValue::Create();
  if (!drag_data->GetFragmentText().empty()) obj->SetString("text", drag_data->GetFragmentText());
  if (!drag_data->GetFragmentHtml().empty()) obj->SetString("html", drag_data->GetFragmentHtml());
  if (drag_data->IsLink()) {
    obj->SetString("url", drag_data->GetLinkURL());
    obj->SetString("urlTitle", drag_data->GetLinkTitle());
  }
  std::vector<std::string> paths;
  if (!drag_data->GetFileName().empty()) {
    std::string error;
    const std::string path = WriteDraggedFile(drag_data, &error);
    if (path.empty()) {
      Host::Get().ReportError(view_id_, OWLHostErrorMalformedMessage, error);
    } else {
      obj->SetString("fileName", Basename(path));
      paths.push_back(path);
    }
  }
  if (!paths.empty()) obj->SetList("paths", StringList(paths));
  Encoder fields;
  fields.U64(OWLFieldDragOperations, static_cast<uint64_t>(allowed_ops))
      .Double(OWLFieldX, x - screen_x_)
      .Double(OWLFieldY, y - screen_y_)
      .String(OWLFieldDragData, WriteJSON(obj));
  if (drag_data->HasImage()) {
    int pw = 0, ph = 0;
    if (auto png = drag_data->GetImage()->GetAsPNG(static_cast<float>(scale_), true, pw, ph);
        png && png->GetSize() > 0) {
      std::vector<uint8_t> bytes(png->GetSize());
      png->GetData(bytes.data(), bytes.size(), 0);
      fields.Bytes(OWLFieldImage, bytes.data(), bytes.size());
    }
  }
  Emit(OWLMessageKindStartDrag, fields);
  return true;
}

void BrowserClient::UpdateDragCursor(CefRefPtr<CefBrowser>, DragOperation operation) {
  if (ClientHandlesPrompts()) {
    Emit(OWLMessageKindDragCursor,
         Encoder().U64(OWLFieldDragOperations, static_cast<uint64_t>(operation)));
  }
}

// MARK: Editing commands

void BrowserClient::RunEditCommand(const Decoder& fields) {
  const uint64_t cmd = fields.U64(OWLFieldEditCommand).value_or(0);
  if (!owl_edit_command_is_known(cmd)) {
    return Host::Get().ReportError(view_id_, OWLHostErrorMalformedMessage,
                                   "EditCommand needs a known EditCommand.");
  }
  if (!browser_) return;
  CefRefPtr<CefFrame> frame = browser_->GetFocusedFrame();
  if (!frame || !frame->IsValid()) frame = browser_->GetMainFrame();
  if (!frame || !frame->IsValid()) {
    return Host::Get().ReportError(view_id_, OWLHostErrorEditFailed,
                                   "EditCommand " + std::to_string(cmd) + " found no frame to run in.");
  }
  switch (static_cast<OWLEditCommand>(cmd)) {
    case OWLEditCommandUndo: frame->Undo(); return;
    case OWLEditCommandRedo: frame->Redo(); return;
    case OWLEditCommandCut: frame->Cut(); return;
    case OWLEditCommandCopy: frame->Copy(); return;
    case OWLEditCommandPaste: frame->Paste(); return;
    case OWLEditCommandPasteAndMatchStyle: frame->PasteAndMatchStyle(); return;
    case OWLEditCommandDelete: frame->Delete(); return;
    case OWLEditCommandSelectAll: frame->SelectAll(); return;
  }
}

// MARK: Page bridge & <input type=color>

void BrowserClient::RunInternalDevTools(const std::string& method,
                                        CefRefPtr<CefDictionaryValue> params) {
  if (!browser_) return;
  const int message_id = ++next_message_id_;
  pending_devtools_[message_id] = PendingDevTools{0, OWLMessageKindDevToolsResult};
  if (browser_->GetHost()->ExecuteDevToolsMethod(message_id, method, params) == 0) {
    pending_devtools_.erase(message_id);
    Host::Get().ReportError(view_id_, OWLHostErrorDevToolsFailed,
                            "CEF rejected the internal DevTools call " + method + ".");
  }
}

void BrowserClient::AddBridgeScript(const char* binding_name, const char* source) {
  CefRefPtr<CefDictionaryValue> binding = CefDictionaryValue::Create();
  binding->SetString("name", binding_name);
  binding->SetString("executionContextName", kBridgeWorld);
  RunInternalDevTools("Runtime.addBinding", binding);
  CefRefPtr<CefDictionaryValue> script = CefDictionaryValue::Create();
  script->SetString("source", source);
  script->SetString("worldName", kBridgeWorld);
  script->SetBool("runImmediately", true);
  RunInternalDevTools("Page.addScriptToEvaluateOnNewDocument", script);
}

void BrowserClient::InstallPageBridge() {
  RunInternalDevTools("Runtime.enable", nullptr);
  RunInternalDevTools("Page.enable", nullptr);
  AddBridgeScript(kColorBinding, kBridgeSource);
}

void BrowserClient::OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString& method,
                                    const void* params, size_t params_size) {
  const std::string name = method.ToString();
  if (name == "Input.dragIntercepted") {
    if (Host::Get().config().client_minor >= OWL_PROTOCOL_MINOR_AGENT_DRAG) {
      const std::string json = params && params_size <= 4 * 1024 * 1024
                                   ? std::string(static_cast<const char*>(params), params_size)
                                   : "";
      Emit(OWLMessageKindAgentDragIntercepted, Encoder().String(OWLFieldJSON, json));
    }
    return;
  }
  if (name != "Runtime.bindingCalled" && name != "Runtime.executionContextDestroyed" &&
      name != "Runtime.executionContextsCleared") {
    return;
  }
  CefRefPtr<CefDictionaryValue> event =
      params_size == 0 ? CefDictionaryValue::Create()
                       : ParseObject(std::string(static_cast<const char*>(params), params_size));
  if (!event || HandleMediaEvent(name, event)) return;
  if (name != "Runtime.bindingCalled" || event->GetString("name") != kColorBinding) return;
  CefRefPtr<CefDictionaryValue> payload = ParseObject(event->GetString("payload").ToString());
  if (!payload) {
    return Host::Get().ReportError(view_id_, OWLHostErrorMalformedMessage,
                                   "The color bridge sent a malformed payload.");
  }
  const uint64_t prompt_id = NextPromptID();
  color_requests_[prompt_id] = PendingColor{event->GetInt("executionContextId"), payload->GetInt("id")};
  Emit(OWLMessageKindColorChooser,
       Encoder()
           .U64(OWLFieldPromptID, prompt_id)
           .String(OWLFieldColor, payload->GetString("value").ToString()));
}

void BrowserClient::HandleColorReply(const Decoder& fields) {
  auto pending = TakePrompt(color_requests_, OWLMessageKindColorReply, fields);
  if (!pending || !fields.Bool(OWLFieldAccepted).value_or(false)) return;
  const std::string color = fields.String(OWLFieldColor).value_or("");
  static const std::regex kHexColor("^#[0-9a-fA-F]{6}$");
  if (!std::regex_match(color, kHexColor)) {
    return Host::Get().ReportError(view_id_, OWLHostErrorMalformedMessage,
                                   "ColorReply needs a #rrggbb Color.");
  }
  CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
  params->SetString("expression", "globalThis.__owlBridge.setColor(" +
                                      std::to_string(pending->element_id) + ", '" + color + "')");
  params->SetInt("contextId", pending->context_id);
  RunInternalDevTools("Runtime.evaluate", params);
}

}  // namespace owl
