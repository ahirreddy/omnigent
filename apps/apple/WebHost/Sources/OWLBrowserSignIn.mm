// Protocol 1.3 sign-in plumbing: external-scheme hand-off to the client.
#include "OWLBrowserClient.hpp"
#include <algorithm>
#include <iterator>
#include "OWLHost.hpp"
#include "include/cef_parser.h"

namespace owl {
namespace {

constexpr size_t kMaxExternalURLLength = 32 * 1024;

bool IsBrowserScheme(const std::string& scheme) {
  static const char* const kBrowser[] = {
      "http", "https", "file", "ftp", "data", "blob", "about", "javascript", "chrome",
      "chrome-error", "chrome-extension", "chrome-untrusted", "devtools", "view-source", "filesystem", "ws", "wss",
  };
  return std::any_of(std::begin(kBrowser), std::end(kBrowser), [&](const char* b) { return scheme == b; });
}

}  // namespace

bool BrowserClient::HandOffExternalNavigation(CefRefPtr<CefFrame> frame, const std::string& url) {
  CefURLParts parts;
  const std::string scheme = CefParseURL(url, parts) ? Lowercase(CefString(&parts.scheme).ToString()) : "";
  if (scheme.empty() || IsBrowserScheme(scheme) || !ClientAtLeast(OWL_PROTOCOL_MINOR_SIGN_IN)) return false;
  if (url.size() > kMaxExternalURLLength) {
    Blocked("Opening an external application", "The " + scheme + ": URL is " + std::to_string(url.size()) + " bytes long.");
    return true;
  }
  Emit(OWLMessageKindExternalProtocol, Encoder().String(OWLFieldURL, url).String(OWLFieldOrigin, frame->GetURL().ToString()));
  return true;
}

}  // namespace owl
