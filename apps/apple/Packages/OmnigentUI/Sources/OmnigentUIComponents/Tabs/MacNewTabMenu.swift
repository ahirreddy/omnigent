#if os(macOS)
  import AppKit
  import SwiftUI

  enum MacNewTabMenu {
    static func makeButton() -> MacDeferredMenuButton {
      let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
      button.configureTabMenuFace("plus", size: 13, weight: .medium, id: "tab-new")
      return button
    }

    static func update(
      _ button: MacDeferredMenuButton, entries: @escaping () -> [TabMenuEntry], locale: Locale
    ) {
      button.entries = entries
      let label = String(localized: "New tab", locale: locale)
      button.setAccessibilityLabel(label)
      button.cell?.setAccessibilityLabel(label)
      button.toolTip = String(
        localized: "Open a side chat, terminal or browser in a new tab", locale: locale)
    }
  }
#endif
