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
      line.addArrangedSubview(disclosure)
      activity.isHidden = true
      line.addArrangedSubview(activity)
      line.addArrangedSubview(UIView())
      line.addArrangedSubview(actions)
      pinToContentView(line, leading: inset, trailing: inset)
      disclosure.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
        .isActive = true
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
      line.applyDirection(environment)
      let font = UIFont.systemFont(
        ofSize: environment.font(.caption1).pointSize,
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

  // MARK: - MobileSidebarHeadingActions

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
      applyDirection(environment)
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
        button.menu = UIMenu.deferred { [weak self, weak button] in
          guard let id = button?.accessibilityIdentifier else { return [] }
          return self?.menuItems(for: id) ?? []
        }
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

  // MARK: - MobileSidebarSectionMenu

  /// Collects menu choices cross-platform and resolves them on demand for UIKit.
  final class SidebarHeadingMenu {
    var title = ""
    private var items: [(@escaping () -> Bool) -> UIMenuElement] = []

    static func sidebarMenu() -> SidebarHeadingMenu { SidebarHeadingMenu() }

    func addSidebarSeparator() {}

    func addSidebarHeader(_ heading: String) { title = heading }

    func sidebarSubmenu(_ title: String, symbol: String? = nil, enabled: Bool = true)
      -> SidebarHeadingMenu
    {
      let submenu = SidebarHeadingMenu()
      items.append { valid in
        UIMenu(
          title: title, image: symbol.flatMap { UIImage(systemName: $0) },
          children: submenu.elements { enabled && valid() })
      }
      return submenu
    }

    func sidebarAction(
      _ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true,
      destructive: Bool = false, perform: @escaping @MainActor () -> Void
    ) {
      items.append { valid in
        var attributes: UIMenuElement.Attributes = destructive ? .destructive : []
        if !enabled { attributes.insert(.disabled) }
        return UIAction(
          title: title, image: symbol.flatMap { UIImage(systemName: $0) },
          attributes: attributes, state: checked ? .on : .off
        ) { _ in
          if enabled && valid() { perform() }
        }
      }
    }

    func elements(_ valid: @escaping () -> Bool) -> [UIMenuElement] {
      let children = items.map { $0(valid) }
      guard !title.isEmpty else { return children }
      return [UIMenu(title: title, options: .displayInline, children: children)]
    }
  }

  // MARK: - MobilePhoneSidebarHeader

  struct MobilePhoneSidebarHeader: NativeControlConfiguration {
    let sidebar: SidebarView
    let page: PhoneSidebarSection
    let back: () -> Void

    typealias Coordinator = Void
    typealias Control = MobilePhoneSidebarHeaderView
    func makeControl(context: Context) -> MobilePhoneSidebarHeaderView { .init() }

    func refresh(_ view: MobilePhoneSidebarHeaderView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobilePhoneSidebarHeaderView, context: Context
    ) -> CGSize? {
      uiView.size(width: proposal.width)
    }
  }

  /// Keeps the brand and server switcher mounted when navigating into phone directory pages.
  final class MobilePhoneSidebarHeaderView: UIView {
    private let home = SidebarHeaderView()
    private let back = TouchPrimaryActionButton(type: .system)
    private let title = NativeLabel("", lines: 1)
    private let actions = MobileSidebarHeadingActions(frame: .zero)
    private let close = TouchPrimaryActionButton(type: .system)
    private var goBack: (() -> Void)?
    private var dismiss: (() -> Void)?
    private let closeSize: CGFloat = 48
    private let homeInset: CGFloat = 28

    override init(frame: CGRect) {
      super.init(frame: frame)
      title.textColor = PhoneSidebarStyle.ink
      title.isHeading = true
      back.setImage(UIImage(systemName: "chevron.backward"), for: .normal)
      back.identify("phone-sidebar-back")
      back.addAction(UIAction { [weak self] _ in self?.goBack?() }, for: .primaryActionTriggered)
      close.setImage(UIImage(systemName: "sidebar.left"), for: .normal)
      close.identify("phone-sidebar-close")
      close.addAction(UIAction { [weak self] _ in self?.dismiss?() }, for: .primaryActionTriggered)
      for button in [back, close] {
        button.tintColor = PhoneSidebarStyle.ink
        button.isPointerInteractionEnabled = true
      }
      actions.tintColor = PhoneSidebarStyle.ink
      for view in [home, back, title, actions, close] as [UIView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ next: MobilePhoneSidebarHeader, environment: NativeViewContext) {
      let sidebar = next.sidebar
      let isHome = next.page == .home
      let rtl = environment.layoutDirection == .rightToLeft
      applyDirection(environment)
      goBack = isHome ? nil : next.back
      dismiss = sidebar.closePhoneSidebar
      home.isHidden = !isHome
      back.isHidden = isHome
      title.isHidden = isHome
      close.isHidden = dismiss == nil
      back.isEnabled = environment.isEnabled
      close.isEnabled = environment.isEnabled
      back.accessibilityLabel = String(localized: "Back", locale: environment.locale)
      close.accessibilityLabel = String(localized: "Close sidebar", locale: environment.locale)
      close.setSurface(
        background: .systemBackground, border: PhoneSidebarStyle.divider.resolved(in: environment),
        borderWidth: 1, cornerRadius: closeSize / 2, continuous: false)
      if isHome {
        home.show(state: sidebar.state, actions: sidebar.actions, in: environment)
      } else {
        title.font = environment.font(.headline)
        title.align(rtl ? .right : .left)
        title.value =
          next.page == .projects
          ? String(localized: "Projects", locale: environment.locale)
          : String(localized: "All sessions", locale: environment.locale)
      }
      if next.page == .projects {
        actions.show(
          sidebar.projectHeadingControls, title: "Projects",
          account: sidebar.state.disclosureAccount, environment: environment)
      } else {
        actions.clear()
      }
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize { size(width: nil) }

    func size(width: CGFloat?) -> CGSize {
      let proposed = width.flatMap { $0.isFinite ? max(0, $0) : nil }
      let button = close.isHidden ? 0 : closeSize
      let content: CGSize
      if home.isHidden {
        content = CGSize(
          width: Theme.Control.target + title.intrinsicContentSize.width + actions.idealWidth,
          height: max(Theme.Control.target, title.intrinsicContentSize.height))
      } else {
        let padding = homeInset + Theme.Spacing.small
        let brand = home.frames(width: proposed.map { max(0, $0 - button - padding) }).size
        content = CGSize(
          width: brand.width + padding, height: brand.height + 2 * Theme.Spacing.small)
      }
      return CGSize(
        width: proposed ?? (content.width + button), height: max(content.height, button))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl = isLayoutRightToLeft
      func place(_ view: UIView, start: CGFloat, width: CGFloat, height: CGFloat) {
        view.place(
          x: rtl ? bounds.width - start - width : start, y: (bounds.height - height) / 2,
          width: width, height: height)
      }
      let end = bounds.width - (close.isHidden ? 0 : closeSize)
      if !close.isHidden { place(close, start: end, width: closeSize, height: closeSize) }
      if home.isHidden {
        let target = Theme.Control.target
        let width = actions.fit(in: end - target - title.intrinsicContentSize.width)
        place(back, start: 0, width: target, height: target)
        place(title, start: target, width: max(0, end - width - target), height: bounds.height)
        if !actions.isHidden { place(actions, start: end - width, width: width, height: target) }
      } else {
        let width = max(0, end - homeInset - Theme.Spacing.small)
        place(home, start: homeInset, width: width, height: home.frames(width: width).size.height)
      }
    }
  }

  // MARK: - MobileSidebarSearchBar

  struct MobileSidebarSearchBar: NativeControlConfiguration {
    let text: String
    let relay: SearchTextRelay

    func makeCoordinator() -> Coordinator { Coordinator(relay) }

    typealias Control = UISearchBar
    func makeControl(context: Context) -> UISearchBar {
      let bar = UISearchBar()
      bar.searchBarStyle = .minimal
      bar.autocapitalizationType = .none
      bar.autocorrectionType = .no
      bar.searchTextField.adjustsFontForContentSizeCategory = true
      bar.searchTextField.identify("sidebar-session-search")
      bar.delegate = context.coordinator
      return bar
    }

    func measure(_ proposal: ControlSizeLimit, control bar: UISearchBar, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      let size = bar.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
      return CGSize(width: width, height: max(Theme.Control.target, size.height))
    }

    func refresh(_ bar: UISearchBar, context: Context) {
      let environment = context.environment
      let field = bar.searchTextField
      let prompt = String(localized: "Search sessions", locale: environment.locale)
      bar.applyDirection(environment)
      let size = environment.dynamicTypeSize.category
      if bar.traitCollection.preferredContentSizeCategory != size {
        bar.traitOverrides.preferredContentSizeCategory = size
      }
      if bar.placeholder != prompt {
        bar.placeholder = prompt
        field.accessibilityLabel = prompt
      }
      if field.isEnabled != environment.isEnabled { field.isEnabled = environment.isEnabled }
      if bar.text != text, field.markedTextRange == nil { bar.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
      private let relay: SearchTextRelay

      init(_ relay: SearchTextRelay) { self.relay = relay }

      func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        if relay.latest.wrappedValue != searchText { relay.latest.wrappedValue = searchText }
      }

      func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
        searchBar.setShowsCancelButton(true, animated: true)
      }

      func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
        searchBar.setShowsCancelButton(false, animated: true)
      }

      func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        let field = searchBar.searchTextField
        if field.markedTextRange != nil {
          field.unmarkText()
        } else {
          field.resignFirstResponder()
        }
      }

      func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchBar.text = ""
        self.searchBar(searchBar, textDidChange: "")
        searchBar.searchTextField.resignFirstResponder()
      }
    }
  }
#endif
