#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileSidebarHeadingCell: UITableViewCell {
    private let disclosure = TouchPrimaryActionButton(type: .system)
    private let activity = MobileProjectActivityButton()
    private let line = UIStackView()
    let actions = MobileSidebarHeadingActions(frame: .zero)
    private var source: SidebarHeadingSource?
    private var account: String?
    private var environment = NativeViewContext()
    private let inset = Theme.Spacing.medium

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = false
      selectionStyle = .none
      backgroundColor = .clear
      disclosure.contentHorizontalAlignment = .leading
      disclosure.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      disclosure.isPointerInteractionEnabled = true
      disclosure.addAction(
        UIAction { [weak self] _ in self?.source?.toggle() }, for: .primaryActionTriggered)
      line.alignment = .center
      line.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(line)
      line.addArrangedSubview(disclosure)
      activity.isHidden = true
      line.addArrangedSubview(activity)
      line.addArrangedSubview(UIView())
      line.addArrangedSubview(actions)
      NSLayoutConstraint.activate([
        line.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
        line.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -inset),
        line.topAnchor.constraint(equalTo: contentView.topAnchor),
        line.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        disclosure.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target),
      ])
      contentView.layer.cornerRadius = Theme.Radius.small
      addInteraction(UIDropInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      source = nil
      actions.clear()
      activity.clear()
      target(false)
    }

    func show(
      _ section: SidebarSections.Section, sidebar: SidebarView, environment: NativeViewContext
    ) {
      show(
        sidebar.heading(section, expanded: sidebar.expansion(of: section.title)),
        account: sidebar.state.disclosureAccount, environment: environment)
    }

    func showGrids(sidebar: SidebarView, environment: NativeViewContext) {
      show(
        .init(title: "Grids", expansion: sidebar.expansion(of: "Grids")),
        account: sidebar.state.disclosureAccount, environment: environment)
    }

    func show(_ next: SidebarHeadingSource, account: String?, environment: NativeViewContext) {
      if self.account != account || source?.title != next.title {
        activity.clear()
        target(false)
      }
      let refresh =
        source?.title != next.title || source?.expanded != next.expanded
        || self.environment.layoutDirection != environment.layoutDirection
        || self.environment.dynamicTypeSize != environment.dynamicTypeSize
        || self.environment.legibilityWeight != environment.legibilityWeight
        || self.environment.locale != environment.locale
      self.account = account
      self.environment = environment
      source = next
      if !canDrop { target(false) }
      line.tintColor = Theme.mutedText.resolve(in: environment)
      disclosure.isEnabled = environment.isEnabled
      if refresh { showDisclosure(next) }
      if let marker = next.marker {
        activity.isHidden = false
        activity.show(.init(projectID: next.title, hidden: marker), environment: environment)
      } else if !activity.isHidden {
        activity.isHidden = true
        activity.clear()
      }
      actions.show(next.controls, title: next.title, account: account, environment: environment)
      setNeedsLayout()
    }

    private func showDisclosure(_ next: SidebarHeadingSource) {
      let rtl = environment.layoutDirection == .rightToLeft
      line.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let font = UIFont.systemFont(
        ofSize: caption.pointSize,
        weight: environment.legibilityWeight == .bold ? .semibold : .medium)
      let control = next.disclosure
      var configuration = UIButton.Configuration.plain()
      configuration.contentInsets = .zero
      configuration.imagePadding = Theme.Spacing.extraSmall
      configuration.image = UIImage(
        systemName: control.symbol, withConfiguration: UIImage.SymbolConfiguration(font: font))
      configuration.title = next.title
      configuration.titleLineBreakMode = .byTruncatingTail
      configuration.titleTextAttributesTransformer = .init { attributes in
        var attributes = attributes
        attributes.font = font
        return attributes
      }
      disclosure.configuration = configuration
      disclosure.semanticContentAttribute = line.semanticContentAttribute
      disclosure.accessibilityIdentifier = control.id
      disclosure.accessibilityLabel = next.title
      disclosure.accessibilityTraits = [.button, .header]
      disclosure.accessibilityValue =
        next.expanded
        ? String(localized: "Expanded", locale: environment.locale)
        : String(localized: "Collapsed", locale: environment.locale)
      disclosure.toolTip = control.title
    }

    override func layoutSubviews() {
      let room =
        bounds.width - 2 * inset - disclosure.intrinsicContentSize.width
        - (activity.isHidden ? 0 : activity.intrinsicContentSize.width)
      actions.fit(in: room)
      super.layoutSubviews()
    }
  }

  extension MobileSidebarHeadingCell: UIDropInteractionDelegate {
    private var canDrop: Bool { source?.drop != nil && environment.isEnabled }

    private func target(_ active: Bool) {
      if active {
        contentView.layer.borderColor = ThemeColor.border.resolve(in: environment).cgColor
      }
      contentView.layer.borderWidth = active ? 1.5 : 0
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      canDrop && session.canLoadObjects(ofClass: String.self)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      target(canDrop)
      return UIDropProposal(operation: canDrop ? .copy : .cancel)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { target(false) }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession)
    { target(false) }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      target(false)
      guard canDrop, let title = source?.title else { return }
      _ = session.loadObjects(ofClass: String.self) { [weak self, account] objects in
        guard let self, let payload = objects.first else { return }
        accept(payload, title: title, account: account)
      }
    }

    func accept(_ payload: String, title: String, account: String?) {
      guard canDrop, self.account == account, source?.title == title,
        let item = SidebarDragItem(payload: payload)
      else { return }
      _ = source?.drop?(item)
    }
  }
#endif
