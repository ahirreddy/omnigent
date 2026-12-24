public import AppKit
public import Foundation
public import Observation
public import OmnigentPlatform

/// Native controls for the menu bar status popover, created only while open.
final class StatusPanelController: NSViewController {
  private static let panelWidth: CGFloat = 340

  private let desktop: DesktopController
  private let sessions: (any MenuBarSessionSource)?
  var openWorkspace: (ServerWindowID) -> Void
  var showSettings: () -> Void
  private let observation = NativeObservation()
  private let column = NativeStack(.vertical, spacing: 8, insets: ContentInsets(14))
  private let badge = NativeLabel("", font: .preferredFont(forTextStyle: .caption1), lines: 1)
  private let serverRow = ServiceRow(title: "Local Server")
  private let hostRow = ServiceRow(title: "Host on This Mac")
  private let attention = NativeStack(.vertical, spacing: 3)
  private var attentionRows: [AttentionSession] = []

  init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)?,
    openWorkspace: @escaping (ServerWindowID) -> Void, showSettings: @escaping () -> Void
  ) {
    self.desktop = desktop
    self.sessions = sessions
    self.openWorkspace = openWorkspace
    self.showSettings = showSettings
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func loadView() {
    view = column
    let title = NativeLabel("Omnigent", font: .systemFont(ofSize: 16, weight: .semibold), lines: 1)
    badge.textColor = .controlAccent
    let header = NativeStack(.horizontal, alignment: .center)
    header.append(title)
    header.appendSpace()
    header.append(badge)
    column.append(header)
    addServices()
    if sessions != nil {
      column.append(NativeRule())
      let heading = NativeLabel(
        String(localized: "Needs Attention"),
        font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), secondary: true,
        lines: 1)
      column.append(heading)
      column.append(attention)
      updateAttention([])
    }
    column.append(NativeRule())
    let actions = NativeStack(.vertical, spacing: 2)
    actions.append(menuAction("New Session", image: "square.and.pencil") { [weak self] in self?.newSession() })
    actions.append(menuAction("Open Omnigent", image: "macwindow") { [weak self] in self?.openOmnigent() })
    if desktop.localServer.capability.isAvailable {
      actions.append(
        menuAction("Show Server Logs", image: "text.alignleft") { [weak self] in
          guard let self else { return }
          desktop.showServerLogs(openServerWindow: openWorkspace)
        })
    }
    actions.append(
      menuAction("Settings…", image: "gearshape") { [weak self] in
        NSApp.activate()
        self?.showSettings()
      })
    column.append(actions)
    column.append(NativeRule())
    column.append(menuAction("Quit Omnigent", image: "power") { NSApp.terminate(nil) })
    observation.observe { [weak self] in self?.refresh() }
  }

  private func addServices() {
    let manager = desktop.localServer
    if case .unavailable(let reason) = manager.capability {
      column.append(NativeLabel(reason.explanation, secondary: true))
    } else {
      column.append(serverRow)
      column.append(hostRow)
      serverRow.button.onPress = {
        if manager.server.canStop {
          LocalServerActions.stopServer(manager)
        } else if manager.server.canStart {
          LocalServerActions.startServer(manager)
        }
      }
      hostRow.button.onPress = { [weak self] in
        if manager.host.canStop {
          LocalServerActions.stopHost(manager)
        } else if manager.host.canStart {
          LocalServerActions.startHost(
            manager, fallback: self?.desktop.preferences.defaultServerURL)
        }
      }
    }
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    desktop.router.attachWindowOpener(openWorkspace)
  }

  private func refresh() {
    let manager = desktop.localServer
    let server = manager.server
    let host = manager.host
    let defaultURL = desktop.preferences.defaultServerURL
    let count = sessions?.unreadCount ?? 0
    let rows = sessions.map { Array($0.sessionsNeedingAttention.prefix(6)) }
    badge.value = count > 0 ? String(localized: "\(count) need you") : ""
    badge.isHidden = count == 0
    if manager.capability.isAvailable {
      serverRow.apply(
        tone: server.tone, summary: server.summary, startTitle: "Start", canStart: server.canStart,
        canStop: server.canStop)
      hostRow.apply(
        tone: host.tone, summary: host.summary, startTitle: "Start…",
        canStart: host.canStart && (server.endpoint?.url ?? defaultURL) != nil,
        canStop: host.canStop)
      hostRow.button.configureAccessibility(
        label: host.canStop ? String(localized: "Stop hosting") : hostRow.button.title)
    }
    if let rows, rows != attentionRows {
      attentionRows = rows
      updateAttention(rows)
    }
    let size = column.contentSizeThatFits(width: Self.panelWidth)
    if preferredContentSize != size { preferredContentSize = size }
  }

  private func updateAttention(_ rows: [AttentionSession]) {
    attention.reset()
    if rows.isEmpty {
      attention.append(NativeLabel(String(localized: "Nothing needs you right now."), secondary: true))
      return
    }
    for session in rows {
      let detail = session.panelDetail
      let button = menuAction(session.title, symbol: session.panelSymbol) { [weak self] in
        NSApp.activate()
        self?.desktop.router.open(.conversation(sessionID: session.id), onServer: session.serverURL)
      }
      let title = NSMutableAttributedString(string: session.title + "\n")
      title.append(
        NSAttributedString(
          string: detail,
          attributes: [
            .font: NSFont.preferredFont(forTextStyle: .caption1),
            .foregroundColor: NSColor.secondaryLabel,
          ]))
      button.attributedTitle = title
      button.cell?.wraps = true
      button.cell?.lineBreakMode = .byTruncatingTail
      button.configureAccessibility(label: session.title, help: detail)
      button.image?.isTemplate = true
      button.symbolConfiguration = NSImage.SymbolConfiguration(hierarchicalColor: session.panelTint)
      attention.append(button, fixed: 36)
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
    if let window = desktop.registry.workspaceToReopen(in: NSApp.orderedWindows) {
      window.presentWithSheets()
    } else {
      NSApp.activate()
      openWorkspace(.newWindow(serverURL: desktop.preferences.defaultServerURL))
    }
  }

  private func menuAction(
    _ title: String.LocalizationValue, image: String, perform: @escaping @MainActor () -> Void
  ) -> NativeButton {
    menuAction(String(localized: title), symbol: image, perform: perform)
  }

  private func menuAction(
    _ title: String, symbol: String, perform: @escaping @MainActor () -> Void
  ) -> NativeButton {
    let button = NativeButton(title, symbol: symbol, pressed: perform)
    button.alignment = .left
    button.bezelStyle = .accessoryBarAction
    button.showsBorderOnlyWhileMouseInside = true
    return button
  }
}

final class ServiceRow: NativeLayoutView {
  let button = NativeButton("")
  private let stack = NativeStack(.horizontal, spacing: 8, alignment: .center)
  private let dot = NativeIcon(symbol: "circle.fill")
  private let summary = NativeLabel("", font: .preferredFont(forTextStyle: .callout), lines: 3)

  init(title: String.LocalizationValue) {
    super.init(frame: .zero)
    let label = NativeLabel(
      String(localized: title), font: .preferredFont(forTextStyle: .headline), lines: 1)
    summary.isSelectable = true
    let text = NativeStack(.vertical, spacing: 2, views: [label, summary])
    button.bezelStyle = .push
    stack.append(dot, fixed: 8)
    stack.append(text, share: 1)
    stack.append(button)
    addSubview(stack)
  }

  func height(at width: CGFloat) -> CGFloat {
    contentSizeThatFits(width: width).height
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    stack.preferredSize(in: limit)
  }

  func apply(
    tone: LocalServiceTone, summary: String, startTitle: String.LocalizationValue,
    canStart: Bool, canStop: Bool
  ) {
    dot.contentTintColor = tone.color
    self.summary.value = summary
    self.summary.textColor = tone == .bad ? .systemRed : .secondaryLabel
    button.setTitle(canStop ? String(localized: "Stop") : String(localized: startTitle))
    button.isEnabled = canStart || canStop
    invalidateMeasurement()
  }
}

extension AttentionSession {
  fileprivate var panelDetail: String {
    let description =
      switch reason {
      case .awaitingInput: String(localized: "Waiting for your answer")
      case .failed: String(localized: "Turn failed")
      case .unread(let count):
        count == 1 ? String(localized: "1 unread") : String(localized: "\(count) unread")
      }
    let server = serverURL.host(percentEncoded: false) ?? serverURL.absoluteString
    return "\(description) · \(server) · \(updatedAt.formatted(.relative(presentation: .named)))"
  }

  fileprivate var panelSymbol: String {
    switch reason {
    case .awaitingInput: "questionmark.bubble.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .unread: "circle.fill"
    }
  }

  fileprivate var panelTint: NSColor {
    switch reason {
    case .awaitingInput: .systemOrange
    case .failed: .systemRed
    case .unread: .controlAccent
    }
  }
}

/// Menu bar status item tracking service and unread state independently of workspace layout.
@MainActor
public final class OmnigentStatusItem: NSObject, NSPopoverDelegate {
  private let desktop: DesktopController
  private let sessions: (any MenuBarSessionSource)?
  private let openWorkspace: (ServerWindowID) -> Void
  private let showSettings: () -> Void
  private let observation = NativeObservation()
  private var visibility: NSKeyValueObservation?
  private(set) var item: NSStatusItem?
  private(set) var panel: NSPopover?
  private var label: MenuBarLabelState?

  /// Installs the status item when the menu bar preference is enabled.
  public init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)? = nil,
    openWorkspace: @escaping (ServerWindowID) -> Void, showSettings: @escaping () -> Void
  ) {
    self.desktop = desktop
    self.sessions = sessions
    self.openWorkspace = openWorkspace
    self.showSettings = showSettings
    super.init()
    observation.observe { [weak self] in self?.refresh() }
  }

  isolated deinit {
    visibility?.invalidate()
    if let item { NSStatusBar.system.removeStatusItem(item) }
  }

  private func refresh() {
    let state: MenuBarLabelState? =
      desktop.localServerPreferences.showsMenuBarExtra
      ? OmnigentMenuBarLabel.state(for: desktop, sessions: sessions)
      : nil
    guard label != state else { return }
    label = state
    guard let state else {
      visibility?.invalidate()
      visibility = nil
      panel?.close()
      panel = nil
      if let item { NSStatusBar.system.removeStatusItem(item) }
      item = nil
      return
    }
    if let button = (item ?? install()).button {
      OmnigentMenuBarLabel.update(button, state: state)
    }
  }

  private func install() -> NSStatusItem {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    self.item = item
    item.autosaveName = "Omnigent"
    item.behavior = .removalAllowed
    item.isVisible = true
    item.button?.target = self
    item.button?.action = #selector(toggle)
    visibility = item.observe(\.isVisible, options: .new) { [weak self] _, _ in
      Task { @MainActor in
        guard let self, self.item?.isVisible == false else { return }
        Self.isInserted(self.desktop.localServerPreferences).value = false
      }
    }
    return item
  }

  @objc private func toggle() {
    if let panel, panel.isShown {
      panel.performClose(nil)
      return
    }
    guard let button = item?.button else { return }
    let content = StatusPanelController(
      desktop: desktop, sessions: sessions, openWorkspace: openWorkspace, showSettings: showSettings
    )
    let panel = NSPopover()
    panel.behavior = .transient
    panel.delegate = self
    content.loadViewIfNeeded()
    panel.contentViewController = content
    panel.contentSize = content.preferredContentSize
    self.panel = panel
    panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
  }

  /// Clears the retained popover reference as dismissal starts.
  public func popoverWillClose(_ notification: Notification) {
    if notification.object as? NSPopover === panel { panel = nil }
  }
}

/// Alias for ``OmnigentStatusItem``.
public typealias OmnigentMenuBarExtra = OmnigentStatusItem

extension OmnigentStatusItem {
  /// Idempotent preference binding for menu bar insertion state.
  static func isInserted(_ preferences: LocalServerPreferences) -> NativeValue<Bool> {
    NativeValue(
      get: { preferences.showsMenuBarExtra },
      set: { if preferences.showsMenuBarExtra != $0 { preferences.showsMenuBarExtra = $0 } })
  }
}

/// Visual state for the menu bar status item.
nonisolated struct MenuBarLabelState: Equatable, Sendable {
  var isServerRunning: Bool
  var unreadCount: Int
}

@MainActor
enum OmnigentMenuBarLabel {
  static func state(for desktop: DesktopController, sessions: (any MenuBarSessionSource)?)
    -> MenuBarLabelState
  {
    MenuBarLabelState(
      isServerRunning: desktop.localServer.server.endpoint != nil,
      unreadCount: sessions?.unreadCount ?? 0)
  }

  static func update(_ button: NSButton, state: MenuBarLabelState) {
    button.image = icon(isServerRunning: state.isServerRunning)
    let count = state.unreadCount
    button.title = count > 0 ? count.formatted() : ""
    button.imagePosition = count > 0 ? .imageLeading : .imageOnly
    button.configureAccessibility(
      label: count > 0 ? String(localized: "Omnigent, \(count) need you") : "Omnigent")
  }

  static func icon(isServerRunning: Bool) -> NSImage { isServerRunning ? running : stopped }

  private static let running = symbol("circle.hexagongrid.fill")
  private static let stopped = symbol("circle.hexagongrid")

  private static func symbol(_ name: String) -> NSImage {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: "Omnigent") ?? NSImage()
    image.isTemplate = true
    return image
  }
}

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
      },
      showSettings: showSettings ?? { [weak router] in router?.showSettings() })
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
    /// Agent is waiting on a question or approval.
    case awaitingInput
    /// Last turn failed.
    case failed
    /// Session has unread activity.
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
    self.id = id
    self.title = title
    self.serverURL = serverURL
    self.reason = reason
    self.updatedAt = updatedAt
  }
}

/// Observable session feed driving the menu bar popover and unread count.
public protocol MenuBarSessionSource: AnyObject, Observable {
  /// Sessions needing attention, most urgent first.
  var sessionsNeedingAttention: [AttentionSession] { get }
  /// Total unread/actionable session count across connected servers.
  var unreadCount: Int { get }
}

/// Mutable session source for previews, examples, and tests.
@Observable
public final class FakeMenuBarSessionSource: MenuBarSessionSource {
  /// Sessions needing attention.
  public var sessionsNeedingAttention: [AttentionSession]
  /// Unread count displayed beside the menu bar icon.
  public var unreadCount: Int

  /// Creates a mutable session source.
  public init(sessions: [AttentionSession] = [], unreadCount: Int = 0) {
    sessionsNeedingAttention = sessions
    self.unreadCount = unreadCount
  }

  /// Representative sample sessions on `serverURL`.
  public static func sample(serverURL: URL, now: Date = Date()) -> FakeMenuBarSessionSource {
    FakeMenuBarSessionSource(
      sessions: [
        AttentionSession(
          id: "conv_review", title: "Approve the database migration plan",
          serverURL: serverURL, reason: .awaitingInput, updatedAt: now.addingTimeInterval(-90)),
        AttentionSession(
          id: "conv_tests", title: "Fix flaky checkout tests", serverURL: serverURL,
          reason: .failed, updatedAt: now.addingTimeInterval(-1_200)),
        AttentionSession(
          id: "conv_docs", title: "Draft the 0.9 release notes", serverURL: serverURL,
          reason: .unread(count: 3), updatedAt: now.addingTimeInterval(-3_600)),
      ], unreadCount: 1)
  }
}

/// Republishes observed reads on the next main-actor turn to avoid mutating status items mid-layout.
@Observable
final class DeferredObservedValue<Value: Equatable> {
  private(set) var value: Value
  @ObservationIgnored private let read: () -> Value

  init(_ read: @escaping () -> Value) {
    self.read = read
    value = read()
    observe()
  }

  private func observe() {
    let current = withObservationTracking(read) { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    if current != value { value = current }
  }
}
