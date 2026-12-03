#if os(macOS)
  import AppKit

  class MacActionButton: NSButton {
    override func accessibilityPerformPress() -> Bool {
      isEnabled && !isHiddenOrHasHiddenAncestor && sendAction(action, to: target)
    }
  }
#endif
