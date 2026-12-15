#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// The tab to place in the next split. Build the full list only when the menu opens.
  struct MobilePanePartnerMenu: NativeControlConfiguration {
    let available: [TabItemState]
    @NativeValue var selection: String?

    typealias Coordinator = Void
    typealias Control = Button
    func makeControl(context: Context) -> Button { Self.makeButton() }

    static func makeButton() -> Button {
      let button = Button(type: .system)
      var configuration = UIButton.Configuration.bordered()
      configuration.image = UIImage(systemName: "chevron.up.chevron.down")
      configuration.preferredSymbolConfigurationForImage = .init(scale: .small)
      configuration.imagePlacement = .trailing
      configuration.imagePadding = Theme.Spacing.small
      configuration.titleLineBreakMode = .byTruncatingTail
      button.configuration = configuration
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.accessibilityIdentifier = "arrange-split-partner"
      button.menu = UIMenu(
        options: .singleSelection,
        children: [
          UIDeferredMenuElement.uncached { [weak button] complete in
            complete(button?.choices() ?? [])
          }
        ])
      return button
    }

    func refresh(_ button: Button, context: Context) {
      button.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control uiView: Button, context: Context) -> CGSize?
    {
      let width = max(0, min(uiView.intrinsicContentSize.width, proposal.width ?? .infinity))
      return CGSize(width: width, height: max(44, uiView.intrinsicContentSize.height))
    }

    class MenuButton: UIButton {
      // Let menu type selection own the keyboard while the menu is onscreen.
      weak var shortcutOwner: UIViewController?
      private var resumesShortcuts = false

      override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
      ) -> UIContextMenuConfiguration? {
        let configuration = super.contextMenuInteraction(
          interaction, configurationForMenuAtLocation: location)
        if configuration != nil, let shortcutOwner, shortcutOwner.isFirstResponder {
          resumesShortcuts = shortcutOwner.resignFirstResponder()
        }
        return configuration
      }

      override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
      ) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        guard resumesShortcuts else { return }
        resumesShortcuts = false
        let restore = { [weak shortcutOwner] in
          if let shortcutOwner, shortcutOwner.viewIfLoaded?.window?.isKeyWindow == true,
            !shortcutOwner.isBeingDismissed, shortcutOwner.parent?.isBeingDismissed != true
          {
            shortcutOwner.becomeFirstResponder()
          }
        }
        let afterDismissal = { DispatchQueue.main.async { restore() } }
        if let animator { animator.addCompletion(afterDismissal) } else { afterDismissal() }
      }

      override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        performPrimaryAction()
        return true
      }
    }

    final class Button: MenuButton {
      private var source: MobilePanePartnerMenu?
      private var newTab = ""

      func show(_ next: MobilePanePartnerMenu, environment: NativeViewContext) {
        source = next
        semanticContentAttribute =
          environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        newTab = String(localized: "New Tab", locale: environment.locale)
        let title =
          next.selection.flatMap { id in next.available.first { $0.id == id }?.displayTitle }
          ?? newTab
        if configuration?.title != title { configuration?.title = title }
        accessibilityLabel = String(localized: "Open in split", locale: environment.locale)
        accessibilityValue = title
        isEnabled = environment.isEnabled
      }

      func choices() -> [UIAction] {
        guard let source else { return [] }
        func choice(_ id: String?, title: String) -> UIAction {
          UIAction(title: title, state: id == source.selection ? .on : .off) { [weak self] _ in
            guard let current = self?.source,
              id == nil || current.available.contains(where: { $0.id == id })
            else { return }
            current.selection = id
          }
        }
        return [choice(nil, title: newTab)]
          + source.available.map { choice($0.id, title: $0.displayTitle) }
      }
    }
  }
#endif
