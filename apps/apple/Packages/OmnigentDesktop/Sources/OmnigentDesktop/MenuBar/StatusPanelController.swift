public import AppKit
public import Foundation
public import Observation
public import OmnigentPlatform

final class StatusPanelController: NSViewController {
  private static let panelWidth: CGFloat = 340
  private let desktop: DesktopController
  private let sessions: (any MenuBarSessionSource)?
  var openWorkspace: (ServerWindowID) -> Void
  var showSettings: () -> Void
  private let observation = NativeObservation()
  private let column = NativeStack(.vertical, spacing: 8, insets: ContentInsets(14))
  private let badge = NativeLabel.styled("", .caption1, lines: 1)
  private let serverRow = ServiceRow(title: "Local Server")
  private let hostRow = ServiceRow(title: "Host on This Mac")
  private let attention = NativeStack(.vertical, spacing: 3)
  private var attentionRows: [AttentionSession] = []
  init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)?,
    openWorkspace: @escaping (ServerWindowID) -> Void, showSettings: @escaping () -> Void
  ) {
    (self.desktop, self.sessions, self.openWorkspace, self.showSettings) =
      (desktop, sessions, openWorkspace, showSettings)
    super.init(nibName: nil, bundle: nil)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  override func loadView() {
    view = column
    badge.textColor = .controlAccent
    let header = NativeStack(
      .horizontal, alignment: .center,
      views: [NativeLabel("Omnigent", font: .systemFont(ofSize: 16, weight: .semibold), lines: 1)])
    header.appendSpace()
    header.append(badge)
    column.append(header)
    addServices()
    if sessions != nil {
      let heading = NativeLabel(
        loc("Needs Attention"),
        font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), secondary: true,
        lines: 1)
      for item in [NativeRule(), heading, attention] as [NativeView] { column.append(item) }
      updateAttention([])
    }
    let actions = NativeStack(.vertical, spacing: 2)
    func add(
      _ title: String.LocalizationValue, _ sym: String, _ fn: @escaping @MainActor () -> Void
    ) { actions.append(menuAction(loc(title), symbol: sym, perform: fn)) }
    add("New Session", "square.and.pencil") { [weak self] in self?.newSession() }
    add("Open Omnigent", "macwindow") { [weak self] in self?.openOmnigent() }
    if desktop.localServer.capability.isAvailable {
      add("Show Server Logs", "text.alignleft") { [weak self] in
        if let self { desktop.showServerLogs(openServerWindow: openWorkspace) }
      }
    }
    add("Settings…", "gearshape") { [weak self] in
      NSApp.activate()
      self?.showSettings()
    }
    let quit = menuAction(loc("Quit Omnigent"), symbol: "power") { NSApp.terminate(nil) }
    for item in [NativeRule(), actions, NativeRule(), quit] as [NativeView] { column.append(item) }
    observation.observe { [weak self] in self?.refresh() }
  }
  private func addServices() {
    let mgr = desktop.localServer
    if case .unavailable(let reason) = mgr.capability {
      column.append(NativeLabel(reason.explanation, secondary: true))
      return
    }
    column.append(serverRow)
    column.append(hostRow)
    serverRow.button.onPress = {
      if mgr.server.canStop {
        LocalServerActions.stopServer(mgr)
      } else if mgr.server.canStart {
        LocalServerActions.startServer(mgr)
      }
    }
    hostRow.button.onPress = { [weak self] in
      if mgr.host.canStop {
        LocalServerActions.stopHost(mgr)
      } else if mgr.host.canStart {
        LocalServerActions.startHost(mgr, fallback: self?.desktop.preferences.defaultServerURL)
      }
    }
  }
  override func viewWillAppear() {
    super.viewWillAppear()
    desktop.router.attachWindowOpener(openWorkspace)
  }
  private func refresh() {
    let mgr = desktop.localServer
    let (srv, host, count) = (mgr.server, mgr.host, sessions?.unreadCount ?? 0)
    (badge.value, badge.isHidden) = (count > 0 ? loc("\(count) need you") : "", count == 0)
    if mgr.capability.isAvailable {
      serverRow.apply(
        tone: srv.toneColor, summary: srv.summary, startTitle: "Start", canStart: srv.canStart,
        canStop: srv.canStop)
      let canHost =
        host.canStart && (srv.endpoint?.url ?? desktop.preferences.defaultServerURL) != nil
      hostRow.apply(
        tone: host.toneColor, summary: host.summary, startTitle: "Start…", canStart: canHost,
        canStop: host.canStop)
      hostRow.button.configureAccessibility(
        label: host.canStop ? loc("Stop hosting") : hostRow.button.title)
    }
    if let rows = sessions.map({ Array($0.sessionsNeedingAttention.prefix(6)) }),
      rows != attentionRows
    {
      attentionRows = rows
      updateAttention(rows)
    }
    let size = column.contentSizeThatFits(width: Self.panelWidth)
    if preferredContentSize != size { preferredContentSize = size }
  }
  private func updateAttention(_ rows: [AttentionSession]) {
    attention.reset()
    guard !rows.isEmpty else {
      attention.append(NativeLabel(loc("Nothing needs you right now."), secondary: true))
      return
    }
    for session in rows {
      let info = session.panelInfo
      let btn = menuAction(session.title, symbol: info.symbol) { [weak self] in
        NSApp.activate()
        self?.desktop.router.open(.conversation(sessionID: session.id), onServer: session.serverURL)
      }
      let title = NSMutableAttributedString(string: session.title + "\n")
      title.append(
        NSAttributedString(
          string: info.detail,
          attributes: [
            .font: NSFont.preferredFont(forTextStyle: .caption1),
            .foregroundColor: NSColor.secondaryLabel,
          ]))
      btn.attributedTitle = title
      btn.cell?.wraps = true
      btn.cell?.lineBreakMode = .byTruncatingTail
      btn.configureAccessibility(label: session.title, help: info.detail)
      btn.image?.isTemplate = true
      btn.symbolConfiguration = NSImage.SymbolConfiguration(hierarchicalColor: info.tint)
      attention.append(btn, fixed: 36)
    }
  }
  private func newSession() {
    NSApp.activate()
    if let url = desktop.localServer.server.endpoint?.url ?? desktop.preferences.defaultServerURL {
      desktop.router.open(.home, onServer: url)
    } else {
      openWorkspace(.newWindow(serverURL: nil))
    }
  }
  private func openOmnigent() {
    if let win = desktop.registry.workspaceToReopen(in: NSApp.orderedWindows) {
      return win.presentWithSheets()
    }
    NSApp.activate()
    openWorkspace(.newWindow(serverURL: desktop.preferences.defaultServerURL))
  }
  private func menuAction(
    _ title: String, symbol: String, perform: @escaping @MainActor () -> Void
  ) -> NativeButton {
    let btn = NativeButton(title, symbol: symbol, pressed: perform)
    (btn.alignment, btn.bezelStyle, btn.showsBorderOnlyWhileMouseInside) =
      (.left, .accessoryBarAction, true)
    return btn
  }
}

final class ServiceRow: StackRow {
  let button = NativeButton("")
  private let dot = NativeIcon(symbol: "circle.fill")
  private let summary = NativeLabel.styled("", .callout, lines: 3)
  static func content(
    title: String.LocalizationValue, tone: NSColor, summary: String,
    startTitle: String.LocalizationValue, canStart: Bool, canStop: Bool,
    start: @escaping @MainActor () -> Void, stop: @escaping @MainActor () -> Void
  ) -> NativeSettingsContent {
    .row(
      reuseID: loc(title), make: { ServiceRow(title: title) },
      update: { row, env in
        row.apply(
          tone: tone, summary: summary, startTitle: startTitle, canStart: canStart, canStop: canStop
        )
        (row.button.isEnabled, row.button.onPress) =
          (env.isEnabled && (canStart || canStop), canStop ? stop : start)
        row.button.configureAccessibility(help: loc(title, env.locale))
      })
  }
  init(title: String.LocalizationValue) {
    super.init(.horizontal, spacing: 8, alignment: .center)
    let label = NativeLabel.styled(loc(title), .headline, lines: 1)
    (summary.isSelectable, button.bezelStyle) = (true, .push)
    root.append(dot, fixed: 8)
    root.append(NativeStack(.vertical, spacing: 2, views: [label, summary]), share: 1)
    root.append(button)
  }
  func apply(
    tone: NSColor, summary: String, startTitle: String.LocalizationValue, canStart: Bool,
    canStop: Bool
  ) {
    (dot.contentTintColor, self.summary.value) = (tone, summary)
    self.summary.textColor = tone == .systemRed ? .systemRed : .secondaryLabel
    button.setTitle(canStop ? loc("Stop") : loc(startTitle))
    button.isEnabled = canStart || canStop
    invalidateMeasurement()
  }
}

extension AttentionSession {
  fileprivate var panelInfo: (detail: String, symbol: String, tint: NSColor) {
    let (desc, sym, tint): (String, String, NSColor) =
      switch reason {
      case .awaitingInput:
        (loc("Waiting for your answer"), "questionmark.bubble.fill", .systemOrange)
      case .failed: (loc("Turn failed"), "exclamationmark.triangle.fill", .systemRed)
      case .unread(let count):
        (count == 1 ? loc("1 unread") : loc("\(count) unread"), "circle.fill", .controlAccent)
      }
    let rel = updatedAt.formatted(.relative(presentation: .named))
    return ("\(desc) · \(serverURL.displayHost) · \(rel)", sym, tint)
  }
}

/// Menu bar status item tracking service and unread state independently of workspace layout.
@MainActor public final class OmnigentStatusItem: NSObject, NSPopoverDelegate {
  private struct LabelState: Equatable {
    var isServerRunning: Bool
    var unreadCount: Int
  }
  private static let runningIcon = symbol("circle.hexagongrid.fill")
  private static let stoppedIcon = symbol("circle.hexagongrid")
  private let desktop: DesktopController
  private let sessions: (any MenuBarSessionSource)?
  private let openWorkspace: (ServerWindowID) -> Void
  private let showSettings: () -> Void
  private let observation = NativeObservation()
  private var visibility: NSKeyValueObservation?
  private(set) var item: NSStatusItem?
  private(set) var panel: NSPopover?
  private var label: LabelState?
  /// Installs the status item when the menu bar preference is enabled.
  public init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)? = nil,
    openWorkspace: @escaping (ServerWindowID) -> Void, showSettings: @escaping () -> Void
  ) {
    (self.desktop, self.sessions, self.openWorkspace, self.showSettings) =
      (desktop, sessions, openWorkspace, showSettings)
    super.init()
    observation.observe { [weak self] in self?.refresh() }
  }
  isolated deinit {
    visibility?.invalidate()
    if let item { NSStatusBar.system.removeStatusItem(item) }
  }
  private func refresh() {
    let state: LabelState? =
      desktop.localServerPreferences.showsMenuBarExtra
      ? .init(
        isServerRunning: desktop.localServer.server.endpoint != nil,
        unreadCount: sessions?.unreadCount ?? 0) : nil
    guard label != state else { return }
    label = state
    guard let state else {
      visibility?.invalidate()
      panel?.close()
      if let item { NSStatusBar.system.removeStatusItem(item) }
      (visibility, panel, item) = (nil, nil, nil)
      return
    }
    guard let btn = (item ?? install()).button else { return }
    let count = state.unreadCount
    (btn.image, btn.title, btn.imagePosition) = (
      state.isServerRunning ? Self.runningIcon : Self.stoppedIcon,
      count > 0 ? count.formatted() : "", count > 0 ? .imageLeading : .imageOnly
    )
    btn.configureAccessibility(label: count > 0 ? loc("Omnigent, \(count) need you") : "Omnigent")
  }
  private func install() -> NSStatusItem {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    self.item = item
    (item.autosaveName, item.behavior, item.isVisible) = ("Omnigent", .removalAllowed, true)
    item.button?.target = self
    item.button?.action = #selector(toggle)
    visibility = item.observe(\.isVisible, options: .new) { [weak self] _, _ in
      Task { @MainActor in
        guard let self, self.item?.isVisible == false,
          self.desktop.localServerPreferences.showsMenuBarExtra
        else { return }
        self.desktop.localServerPreferences.showsMenuBarExtra = false
      }
    }
    return item
  }
  @objc private func toggle() {
    if let panel, panel.isShown {
      panel.performClose(nil)
      return
    }
    guard let btn = item?.button else { return }
    let content = StatusPanelController(
      desktop: desktop, sessions: sessions, openWorkspace: openWorkspace, showSettings: showSettings
    )
    let pop = NSPopover()
    (pop.behavior, pop.delegate) = (.transient, self)
    content.loadViewIfNeeded()
    (pop.contentViewController, pop.contentSize, panel) = (
      content, content.preferredContentSize, pop
    )
    pop.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
  }
  /// Clears the retained popover reference as dismissal starts.
  public func popoverWillClose(_ notification: Notification) {
    if notification.object as? NSPopover === panel { panel = nil }
  }
  private static func symbol(_ name: String) -> NSImage {
    let img = NSImage(systemSymbolName: name, accessibilityDescription: "Omnigent") ?? NSImage()
    img.isTemplate = true
    return img
  }
}

/// Alias for ``OmnigentStatusItem``.
public typealias OmnigentMenuBarExtra = OmnigentStatusItem
/// Standalone view hosting the status panel and its controller.
public final class OmnigentMenuBarContent: NativeLayoutView {
  private let panel: StatusPanelController
  /// Creates a status panel with optional workspace and settings actions.
  public init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)?,
    openWorkspace: ((ServerWindowID) -> Void)? = nil, showSettings: (() -> Void)? = nil
  ) {
    let router = desktop.router
    panel = StatusPanelController(
      desktop: desktop, sessions: sessions,
      openWorkspace: openWorkspace ?? router.primaryWindowOpener ?? { [weak router] _ in
        router?.requestWindow()
      }, showSettings: showSettings ?? { [weak router] in router?.showSettings() })
    super.init(frame: .zero)
    addSubview(panel.view)
  }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    panel.preferredContentSize
  }
}

/// Conversation listed in the menu bar extra because it needs user attention.
nonisolated public struct AttentionSession: Identifiable, Hashable, Sendable {
  /// Reason a session needs user attention.
  public enum Reason: Hashable, Sendable {
    case awaitingInput
    case failed
    case unread(count: Int)
  }
  /// Session identifier (`/c/<id>` path component).
  public var id: String
  /// Display title.
  public var title: String
  /// Full server URL including any workspace mount.
  public var serverURL: URL
  /// Reason the session is listed.
  public var reason: Reason
  /// Timestamp of the last update.
  public var updatedAt: Date
  /// Creates an attention session record.
  public init(id: String, title: String, serverURL: URL, reason: Reason, updatedAt: Date) {
    (self.id, self.title, self.serverURL, self.reason, self.updatedAt) =
      (id, title, serverURL, reason, updatedAt)
  }
}
/// Observable session feed driving the menu bar popover and unread count.
public protocol MenuBarSessionSource: AnyObject, Observable {
  var sessionsNeedingAttention: [AttentionSession] { get }
  var unreadCount: Int { get }
}
/// Mutable session source for previews, examples, and tests.
@Observable public final class FakeMenuBarSessionSource: MenuBarSessionSource {
  /// Sessions needing attention.
  public var sessionsNeedingAttention: [AttentionSession]
  /// Unread count displayed beside the menu bar icon.
  public var unreadCount: Int
  /// Creates a mutable session source.
  public init(sessions: [AttentionSession] = [], unreadCount: Int = 0) {
    (sessionsNeedingAttention, self.unreadCount) = (sessions, unreadCount)
  }
  /// Representative sample sessions on `serverURL`.
  public static func sample(serverURL: URL, now: Date = Date()) -> FakeMenuBarSessionSource {
    FakeMenuBarSessionSource(
      sessions: [
        .init(
          id: "conv_review", title: "Approve the database migration plan", serverURL: serverURL,
          reason: .awaitingInput, updatedAt: now.addingTimeInterval(-90)),
        .init(
          id: "conv_tests", title: "Fix flaky checkout tests", serverURL: serverURL,
          reason: .failed, updatedAt: now.addingTimeInterval(-1_200)),
        .init(
          id: "conv_docs", title: "Draft the 0.9 release notes", serverURL: serverURL,
          reason: .unread(count: 3), updatedAt: now.addingTimeInterval(-3_600)),
      ], unreadCount: 1)
  }
}

@Observable final class DeferredObservedValue<Value: Equatable> {
  private(set) var value: Value
  @ObservationIgnored private let read: () -> Value
  init(_ read: @escaping () -> Value) {
    (self.read, value) = (read, read())
    observe()
  }
  private func observe() {
    let cur = withObservationTracking(read) { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    if cur != value { value = cur }
  }
}
