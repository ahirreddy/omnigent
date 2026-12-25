#include "host/host_app.h"

#include "host/browser_host.h"

namespace rb {

void HostApp::OnBeforeCommandLineProcessing(const CefString& process_type,
                                            CefRefPtr<CefCommandLine> cmd) {
  if (!process_type.empty()) return;
  for (const char* sw : {"disable-gpu", "disable-gpu-compositing", "mute-audio",
                         "disable-chrome-login-prompt", "no-first-run", "no-default-browser-check",
                         "disable-component-update", "disable-smooth-scrolling"}) {
    cmd->AppendSwitch(sw);
  }
  if (!switches_.ozone_platform.empty()) {
    cmd->AppendSwitchWithValue("ozone-platform", switches_.ozone_platform);
  }
#if defined(__APPLE__)
  cmd->AppendSwitch("use-mock-keychain");
  cmd->AppendSwitchWithValue("disable-features", "BackForwardCache,MacAppCodeSignClone");
#else
  cmd->AppendSwitchWithValue("disable-features", "BackForwardCache");
  cmd->AppendSwitchWithValue("password-store", "basic");
#endif
  if (switches_.no_sandbox) cmd->AppendSwitch("no-sandbox");
}

void HostApp::OnContextInitialized() { BrowserHost::Get().OnContextInitialized(); }

CefRefPtr<CefClient> HostApp::GetDefaultClient() {
  return BrowserHost::Get().DefaultClientForNewBrowser();
}

}  // namespace rb
