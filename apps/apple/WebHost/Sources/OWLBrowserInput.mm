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
constexpr char kBridgeWorld[] = "owl-browser-ui", kColorBinding[] = "owlColorChooser";
constexpr char kBridgeSource[] = R"JS((() => {
  if (globalThis.__owlBridge) return;
  const inputs = new Map(); let next = 0;
  globalThis.__owlBridge = { setColor(id, value) {
    const input = inputs.get(id)?.deref(); inputs.delete(id);
    if (!input) return false;
    input.value = value; input.dispatchEvent(new Event('input', { bubbles: true }));
    input.dispatchEvent(new Event('change', { bubbles: true })); return true;
  } };
  document.addEventListener('click', (e) => {
    const t = e.composedPath()[0];
    if (!(t instanceof HTMLInputElement) || t.type !== 'color' || t.disabled) return;
    e.preventDefault(); const id = ++next; inputs.set(id, new WeakRef(t));
    globalThis.owlColorChooser(JSON.stringify({ id, value: t.value }));
  }, true);
})())JS";

CefMouseEvent MouseEventFrom(const Decoder& f) {
  CefMouseEvent ev; ev.x = static_cast<int>(f.Double(OWLFieldX).value_or(0)); ev.y = static_cast<int>(f.Double(OWLFieldY).value_or(0));
  ev.modifiers = static_cast<uint32_t>(f.U64(OWLFieldModifiers).value_or(0)); return ev;
}
CefRange RangeFrom(const Decoder& f, OWLField s, OWLField e) {
  auto lo = f.I64(s), hi = f.I64(e);
  return (!lo || !hi || *lo < 0 || *hi < *lo) ? CefRange::InvalidRange() : CefRange(static_cast<uint32_t>(*lo), static_cast<uint32_t>(*hi));
}
std::string Basename(const std::string& p) { const size_t s = p.find_last_of('/'); return s == std::string::npos ? p : p.substr(s + 1); }

bool DragDataFromJSON(const std::string& json, CefRefPtr<CefDragData> data) {
  auto obj = ParseObject(json);
  if (!obj) return false;
  if (obj->HasKey("text")) data->SetFragmentText(obj->GetString("text"));
  if (obj->HasKey("html")) data->SetFragmentHtml(obj->GetString("html"));
  if (obj->HasKey("url")) data->SetLinkURL(obj->GetString("url"));
  if (obj->HasKey("urlTitle")) data->SetLinkTitle(obj->GetString("urlTitle"));
  if (auto paths = obj->GetList("paths")) for (size_t i = 0; i < paths->GetSize(); ++i) { const std::string p = paths->GetString(i).ToString(); data->AddFile(p, Basename(p)); }
  return true;
}

std::string WriteDraggedFile(CefRefPtr<CefDragData> data, std::string* error) {
  std::string name = Basename(data->GetFileName().ToString());
  if (name.empty() || name == "." || name == "..") name = "dragged-file";
  std::string tmpl = std::string(NSTemporaryDirectory().fileSystemRepresentation) + "/owl-drag-XXXXXX";
  const char* dir = mkdtemp(tmpl.data());
  if (!dir) { *error = "Could not create a directory for the dragged file."; return ""; }
  const std::string path = std::string(dir) + "/" + name;
  auto writer = CefStreamWriter::CreateForFile(path);
  if (!writer || data->GetFileContents(writer) == 0) { *error = "Could not write the dragged file " + name + "."; return ""; }
  writer->Flush();
  return path;
}
}  // namespace

void BrowserClient::HandleImeCommand(uint16_t kind, const Decoder& f) {
  if (!browser_) return;
  auto host = browser_->GetHost();
  switch (kind) {
    case OWLMessageKindImeSetComposition: {
      const CefString text = f.String(OWLFieldText).value_or("");
      if (text.empty()) return host->ImeCancelComposition();
      CefCompositionUnderline u{}; u.size = sizeof(u); u.range = CefRange(0, static_cast<uint32_t>(text.length()));
      u.color = CefColorSetARGB(255, 0, 0, 0); u.background_color = CefColorSetARGB(0, 0, 0, 0); u.style = CEF_CUS_SOLID;
      host->ImeSetComposition(text, {u}, RangeFrom(f, OWLFieldReplaceStart, OWLFieldReplaceEnd), RangeFrom(f, OWLFieldRangeStart, OWLFieldRangeEnd));
      return;
    }
    case OWLMessageKindImeCommitText:
      if (f.Bool(OWLFieldAgentInput).value_or(false)) FocusForAgent(OWLInputOriginAgent);
      host->ImeCommitText(f.String(OWLFieldText).value_or(""), RangeFrom(f, OWLFieldReplaceStart, OWLFieldReplaceEnd), static_cast<int>(f.I64(OWLFieldCursorPosition).value_or(0)));
      return;
    case OWLMessageKindImeFinishComposing: host->ImeFinishComposingText(f.Bool(OWLFieldKeepSelection).value_or(false)); return;
    default: host->ImeCancelComposition(); return;
  }
}

void BrowserClient::OnImeCompositionRangeChanged(CefRefPtr<CefBrowser>, const CefRange& sel, const RectList& bounds) {
  if (!ClientHandlesPrompts()) return;
  auto rects = CefListValue::Create();
  for (const CefRect& b : bounds) {
    auto r = CefListValue::Create(); r->SetInt(0, b.x); r->SetInt(1, b.y); r->SetInt(2, b.width); r->SetInt(3, b.height);
    rects->SetList(rects->GetSize(), r);
  }
  Emit(OWLMessageKindImeCompositionChanged, Encoder().I64(OWLFieldRangeStart, sel.from).I64(OWLFieldRangeEnd, sel.to).String(OWLFieldRects, WriteJSON(rects)));
}

void BrowserClient::OnTextSelectionChanged(CefRefPtr<CefBrowser>, const CefString& text, const CefRange& range) {
  if (ClientHandlesPrompts()) Emit(OWLMessageKindTextSelectionChanged, Encoder().String(OWLFieldText, text.ToString()).I64(OWLFieldRangeStart, range.from).I64(OWLFieldRangeEnd, range.to));
}

void BrowserClient::HandleDragCommand(uint16_t kind, const Decoder& f) {
  if (!browser_) return;
  auto host = browser_->GetHost();
  const auto ops = static_cast<cef_drag_operations_mask_t>(f.U64(OWLFieldDragOperations).value_or(DRAG_OPERATION_NONE));
  switch (kind) {
    case OWLMessageKindDragEnter: {
      auto data = CefDragData::Create();
      if (!DragDataFromJSON(f.String(OWLFieldDragData).value_or(""), data)) return Error(OWLHostErrorMalformedMessage, "DragEnter needs a DragData JSON object.");
      host->DragTargetDragEnter(data, MouseEventFrom(f), ops); return;
    }
    case OWLMessageKindDragOver: host->DragTargetDragOver(MouseEventFrom(f), ops); return;
    case OWLMessageKindDragLeave: host->DragTargetDragLeave(); return;
    case OWLMessageKindDragDrop: host->DragTargetDrop(MouseEventFrom(f)); return;
    default: { const CefMouseEvent ev = MouseEventFrom(f); host->DragSourceEndedAt(ev.x, ev.y, ops); host->DragSourceSystemDragEnded(); return; }
  }
}

bool BrowserClient::StartDragging(CefRefPtr<CefBrowser>, CefRefPtr<CefDragData> data, DragOperationsMask ops, int x, int y) {
  if (!ClientHandlesPrompts() || last_pointer_origin_ == OWLInputOriginAgent) return false;
  auto obj = CefDictionaryValue::Create();
  if (!data->GetFragmentText().empty()) obj->SetString("text", data->GetFragmentText());
  if (!data->GetFragmentHtml().empty()) obj->SetString("html", data->GetFragmentHtml());
  if (data->IsLink()) { obj->SetString("url", data->GetLinkURL()); obj->SetString("urlTitle", data->GetLinkTitle()); }
  std::vector<std::string> paths;
  if (!data->GetFileName().empty()) {
    std::string err;
    if (const std::string p = WriteDraggedFile(data, &err); p.empty()) Error(OWLHostErrorMalformedMessage, err);
    else { obj->SetString("fileName", Basename(p)); paths.push_back(p); }
  }
  if (!paths.empty()) obj->SetList("paths", StringList(paths));
  Encoder f;
  f.U64(OWLFieldDragOperations, static_cast<uint64_t>(ops)).Double(OWLFieldX, x - screen_x_).Double(OWLFieldY, y - screen_y_).String(OWLFieldDragData, WriteJSON(obj));
  if (data->HasImage()) {
    int pw = 0, ph = 0;
    if (auto bytes = BinaryBytes(data->GetImage()->GetAsPNG(static_cast<float>(scale_), true, pw, ph)); !bytes.empty()) f.Bytes(OWLFieldImage, bytes.data(), bytes.size());
  }
  Emit(OWLMessageKindStartDrag, f);
  return true;
}

void BrowserClient::UpdateDragCursor(CefRefPtr<CefBrowser>, DragOperation op) {
  if (ClientHandlesPrompts()) Emit(OWLMessageKindDragCursor, Encoder().U64(OWLFieldDragOperations, static_cast<uint64_t>(op)));
}

void BrowserClient::RunEditCommand(const Decoder& f) {
  const uint64_t cmd = f.U64(OWLFieldEditCommand).value_or(0);
  if (!owl_edit_command_is_known(cmd)) return Error(OWLHostErrorMalformedMessage, "EditCommand needs a known EditCommand.");
  if (!browser_) return;
  auto frame = browser_->GetFocusedFrame();
  if (!frame || !frame->IsValid()) frame = browser_->GetMainFrame();
  if (!frame || !frame->IsValid()) return Error(OWLHostErrorEditFailed, "EditCommand " + std::to_string(cmd) + " found no frame to run in.");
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

void BrowserClient::RunInternalDevTools(const std::string& method, CefRefPtr<CefDictionaryValue> params) {
  if (!browser_) return;
  const int id = ++next_message_id_; pending_devtools_[id] = PendingDevTools{0, OWLMessageKindDevToolsResult};
  if (browser_->GetHost()->ExecuteDevToolsMethod(id, method, params) == 0) {
    pending_devtools_.erase(id); Error(OWLHostErrorDevToolsFailed, "CEF rejected the internal DevTools call " + method + ".");
  }
}

void BrowserClient::AddBridgeScript(const char* binding_name, const char* source) {
  auto b = CefDictionaryValue::Create(); b->SetString("name", binding_name); b->SetString("executionContextName", kBridgeWorld);
  RunInternalDevTools("Runtime.addBinding", b);
  auto s = CefDictionaryValue::Create(); s->SetString("source", source); s->SetString("worldName", kBridgeWorld); s->SetBool("runImmediately", true);
  RunInternalDevTools("Page.addScriptToEvaluateOnNewDocument", s);
}

void BrowserClient::InstallPageBridge() { RunInternalDevTools("Runtime.enable", nullptr); RunInternalDevTools("Page.enable", nullptr); AddBridgeScript(kColorBinding, kBridgeSource); }

void BrowserClient::OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString& method, const void* params, size_t size) {
  const std::string name = method.ToString();
  if (name == "Input.dragIntercepted") {
    if (ClientAtLeast(OWL_PROTOCOL_MINOR_AGENT_DRAG)) {
      Emit(OWLMessageKindAgentDragIntercepted, Encoder().String(OWLFieldJSON, params && size <= 4 * 1024 * 1024 ? std::string(static_cast<const char*>(params), size) : ""));
    }
    return;
  }
  if (name != "Runtime.bindingCalled" && name != "Runtime.executionContextDestroyed" && name != "Runtime.executionContextsCleared") return;
  auto event = size == 0 ? CefDictionaryValue::Create() : ParseObject(std::string(static_cast<const char*>(params), size));
  if (!event || HandleMediaEvent(name, event)) return;
  if (name != "Runtime.bindingCalled" || event->GetString("name") != kColorBinding) return;
  auto payload = ParseObject(event->GetString("payload").ToString());
  if (!payload) return Error(OWLHostErrorMalformedMessage, "The color bridge sent a malformed payload.");
  Emit(OWLMessageKindColorChooser, Encoder().U64(OWLFieldPromptID, RegisterPrompt(color_requests_, PendingColor{event->GetInt("executionContextId"), payload->GetInt("id")}))
       .String(OWLFieldColor, payload->GetString("value").ToString()));
}

void BrowserClient::HandleColorReply(const Decoder& f) {
  auto pending = TakePrompt(color_requests_, OWLMessageKindColorReply, f);
  if (!pending || !f.Bool(OWLFieldAccepted).value_or(false)) return;
  const std::string color = f.String(OWLFieldColor).value_or("");
  static const std::regex kHexColor("^#[0-9a-fA-F]{6}$");
  if (!std::regex_match(color, kHexColor)) return Error(OWLHostErrorMalformedMessage, "ColorReply needs a #rrggbb Color.");
  auto p = CefDictionaryValue::Create();
  p->SetString("expression", "globalThis.__owlBridge.setColor(" + std::to_string(pending->element_id) + ", '" + color + "')");
  p->SetInt("contextId", pending->context_id);
  RunInternalDevTools("Runtime.evaluate", p);
}
}  // namespace owl
