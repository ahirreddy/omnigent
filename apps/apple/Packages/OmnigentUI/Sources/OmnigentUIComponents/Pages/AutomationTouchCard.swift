#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// The action button is a separate hit target and accessibility element from the row's menu.
  final class AutomationTouchCard: UIView, UIContextMenuInteractionDelegate {
    private let primary = AutomationCardOpenButton(type: .custom)
    private let title = UILabel()
    private let detail = UILabel()
    private lazy var warning: UIImageView = {
      let warning = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill"))
      warning.contentMode = .scaleAspectFit
      warning.tintColor = .systemRed
      warning.isAccessibilityElement = true
      warning.accessibilityLabel = String(localized: "Last run failed")
      return warning
    }()
    private lazy var paused: UILabel = {
      let paused = UILabel()
      paused.text = String(localized: "Paused")
      paused.textColor = .secondaryLabel
      paused.backgroundColor = .quaternarySystemFill
      paused.textAlignment = .center
      paused.layer.masksToBounds = true
      paused.adjustsFontForContentSizeCategory = true
      return paused
    }()
    private lazy var activity = UIActivityIndicatorView(style: .medium)
    private let menuButton = UIButton(type: .system)
    private var row: AutomationRow?
    private var actions = AutomationRowView.Actions()
    private var rtl = false
    private lazy var editTap: UITapGestureRecognizer = {
      let tap = UITapGestureRecognizer(target: self, action: #selector(edit))
      tap.numberOfTapsRequired = 2
      tap.cancelsTouchesInView = false
      return tap
    }()

    override init(frame: CGRect) {
      super.init(frame: frame)
      layer.cornerRadius = AutomationStyle.cardRadius
      layer.cornerCurve = .continuous
      layer.borderWidth = 0.5
      clipsToBounds = true
      primary.addTarget(self, action: #selector(open), for: .primaryActionTriggered)
      primary.activate = { [weak self] in self?.activate() ?? false }
      primary.addGestureRecognizer(editTap)
      primary.isPointerInteractionEnabled = true
      menuButton.isPointerInteractionEnabled = true
      menuButton.showsMenuAsPrimaryAction = true
      menuButton.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
      menuButton.tintColor = .secondaryLabel
      detail.textColor = .secondaryLabel
      for label in [title, detail] {
        label.adjustsFontForContentSizeCategory = true
        label.lineBreakMode = .byTruncatingTail
      }
      title.isAccessibilityElement = false
      for child in [primary, title, detail, menuButton] {
        addSubview(child)
      }
      addInteraction(UIContextMenuInteraction(delegate: self))
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    static func height(for traits: UITraitCollection) -> CGFloat {
      let title = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
      let detail = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
      let lines = ceil(title.lineHeight) + Theme.Spacing.tiny + ceil(detail.lineHeight)
      return max(lines, Theme.Control.target) + 2 * Theme.Spacing.medium
    }

    func show(
      row: AutomationRow, actions: AutomationRowView.Actions, layoutDirection: InterfaceDirection
    ) {
      let previous = self.row
      self.row = row
      self.actions = actions
      rtl = layoutDirection == .rightToLeft
      title.font = .preferredFont(forTextStyle: .headline, compatibleWith: traitCollection)
      detail.font = .preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection)
      title.text = row.name
      detail.text = row.subtitle
      updateIndicators(row, previous: previous)
      primary.accessibilityLabel = row.name
      primary.accessibilityIdentifier = "automation-\(row.id)"
      let editable = !row.isReadOnly && actions.edit != nil
      primary.isEnabled = actions.open != nil || editable
      primary.accessibilityTraits = primary.isEnabled ? .button : .staticText
      editTap.isEnabled = actions.open == nil && editable
      detail.accessibilityIdentifier = "automation-schedule-\(row.id)"
      menuButton.accessibilityLabel = String(localized: "Actions for \(row.name)")
      menuButton.accessibilityIdentifier = "automation-menu-\(row.id)"
      menuButton.isEnabled = !row.isBusy
      menuButton.menu = row.isBusy ? nil : commandMenu()
      var elements: [UIView] = [primary]
      if row.lastRunFailed { elements.append(warning) }
      if row.isPaused { elements.append(paused) }
      accessibilityElements = elements + [detail, menuButton]
      setNeedsLayout()
    }

    private func updateIndicators(_ row: AutomationRow, previous: AutomationRow?) {
      if row.lastRunFailed {
        warning.accessibilityIdentifier = "automation-failed-\(row.id)"
        if warning.superview == nil { addSubview(warning) }
      } else if previous?.lastRunFailed == true {
        warning.removeFromSuperview()
      }
      if row.isPaused {
        paused.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        paused.accessibilityIdentifier = "automation-paused-\(row.id)"
        if paused.superview == nil { addSubview(paused) }
      } else if previous?.isPaused == true {
        paused.removeFromSuperview()
      }
      if row.isBusy {
        activity.startAnimating()
        if activity.superview == nil { addSubview(activity) }
      } else if previous?.isBusy == true {
        activity.stopAnimating()
        activity.removeFromSuperview()
      }
    }

    @objc private func open() { actions.open?() }

    private func activate() -> Bool {
      guard let action = actions.open ?? (row?.isReadOnly == false ? actions.edit : nil) else {
        return false
      }
      action()
      return true
    }

    @objc private func edit() {
      guard actions.open == nil, row?.isReadOnly == false else { return }
      actions.edit?()
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      let over = gesture.state == .began || gesture.state == .changed
      backgroundColor = over ? .quaternarySystemFill : .clear
      menuButton.tintColor = over ? .label : .secondaryLabel
    }

    private func commandMenu() -> UIMenu {
      guard let row else { return UIMenu() }
      let items: [UIMenuElement] = actions.commands(for: row).map { command in
        var attributes: UIMenuElement.Attributes = command.perform == nil ? [.disabled] : []
        if command.destructive { attributes.insert(.destructive) }
        let item = UIAction(
          title: String(localized: String.LocalizationValue(command.title)),
          image: UIImage(systemName: command.symbol),
          identifier: .init("automation-\(command.id)"), attributes: attributes
        ) { _ in command.perform?() }
        item.subtitle = command.reason
        return command.destructive ? UIMenu(options: .displayInline, children: [item]) : item
      }
      return UIMenu(children: items)
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction,
      configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let menu = menuButton.menu, menuButton.isEnabled else { return nil }
      return UIContextMenuConfiguration(actionProvider: { _ in menu })
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
      let pad = Theme.Spacing.medium
      let start = Theme.Spacing.large
      let gap = Theme.Spacing.small
      let target = Theme.Control.target
      let trailing = bounds.width - gap - target
      menuButton.frame = rect(trailing, (bounds.height - target) / 2, target, target)
      primary.frame = rect(0, 0, max(0, trailing), bounds.height)
      var textEnd = trailing - pad
      if row?.isBusy == true {
        let size = activity.intrinsicContentSize
        textEnd -= size.width
        activity.frame = rect(textEnd, (bounds.height - size.height) / 2, size.width, size.height)
        textEnd -= pad
      }
      let width = max(0, textEnd - start)
      let titleHeight = ceil(title.font.lineHeight)
      let detailHeight = ceil(detail.font.lineHeight)
      let badgeHeight = row?.isPaused == true ? ceil(paused.font.lineHeight) + 2 : 0
      let line = max(titleHeight, badgeHeight)
      let top = (bounds.height - line - Theme.Spacing.tiny - detailHeight) / 2
      let symbol = ceil(detail.font.pointSize)
      let badge = badgeHeight > 0 ? min(width, ceil(paused.intrinsicContentSize.width) + 12) : 0
      let marks = (row?.lastRunFailed == true ? gap + symbol : 0) + (badge > 0 ? gap + badge : 0)
      let name = min(max(0, width - marks), ceil(title.intrinsicContentSize.width))
      title.frame = rect(start, top + (line - titleHeight) / 2, name, titleHeight)
      var cursor = start + name
      if row?.lastRunFailed == true {
        cursor += gap
        warning.frame = rect(cursor, top + (line - symbol) / 2, symbol, symbol)
        cursor += symbol
      }
      if badge > 0 {
        paused.frame = rect(cursor + gap, top + (line - badgeHeight) / 2, badge, badgeHeight)
        paused.layer.cornerRadius = badgeHeight / 2
      }
      detail.frame = rect(start, top + line + Theme.Spacing.tiny, width, detailHeight)
      title.textAlignment = rtl ? .right : .left
      detail.textAlignment = rtl ? .right : .left
    }

    private func rect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat)
      -> CGRect
    {
      CGRect(
        x: rtl ? bounds.width - leading - width : leading, y: top, width: width, height: height)
    }
  }
  private final class AutomationCardOpenButton: UIButton {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  }
#endif
