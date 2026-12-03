#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacNewTabMenu: NSViewRepresentable {
    let entries: () -> [TabMenuEntry]

    func makeNSView(context: Context) -> MacDeferredMenuButton {
      let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
      button.configureTabMenuFace("plus", size: 13, weight: .medium, id: "tab-new")
      return button
    }

    func updateNSView(_ button: MacDeferredMenuButton, context: Context) {
      button.entries = entries
      let locale = context.environment.locale
      let label = String(localized: "New tab", locale: locale)
      button.setAccessibilityLabel(label)
      button.cell?.setAccessibilityLabel(label)
      button.toolTip = String(
        localized: "Open a side chat, terminal or browser in a new tab", locale: locale)
    }
  }
#endif
