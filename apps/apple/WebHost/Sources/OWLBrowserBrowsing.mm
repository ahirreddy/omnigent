// Protocol 1.2 browsing state: favicons, navigation history, audible state, and mute.
#include "OWLBrowserClient.hpp"
#include <functional>
#include "OWLHost.hpp"
#include "OWLJSON.hpp"
#include "include/cef_navigation_entry.h"

namespace owl {
namespace {

constexpr char kMediaBinding[] = "owlMediaState";
constexpr char kMediaSource[] = R"JS((() => {
  if (globalThis.__owlMedia) return;
  const seen = new WeakSet(); let tracked = [], last = null;
  const audible = (el) => !el.paused && !el.ended && !el.muted && el.volume > 0 && el.readyState >= 2;
  const report = () => {
    tracked = tracked.filter((r) => r.deref() !== undefined);
    const els = new Set(document.querySelectorAll('audio, video'));
    for (const r of tracked) els.add(r.deref());
    let now = false;
    for (const el of els) { if (el && audible(el)) { now = true; break; } }
    if (now !== last) { last = now; globalThis.owlMediaState(JSON.stringify({ audible: now })); }
  };
  for (const type of ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied', 'loadeddata']) {
    document.addEventListener(type, (e) => {
      if (e.target instanceof HTMLMediaElement && !seen.has(e.target)) { seen.add(e.target); tracked.push(new WeakRef(e.target)); }
      report();
    }, true);
  }
  globalThis.__owlMedia = { report };
})())JS";

class HistoryVisitor : public CefNavigationEntryVisitor {
 public:
  using Done = std::function<void(const std::string&)>;
  explicit HistoryVisitor(Done done) : done_(std::move(done)) {}
  bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int index, int total) override {
    auto item = CefDictionaryValue::Create();
    item->SetString("url", entry->GetURL()); item->SetString("title", entry->GetTitle());
    entries_->SetDictionary(entries_->GetSize(), item);
    if (current) current_ = index;
    if (index == total - 1) {
      auto history = CefDictionaryValue::Create();
      history->SetInt("index", current_); history->SetList("entries", entries_);
      done_(WriteJSON(history));
    }
    return true;
  }
 private:
  Done done_;
  CefRefPtr<CefListValue> entries_ = CefListValue::Create();
  int current_ = 0;
  IMPLEMENT_REFCOUNTING(HistoryVisitor);
};

}  // namespace

void BrowserClient::InstallMediaBridge() { AddBridgeScript(kMediaBinding, kMediaSource); }

void BrowserClient::SetAudioMuted(bool muted) {
  if (!browser_) return;
  browser_->GetHost()->SetAudioMuted(muted);
  muted_ = muted;
  Emit(OWLMessageKindAudioStateChanged, Encoder().Bool(OWLFieldAudible, audible_).Bool(OWLFieldMuted, muted_));
}

void BrowserClient::EmitAudioState() {
  bool audible = false;
  for (const auto& [id, a] : audible_contexts_) audible = audible || a;
  if (audible == audible_) return;
  audible_ = audible;
  Emit(OWLMessageKindAudioStateChanged, Encoder().Bool(OWLFieldAudible, audible_).Bool(OWLFieldMuted, muted_));
}

bool BrowserClient::HandleMediaEvent(const std::string& method, CefRefPtr<CefDictionaryValue> event) {
  if (!ClientHandlesBrowsing()) return false;
  if (method == "Runtime.executionContextsCleared") { audible_contexts_.clear(); EmitAudioState(); return true; }
  if (method == "Runtime.executionContextDestroyed") { audible_contexts_.erase(event->GetInt("executionContextId")); EmitAudioState(); return true; }
  if (event->GetString("name") != kMediaBinding) return false;
  auto payload = ParseObject(event->GetString("payload").ToString());
  if (!payload) { Error(OWLHostErrorMalformedMessage, "The media bridge sent a malformed payload."); return true; }
  audible_contexts_[event->GetInt("executionContextId")] = payload->GetBool("audible");
  EmitAudioState();
  return true;
}

void BrowserClient::EmitNavigationHistory() {
  if (!browser_ || !ClientHandlesBrowsing()) return;
  CefRefPtr<BrowserClient> self(this);
  browser_->GetHost()->GetNavigationEntries(new HistoryVisitor([self](const std::string& json) {
    if (json == self->last_history_json_) return;
    self->last_history_json_ = json;
    self->Emit(OWLMessageKindNavigationHistory, Encoder().String(OWLFieldJSON, json));
  }), false);
}

void BrowserClient::OnFaviconURLChange(CefRefPtr<CefBrowser>, const std::vector<CefString>& icon_urls) {
  if (!ClientHandlesBrowsing()) return;
  std::vector<std::string> urls;
  for (const CefString& u : icon_urls) urls.push_back(u.ToString());
  Emit(OWLMessageKindFaviconURLChanged, Encoder().String(OWLFieldJSON, WriteJSON(StringList(urls))));
}

}  // namespace owl
