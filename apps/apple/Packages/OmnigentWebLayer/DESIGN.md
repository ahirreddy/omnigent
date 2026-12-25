# OmnigentWebLayer (OWL) Design Summary

`OmnigentWebLayer` connects the Developer ID macOS app (`OmnigentMac`) to the out-of-process Chromium web host (`Contents/Helpers/Omnigent Web Host.app`), which embeds Chromium Embedded Framework (CEF) in windowless Alloy mode with five helper processes.

- **Transport**: Length-prefixed binary framing over a Mach port / pipe (`OWLWire`), carrying navigation, input, viewport, popup, JS dialog, download, and DevTools commands/events.
- **Presentation**: The host renders frames into Mach-transferred `IOSurface` buffers presented directly by the app's `CALayer` (`WebSurfaceView`).
- **Isolation**: Crashes or stalls in Chromium stay isolated to the helper process; the app tears down and relaunches the host cleanly. The Mac App Store edition omits CEF and uses WebKit instead.
