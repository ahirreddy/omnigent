#if os(iOS)
  import OmnigentAuthUI
  import OmnigentPlatform
  import UIKit

  struct MobileSidebarHeader: NativeControlConfiguration {
    let state: SidebarViewState
    let actions: SidebarActions
    let brand: String
    let openSearch: (() -> Void)?

    typealias Coordinator = Void
    typealias Control = MobileSidebarHeaderView
    func makeControl(context: Context) -> MobileSidebarHeaderView { MobileSidebarHeaderView() }

    func refresh(_ view: MobileSidebarHeaderView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileSidebarHeaderView, context: Context
    ) -> CGSize? {
      uiView.frames(width: proposal.width).size
    }
  }

  final class MobileSidebarHeaderView: UIView {
    private let brand = UIButton(type: .custom)
    private let server = MobileSidebarServerMenu.makeButton()
    private let search = TouchPrimaryActionButton(type: .system)
    private var newSession: (() -> Void)?
    private var openSearch: (() -> Void)?
    private var brandSize = CGSize.zero
    private var serverSize: CGSize?
    private var presentation: Presentation?
    private var textTraits = UITraitCollection()

    private struct Presentation: Equatable {
      let name: String
      let interactive: Bool
      let showsSearch: Bool
      let enabled: Bool
      let rightToLeft: Bool
      let locale: Locale
      let size: InterfaceTextSize
      let bold: Bool
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      brand.setTitleColor(.label, for: .normal)
      brand.titleLabel?.lineBreakMode = .byTruncatingTail
      brand.addAction(
        UIAction { [weak self] _ in self?.newSession?() }, for: .primaryActionTriggered)
      search.accessibilityIdentifier = "sidebar-search"
      search.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
      search.tintColor = .secondaryLabel
      search.addAction(
        UIAction { [weak self] _ in self?.openSearch?() }, for: .primaryActionTriggered)
      for button in [brand, server, search] {
        button.isPointerInteractionEnabled = true
        addSubview(button)
      }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ header: MobileSidebarHeader, environment: NativeViewContext) {
      newSession = header.actions.sessions.newSession
      openSearch = header.openSearch
      let next = Presentation(
        name: header.brand, interactive: newSession != nil, showsSearch: openSearch != nil,
        enabled: environment.isEnabled, rightToLeft: environment.layoutDirection == .rightToLeft,
        locale: environment.locale, size: environment.dynamicTypeSize,
        bold: environment.legibilityWeight == .bold)
      if next.size != presentation?.size || next.bold != presentation?.bold {
        textTraits = UITraitCollection {
          $0.preferredContentSizeCategory = next.size.category
          $0.legibilityWeight = next.bold ? .bold : .regular
        }
      }
      let previousSize = serverSize
      let menu = MobileSidebarServerMenu(state: header.state, actions: header.actions)
      menu.update(server, environment: environment, traits: textTraits)
      server.isHidden = header.state.servers.isEmpty && header.actions.addServer == nil
      serverSize = server.isHidden ? nil : server.intrinsicContentSize
      guard previousSize != serverSize || next != presentation else { return }
      if next != presentation {
        presentation = next
        updateButtons(next)
      }
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    private func updateButtons(_ next: Presentation) {
      semanticContentAttribute = next.rightToLeft ? .forceRightToLeft : .forceLeftToRight
      brand.titleLabel?.font = .preferredFont(forTextStyle: .headline, compatibleWith: textTraits)
      brand.setTitle(next.name, for: .normal)
      brandSize = brand.titleLabel?.intrinsicContentSize ?? .zero
      brand.isEnabled = next.enabled
      brand.isUserInteractionEnabled = next.interactive
      brand.accessibilityTraits = next.interactive ? .button : .header
      brand.accessibilityIdentifier = next.interactive ? "sidebar-brand" : nil
      brand.accessibilityLabel =
        next.interactive
        ? String(localized: "\(next.name), new session", locale: next.locale) : next.name
      brand.toolTip = next.interactive ? String(localized: "New session", locale: next.locale) : nil
      search.isHidden = !next.showsSearch
      search.isEnabled = next.enabled
      search.accessibilityLabel = String(localized: "Search", locale: next.locale)
      search.toolTip = String(localized: "Search (\u{2318}K)", locale: next.locale)
    }

    func frames(width: CGFloat?) -> SidebarHeaderFrames {
      SidebarHeaderFrames(
        width: width, brand: brandSize, server: serverSize,
        tools: search.isHidden ? .zero : CGSize(width: 28, height: 28),
        spacing: Theme.Spacing.small, rightToLeft: presentation?.rightToLeft == true)
    }

    override var intrinsicContentSize: CGSize { frames(width: nil).size }

    override func layoutSubviews() {
      super.layoutSubviews()
      let layout = frames(width: bounds.width)
      brand.frame = layout.brand
      if let frame = layout.server { server.frame = frame }
      search.frame = layout.tools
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

  /// The brand and server switcher stay mounted when navigating into the phone's directory pages.
  final class MobilePhoneSidebarHeaderView: UIView {
    private let home = MobileSidebarHeaderView()
    private let back = TouchPrimaryActionButton(type: .system)
    private let title = UILabel()
    private let actions = MobileSidebarHeadingActions(frame: .zero)
    private let close = TouchPrimaryActionButton(type: .system)
    private var goBack: (() -> Void)?
    private var dismiss: (() -> Void)?
    private let closeSize: CGFloat = 48
    private let homeInset: CGFloat = 28

    override init(frame: CGRect) {
      super.init(frame: frame)
      title.lineBreakMode = .byTruncatingTail
      title.textColor = PhoneSidebarStyle.ink
      title.accessibilityTraits.insert(.header)
      back.setImage(UIImage(systemName: "chevron.backward"), for: .normal)
      back.accessibilityIdentifier = "phone-sidebar-back"
      back.addAction(UIAction { [weak self] _ in self?.goBack?() }, for: .primaryActionTriggered)
      close.setImage(UIImage(systemName: "sidebar.left"), for: .normal)
      close.accessibilityIdentifier = "phone-sidebar-close"
      close.addAction(UIAction { [weak self] _ in self?.dismiss?() }, for: .primaryActionTriggered)
      close.layer.cornerRadius = closeSize / 2
      close.backgroundColor = .systemBackground
      close.layer.borderWidth = 1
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
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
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
      close.layer.borderColor =
        PhoneSidebarStyle.divider.resolved(in: environment).cgColor
      if isHome {
        let source = MobileSidebarHeader(
          state: sidebar.state, actions: sidebar.actions,
          brand: environment.appBranding?.name ?? AppBranding.defaultAppName,
          openSearch: environment.openCommandPalette.map { action in { action() } })
        home.show(source, environment: environment)
      } else {
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        title.font = .preferredFont(forTextStyle: .headline, compatibleWith: traits)
        title.textAlignment = rtl ? .right : .left
        title.text =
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
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      func place(_ view: UIView, start: CGFloat, width: CGFloat, height: CGFloat) {
        view.frame = CGRect(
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
      bar.searchTextField.accessibilityIdentifier = "sidebar-session-search"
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
      let direction: UISemanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      if bar.semanticContentAttribute != direction { bar.semanticContentAttribute = direction }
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

  // MARK: - MobileSidebarServerMenu

  struct MobileSidebarServerMenu {
    private static let dotSize: CGFloat = 6
    let state: SidebarViewState
    let actions: SidebarActions

    static func makeButton() -> Button {
      let button = Button(type: .system)
      button.prepareLabel()
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.accessibilityIdentifier = "server-switcher"
      button.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak button] complete in
          complete(button?.sections() ?? [])
        }
      ])
      return button
    }

    func update(_ button: Button, environment: NativeViewContext, traits: UITraitCollection) {
      button.source = SidebarServerMenu(
        state: state, actions: actions, locale: environment.locale,
        openSettingsScreen: environment.openSettingsScreen,
        openAppearanceSettings: environment.openAppearanceSettings,
        openNotificationSettings: environment.openNotificationSettings)
      button.isEnabled = environment.isEnabled
      button.semanticContentAttribute =
        environment.layoutDirection == .rightToLeft
        ? .forceRightToLeft : .forceLeftToRight
      button.show(state.currentServer, in: environment, traits: traits)
    }

    private struct Face: Equatable {
      let name: String?
      let connected: Bool
      let font: UIFont
      let dot: UIColor
      let locale: Locale
    }

    final class Button: UIButton {
      private let statusDot = CALayer()

      override var intrinsicContentSize: CGSize {
        let ideal = titleLabel?.intrinsicContentSize ?? .zero
        return CGSize(
          width: min(Theme.Control.serverNameWidth, ideal.width) + MobileSidebarServerMenu.dotSize
            + Theme.Spacing.extraSmall, height: ideal.height)
      }

      fileprivate func prepareLabel() {
        titleLabel?.lineBreakMode = .byTruncatingMiddle
        setTitleColor(.secondaryLabel, for: .normal)
        statusDot.cornerRadius = MobileSidebarServerMenu.dotSize / 2
        layer.addSublayer(statusDot)
      }

      override func layoutSubviews() {
        super.layoutSubviews()
        let size = MobileSidebarServerMenu.dotSize
        let inset = size + Theme.Spacing.extraSmall
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        statusDot.frame = CGRect(
          x: rtl ? bounds.maxX - size : bounds.minX, y: bounds.midY - size / 2, width: size,
          height: size)
        titleLabel?.frame = bounds.inset(
          by: .init(top: 0, left: rtl ? 0 : inset, bottom: 0, right: rtl ? inset : 0))
      }

      fileprivate var source: SidebarServerMenu?
      private var face: Face?

      fileprivate func show(
        _ server: ServerChoice?, in environment: NativeViewContext, traits: UITraitCollection
      ) {
        let connected = server?.isConnected != false
        let next = Face(
          name: server?.name, connected: connected,
          font: .preferredFont(forTextStyle: .caption1, compatibleWith: traits),
          dot: (connected ? ThemeColor.success : .secondary).resolve(in: environment)
            .resolvedColor(with: traitCollection),
          locale: environment.locale)
        guard next != face else { return }
        face = next
        titleLabel?.font = next.font
        setTitle(server?.name ?? String(localized: "Server", locale: next.locale), for: .normal)
        statusDot.backgroundColor = next.dot.cgColor
        invalidateIntrinsicContentSize()
        setNeedsLayout()

        let name = server?.name ?? "none"
        accessibilityLabel = String(localized: "Server: \(name)", locale: next.locale)
        accessibilityValue =
          connected
          ? String(localized: "Connected", locale: next.locale)
          : String(localized: "Disconnected", locale: next.locale)
        accessibilityHint = String(
          localized: "Switches the server, connects another, or opens server settings",
          locale: next.locale)
        toolTip = String(
          localized: "Server: \(name). Switch server or open its settings", locale: next.locale)
      }

      override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        performPrimaryAction()
        return true
      }

      func sections() -> [UIMenu] {
        guard let source else { return [] }
        return source.groups.compactMap { group in
          guard !group.items.isEmpty else { return nil }
          let actions = group.items.map { item in
            let action = UIAction(
              title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
              attributes: item.enabled ? [] : .disabled, state: item.checked ? .on : .off
            ) { [weak self] _ in
              guard let self, isEnabled, window != nil, let source = self.source else { return }
              item.perform(source)
            }
            action.accessibilityIdentifier = item.identifier
            return action
          }
          return UIMenu(title: group.title ?? "", options: .displayInline, children: actions)
        }
      }
    }
  }
#endif
