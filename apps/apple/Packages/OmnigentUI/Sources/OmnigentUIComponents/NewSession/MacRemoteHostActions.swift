#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacRemoteHostActions: NativeControlConfiguration {
    let name: String
    let entries: () -> [TabMenuEntry]

    typealias Coordinator = Void
    typealias Control = MacDeferredMenuButton
    func makeControl(context: Context) -> MacDeferredMenuButton {
      let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
      button.addItem(withTitle: "")
      return button
    }

    func refresh(_ button: MacDeferredMenuButton, context: Context) {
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
