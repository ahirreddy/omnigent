# OmnigentTerminalUI Design Summary

`OmnigentTerminalUI` embeds `libghostty` (`GhosttyKit.xcframework`) to render interactive terminal sessions using Metal on macOS and iOS.

## Which libghostty

`apps/apple/scripts/fetch-ghostty.sh` builds a pinned upstream Ghostty commit with local patches under `apps/apple/scripts/ghostty-patches/` (IOSurface presentation safety, main-thread display-link lifecycle, and terminal palette fixes). The terminal surface forwards keyboard, mouse, paste, and smooth-scroll events directly to the Ghostty surface and streams PTY bytes over `TerminalConnection`.
