#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacSidebarHeader: NativeControlConfiguration {
    let state: SidebarViewState
    let actions: SidebarActions
    let brand: String
    let openSearch: (() -> Void)?
    let openSettings: (() -> Void)?

    typealias Coordinator = Void
    typealias Control = MacSidebarHeaderView
    func makeControl(context: Context) -> MacSidebarHeaderView { MacSidebarHeaderView() }

    func refresh(_ view: MacSidebarHeaderView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacSidebarHeaderView, context: Context
    )
      -> CGSize?
    {
      nsView.size(for: proposal.width)
    }
  }

  final class MacSidebarHeaderView: NSView {
    private let brand = NSButton()
    private let server = MacSidebarServerButton(frame: .zero, pullsDown: true)
    private let search = MacSidebarHeadingButton()
    private let settings = MacSidebarHeadingButton()
    private var newSession: (() -> Void)?
    private var openSearch: (() -> Void)?
    private var openSettings: (() -> Void)?
    private var presentation: Presentation?

    private struct Presentation: Equatable {
      let brand: String
      let showsServer: Bool
      let server: String?
      let connected: Bool
      let statusColor: NSColor
      let newSession: Bool
      let search: Bool
      let settings: Bool
      let locale: Locale
      let enabled: Bool
      let rightToLeft: Bool
    }
    private var rightToLeft = false
    private var brandSize = CGSize.zero
    private var serverSize = CGSize.zero
    private let target: CGFloat = 22

    private struct Metrics: Equatable {
      var brand: CGSize
      var server: CGSize?
      var hasSearch: Bool
      var hasSettings: Bool
      var rightToLeft: Bool
    }

    private var metrics: Metrics {
      Metrics(
        brand: brandSize, server: server.isHidden ? nil : serverSize, hasSearch: !search.isHidden,
        hasSettings: !settings.isHidden, rightToLeft: rightToLeft)
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      brand.isBordered = false
      brand.setButtonType(.momentaryPushIn)
      brand.font = .preferredFont(forTextStyle: .headline)
      brand.lineBreakMode = .byTruncatingTail
      brand.target = self
      brand.action = #selector(startSession)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      for control in [brand, server, search, settings] { addSubview(control) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ header: MacSidebarHeader, environment: NativeViewContext) {
      newSession = header.actions.sessions.newSession
      openSearch = header.openSearch
      openSettings = header.openSettings
      let hasServer = !header.state.servers.isEmpty || header.actions.addServer != nil
      let current = header.state.currentServer
      let connected = current?.isConnected != false
      let tone = connected ? Theme.success : ThemeColor.secondary
      let next = Presentation(
        brand: header.brand, showsServer: hasServer, server: current?.name, connected: connected,
        statusColor: tone.resolve(in: environment), newSession: newSession != nil,
        search: openSearch != nil, settings: openSettings != nil, locale: environment.locale,
        enabled: environment.isEnabled,
        rightToLeft: environment.layoutDirection == .rightToLeft)
      server.updateMenu(header, environment: environment)
      guard next != presentation else { return }
      presentation = next
      let previous = metrics
      setAccessibilityLabel(String(localized: "Sidebar controls", locale: next.locale))
      let direction: NSUserInterfaceLayoutDirection = next.rightToLeft ? .rightToLeft : .leftToRight
      brand.userInterfaceLayoutDirection = direction
      server.userInterfaceLayoutDirection = direction
      showBrand(next)
      server.isHidden = !hasServer
      if !server.isHidden {
        server.show(
          name: current?.name, connected: connected, color: next.statusColor, enabled: next.enabled,
          locale: next.locale)
        serverSize = server.intrinsicContentSize
        serverSize.width = min(serverSize.width, Theme.Control.serverNameWidth + 28)
      }
      showTools(next, environment: environment)
      rightToLeft = next.rightToLeft
      if metrics != previous {
        setAccessibilityChildren([brand, server, search, settings].filter { !$0.isHidden })
        invalidateIntrinsicContentSize()
        needsLayout = true
      }
    }

    private func showTools(_ next: Presentation, environment: NativeViewContext) {
      search.isHidden = !next.search
      settings.isHidden = !next.settings
      search.show(
        .init(
          id: "sidebar-search", title: String(localized: "Search", locale: next.locale),
          symbol: "magnifyingglass",
          press: { [weak self] in self?.openSearch?() }),
        environment: environment)
      settings.show(
        .init(
          id: "sidebar-settings", title: String(localized: "Settings", locale: next.locale),
          symbol: "gearshape",
          press: { [weak self] in self?.openSettings?() }),
        environment: environment)
      search.toolTip = String(localized: "Search (\u{2318}K)", locale: next.locale)
      settings.toolTip = String(localized: "Settings (\u{2318},)", locale: next.locale)
    }

    private func showBrand(_ next: Presentation) {
      if brand.title != next.brand {
        brand.title = next.brand
        brandSize = brand.intrinsicContentSize
      }
      brand.isEnabled = next.enabled
      brand.refusesFirstResponder = newSession == nil
      brand.toolTip =
        newSession == nil ? nil : String(localized: "New session", locale: next.locale)
      brand.action = newSession == nil ? nil : #selector(startSession)
      brand.setAccessibilityRole(newSession == nil ? .init(rawValue: "AXHeading") : .button)
      brand.setAccessibilityIdentifier(newSession == nil ? nil : "sidebar-brand")
      brand.setAccessibilityLabel(
        newSession == nil
          ? next.brand : String(localized: "\(next.brand), new session", locale: next.locale))
    }

    @objc private func startSession() { newSession?() }

    private var toolsWidth: CGFloat {
      if search.isHidden && settings.isHidden { return 0 }
      return search.isHidden || settings.isHidden ? target : 2 * target + Theme.Spacing.tiny
    }

    private func frames(width: CGFloat?) -> SidebarHeaderFrames {
      SidebarHeaderFrames(
        width: width, brand: brandSize, server: server.isHidden ? nil : serverSize,
        tools: CGSize(width: toolsWidth, height: toolsWidth > 0 ? target : 0),
        spacing: Theme.Spacing.small, rightToLeft: rightToLeft)
    }

    func size(for proposedWidth: CGFloat?) -> CGSize {
      frames(width: proposedWidth).size
    }

    override func layout() {
      super.layout()
      let layout = frames(width: bounds.width)
      func place(_ view: NSView, _ frame: CGRect) {
        if view.frame != frame { view.frame = frame }
      }
      place(brand, layout.brand)
      if let frame = layout.server { place(server, frame) }
      let leading = layout.tools.minX
      let trailing = layout.tools.maxX - target
      func tool(at left: CGFloat) -> CGRect {
        CGRect(x: left, y: layout.tools.minY, width: target, height: target)
      }
      if !search.isHidden { place(search, tool(at: rightToLeft ? trailing : leading)) }
      if !settings.isHidden { place(settings, tool(at: rightToLeft ? leading : trailing)) }
    }
  }
#endif
