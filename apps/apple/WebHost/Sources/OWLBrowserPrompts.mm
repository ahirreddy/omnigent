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

const char* DialogName(cef_jsdialog_type_t type) {
  switch (type) {
    case JSDIALOGTYPE_ALERT: return "alert()";
    case JSDIALOGTYPE_CONFIRM: return "confirm()";
    case JSDIALOGTYPE_PROMPT: return "prompt()";
    case JSDIALOGTYPE_NUM_VALUES: break;
  }
  return "JavaScript dialog";
}

OWLDialogKind DialogKindFor(cef_jsdialog_type_t type) {
  return type == JSDIALOGTYPE_CONFIRM  ? OWLDialogKindConfirm
         : type == JSDIALOGTYPE_PROMPT ? OWLDialogKindPrompt
                                       : OWLDialogKindAlert;
}

uint64_t PermissionsFromPrompt(uint32_t requested, bool local_network) {
  uint64_t result = 0;
  uint32_t known = 0;
  auto map = [&](uint32_t cef, OWLPermission owl) {
    known |= cef;
    if ((requested & cef) != 0) result |= owl;
  };
  map(CEF_PERMISSION_TYPE_CAMERA_STREAM | CEF_PERMISSION_TYPE_CAMERA_PAN_TILT_ZOOM,
      OWLPermissionCamera);
  map(CEF_PERMISSION_TYPE_MIC_STREAM, OWLPermissionMicrophone);
  map(CEF_PERMISSION_TYPE_GEOLOCATION, OWLPermissionGeolocation);
  map(CEF_PERMISSION_TYPE_NOTIFICATIONS, OWLPermissionNotifications);
  map(CEF_PERMISSION_TYPE_CLIPBOARD, OWLPermissionClipboard);
  map(CEF_PERMISSION_TYPE_MIDI_SYSEX, OWLPermissionMIDI);
  if (local_network) {
    map(CEF_PERMISSION_TYPE_LOCAL_NETWORK_ACCESS_DEPRECATED | CEF_PERMISSION_TYPE_LOCAL_NETWORK |
            CEF_PERMISSION_TYPE_LOOPBACK_NETWORK,
        OWLPermissionLocalNetwork);
  }
  if ((requested & ~known) != 0) result |= OWLPermissionOther;
  return result;
}

uint64_t PermissionsFromMedia(uint32_t requested) {
  uint64_t result = 0;
  if ((requested & CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE) != 0) result |= OWLPermissionCamera;
  if ((requested & CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE) != 0) {
    result |= OWLPermissionMicrophone;
  }
  if ((requested & (CEF_MEDIA_PERMISSION_DESKTOP_AUDIO_CAPTURE |
                    CEF_MEDIA_PERMISSION_DESKTOP_VIDEO_CAPTURE)) != 0) {
    result |= OWLPermissionScreenCapture;
  }
  return result;
}

const char* CertificateErrorName(cef_errorcode_t code) {
  switch (code) {
    case ERR_CERT_COMMON_NAME_INVALID: return "The certificate is not valid for this host name.";
    case ERR_CERT_DATE_INVALID: return "The certificate has expired or is not yet valid.";
    case ERR_CERT_AUTHORITY_INVALID:
      return "The certificate is not issued by a trusted authority.";
    case ERR_CERT_REVOKED: return "The certificate has been revoked.";
    case ERR_CERT_WEAK_SIGNATURE_ALGORITHM: case ERR_CERT_WEAK_KEY:
      return "The certificate uses weak cryptography.";
    default: return "The certificate is not valid.";
  }
}

std::string StripMnemonics(const std::string& label) {
  std::string result;
  for (size_t i = 0; i < label.size(); ++i) {
    if (label[i] == '&') {
      if (i + 1 < label.size() && label[i + 1] == '&') result.push_back(label[++i]);
      continue;
    }
    result.push_back(label[i]);
  }
  return result;
}

const char* MenuItemKind(cef_menu_item_type_t type) {
  switch (type) {
    case MENUITEMTYPE_CHECK: return "check";
    case MENUITEMTYPE_RADIO: return "radio";
    case MENUITEMTYPE_SEPARATOR: return "separator";
    case MENUITEMTYPE_SUBMENU: return "submenu";
    default: return "command";
  }
}

CefRefPtr<CefListValue> SerializeMenu(CefRefPtr<CefMenuModel> model, int depth) {
  CefRefPtr<CefListValue> items = CefListValue::Create();
  for (size_t i = 0; i < model->GetCount(); ++i) {
    CefRefPtr<CefDictionaryValue> item = CefDictionaryValue::Create();
    const cef_menu_item_type_t type = model->GetTypeAt(i);
    item->SetInt("id", model->GetCommandIdAt(i));
    item->SetString("kind", MenuItemKind(type));
    item->SetString("label", StripMnemonics(model->GetLabelAt(i).ToString()));
    item->SetBool("enabled", model->IsEnabledAt(i));
    item->SetBool("checked", model->IsCheckedAt(i));
    if (CefRefPtr<CefMenuModel> sub = model->GetSubMenuAt(i);
        type == MENUITEMTYPE_SUBMENU && sub && depth < 4) {
      item->SetList("items", SerializeMenu(sub, depth + 1));
    }
    items->SetDictionary(items->GetSize(), item);
  }
  return items;
}

void PruneMenu(CefRefPtr<CefMenuModel> model) {
  model->Remove(MENU_ID_PRINT);
  model->Remove(MENU_ID_VIEW_SOURCE);
  bool prev_sep = true;
  for (size_t i = 0; i < model->GetCount();) {
    const bool sep = model->GetTypeAt(i) == MENUITEMTYPE_SEPARATOR;
    if (sep && prev_sep) {
      model->RemoveAt(i);
      continue;
    }
    prev_sep = sep;
    ++i;
  }
  while (model->GetCount() > 0 &&
         model->GetTypeAt(model->GetCount() - 1) == MENUITEMTYPE_SEPARATOR) {
    model->RemoveAt(model->GetCount() - 1);
  }
}

double SecondsSinceEpoch(const CefBaseTime& time) {
  cef_time_t exploded{};
  return cef_time_from_basetime(time, &exploded) == 0 ? 0 : CefTime(exploded).GetDoubleT();
}

}  // namespace

bool BrowserClient::ClientHandlesPrompts() const {
  return Host::Get().config().client_minor >= OWL_PROTOCOL_MINOR_PROMPTS;
}

void BrowserClient::PromptCancelled(uint64_t prompt_id, const std::string& reason) {
  Emit(OWLMessageKindPromptCancelled,
       Encoder().U64(OWLFieldPromptID, prompt_id).String(OWLFieldReason, reason));
}

void BrowserClient::UnknownPrompt(uint16_t kind, uint64_t prompt_id) {
  Host::Get().ReportError(view_id_, OWLHostErrorUnknownPrompt,
                          "Reply " + std::to_string(kind) + " names prompt " +
                              std::to_string(prompt_id) +
                              ", which is not pending (answered, cancelled or never sent).");
}

void BrowserClient::CancelPendingPrompts(const std::string& reason) {
  std::vector<uint64_t> cancelled;
  auto drain = [&](auto& map, auto fn) {
    for (const auto& [id, val] : map) {
      fn(val);
      cancelled.push_back(id);
    }
    map.clear();
  };
  auto noop = [](const auto&) {};
  auto cancel_cb = [](const auto& cb) { cb->Cancel(); };
  drain(dialogs_, noop);
  drain(permission_prompts_, [](const auto& cb) { cb->Continue(CEF_PERMISSION_RESULT_DISMISS); });
  drain(media_requests_, [](const PendingMedia& m) { m.callback->Cancel(); });
  drain(file_dialogs_, cancel_cb);
  drain(context_menus_, cancel_cb);
  drain(auth_requests_, cancel_cb);
  drain(certificate_errors_, cancel_cb);
  drain(download_requests_, noop);
  drain(color_requests_, noop);
  cef_permission_prompts_.clear();
  pending_popups_.clear();
  for (uint64_t id : cancelled) PromptCancelled(id, reason);
}

bool BrowserClient::IsBrowserUICommand(uint16_t kind) {
  return kind >= OWLMessageKindSetPopupPolicy && kind <= OWLMessageKindColorReply;
}

void BrowserClient::HandleBrowserUICommand(uint16_t kind, const Decoder& fields) {
  switch (kind) {
    case OWLMessageKindSetPopupPolicy: case OWLMessageKindSetNavigationRules:
      return HandlePolicyCommand(kind, fields);
    case OWLMessageKindDialogReply: return HandleDialogReply(fields);
    case OWLMessageKindPermissionReply: return HandlePermissionReply(fields);
    case OWLMessageKindFileChooserReply: return HandleFileChooserReply(fields);
    case OWLMessageKindDownloadReply: return HandleDownloadReply(fields);
    case OWLMessageKindDownloadControl: return HandleDownloadControl(fields);
    case OWLMessageKindContextMenuReply: return HandleContextMenuReply(fields);
    case OWLMessageKindAuthReply: return HandleAuthReply(fields);
    case OWLMessageKindCertificateReply: return HandleCertificateReply(fields);
    case OWLMessageKindColorReply: return HandleColorReply(fields);
    default: break;
  }
  if (kind >= OWLMessageKindImeSetComposition && kind <= OWLMessageKindImeCancelComposition) {
    HandleImeCommand(kind, fields);
  } else if (kind >= OWLMessageKindDragEnter && kind <= OWLMessageKindDragSourceEnded) {
    HandleDragCommand(kind, fields);
  } else {
    Host::Get().ReportError(view_id_, OWLHostErrorUnknownMessage,
                            "Unknown view message " + std::to_string(kind) + ".");
  }
}

// MARK: JavaScript dialogs

bool BrowserClient::OnJSDialog(CefRefPtr<CefBrowser>, const CefString& origin_url,
                               JSDialogType dialog_type, const CefString& message_text,
                               const CefString& default_prompt_text,
                               CefRefPtr<CefJSDialogCallback> callback, bool& suppress_message) {
  if (!ClientHandlesPrompts()) {
    suppress_message = true;
    Blocked(DialogName(dialog_type), origin_url.ToString() + ": " + message_text.ToString());
    return false;
  }
  const uint64_t prompt_id = NextPromptID();
  dialogs_[prompt_id] = callback;
  Encoder fields;
  fields.U64(OWLFieldPromptID, prompt_id)
      .U64(OWLFieldDialogKind, DialogKindFor(dialog_type))
      .String(OWLFieldOrigin, origin_url.ToString())
      .String(OWLFieldMessage, message_text.ToString());
  if (dialog_type == JSDIALOGTYPE_PROMPT) {
    fields.String(OWLFieldDefaultText, default_prompt_text.ToString());
  }
  Emit(OWLMessageKindJSDialog, fields);
  return true;
}

bool BrowserClient::OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser,
                                         const CefString& message_text, bool is_reload,
                                         CefRefPtr<CefJSDialogCallback> callback) {
  if (!ClientHandlesPrompts()) {
    callback->Continue(true, CefString());
    return true;
  }
  const uint64_t prompt_id = NextPromptID();
  dialogs_[prompt_id] = callback;
  Emit(OWLMessageKindJSDialog,
       Encoder()
           .U64(OWLFieldPromptID, prompt_id)
           .U64(OWLFieldDialogKind, OWLDialogKindBeforeUnload)
           .String(OWLFieldOrigin, browser->GetMainFrame()->GetURL().ToString())
           .String(OWLFieldMessage, message_text.ToString())
           .Bool(OWLFieldIsReload, is_reload));
  return true;
}

void BrowserClient::OnResetDialogState(CefRefPtr<CefBrowser>) {
  std::vector<uint64_t> cancelled;
  for (const auto& [id, cb] : dialogs_) cancelled.push_back(id);
  dialogs_.clear();
  for (uint64_t id : cancelled) PromptCancelled(id, "The page navigated or was closed.");
}

void BrowserClient::HandleDialogReply(const Decoder& fields) {
  if (auto cb = TakePrompt(dialogs_, OWLMessageKindDialogReply, fields)) {
    (*cb)->Continue(fields.Bool(OWLFieldAccepted).value_or(false),
                    fields.String(OWLFieldText).value_or(""));
  }
}

// MARK: Permissions

bool BrowserClient::OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                                   const CefString& requesting_origin,
                                                   uint32_t requested_permissions,
                                                   CefRefPtr<CefMediaAccessCallback> callback) {
  if (!ClientHandlesPrompts()) {
    callback->Cancel();
    Blocked("Camera and microphone access", requesting_origin.ToString());
    return true;
  }
  const uint64_t prompt_id = NextPromptID();
  media_requests_[prompt_id] = PendingMedia{callback, requested_permissions};
  Emit(OWLMessageKindPermissionRequest,
       Encoder()
           .U64(OWLFieldPromptID, prompt_id)
           .String(OWLFieldOrigin, requesting_origin.ToString())
           .U64(OWLFieldPermissions, PermissionsFromMedia(requested_permissions)));
  return true;
}

bool BrowserClient::OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t cef_prompt_id,
                                           const CefString& requesting_origin,
                                           uint32_t requested_permissions,
                                           CefRefPtr<CefPermissionPromptCallback> callback) {
  if (!ClientHandlesPrompts()) {
    callback->Continue(CEF_PERMISSION_RESULT_DENY);
    Blocked("Permission prompt", requesting_origin.ToString() + " requested permissions 0x" +
                                     std::to_string(requested_permissions));
    return true;
  }
  const uint64_t prompt_id = NextPromptID();
  permission_prompts_[prompt_id] = callback;
  cef_permission_prompts_[cef_prompt_id] = prompt_id;
  Emit(OWLMessageKindPermissionRequest,
       Encoder()
           .U64(OWLFieldPromptID, prompt_id)
           .String(OWLFieldOrigin, requesting_origin.ToString())
           .U64(OWLFieldPermissions,
                PermissionsFromPrompt(requested_permissions, ClientHandlesSignIn())));
  return true;
}

void BrowserClient::OnDismissPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t cef_prompt_id,
                                              cef_permission_request_result_t) {
  auto mapped = cef_permission_prompts_.find(cef_prompt_id);
  if (mapped == cef_permission_prompts_.end()) return;
  const uint64_t prompt_id = mapped->second;
  cef_permission_prompts_.erase(mapped);
  if (permission_prompts_.erase(prompt_id) != 0) {
    PromptCancelled(prompt_id, "Chromium dismissed the permission request.");
  }
}

void BrowserClient::HandlePermissionReply(const Decoder& fields) {
  const uint64_t prompt_id = fields.U64(OWLFieldPromptID).value_or(0);
  const uint64_t result = fields.U64(OWLFieldPermissionResult).value_or(OWLPermissionResultDeny);
  if (auto prompt = permission_prompts_.find(prompt_id); prompt != permission_prompts_.end()) {
    auto cb = prompt->second;
    permission_prompts_.erase(prompt);
    for (auto it = cef_permission_prompts_.begin(); it != cef_permission_prompts_.end(); ++it) {
      if (it->second == prompt_id) {
        cef_permission_prompts_.erase(it);
        break;
      }
    }
    cb->Continue(result == OWLPermissionResultAllow   ? CEF_PERMISSION_RESULT_ACCEPT
                 : result == OWLPermissionResultDeny  ? CEF_PERMISSION_RESULT_DENY
                                                      : CEF_PERMISSION_RESULT_DISMISS);
    return;
  }
  if (auto media = media_requests_.find(prompt_id); media != media_requests_.end()) {
    PendingMedia pending = media->second;
    media_requests_.erase(media);
    if (result == OWLPermissionResultAllow) pending.callback->Continue(pending.requested);
    else pending.callback->Cancel();
    return;
  }
  UnknownPrompt(OWLMessageKindPermissionReply, prompt_id);
}

// MARK: File chooser & Context menus

bool BrowserClient::OnFileDialog(CefRefPtr<CefBrowser>, FileDialogMode mode,
                                 const CefString& title, const CefString& default_file_path,
                                 const std::vector<CefString>& accept_filters,
                                 const std::vector<CefString>& accept_extensions,
                                 const std::vector<CefString>& accept_descriptions,
                                 CefRefPtr<CefFileDialogCallback> callback) {
  if (!ClientHandlesPrompts()) {
    callback->Cancel();
    Blocked("File chooser", title.ToString());
    return true;
  }
  CefRefPtr<CefListValue> accept = CefListValue::Create();
  for (size_t i = 0; i < accept_filters.size(); ++i) {
    CefRefPtr<CefDictionaryValue> entry = CefDictionaryValue::Create();
    entry->SetString("filter", accept_filters[i]);
    std::vector<std::string> exts;
    const std::string joined = i < accept_extensions.size() ? accept_extensions[i].ToString() : "";
    for (size_t start = 0; start < joined.size();) {
      const size_t end = joined.find(';', start);
      std::string ext = joined.substr(start, end == std::string::npos ? end : end - start);
      if (!ext.empty() && ext[0] == '.') ext.erase(0, 1);
      if (!ext.empty()) exts.push_back(ext);
      if (end == std::string::npos) break;
      start = end + 1;
    }
    entry->SetList("extensions", StringList(exts));
    entry->SetString("description", i < accept_descriptions.size() ? accept_descriptions[i] : "");
    accept->SetDictionary(i, entry);
  }
  const uint64_t prompt_id = NextPromptID();
  file_dialogs_[prompt_id] = callback;
  Emit(OWLMessageKindFileChooser, Encoder()
                                      .U64(OWLFieldPromptID, prompt_id)
                                      .U64(OWLFieldFileChooserMode, static_cast<uint64_t>(mode))
                                      .String(OWLFieldTitle, title.ToString())
                                      .String(OWLFieldDefaultText, default_file_path.ToString())
                                      .String(OWLFieldAcceptTypes, WriteJSON(accept)));
  return true;
}

void BrowserClient::HandleFileChooserReply(const Decoder& fields) {
  auto cb = TakePrompt(file_dialogs_, OWLMessageKindFileChooserReply, fields);
  if (!cb) return;
  std::vector<std::string> paths;
  if (!fields.Bool(OWLFieldAccepted).value_or(false)) return (*cb)->Cancel();
  if (!ParseStringList(fields.String(OWLFieldPaths).value_or(""), &paths)) {
    (*cb)->Cancel();
    return Host::Get().ReportError(view_id_, OWLHostErrorMalformedMessage,
                                   "FileChooserReply Paths must be a JSON array of strings.");
  }
  (*cb)->Continue(std::vector<CefString>(paths.begin(), paths.end()));
}

void BrowserClient::OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                        CefRefPtr<CefContextMenuParams>,
                                        CefRefPtr<CefMenuModel> model) {
  if (!ClientHandlesPrompts()) model->Clear();
  else PruneMenu(model);
}

bool BrowserClient::RunContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                   CefRefPtr<CefContextMenuParams> params,
                                   CefRefPtr<CefMenuModel> model,
                                   CefRefPtr<CefRunContextMenuCallback> callback) {
  if (!ClientHandlesPrompts() || last_pointer_origin_ == OWLInputOriginAgent) {
    callback->Cancel();
    if (last_pointer_origin_ == OWLInputOriginAgent) {
      Blocked("Context menu", "Agent input never opens browser UI.");
    }
    return true;
  }
  CefRefPtr<CefDictionaryValue> ctx = CefDictionaryValue::Create();
  ctx->SetInt("x", params->GetXCoord());
  ctx->SetInt("y", params->GetYCoord());
  ctx->SetString("linkURL", params->GetLinkUrl());
  ctx->SetString("sourceURL", params->GetSourceUrl());
  ctx->SetString("pageURL", params->GetPageUrl());
  ctx->SetString("frameURL", params->GetFrameUrl());
  ctx->SetString("selectionText", params->GetSelectionText());
  ctx->SetBool("isEditable", params->IsEditable());
  ctx->SetInt("mediaType", static_cast<int>(params->GetMediaType()));
  ctx->SetInt("editFlags", static_cast<int>(params->GetEditStateFlags()));
  const uint64_t prompt_id = NextPromptID();
  context_menus_[prompt_id] = callback;
  Emit(OWLMessageKindContextMenu, Encoder()
                                      .U64(OWLFieldPromptID, prompt_id)
                                      .Double(OWLFieldX, params->GetXCoord())
                                      .Double(OWLFieldY, params->GetYCoord())
                                      .String(OWLFieldMenuItems, WriteJSON(SerializeMenu(model, 0)))
                                      .String(OWLFieldMenuParams, WriteJSON(ctx)));
  return true;
}

void BrowserClient::HandleContextMenuReply(const Decoder& fields) {
  auto cb = TakePrompt(context_menus_, OWLMessageKindContextMenuReply, fields);
  if (!cb) return;
  const int64_t cmd = fields.I64(OWLFieldCommandID).value_or(-1);
  if (cmd < 0) (*cb)->Cancel();
  else (*cb)->Continue(static_cast<int>(cmd), EVENTFLAG_NONE);
}

// MARK: HTTP authentication & Certificate errors

bool BrowserClient::GetAuthCredentials(CefRefPtr<CefBrowser>, const CefString& origin_url,
                                       bool is_proxy, const CefString& host, int port,
                                       const CefString& realm, const CefString& scheme,
                                       CefRefPtr<CefAuthCallback> callback) {
  CefPostTask(TID_UI, base::BindOnce(&BrowserClient::RequestAuth, CefRefPtr<BrowserClient>(this),
                                     origin_url.ToString(), is_proxy, host.ToString(), port,
                                     realm.ToString(), scheme.ToString(), callback));
  return true;
}

void BrowserClient::RequestAuth(std::string origin, bool is_proxy, std::string host, int port,
                                std::string realm, std::string scheme,
                                CefRefPtr<CefAuthCallback> callback) {
  if (!ClientHandlesPrompts() || close_requested_) {
    callback->Cancel();
    return Blocked("HTTP authentication", host + ":" + std::to_string(port) + " realm " + realm);
  }
  const uint64_t prompt_id = NextPromptID();
  auth_requests_[prompt_id] = callback;
  Emit(OWLMessageKindAuthRequest, Encoder()
                                      .U64(OWLFieldPromptID, prompt_id)
                                      .String(OWLFieldOrigin, origin)
                                      .String(OWLFieldHost, host)
                                      .U64(OWLFieldPort, static_cast<uint64_t>(port))
                                      .String(OWLFieldRealm, realm)
                                      .String(OWLFieldScheme, scheme)
                                      .Bool(OWLFieldIsProxy, is_proxy));
}

void BrowserClient::HandleAuthReply(const Decoder& fields) {
  auto cb = TakePrompt(auth_requests_, OWLMessageKindAuthReply, fields);
  if (!cb) return;
  if (fields.Bool(OWLFieldAccepted).value_or(false)) {
    (*cb)->Continue(fields.String(OWLFieldUsername).value_or(""),
                    fields.String(OWLFieldPassword).value_or(""));
  } else {
    (*cb)->Cancel();
  }
}

bool BrowserClient::OnCertificateError(CefRefPtr<CefBrowser>, cef_errorcode_t cert_error,
                                       const CefString& request_url, CefRefPtr<CefSSLInfo> ssl_info,
                                       CefRefPtr<CefCallback> callback) {
  if (!ClientHandlesPrompts()) return false;
  const bool overridable = callback != nullptr;
  const uint64_t prompt_id = overridable ? NextPromptID() : 0;
  Encoder fields;
  fields.U64(OWLFieldPromptID, prompt_id)
      .String(OWLFieldURL, request_url.ToString())
      .I64(OWLFieldErrorCode, cert_error)
      .String(OWLFieldMessage, CertificateErrorName(cert_error))
      .Bool(OWLFieldOverridable, overridable);
  if (CefRefPtr<CefX509Certificate> cert = ssl_info ? ssl_info->GetX509Certificate() : nullptr) {
    if (auto subj = cert->GetSubject()) fields.String(OWLFieldCertSubject, subj->GetDisplayName().ToString());
    if (auto iss = cert->GetIssuer()) fields.String(OWLFieldCertIssuer, iss->GetDisplayName().ToString());
    fields.Double(OWLFieldCertValidStart, SecondsSinceEpoch(cert->GetValidStart()))
        .Double(OWLFieldCertValidExpiry, SecondsSinceEpoch(cert->GetValidExpiry()));
  }
  Emit(OWLMessageKindCertificateError, fields);
  if (!overridable) return false;
  certificate_errors_[prompt_id] = callback;
  return true;
}

void BrowserClient::HandleCertificateReply(const Decoder& fields) {
  auto cb = TakePrompt(certificate_errors_, OWLMessageKindCertificateReply, fields);
  if (!cb) return;
  if (fields.Bool(OWLFieldAccepted).value_or(false)) (*cb)->Continue();
  else (*cb)->Cancel();
}

// MARK: Downloads

bool BrowserClient::CanDownload(CefRefPtr<CefBrowser>, const CefString& url, const CefString&) {
  if (!ClientHandlesPrompts()) {
    Emit(OWLMessageKindDownloadBlocked, Encoder().String(OWLFieldURL, url.ToString()));
    return false;
  }
  return true;
}

bool BrowserClient::OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                                     const CefString& suggested_name,
                                     CefRefPtr<CefBeforeDownloadCallback> callback) {
  if (!ClientHandlesPrompts()) return false;
  const uint64_t prompt_id = NextPromptID();
  download_requests_[prompt_id] = callback;
  Emit(OWLMessageKindDownloadRequest, Encoder()
                                          .U64(OWLFieldPromptID, prompt_id)
                                          .U64(OWLFieldDownloadID, item->GetId())
                                          .String(OWLFieldURL, item->GetURL().ToString())
                                          .String(OWLFieldSuggestedName, suggested_name.ToString())
                                          .String(OWLFieldMimeType, item->GetMimeType().ToString())
                                          .I64(OWLFieldTotalBytes, item->GetTotalBytes()));
  return true;
}

void BrowserClient::OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                                      CefRefPtr<CefDownloadItemCallback> callback) {
  if (!ClientHandlesPrompts()) return;
  const OWLDownloadState state = item->IsComplete()      ? OWLDownloadStateComplete
                                 : item->IsCanceled()    ? OWLDownloadStateCancelled
                                 : item->IsInterrupted() ? OWLDownloadStateInterrupted
                                 : item->IsPaused()      ? OWLDownloadStatePaused
                                                         : OWLDownloadStateInProgress;
  const uint32_t id = item->GetId();
  if (state == OWLDownloadStateInProgress || state == OWLDownloadStatePaused) {
    download_controls_[id] = callback;
  } else {
    download_controls_.erase(id);
  }
  Emit(OWLMessageKindDownloadUpdated, Encoder()
                                          .U64(OWLFieldDownloadID, id)
                                          .String(OWLFieldURL, item->GetURL().ToString())
                                          .I64(OWLFieldReceivedBytes, item->GetReceivedBytes())
                                          .I64(OWLFieldTotalBytes, item->GetTotalBytes())
                                          .U64(OWLFieldDownloadState, state)
                                          .String(OWLFieldPath, item->GetFullPath().ToString()));
}

void BrowserClient::HandleDownloadReply(const Decoder& fields) {
  auto cb = TakePrompt(download_requests_, OWLMessageKindDownloadReply, fields);
  if (!cb) return;
  auto path = fields.String(OWLFieldPath);
  if (fields.Bool(OWLFieldAccepted).value_or(false) && path && !path->empty()) {
    (*cb)->Continue(*path, false);
  }
}

void BrowserClient::HandleDownloadControl(const Decoder& fields) {
  const uint32_t id = static_cast<uint32_t>(fields.U64(OWLFieldDownloadID).value_or(0));
  auto found = download_controls_.find(id);
  if (found == download_controls_.end()) {
    return Host::Get().ReportError(view_id_, OWLHostErrorUnknownPrompt,
                                   "Download " + std::to_string(id) + " is not in progress.");
  }
  switch (fields.U64(OWLFieldDownloadCommand).value_or(0)) {
    case OWLDownloadCommandCancel: found->second->Cancel(); break;
    case OWLDownloadCommandPause: found->second->Pause(); break;
    case OWLDownloadCommandResume: found->second->Resume(); break;
    default:
      Host::Get().ReportError(view_id_, OWLHostErrorMalformedMessage,
                              "DownloadControl needs a valid DownloadCommand.");
      break;
  }
}

}  // namespace owl
