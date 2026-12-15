#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileNewTabMenu: NativeControlConfiguration {
    let entries: () -> [TabMenuEntry]

    typealias Coordinator = Void
    typealias Control = Button
    func makeControl(context: Context) -> Button {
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

    func measure(_ proposal: ControlSizeLimit, control uiView: Button, context: Context) -> CGSize?
    {
      CGSize(width: TabMetrics.touchTarget, height: TabMetrics.touchTarget)
    }

    func refresh(_ button: Button, context: Context) {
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
