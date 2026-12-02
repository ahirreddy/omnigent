#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileNewTabMenu: UIViewRepresentable {
    let entries: () -> [TabMenuEntry]

    func makeUIView(context: Context) -> Button {
      let button = Button(type: .system)
      button.setImage(
        UIImage(
          systemName: "plus",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)),
        for: .normal)
      button.tintColor = .secondaryLabel
      button.accessibilityIdentifier = "tab-new"
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak button] complete in
          complete(button?.menuElements() ?? [])
        }
      ])
      return button
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Button, context: Context) -> CGSize? {
      CGSize(width: TabMetrics.touchTarget, height: TabMetrics.touchTarget)
    }

    func updateUIView(_ button: Button, context: Context) {
      button.entries = entries
      button.isEnabled = context.environment.isEnabled
      button.accessibilityLabel = String(localized: "New tab", locale: context.environment.locale)
    }

    final class Button: UIButton {
      var entries: () -> [TabMenuEntry] = { [] }

      override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        performPrimaryAction()
        return true
      }

      func menuElements() -> [UIMenuElement] { MobileTabMenu.elements(entries()) }
    }
  }
#endif
