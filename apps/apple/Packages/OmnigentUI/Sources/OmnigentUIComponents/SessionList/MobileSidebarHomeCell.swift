#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension MobileSidebarHomeController {
    class Cell: UITableViewCell {
      private let observation = SidebarCellObservation()
      private var identity: Row?
      private var navigation: SidebarNavigationItem?
      private var lastBadge: String?
      var open: (() -> Bool)?

      func begin(_ row: Row) {
        observation.cancel()
        guard identity != row else { return }
        identity = row
        navigation = nil
        lastBadge = nil
        accessoryView = nil
        accessibilityTraits.remove(.staticText)
        accessibilityValue = nil
        accessibilityHint = nil
      }

      override func prepareForReuse() {
        super.prepareForReuse()
        observation.cancel()
        identity = nil
        open = nil
      }

      override func accessibilityActivate() -> Bool {
        open?() ?? super.accessibilityActivate()
      }
    }
  }

  extension MobileSidebarHomeController.Cell {
    func showPagesFailure(_ failure: String, retry: (@MainActor () -> Void)?) {
      var label = UIListContentConfiguration.cell()
      label.image = UIImage(systemName: "exclamationmark.circle")
      label.imageProperties.tintColor = .secondaryLabel
      label.text = SidebarNavigationItem.pagesFailureText
      label.textProperties.color = .secondaryLabel
      label.textProperties.font = .preferredFont(forTextStyle: .caption1)
      label.textProperties.numberOfLines = 0
      label.directionalLayoutMargins = .init(top: 8, leading: 28, bottom: 8, trailing: 12)
      if contentConfiguration as? UIListContentConfiguration != label {
        contentConfiguration = label
      }
      accessibilityIdentifier = "sidebar-pages-failure"
      accessibilityHint = failure
      accessibilityTraits = retry == nil ? .staticText : .button
      guard retry != nil else {
        accessoryView = nil
        return
      }
      guard accessoryView == nil else { return }
      let action = UIAction(title: String(localized: "Retry")) { [weak self] action in
        guard let self, let button = action.sender as? UIButton, accessoryView === button else {
          return
        }
        _ = open?()
      }
      let button = UIButton(configuration: .plain(), primaryAction: action)
      button.accessibilityIdentifier = "sidebar-pages-retry"
      button.sizeToFit()
      accessoryView = button
    }

    func markSelected(_ selected: Bool, environment: NativeViewContext) {
      var fill = UIBackgroundConfiguration.clear()
      if selected {
        fill.cornerRadius = Theme.Radius.large
        fill.backgroundInsets = NSDirectionalEdgeInsets(
          top: 1, leading: 20, bottom: 1, trailing: 20)
        fill.backgroundColor = UIColor.label.withAlphaComponent(
          environment.colorScheme == .dark ? 0.16 : 0.05)
        if environment.colorSchemeContrast == .increased {
          fill.strokeColor = ThemeColor.border.resolve(in: environment)
          fill.strokeWidth = 1
        }
      }
      if self.backgroundConfiguration != fill { self.backgroundConfiguration = fill }
      if selected {
        self.accessibilityTraits.insert(.selected)
      } else {
        self.accessibilityTraits.remove(.selected)
      }
    }

    func showNavigation(_ model: SidebarNavigationSource, environment: NativeViewContext) {
      let label = model.label
      let isFilter = if case .filter = model.item { true } else { false }
      let reuse = model.liveBadge != nil && navigation == model.item
      let badge = reuse ? lastBadge : model.snapshotBadge
      lastBadge = badge
      navigation = model.item
      nativeLabel(
        title: label.title, symbol: label.symbol, id: label.identifier,
        badge: isFilter ? nil : badge, indent: model.item.indent,
        medium: model.item == .newSession || (isFilter && model.selected))
      accessibilityHint = model.hint
      if isFilter { showCount(badge, in: environment) }
      if let live = model.liveBadge {
        observation.observe(live) { [weak self] badge in
          guard let self else { return }
          guard lastBadge != badge else { return }
          lastBadge = badge
          if isFilter {
            showCount(badge, in: environment)
          } else if var config = contentConfiguration as? UIListContentConfiguration,
            config.secondaryText != badge
          {
            config.secondaryText = badge
            contentConfiguration = config
          }
        }
      }
    }

    private func showCount(_ value: String?, in environment: NativeViewContext) {
      accessibilityValue = value
      guard let value else {
        accessoryView = nil
        return
      }
      let badge = accessoryView as? UILabel ?? UILabel()
      let font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
      badge.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold)
      badge.text = value
      badge.textAlignment = .center
      badge.isAccessibilityElement = false
      let tint = navigation == .filter(.needsResponse) ? Theme.attention : Theme.secondary
      badge.textColor = tint.resolve(in: environment)
      badge.backgroundColor = ThemeColor.hover.resolve(in: environment)
      badge.sizeToFit()
      badge.frame.size.width += 2 * Theme.Spacing.small
      badge.frame.size.height += 2 * Theme.Spacing.tiny
      badge.layer.cornerRadius = badge.bounds.height / 2
      badge.clipsToBounds = true
      if accessoryView !== badge { accessoryView = badge }
      setNeedsLayout()
    }

    func nativeLabel(
      title: String, symbol: String?, id: String, badge: String? = nil,
      indent: CGFloat = 0, medium: Bool = false
    ) {
      var label = UIListContentConfiguration.valueCell()
      label.text = title
      label.secondaryText = badge
      label.image = symbol.flatMap { UIImage(systemName: $0) }
      label.imageProperties.tintColor = PhoneSidebarStyle.ink
      label.imageProperties.reservedLayoutSize = CGSize(width: symbol == nil ? 0 : 24, height: 0)
      label.imageToTextPadding = 16
      label.textProperties.color = PhoneSidebarStyle.ink
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      label.textProperties.font =
        medium ? .systemFont(ofSize: font.pointSize, weight: .medium) : font
      label.directionalLayoutMargins = .init(
        top: 12, leading: 28 + indent, bottom: 12, trailing: 28)
      if self.contentConfiguration as? UIListContentConfiguration != label {
        self.contentConfiguration = label
      }
      self.accessibilityIdentifier = id
      self.accessibilityTraits.insert(.button)
    }
  }

#endif
