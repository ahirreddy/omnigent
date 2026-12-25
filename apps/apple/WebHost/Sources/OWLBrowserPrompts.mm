// Browser UI prompts (JS dialogs, permissions, file choosers, downloads, context menus,
// HTTP auth, certificate errors) projected to 1.1+ clients by PromptID.
#include "OWLBrowserClient.hpp"
#include "OWLHost.hpp"
#include "OWLJSON.hpp"
#include "include/base/cef_callback.h"
#include "include/cef_menu_model.h"
#include "include/cef_ssl_info.h"
#include "include/cef_task.h"
#include "include/wrapper/cef_closure_task.h"

namespace owl {
namespace {
const char* DialogName(cef_jsdialog_type_t t) {
  switch (t) {
    case JSDIALOGTYPE_ALERT: return "alert()";
    case JSDIALOGTYPE_CONFIRM: return "confirm()";
    case JSDIALOGTYPE_PROMPT: return "prompt()";
    case JSDIALOGTYPE_NUM_VALUES: break;
  }
  return "JavaScript dialog";
}
OWLDialogKind DialogKindFor(cef_jsdialog_type_t t) {
  return t == JSDIALOGTYPE_CONFIRM ? OWLDialogKindConfirm : t == JSDIALOGTYPE_PROMPT ? OWLDialogKindPrompt : OWLDialogKindAlert;
}
uint64_t PermissionsFromPrompt(uint32_t req, bool local_network) {
  uint64_t out = 0; uint32_t known = 0;
  auto map = [&](uint32_t cef, OWLPermission owl) { known |= cef; if ((req & cef) != 0) out |= owl; };
  map(CEF_PERMISSION_TYPE_CAMERA_STREAM | CEF_PERMISSION_TYPE_CAMERA_PAN_TILT_ZOOM, OWLPermissionCamera);
  map(CEF_PERMISSION_TYPE_MIC_STREAM, OWLPermissionMicrophone);
  map(CEF_PERMISSION_TYPE_GEOLOCATION, OWLPermissionGeolocation);
  map(CEF_PERMISSION_TYPE_NOTIFICATIONS, OWLPermissionNotifications);
  map(CEF_PERMISSION_TYPE_CLIPBOARD, OWLPermissionClipboard);
  map(CEF_PERMISSION_TYPE_MIDI_SYSEX, OWLPermissionMIDI);
  if (local_network) map(CEF_PERMISSION_TYPE_LOCAL_NETWORK_ACCESS_DEPRECATED | CEF_PERMISSION_TYPE_LOCAL_NETWORK | CEF_PERMISSION_TYPE_LOOPBACK_NETWORK, OWLPermissionLocalNetwork);
  return (req & ~known) != 0 ? (out | OWLPermissionOther) : out;
}
uint64_t PermissionsFromMedia(uint32_t req) {
  uint64_t out = 0;
  if ((req & CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE) != 0) out |= OWLPermissionCamera;
  if ((req & CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE) != 0) out |= OWLPermissionMicrophone;
  if ((req & (CEF_MEDIA_PERMISSION_DESKTOP_AUDIO_CAPTURE | CEF_MEDIA_PERMISSION_DESKTOP_VIDEO_CAPTURE)) != 0) out |= OWLPermissionScreenCapture;
  return out;
}
const char* CertificateErrorName(cef_errorcode_t code) {
  switch (code) {
    case ERR_CERT_COMMON_NAME_INVALID: return "The certificate is not valid for this host name.";
    case ERR_CERT_DATE_INVALID: return "The certificate has expired or is not yet valid.";
    case ERR_CERT_AUTHORITY_INVALID: return "The certificate is not issued by a trusted authority.";
    case ERR_CERT_REVOKED: return "The certificate has been revoked.";
    case ERR_CERT_WEAK_SIGNATURE_ALGORITHM: case ERR_CERT_WEAK_KEY: return "The certificate uses weak cryptography.";
    default: return "The certificate is not valid.";
  }
}
std::string StripMnemonics(const std::string& label) {
  std::string out;
  for (size_t i = 0; i < label.size(); ++i) {
    if (label[i] == '&') { if (i + 1 < label.size() && label[i + 1] == '&') out.push_back(label[++i]); continue; }
    out.push_back(label[i]);
  }
  return out;
}
const char* MenuItemKind(cef_menu_item_type_t t) {
  switch (t) {
    case MENUITEMTYPE_CHECK: return "check";
    case MENUITEMTYPE_RADIO: return "radio";
    case MENUITEMTYPE_SEPARATOR: return "separator";
    case MENUITEMTYPE_SUBMENU: return "submenu";
    default: return "command";
  }
}
CefRefPtr<CefListValue> SerializeMenu(CefRefPtr<CefMenuModel> model, int depth) {
  auto items = CefListValue::Create();
  for (size_t i = 0; i < model->GetCount(); ++i) {
    auto item = CefDictionaryValue::Create();
    const auto type = model->GetTypeAt(i);
    item->SetInt("id", model->GetCommandIdAt(i)); item->SetString("kind", MenuItemKind(type));
    item->SetString("label", StripMnemonics(model->GetLabelAt(i).ToString()));
    item->SetBool("enabled", model->IsEnabledAt(i)); item->SetBool("checked", model->IsCheckedAt(i));
    if (auto sub = model->GetSubMenuAt(i); type == MENUITEMTYPE_SUBMENU && sub && depth < 4) item->SetList("items", SerializeMenu(sub, depth + 1));
    items->SetDictionary(items->GetSize(), item);
  }
  return items;
}
void PruneMenu(CefRefPtr<CefMenuModel> model) {
  model->Remove(MENU_ID_PRINT); model->Remove(MENU_ID_VIEW_SOURCE);
  bool prev_sep = true;
  for (size_t i = 0; i < model->GetCount();) {
    const bool sep = model->GetTypeAt(i) == MENUITEMTYPE_SEPARATOR;
    if (sep && prev_sep) { model->RemoveAt(i); continue; }
    prev_sep = sep; ++i;
  }
  while (model->GetCount() > 0 && model->GetTypeAt(model->GetCount() - 1) == MENUITEMTYPE_SEPARATOR) model->RemoveAt(model->GetCount() - 1);
}
double SecondsSinceEpoch(const CefBaseTime& time) {
  cef_time_t e{};
  return cef_time_from_basetime(time, &e) == 0 ? 0 : CefTime(e).GetDoubleT();
}
}  // namespace

void BrowserClient::PromptCancelled(uint64_t id, const std::string& reason) { Emit(OWLMessageKindPromptCancelled, Encoder().U64(OWLFieldPromptID, id).String(OWLFieldReason, reason)); }
void BrowserClient::UnknownPrompt(uint16_t kind, uint64_t id) {
  Error(OWLHostErrorUnknownPrompt, "Reply " + std::to_string(kind) + " names prompt " + std::to_string(id) + ", which is not pending (answered, cancelled or never sent).");
}

void BrowserClient::CancelPendingPrompts(const std::string& reason) {
  std::vector<uint64_t> cancelled;
  auto drain = [&](auto& map, auto fn) { for (const auto& [id, val] : map) { fn(val); cancelled.push_back(id); } map.clear(); };
  auto noop = [](const auto&) {}; auto cancel_cb = [](const auto& cb) { cb->Cancel(); };
  drain(dialogs_, noop);
  drain(permission_prompts_, [](const auto& cb) { cb->Continue(CEF_PERMISSION_RESULT_DISMISS); });
  drain(media_requests_, [](const PendingMedia& m) { m.callback->Cancel(); });
  drain(file_dialogs_, cancel_cb); drain(context_menus_, cancel_cb); drain(auth_requests_, cancel_cb); drain(certificate_errors_, cancel_cb);
  drain(download_requests_, noop); drain(color_requests_, noop);
  cef_permission_prompts_.clear(); pending_popups_.clear();
  for (uint64_t id : cancelled) PromptCancelled(id, reason);
}

bool BrowserClient::IsBrowserUICommand(uint16_t kind) { return kind >= OWLMessageKindSetPopupPolicy && kind <= OWLMessageKindColorReply; }

void BrowserClient::HandleBrowserUICommand(uint16_t kind, const Decoder& f) {
  switch (kind) {
    case OWLMessageKindSetPopupPolicy: case OWLMessageKindSetNavigationRules: return HandlePolicyCommand(kind, f);
    case OWLMessageKindDialogReply: return HandleDialogReply(f);
    case OWLMessageKindPermissionReply: return HandlePermissionReply(f);
    case OWLMessageKindFileChooserReply: return HandleFileChooserReply(f);
    case OWLMessageKindDownloadReply: return HandleDownloadReply(f);
    case OWLMessageKindDownloadControl: return HandleDownloadControl(f);
    case OWLMessageKindContextMenuReply: return HandleContextMenuReply(f);
    case OWLMessageKindAuthReply: return HandleAuthReply(f);
    case OWLMessageKindCertificateReply: return HandleCertificateReply(f);
    case OWLMessageKindColorReply: return HandleColorReply(f);
    default: break;
  }
  if (kind >= OWLMessageKindImeSetComposition && kind <= OWLMessageKindImeCancelComposition) HandleImeCommand(kind, f);
  else if (kind >= OWLMessageKindDragEnter && kind <= OWLMessageKindDragSourceEnded) HandleDragCommand(kind, f);
  else Error(OWLHostErrorUnknownMessage, "Unknown view message " + std::to_string(kind) + ".");
}

bool BrowserClient::OnJSDialog(CefRefPtr<CefBrowser>, const CefString& origin, JSDialogType type, const CefString& msg,
                               const CefString& def_text, CefRefPtr<CefJSDialogCallback> cb, bool& suppress) {
  if (!ClientHandlesPrompts()) { suppress = true; Blocked(DialogName(type), origin.ToString() + ": " + msg.ToString()); return false; }
  Encoder f;
  f.U64(OWLFieldPromptID, RegisterPrompt(dialogs_, cb)).U64(OWLFieldDialogKind, DialogKindFor(type))
      .String(OWLFieldOrigin, origin.ToString()).String(OWLFieldMessage, msg.ToString());
  if (type == JSDIALOGTYPE_PROMPT) f.String(OWLFieldDefaultText, def_text.ToString());
  Emit(OWLMessageKindJSDialog, f);
  return true;
}

bool BrowserClient::OnBeforeUnloadDialog(CefRefPtr<CefBrowser> b, const CefString& msg, bool is_reload, CefRefPtr<CefJSDialogCallback> cb) {
  if (!ClientHandlesPrompts()) { cb->Continue(true, CefString()); return true; }
  Emit(OWLMessageKindJSDialog, Encoder().U64(OWLFieldPromptID, RegisterPrompt(dialogs_, cb)).U64(OWLFieldDialogKind, OWLDialogKindBeforeUnload)
       .String(OWLFieldOrigin, b->GetMainFrame()->GetURL().ToString()).String(OWLFieldMessage, msg.ToString()).Bool(OWLFieldIsReload, is_reload));
  return true;
}

void BrowserClient::OnResetDialogState(CefRefPtr<CefBrowser>) {
  std::vector<uint64_t> ids;
  for (const auto& [id, cb] : dialogs_) ids.push_back(id);
  dialogs_.clear();
  for (uint64_t id : ids) PromptCancelled(id, "The page navigated or was closed.");
}

void BrowserClient::HandleDialogReply(const Decoder& f) {
  if (auto cb = TakePrompt(dialogs_, OWLMessageKindDialogReply, f)) (*cb)->Continue(f.Bool(OWLFieldAccepted).value_or(false), f.String(OWLFieldText).value_or(""));
}

bool BrowserClient::OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString& origin, uint32_t req, CefRefPtr<CefMediaAccessCallback> cb) {
  if (!ClientHandlesPrompts()) { cb->Cancel(); Blocked("Camera and microphone access", origin.ToString()); return true; }
  Emit(OWLMessageKindPermissionRequest, Encoder().U64(OWLFieldPromptID, RegisterPrompt(media_requests_, PendingMedia{cb, req}))
       .String(OWLFieldOrigin, origin.ToString()).U64(OWLFieldPermissions, PermissionsFromMedia(req)));
  return true;
}

bool BrowserClient::OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t cef_id, const CefString& origin, uint32_t req, CefRefPtr<CefPermissionPromptCallback> cb) {
  if (!ClientHandlesPrompts()) { cb->Continue(CEF_PERMISSION_RESULT_DENY); Blocked("Permission prompt", origin.ToString() + " requested permissions 0x" + std::to_string(req)); return true; }
  const uint64_t id = RegisterPrompt(permission_prompts_, cb);
  cef_permission_prompts_[cef_id] = id;
  Emit(OWLMessageKindPermissionRequest, Encoder().U64(OWLFieldPromptID, id).String(OWLFieldOrigin, origin.ToString())
       .U64(OWLFieldPermissions, PermissionsFromPrompt(req, ClientAtLeast(OWL_PROTOCOL_MINOR_SIGN_IN))));
  return true;
}

void BrowserClient::OnDismissPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t cef_id, cef_permission_request_result_t) {
  auto m = cef_permission_prompts_.find(cef_id);
  if (m == cef_permission_prompts_.end()) return;
  const uint64_t id = m->second; cef_permission_prompts_.erase(m);
  if (permission_prompts_.erase(id) != 0) PromptCancelled(id, "Chromium dismissed the permission request.");
}

void BrowserClient::HandlePermissionReply(const Decoder& f) {
  const uint64_t id = f.U64(OWLFieldPromptID).value_or(0), res = f.U64(OWLFieldPermissionResult).value_or(OWLPermissionResultDeny);
  if (auto it = permission_prompts_.find(id); it != permission_prompts_.end()) {
    auto cb = it->second; permission_prompts_.erase(it);
    std::erase_if(cef_permission_prompts_, [id](const auto& kv) { return kv.second == id; });
    cb->Continue(res == OWLPermissionResultAllow ? CEF_PERMISSION_RESULT_ACCEPT : res == OWLPermissionResultDeny ? CEF_PERMISSION_RESULT_DENY : CEF_PERMISSION_RESULT_DISMISS);
    return;
  }
  if (auto it = media_requests_.find(id); it != media_requests_.end()) {
    PendingMedia p = it->second; media_requests_.erase(it);
    if (res == OWLPermissionResultAllow) p.callback->Continue(p.requested); else p.callback->Cancel();
    return;
  }
  UnknownPrompt(OWLMessageKindPermissionReply, id);
}

bool BrowserClient::OnFileDialog(CefRefPtr<CefBrowser>, FileDialogMode mode, const CefString& title, const CefString& def_path,
                                 const std::vector<CefString>& filters, const std::vector<CefString>& exts_list,
                                 const std::vector<CefString>& descs, CefRefPtr<CefFileDialogCallback> cb) {
  if (!ClientHandlesPrompts()) { cb->Cancel(); Blocked("File chooser", title.ToString()); return true; }
  auto accept = CefListValue::Create();
  for (size_t i = 0; i < filters.size(); ++i) {
    auto entry = CefDictionaryValue::Create(); entry->SetString("filter", filters[i]);
    std::vector<std::string> exts;
    const std::string joined = i < exts_list.size() ? exts_list[i].ToString() : "";
    for (size_t s = 0; s < joined.size();) {
      const size_t e = joined.find(';', s);
      std::string ext = joined.substr(s, e == std::string::npos ? e : e - s);
      if (!ext.empty() && ext[0] == '.') ext.erase(0, 1);
      if (!ext.empty()) exts.push_back(ext);
      if (e == std::string::npos) break;
      s = e + 1;
    }
    entry->SetList("extensions", StringList(exts)); entry->SetString("description", i < descs.size() ? descs[i] : "");
    accept->SetDictionary(i, entry);
  }
  Emit(OWLMessageKindFileChooser, Encoder().U64(OWLFieldPromptID, RegisterPrompt(file_dialogs_, cb))
       .U64(OWLFieldFileChooserMode, static_cast<uint64_t>(mode)).String(OWLFieldTitle, title.ToString())
       .String(OWLFieldDefaultText, def_path.ToString()).String(OWLFieldAcceptTypes, WriteJSON(accept)));
  return true;
}

void BrowserClient::HandleFileChooserReply(const Decoder& f) {
  auto cb = TakePrompt(file_dialogs_, OWLMessageKindFileChooserReply, f);
  if (!cb) return;
  if (!f.Bool(OWLFieldAccepted).value_or(false)) return (*cb)->Cancel();
  std::vector<std::string> paths;
  if (!ParseStringList(f.String(OWLFieldPaths).value_or(""), &paths)) { (*cb)->Cancel(); return Error(OWLHostErrorMalformedMessage, "FileChooserReply Paths must be a JSON array of strings."); }
  (*cb)->Continue(std::vector<CefString>(paths.begin(), paths.end()));
}

void BrowserClient::OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams>, CefRefPtr<CefMenuModel> m) {
  if (!ClientHandlesPrompts()) m->Clear(); else PruneMenu(m);
}

bool BrowserClient::RunContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, CefRefPtr<CefContextMenuParams> p,
                                   CefRefPtr<CefMenuModel> model, CefRefPtr<CefRunContextMenuCallback> cb) {
  if (!ClientHandlesPrompts() || last_pointer_origin_ == OWLInputOriginAgent) {
    cb->Cancel();
    if (last_pointer_origin_ == OWLInputOriginAgent) Blocked("Context menu", "Agent input never opens browser UI.");
    return true;
  }
  auto ctx = CefDictionaryValue::Create();
  ctx->SetInt("x", p->GetXCoord()); ctx->SetInt("y", p->GetYCoord()); ctx->SetString("linkURL", p->GetLinkUrl());
  ctx->SetString("sourceURL", p->GetSourceUrl()); ctx->SetString("pageURL", p->GetPageUrl()); ctx->SetString("frameURL", p->GetFrameUrl());
  ctx->SetString("selectionText", p->GetSelectionText()); ctx->SetBool("isEditable", p->IsEditable());
  ctx->SetInt("mediaType", static_cast<int>(p->GetMediaType())); ctx->SetInt("editFlags", static_cast<int>(p->GetEditStateFlags()));
  Emit(OWLMessageKindContextMenu, Encoder().U64(OWLFieldPromptID, RegisterPrompt(context_menus_, cb))
       .Double(OWLFieldX, p->GetXCoord()).Double(OWLFieldY, p->GetYCoord())
       .String(OWLFieldMenuItems, WriteJSON(SerializeMenu(model, 0))).String(OWLFieldMenuParams, WriteJSON(ctx)));
  return true;
}

void BrowserClient::HandleContextMenuReply(const Decoder& f) {
  if (auto cb = TakePrompt(context_menus_, OWLMessageKindContextMenuReply, f)) {
    if (const int64_t cmd = f.I64(OWLFieldCommandID).value_or(-1); cmd < 0) (*cb)->Cancel(); else (*cb)->Continue(static_cast<int>(cmd), EVENTFLAG_NONE);
  }
}

bool BrowserClient::GetAuthCredentials(CefRefPtr<CefBrowser>, const CefString& origin, bool is_proxy, const CefString& host, int port,
                                       const CefString& realm, const CefString& scheme, CefRefPtr<CefAuthCallback> cb) {
  CefPostTask(TID_UI, base::BindOnce(&BrowserClient::RequestAuth, CefRefPtr<BrowserClient>(this), origin.ToString(), is_proxy, host.ToString(), port, realm.ToString(), scheme.ToString(), cb));
  return true;
}

void BrowserClient::RequestAuth(std::string origin, bool is_proxy, std::string host, int port, std::string realm, std::string scheme, CefRefPtr<CefAuthCallback> cb) {
  if (!ClientHandlesPrompts() || close_requested_) { cb->Cancel(); return Blocked("HTTP authentication", host + ":" + std::to_string(port) + " realm " + realm); }
  Emit(OWLMessageKindAuthRequest, Encoder().U64(OWLFieldPromptID, RegisterPrompt(auth_requests_, cb)).String(OWLFieldOrigin, origin)
       .String(OWLFieldHost, host).U64(OWLFieldPort, static_cast<uint64_t>(port)).String(OWLFieldRealm, realm).String(OWLFieldScheme, scheme).Bool(OWLFieldIsProxy, is_proxy));
}

void BrowserClient::HandleAuthReply(const Decoder& f) {
  if (auto cb = TakePrompt(auth_requests_, OWLMessageKindAuthReply, f)) {
    if (f.Bool(OWLFieldAccepted).value_or(false)) (*cb)->Continue(f.String(OWLFieldUsername).value_or(""), f.String(OWLFieldPassword).value_or("")); else (*cb)->Cancel();
  }
}

bool BrowserClient::OnCertificateError(CefRefPtr<CefBrowser>, cef_errorcode_t err, const CefString& url, CefRefPtr<CefSSLInfo> ssl, CefRefPtr<CefCallback> cb) {
  if (!ClientHandlesPrompts()) return false;
  const bool overridable = cb != nullptr;
  Encoder f;
  f.U64(OWLFieldPromptID, overridable ? RegisterPrompt(certificate_errors_, cb) : 0).String(OWLFieldURL, url.ToString())
      .I64(OWLFieldErrorCode, err).String(OWLFieldMessage, CertificateErrorName(err)).Bool(OWLFieldOverridable, overridable);
  if (auto cert = ssl ? ssl->GetX509Certificate() : nullptr) {
    if (auto s = cert->GetSubject()) f.String(OWLFieldCertSubject, s->GetDisplayName().ToString());
    if (auto i = cert->GetIssuer()) f.String(OWLFieldCertIssuer, i->GetDisplayName().ToString());
    f.Double(OWLFieldCertValidStart, SecondsSinceEpoch(cert->GetValidStart())).Double(OWLFieldCertValidExpiry, SecondsSinceEpoch(cert->GetValidExpiry()));
  }
  Emit(OWLMessageKindCertificateError, f);
  return overridable;
}

void BrowserClient::HandleCertificateReply(const Decoder& f) {
  if (auto cb = TakePrompt(certificate_errors_, OWLMessageKindCertificateReply, f)) { if (f.Bool(OWLFieldAccepted).value_or(false)) (*cb)->Continue(); else (*cb)->Cancel(); }
}

bool BrowserClient::CanDownload(CefRefPtr<CefBrowser>, const CefString& url, const CefString&) {
  if (!ClientHandlesPrompts()) { Emit(OWLMessageKindDownloadBlocked, Encoder().String(OWLFieldURL, url.ToString())); return false; }
  return true;
}

bool BrowserClient::OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item, const CefString& name, CefRefPtr<CefBeforeDownloadCallback> cb) {
  if (!ClientHandlesPrompts()) return false;
  Emit(OWLMessageKindDownloadRequest, Encoder().U64(OWLFieldPromptID, RegisterPrompt(download_requests_, cb)).U64(OWLFieldDownloadID, item->GetId())
       .String(OWLFieldURL, item->GetURL().ToString()).String(OWLFieldSuggestedName, name.ToString()).String(OWLFieldMimeType, item->GetMimeType().ToString()).I64(OWLFieldTotalBytes, item->GetTotalBytes()));
  return true;
}

void BrowserClient::OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item, CefRefPtr<CefDownloadItemCallback> cb) {
  if (!ClientHandlesPrompts()) return;
  const OWLDownloadState state = item->IsComplete() ? OWLDownloadStateComplete : item->IsCanceled() ? OWLDownloadStateCancelled
                                 : item->IsInterrupted() ? OWLDownloadStateInterrupted : item->IsPaused() ? OWLDownloadStatePaused : OWLDownloadStateInProgress;
  const uint32_t id = item->GetId();
  if (state == OWLDownloadStateInProgress || state == OWLDownloadStatePaused) download_controls_[id] = cb; else download_controls_.erase(id);
  Emit(OWLMessageKindDownloadUpdated, Encoder().U64(OWLFieldDownloadID, id).String(OWLFieldURL, item->GetURL().ToString())
       .I64(OWLFieldReceivedBytes, item->GetReceivedBytes()).I64(OWLFieldTotalBytes, item->GetTotalBytes()).U64(OWLFieldDownloadState, state).String(OWLFieldPath, item->GetFullPath().ToString()));
}

void BrowserClient::HandleDownloadReply(const Decoder& f) {
  auto cb = TakePrompt(download_requests_, OWLMessageKindDownloadReply, f);
  auto path = f.String(OWLFieldPath);
  if (cb && f.Bool(OWLFieldAccepted).value_or(false) && path && !path->empty()) (*cb)->Continue(*path, false);
}

void BrowserClient::HandleDownloadControl(const Decoder& f) {
  const uint32_t id = static_cast<uint32_t>(f.U64(OWLFieldDownloadID).value_or(0));
  auto found = download_controls_.find(id);
  if (found == download_controls_.end()) return Error(OWLHostErrorUnknownPrompt, "Download " + std::to_string(id) + " is not in progress.");
  switch (f.U64(OWLFieldDownloadCommand).value_or(0)) {
    case OWLDownloadCommandCancel: found->second->Cancel(); break;
    case OWLDownloadCommandPause: found->second->Pause(); break;
    case OWLDownloadCommandResume: found->second->Resume(); break;
    default: Error(OWLHostErrorMalformedMessage, "DownloadControl needs a valid DownloadCommand."); break;
  }
}

}  // namespace owl
