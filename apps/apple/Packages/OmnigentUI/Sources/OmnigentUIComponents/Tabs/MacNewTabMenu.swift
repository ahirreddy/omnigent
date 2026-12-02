#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacNewTabMenu: NSViewRepresentable {
    let entries: () -> [TabMenuEntry]

    func makeNSView(context: Context) -> Button { Button(frame: .zero, pullsDown: true) }

    func updateNSView(_ button: Button, context: Context) {
      button.entries = entries
      let locale = context.environment.locale
      let label = String(localized: "New tab", locale: locale)
      button.setAccessibilityLabel(label)
      button.cell?.setAccessibilityLabel(label)
      button.toolTip = String(
        localized: "Open a side chat, terminal or browser in a new tab", locale: locale)
    }

    final class Button: NSPopUpButton, NSMenuDelegate {
      var entries: (() -> [TabMenuEntry])? { didSet { needsItems = true } }
      private var needsItems = true

      override init(frame: NSRect, pullsDown flag: Bool) {
        super.init(frame: frame, pullsDown: flag)
        configureTabMenuFace("plus", size: 13, weight: .medium, id: "tab-new")
        menu?.delegate = self
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      func menuNeedsUpdate(_ menu: NSMenu) {
        guard needsItems, let entries else { return }
        needsItems = false
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        MacTabMenu.append(entries(), to: menu)
      }
    }
  }
#endif
