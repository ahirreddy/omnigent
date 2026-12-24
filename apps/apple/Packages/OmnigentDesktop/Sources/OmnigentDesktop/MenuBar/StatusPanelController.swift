public import AppKit
public import Foundation
public import Observation
public import OmnigentPlatform

/// Native controls for the status popover, created only while the panel is in use.
final class StatusPanelController: NSViewController {
  private let desktop: DesktopController
  private let sessions: (any MenuBarSessionSource)?
  var openWorkspace: (ServerWindowID) -> Void
  var showSettings: () -> Void
  private let column = NSStackView()
  private let badge = NSTextField(labelWithString: "")
  private let serverRow = ServiceRow(title: "Local Server")
  private let hostRow = ServiceRow(title: "Host on This Mac")
  private let attention = NSStackView()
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
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 8
    column.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
    column.widthAnchor.constraint(equalToConstant: 340).isActive = true
    view = column

    let title = NSTextField(labelWithString: "Omnigent")
    title.font = .systemFont(ofSize: 16, weight: .semibold)
    badge.font = .preferredFont(forTextStyle: .caption1)
    badge.textColor = .controlAccentColor
    add(NSStackView(views: [title, NSView(), badge]))
    addServices()
    if sessions != nil {
      divide()
      let heading = NSTextField(labelWithString: String(localized: "Needs Attention"))
      heading.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
      heading.textColor = .secondaryLabelColor
      add(heading)
      attention.orientation = .vertical
      attention.alignment = .leading
      attention.spacing = 3
      add(attention)
      updateAttention([])
    }
    divide()
    action("New Session", image: "square.and.pencil") { [weak self] in self?.newSession() }
    action("Open Omnigent", image: "macwindow") { [weak self] in self?.openOmnigent() }
    if desktop.localServer.capability.isAvailable {
      action("Show Server Logs", image: "text.alignleft") { [weak self] in
        guard let self else { return }
        desktop.showServerLogs(openServerWindow: openWorkspace)
      }
    }
    action("Settings…", image: "gearshape") { [weak self] in
      NSApp.activate()
      self?.showSettings()
    }
    divide()
    action("Quit Omnigent", image: "power") { NSApp.terminate(nil) }
    observe()
  }

  private func addServices() {
    let manager = desktop.localServer
    if case .unavailable(let reason) = manager.capability {
      let explanation = NSTextField(wrappingLabelWithString: reason.explanation)
      explanation.textColor = .secondaryLabelColor
      add(explanation)
    } else {
      add(serverRow)
      add(hostRow)
      serverRow.button.invoke = {
        if manager.server.canStop {
          LocalServerActions.stopServer(manager)
        } else if manager.server.canStart {
          LocalServerActions.startServer(manager)
        }
      }
      hostRow.button.invoke = { [weak self] in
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

  private func observe() {
    let manager = desktop.localServer
    let (server, host, defaultURL, count, rows) = withObservationTracking {
      (
        manager.server, manager.host, desktop.preferences.defaultServerURL,
        sessions?.unreadCount ?? 0, sessions.map { Array($0.sessionsNeedingAttention.prefix(6)) }
      )
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    badge.stringValue = count > 0 ? String(localized: "\(count) need you") : ""
    badge.isHidden = count == 0
    if manager.capability.isAvailable {
      serverRow.apply(
        tone: server.tone, summary: server.summary, startTitle: "Start", canStart: server.canStart,
        canStop: server.canStop)
      hostRow.apply(
        tone: host.tone, summary: host.summary, startTitle: "Start…",
        canStart: host.canStart && (server.endpoint?.url ?? defaultURL) != nil,
        canStop: host.canStop)
      if host.canStop {
        hostRow.button.setAccessibilityLabel(String(localized: "Stop hosting"))
      } else {
        hostRow.button.setAccessibilityLabel(hostRow.button.title)
      }
    }
    if let rows, rows != attentionRows {
      attentionRows = rows
      updateAttention(rows)
    }
    let size = column.fittingSize
    if preferredContentSize != size { preferredContentSize = size }
  }

  private func updateAttention(_ rows: [AttentionSession]) {
    for old in attention.arrangedSubviews { old.removeFromSuperview() }
    if rows.isEmpty {
      let quiet = NSTextField(labelWithString: String(localized: "Nothing needs you right now."))
      quiet.textColor = .secondaryLabelColor
      attention.addArrangedSubview(quiet)
      return
    }
    for session in rows {
      let button = PanelButton()
      let detail = session.panelDetail
      button.configure(title: session.title, symbol: session.panelSymbol) { [weak self] in
        NSApp.activate()
        self?.desktop.router.open(.conversation(sessionID: session.id), onServer: session.serverURL)
      }
      let title = NSMutableAttributedString(string: session.title + "\n")
      title.append(
        NSAttributedString(
          string: detail,
          attributes: [
            .font: NSFont.preferredFont(forTextStyle: .caption1),
            .foregroundColor: NSColor.secondaryLabelColor,
          ]))
      button.attributedTitle = title
      button.cell?.wraps = true
      button.cell?.lineBreakMode = .byTruncatingTail
      button.setAccessibilityLabel(session.title)
      button.setAccessibilityHelp(detail)
      button.image?.isTemplate = true
      button.symbolConfiguration = NSImage.SymbolConfiguration(hierarchicalColor: session.panelTint)
      attention.addArrangedSubview(button)
      button.widthAnchor.constraint(equalTo: attention.widthAnchor).isActive = true
      button.heightAnchor.constraint(equalToConstant: 36).isActive = true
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

  private func action(
    _ title: String.LocalizationValue, image: String, perform: @escaping () -> Void
  ) {
    let button = PanelButton()
    button.configure(title: String(localized: title), symbol: image, perform: perform)
    add(button)
    column.setCustomSpacing(2, after: button)
  }

  private func add(_ row: NSView) {
    column.addArrangedSubview(row)
    row.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -28).isActive = true
  }

  private func divide() {
    let separator = NSBox()
    separator.boxType = .separator
    add(separator)
  }
}

final class PanelButton: NSButton {
  var invoke: (() -> Void)?

  func configure(title: String, symbol: String, perform: @escaping () -> Void) {
    self.title = title
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    imagePosition = .imageLeading
    alignment = .left
    bezelStyle = .accessoryBarAction
    showsBorderOnlyWhileMouseInside = true
    target = self
    action = #selector(pressed)
    invoke = perform
  }

  @objc func pressed() { invoke?() }
}

final class ServiceRow: NSStackView {
  let button = PanelButton()
  private let dot = NSImageView()
  private let summary = NSTextField(wrappingLabelWithString: "")

  init(title: String.LocalizationValue) {
    super.init(frame: .zero)
    let label = NSTextField(labelWithString: String(localized: title))
    label.font = .preferredFont(forTextStyle: .headline)
    summary.font = .preferredFont(forTextStyle: .callout)
    summary.maximumNumberOfLines = 3
    summary.isSelectable = true
    let text = NSStackView(views: [label, summary])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 2
    summary.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
    text.setHuggingPriority(.defaultLow, for: .horizontal)
    dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
    dot.setAccessibilityElement(false)
    dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
    dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
    button.bezelStyle = .push
    button.target = button
    button.action = #selector(PanelButton.pressed)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    for view in [dot, text, button] { addArrangedSubview(view) }
    alignment = .centerY
    spacing = 8
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func height(at width: CGFloat) -> CGFloat {
    let available = max(1, width - button.fittingSize.width - 24)
    if summary.preferredMaxLayoutWidth != available { summary.preferredMaxLayoutWidth = available }
    return fittingSize.height
  }

  func apply(
    tone: LocalServiceTone, summary: String, startTitle: String.LocalizationValue,
    canStart: Bool, canStop: Bool
  ) {
    dot.contentTintColor = tone.color
    if self.summary.stringValue != summary { self.summary.stringValue = summary }
    self.summary.textColor = tone == .bad ? .systemRed : .secondaryLabelColor
    button.title = canStop ? String(localized: "Stop") : String(localized: startTitle)
    button.isEnabled = canStart || canStop
  }
}

extension AttentionSession {
  fileprivate var panelDetail: String {
    let description =
      switch reason {
      case .awaitingInput: String(localized: "Waiting for your answer")
      case .failed: String(localized: "Turn failed")
      case .unread(let count):
        if count == 1 {
          String(localized: "1 unread")
        } else {
          String(localized: "\(count) unread")
        }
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
    case .unread: .controlAccentColor
    }
  }
}

/// The menu bar icon follows service and unread state independently of workspace layout.
@MainActor
public final class OmnigentStatusItem: NSObject, NSPopoverDelegate {
  private let desktop: DesktopController
  private let sessions: (any MenuBarSessionSource)?
  private let openWorkspace: (ServerWindowID) -> Void
  private let showSettings: () -> Void
  private var visibility: NSKeyValueObservation?
  private(set) var item: NSStatusItem?
  private(set) var panel: NSPopover?
  private var label: MenuBarLabelState?

  /// Installs the item when the user's menu bar preference is enabled.
  public init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)? = nil,
    openWorkspace: @escaping (ServerWindowID) -> Void, showSettings: @escaping () -> Void
  ) {
    self.desktop = desktop
    self.sessions = sessions
    self.openWorkspace = openWorkspace
    self.showSettings = showSettings
    super.init()
    observe()
  }

  isolated deinit {
    visibility?.invalidate()
    if let item { NSStatusBar.system.removeStatusItem(item) }
  }

  private func observe() {
    let state = withObservationTracking {
      guard desktop.localServerPreferences.showsMenuBarExtra else {
        return nil as MenuBarLabelState?
      }
      return OmnigentMenuBarLabel.state(for: desktop, sessions: sessions)
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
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

  /// A new status-item press can open a panel as soon as dismissal starts.
  public func popoverWillClose(_ notification: Notification) {
    if notification.object as? NSPopover === panel { panel = nil }
  }
}

/// The status item and popover used by the app and the desktop example.
public typealias OmnigentMenuBarExtra = OmnigentStatusItem

extension OmnigentStatusItem {
  /// The system may write the same insertion state more than once.
  static func isInserted(_ preferences: LocalServerPreferences) -> NativeValue<Bool> {
    NativeValue(
      get: { preferences.showsMenuBarExtra },
      set: { if preferences.showsMenuBarExtra != $0 { preferences.showsMenuBarExtra = $0 } })
  }
}

/// What the menu bar icon shows.
nonisolated struct MenuBarLabelState: Equatable, Sendable {
  /// Whether the local server is running.
  var isServerRunning: Bool
  /// Sessions that need the user.
  var unreadCount: Int
}

/// The icon in the menu bar, with the unread count when there is one.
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
    button.setAccessibilityLabel(
      count > 0 ? String(localized: "Omnigent, \(count) need you") : "Omnigent")
  }

  /// Reusing the same image avoids another layout of the system status bar.
  static func icon(isServerRunning: Bool) -> NSImage {
    isServerRunning ? running : stopped
  }

  private static let running = symbol("circle.hexagongrid.fill")
  private static let stopped = symbol("circle.hexagongrid")

  private static func symbol(_ name: String) -> NSImage {
    let image = NSImage(systemSymbolName: name, accessibilityDescription: "Omnigent") ?? NSImage()
    image.isTemplate = true
    return image
  }
}

/// A standalone host for the status panel and its controller.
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    panel.preferredContentSize
  }
}

/// A conversation the menu bar extra lists because it needs the user.
nonisolated public struct AttentionSession: Identifiable, Hashable, Sendable {
  /// Why it needs attention.
  public enum Reason: Hashable, Sendable {
    /// An agent asked a question or for approval.
    case awaitingInput
    /// The last turn failed.
    case failed
    /// It has unread activity.
    case unread(count: Int)
  }

  /// The session ID, the `/c/<id>` path component.
  public var id: String
  /// Its title.
  public var title: String
  /// The full server URL including any workspace mount.
  public var serverURL: URL
  /// Why it is listed.
  public var reason: Reason
  /// When it last changed.
  public var updatedAt: Date

  /// Creates a session row.
  /// - Parameters:
  ///   - id: Session ID.
  ///   - title: Title.
  ///   - serverURL: Server URL.
  ///   - reason: Why it is listed.
  ///   - updatedAt: Last change.
  public init(id: String, title: String, serverURL: URL, reason: Reason, updatedAt: Date) {
    self.id = id
    self.title = title
    self.serverURL = serverURL
    self.reason = reason
    self.updatedAt = updatedAt
  }
}

/// What the menu bar extra shows about sessions. The app's stores conform with an `@Observable`
/// type so the menu updates live; `FakeMenuBarSessionSource` stands in until they do.
public protocol MenuBarSessionSource: AnyObject, Observable {
  /// Sessions that need the user, most urgent first.
  var sessionsNeedingAttention: [AttentionSession] { get }
  /// Sessions that need the user (pending decisions they can answer) across every connected
  /// server, shown next to the menu bar icon. The same number as the Dock badge.
  var unreadCount: Int { get }
}

/// A settable source for previews, the example app and tests.
@Observable
public final class FakeMenuBarSessionSource: MenuBarSessionSource {
  /// Sessions that need the user.
  public var sessionsNeedingAttention: [AttentionSession]
  /// Unread conversations.
  public var unreadCount: Int

  /// Creates a source.
  /// - Parameters:
  ///   - sessions: Sessions that need the user.
  ///   - unreadCount: Unread conversations.
  public init(sessions: [AttentionSession] = [], unreadCount: Int = 0) {
    sessionsNeedingAttention = sessions
    self.unreadCount = unreadCount
  }

  /// Three representative sessions on `serverURL`.
  /// - Parameters:
  ///   - serverURL: Their server.
  ///   - now: The reference time.
  /// - Returns: A populated source.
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

/// A value read from observable sources and republished one main-actor turn after they change,
/// never in the middle of the change. The menu bar icon reads it: a window's views mutate its
/// sources from their update callbacks during layout, and AppKit throws when the status item's
/// image changes then.
@Observable
final class DeferredObservedValue<Value: Equatable> {
  /// The latest value read.
  private(set) var value: Value
  @ObservationIgnored private let read: () -> Value

  /// Reads the value now and starts following its sources.
  /// - Parameter read: Computes the value from observable state.
  init(_ read: @escaping () -> Value) {
    self.read = read
    value = read()
    observe()
  }

  private func observe() {
    let current = withObservationTracking(read) { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    if current != value {
      value = current
    }
  }
}
