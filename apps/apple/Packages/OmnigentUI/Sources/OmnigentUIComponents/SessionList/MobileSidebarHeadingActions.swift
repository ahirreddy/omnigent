#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Trailing actions for a table heading or the phone's project navigation bar.
  final class MobileSidebarHeadingActions: UIStackView {
    private var controls: [UIButton] = []
    private lazy var overflow = makeButton()
    private var inlineCount = 0
    private var title: String?
    private var buttons: [SidebarHeadingSource.Control] = []
    private var account: String?
    private var environment = NativeViewContext()

    override init(frame: CGRect) {
      super.init(frame: frame)
      overflow.isHidden = true
      addArrangedSubview(overflow)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func clear() {
      title = nil
      buttons = []
      if !isHidden { isHidden = true }
    }

    func show(
      _ buttons: [SidebarHeadingSource.Control], title: String, account: String?,
      environment: NativeViewContext
    ) {
      self.buttons = buttons
      self.title = title
      self.account = account
      self.environment = environment
      semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      if isHidden != buttons.isEmpty { isHidden = buttons.isEmpty }
      while controls.count > buttons.count { controls.removeLast().removeFromSuperview() }
      while controls.count < buttons.count {
        let button = makeButton(index: controls.count)
        insertArrangedSubview(button, at: arrangedSubviews.count - 1)
        controls.append(button)
      }
      for (button, control) in zip(controls, buttons) {
        configure(button, control)
      }
      if controls.count > 1 {
        let label = String(localized: "\(title) actions", locale: environment.locale)
        configure(
          overflow, .init(id: "sidebar-more-\(title)", title: label, symbol: "ellipsis"))
      }
    }

    var idealWidth: CGFloat { CGFloat(buttons.count) * Theme.Control.target }

    @discardableResult
    func fit(in room: CGFloat) -> CGFloat {
      guard !isHidden else { return 0 }
      let capacity = max(1, Int(floor(room / Theme.Control.target)))
      inlineCount = controls.count <= capacity ? controls.count : capacity - 1
      for (index, control) in controls.enumerated() where control.isHidden != (index >= inlineCount)
      {
        control.isHidden = index >= inlineCount
      }
      if overflow.isHidden != (inlineCount == controls.count) {
        overflow.isHidden = inlineCount == controls.count
      }
      return min(idealWidth, CGFloat(capacity) * Theme.Control.target)
    }

    private func makeButton(index: Int? = nil) -> UIButton {
      let button = UIButton(type: .system)
      button.isPointerInteractionEnabled = true
      let width = button.widthAnchor.constraint(equalToConstant: Theme.Control.target)
      width.priority = UILayoutPriority(999)
      width.isActive = true
      button.heightAnchor.constraint(equalToConstant: Theme.Control.target).isActive = true
      if let index {
        button.addAction(
          UIAction { [weak self] _ in
            guard let self, environment.isEnabled, buttons.indices.contains(index) else { return }
            buttons[index].press?()
          }, for: .primaryActionTriggered)
      }
      return button
    }

    private func configure(_ button: UIButton, _ control: SidebarHeadingSource.Control) {
      let menu = button === overflow || control.menu != nil
      let localized = String(
        localized: String.LocalizationValue(control.title), locale: environment.locale)
      if button.accessibilityIdentifier != control.id {
        button.setImage(UIImage(systemName: control.symbol), for: .normal)
      }
      button.accessibilityLabel = localized
      button.accessibilityIdentifier = control.id
      button.accessibilityHint = control.hint
      button.toolTip = localized
      button.isEnabled = environment.isEnabled
      button.showsMenuAsPrimaryAction = menu
      if menu, button.menu == nil {
        button.menu = UIMenu(children: [
          UIDeferredMenuElement.uncached { [weak self, weak button] complete in
            guard let id = button?.accessibilityIdentifier else { return complete([]) }
            complete(self?.menuItems(for: id) ?? [])
          }
        ])
      } else if !menu {
        button.menu = nil
      }
    }

    func menuItems(for id: String) -> [UIMenuElement] {
      guard let title else { return [] }
      let locale = environment.locale
      let valid = { [weak self, account, ids = buttons.map(\.id)] in
        guard let self else { return false }
        return self.account == account && self.title == title && self.environment.isEnabled
          && self.buttons.map(\.id) == ids
      }
      if let control = buttons.first(where: { $0.id == id }) {
        return control.menu?(locale).elements(valid) ?? []
      }
      guard id == "sidebar-more-\(title)" else { return [] }
      return buttons.dropFirst(inlineCount).map { control in
        let title = String(localized: String.LocalizationValue(control.title), locale: locale)
        let image = UIImage(systemName: control.symbol)
        if let menu = control.menu?(locale) {
          return UIMenu(title: title, image: image, children: menu.elements(valid))
        }
        let action = UIAction(title: title, image: image) { [weak self] _ in
          guard valid() else { return }
          self?.buttons.first { $0.id == control.id }?.press?()
        }
        action.accessibilityIdentifier = control.id
        return action
      }
    }
  }

#endif
