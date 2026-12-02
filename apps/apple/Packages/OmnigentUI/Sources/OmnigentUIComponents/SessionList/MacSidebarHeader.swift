#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacSidebarHeader: NSViewRepresentable {
    let state: SidebarViewState
    let actions: SidebarActions
    let brand: String
    let openSearch: (() -> Void)?
    let openSettings: (() -> Void)?

    func makeNSView(context: Context) -> MacSidebarHeaderView { MacSidebarHeaderView() }

    func updateNSView(_ view: MacSidebarHeaderView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacSidebarHeaderView, context: Context)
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

    func show(_ header: MacSidebarHeader, environment: EnvironmentValues) {
      newSession = header.actions.sessions.newSession
      openSearch = header.openSearch
      openSettings = header.openSettings
      let hasServer = !header.state.servers.isEmpty || header.actions.addServer != nil
      let current = header.state.currentServer
      let connected = current?.isConnected != false
      let tone = connected ? Theme.success : ThemeColor.secondary
      let next = Presentation(
        brand: header.brand, showsServer: hasServer, server: current?.name, connected: connected,
        statusColor: NSColor(tone.resolve(in: environment)), newSession: newSession != nil,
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

    private func showTools(_ next: Presentation, environment: EnvironmentValues) {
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

    private var rowHeight: CGFloat { max(brandSize.height, toolsWidth > 0 ? target : 0) }

    private var idealWidth: CGFloat {
      brandSize.width + toolsWidth + Theme.Spacing.small
        + (server.isHidden ? 0 : serverSize.width + Theme.Spacing.small)
    }

    func size(for proposedWidth: CGFloat?) -> CGSize {
      let width = proposedWidth ?? idealWidth
      var height = rowHeight
      if !server.isHidden {
        height =
          width >= idealWidth
          ? max(height, serverSize.height) : height + Theme.Spacing.small + serverSize.height
      }
      return CGSize(width: width, height: height)
    }

    override func layout() {
      super.layout()
      let sameLine = bounds.width >= idealWidth
      let height = sameLine ? max(rowHeight, server.isHidden ? 0 : serverSize.height) : rowHeight
      let toolsStart = max(0, bounds.width - toolsWidth)
      let brandWidth = min(
        brandSize.width, max(0, toolsStart - (toolsWidth == 0 ? 0 : Theme.Spacing.small)))
      place(
        brand, x: 0, y: (height - brandSize.height) / 2, width: brandWidth, height: brandSize.height
      )
      if !server.isHidden {
        let width = min(bounds.width, serverSize.width)
        place(
          server, x: sameLine ? toolsStart - Theme.Spacing.small - width : 0,
          y: sameLine ? (height - serverSize.height) / 2 : height + Theme.Spacing.small,
          width: width, height: serverSize.height)
      }
      if !search.isHidden {
        place(search, x: toolsStart, y: (height - target) / 2, width: target, height: target)
      }
      if !settings.isHidden {
        place(
          settings, x: bounds.width - target, y: (height - target) / 2, width: target,
          height: target)
      }
    }

    private func place(
      _ view: NSView, x leading: CGFloat, y top: CGFloat, width: CGFloat, height: CGFloat
    ) {
      let left = rightToLeft ? bounds.width - leading - width : leading
      let frame = CGRect(x: left, y: top, width: width, height: height)
      if view.frame != frame { view.frame = frame }
    }
  }
#endif
