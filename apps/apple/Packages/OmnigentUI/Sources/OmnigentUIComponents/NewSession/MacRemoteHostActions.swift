#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacRemoteHostActions: NSViewRepresentable {
    let name: String
    let entries: () -> [TabMenuEntry]

    func makeNSView(context: Context) -> MacDeferredMenuButton {
      let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
      button.addItem(withTitle: "")
      return button
    }

    func updateNSView(_ button: MacDeferredMenuButton, context: Context) {
      let locale = context.environment.locale
      let title = String(localized: "Actions", locale: locale)
      if button.item(at: 0)?.title != title {
        button.item(at: 0)?.title = title
        button.synchronizeTitleAndSelectedItem()
      }
      let label = String(localized: "Actions for \(name)", locale: locale)
      button.setAccessibilityLabel(label)
      button.cell?.setAccessibilityLabel(label)
      button.isEnabled = context.environment.isEnabled
      button.entries = entries
    }
  }
#endif
