#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension NativeApprovalMenu: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileApprovalMenuButton
    func makeControl(context: Context) -> MobileApprovalMenuButton {
      let button = MobileApprovalMenuButton(type: .system)
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.accessibilityIdentifier = "composer-approval-mode"
      button.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak button] complete in complete(button?.choices() ?? [])
        }
      ])
      return button
    }

    func refresh(_ button: MobileApprovalMenuButton, context: Context) {
      button.source = self
      button.locale = context.environment.locale
      let enabled = context.environment.isEnabled && select != nil
      if button.isEnabled != enabled { button.isEnabled = enabled }
      button.show(Face(self, environment: context.environment))
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileApprovalMenuButton, context: Context
    ) -> CGSize? {
      uiView.face?.size(uiView.intrinsicContentSize, proposal: proposal)
    }

    static func releaseControl(_ uiView: MobileApprovalMenuButton, coordinator: ()) {
      uiView.source = nil
    }
  }

  final class MobileApprovalMenuButton: UIButton {
    var source: NativeApprovalMenu?
    var locale = Locale.current
    private(set) var face: NativeApprovalMenu.Face?

    func show(_ next: NativeApprovalMenu.Face) {
      guard next != face else { return }
      face = next
      var config = UIButton.Configuration.plain()
      config.contentInsets = .zero
      config.title = next.title
      config.titleLineBreakMode = .byTruncatingTail
      config.titleTextAttributesTransformer = .init { attributes in
        var attributes = attributes
        attributes.font = next.font
        return attributes
      }
      config.image = next.symbol.flatMap {
        UIImage(systemName: $0)?.withTintColor(next.symbolColor, renderingMode: .alwaysOriginal)
      }
      config.imagePadding = Theme.Spacing.extraSmall
      config.preferredSymbolConfigurationForImage = .init(
        pointSize: next.font.pointSize, weight: .regular)
      config.baseForegroundColor = next.text
      config.indicator = next.touch ? .popup : .none
      config.indicatorColorTransformer = .init { _ in .secondaryLabel }
      configuration = config
      accessibilityLabel = next.label
      accessibilityValue = next.value
      accessibilityHint = next.help
      toolTip = next.help
    }

    func choices() -> [UIMenuElement] {
      guard isEnabled, let source else { return [] }
      let actions = source.options.map { option in
        let action = UIAction(
          title: option.label,
          image: source.style.isStatusLine ? nil : UIImage(systemName: option.risk.systemImage),
          attributes: source.canSelect(option) ? [] : .disabled,
          state: option.id == source.modes.selectedID ? .on : .off
        ) { [weak self] _ in
          guard let self, isEnabled else { return }
          self.source?.choose(option.id)
        }
        if !source.style.isStatusLine { action.subtitle = option.detail }
        action.accessibilityIdentifier = "composer-approval-mode-\(option.id)"
        return action
      }
      if source.style.isStatusLine { return actions }
      return [
        UIMenu(title: source.modes.title, options: .displayInline, children: actions),
        UIAction(title: source.note(locale), attributes: .disabled) { _ in },
      ]
    }

    override func accessibilityActivate() -> Bool {
      guard isEnabled else { return false }
      performPrimaryAction()
      return true
    }
  }
#endif
