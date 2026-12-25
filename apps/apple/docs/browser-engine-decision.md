# Browser Engine Decision Summary

The macOS Developer ID build (`OmnigentMac`) uses Chromium Embedded Framework (CEF) out-of-process via `Omnigent Web Host.app` for full web compatibility, DevTools protocol support, and persistent profile isolation. The Mac App Store build (`OmnigentMacAppStore`) and iOS build use WebKit (`WKWebView`) because stock CEF cannot run inside App Sandbox.

## Prebuilt engine pipeline

`apps/apple/scripts/fetch-cef.sh` fetches and verifies the pinned CEF distribution in `apps/apple/scripts/engine/omnigent-cef.lock`, builds `libcef_dll_wrapper`, and stages the result under `apps/apple/Vendor/cef/out`.
