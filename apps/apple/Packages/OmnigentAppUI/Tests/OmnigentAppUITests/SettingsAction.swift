import AppKit
import OmnigentViewTesting

extension OffscreenWindow where Content == NSView {
  /// Address a native settings button by stable identifier or its accessible name.
  func setting(_ name: String) -> NSButton? {
    drawnViews.lazy.compactMap { $0 as? NSButton }.first {
      !$0.isHiddenOrHasHiddenAncestor
        && ($0.accessibilityIdentifier() == name || $0.accessibilityLabel() == name
          || $0.title == name)
    }
  }

  func clickSetting(_ name: String) throws {
    guard let button = setting(name), button.isEnabled else {
      throw OffscreenWindowError.notFound(name)
    }
    button.scrollToVisible(button.bounds)
    settle(0.02)
    try click(button)
  }
}
