import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentStores

/// Shows or hides the key window's core inspector.
struct CoreDebugToggle {
  let toggle: () -> Void
}

extension NativeViewContext {
  private enum CoreDebug: NativeContextKey {
    static let defaultValue: CoreDebugToggle? = nil
  }
  var coreDebug: CoreDebugToggle? {
    get { self[CoreDebug.self] }
    set { self[CoreDebug.self] = newValue }
  }
}

/// Debug > Show Core Inspector (Option-Shift-Command-D). The menu exists in Debug builds, and in
/// any build launched with `-OmnigentDebugMenu YES`.
struct DebugCommands {
  @WindowCommandValue(\.coreDebug) private var coreDebug

  static var isEnabled: Bool {
    #if DEBUG
      isEnabled(isDebugBuild: true, defaults: .standard)
    #else
      isEnabled(isDebugBuild: false, defaults: .standard)
    #endif
  }

  /// Whether the Debug menu shows.
  /// - Parameters:
  ///   - isDebugBuild: Whether this is a Debug build.
  ///   - defaults: Where `-OmnigentDebugMenu YES` lands.
  /// - Returns: `true` in a Debug build, and elsewhere only when the launch asked.
  static func isEnabled(isDebugBuild: Bool, defaults: UserDefaults) -> Bool {
    isDebugBuild || defaults.bool(forKey: "OmnigentDebugMenu")
  }

  func menu() -> NSMenu {
    DesktopMenu("Debug") { menu in
      menu.desktopAction(
        "Show Core Inspector", key: "d",
        modifiers: [.command, .option, .shift], perform: coreDebug?.toggle)
    }
  }
}

/// A plain view of what the Rust core reports: the connection phase, the session list and the
/// rows of the selected conversation. A diagnostic, reachable only from the Debug menu.
final class CoreDebugView: NativeLayoutView {
  private let store: ConnectionStore
  private let status = DebugStatus()
  private let current = DebugStatus()
  private let sessions = NativeListView<Int, String>(style: .plain, rowHeight: .fixed(40))
  private let transcript = NativeListView<Int, String>(style: .plain)
  private let sessionsEmpty = DebugEmptyView()
  private let transcriptEmpty = DebugEmptyView()
  private let content = NativeStack()
  private let connection = NativeObservation()
  private let list = NativeObservation()
  private let conversation = NativeObservation()
  private let measure = CoreDebugRow()
  private var selection: String?
  private var visibleByID: [String: SessionSummary] = [:]
  private var rowsByID: [String: Row] = [:]
  private var syncingSessions = false

  init(connection store: ConnectionStore) {
    self.store = store
    super.init(frame: .zero)
    status.heading.setAccessibilityIdentifier("debug.phase")
    current.subtitle.setAccessibilityIdentifier("debug.conversation.status")
    configureSessions()
    configureTranscript()
    content.append(status)
    content.append(sessions, fixed: 180)
    content.append(current)
    content.append(transcript, share: 1)
    addSubview(content)
    connection.observe { [weak self] in
      self?.status.show(
        "Core: \(Self.describe(store.phase))",
        subtitle: "Updates socket: \(Self.describe(store.updatesLink))",
        issues: store.issues.suffix(3).map(\.error.message))
    }
    list.observe { [weak self] in self?.showSessions() }
    select(UserDefaults.standard.string(forKey: "OmnigentCoreDebugSession"))
  }

  private func configureSessions() {
    sessions.tableView.setAccessibilityIdentifier("debug.sessions")
    sessions.scrollView?.borderType = .lineBorder
    sessions.selectionMode = .single(allowsEmpty: true)
    sessions.emptyView = sessionsEmpty
    sessions.makeRow = { _ in CoreDebugRow() }
    sessions.configureRow = { [weak self] view, id, _ in
      guard let session = self?.visibleByID[id], let row = view as? CoreDebugRow else { return }
      row.update(session)
    }
    sessions.onSelectionChanged = { [weak self] selected in
      guard let self, !self.syncingSessions else { return }
      let next = selected.first
      if next != self.selection { self.select(next) }
    }
  }

  private func configureTranscript() {
    transcript.tableView.setAccessibilityIdentifier("debug.rows")
    transcript.scrollView?.borderType = .lineBorder
    transcript.highlightStyle = .none
    transcript.emptyView = transcriptEmpty
    transcript.rowHeight = .measured(estimated: 40) { [weak self] id, width in
      guard let self, let row = self.rowsByID[id] else { return 40 }
      self.measure.update(row)
      return self.measure.contentSizeThatFits(width: max(1, width - 8)).height
    }
    transcript.makeRow = { _ in CoreDebugRow() }
    transcript.configureRow = { [weak self] view, id, _ in
      guard let row = self?.rowsByID[id], let cell = view as? CoreDebugRow else { return }
      cell.update(row)
    }
  }

  private func showSessions() {
    syncingSessions = true
    defer { syncingSessions = false }
    let visible = store.sessionList.visible
    visibleByID = Dictionary(
      visible.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    sessionsEmpty.show(
      store.sessionList.isLoaded
        ? (visible.isEmpty ? "No sessions" : nil)
        : "Loading sessions", progress: !store.sessionList.isLoaded)
    sessions.apply(rows: visible.map(\.id))
    let target: Set<String> =
      if let selection, visibleByID[selection] != nil { [selection] } else { [] }
    sessions.setSelection(target)
  }

  private func select(_ id: String?) {
    if let selection, selection != id { store.closeConversation(selection) }
    if selection != id {
      if let id { _ = store.conversation(id) }
      store.setView(sessionID: id, focused: true)
    }
    selection = id
    showSessions()
    conversation.observe { [weak self] in
      guard let self else { return }
      showConversation(id.flatMap { self.store.conversations[$0] })
    }
  }

  private func showConversation(_ conversation: ConversationStore?) {
    current.isHidden = conversation == nil
    transcriptEmpty.show(conversation == nil ? "Select a session" : nil)
    if let conversation {
      current.show(
        conversation.header?.title ?? conversation.sessionID,
        subtitle: "stream \(Self.describe(conversation.link)), "
          + "status \(conversation.header.map { "\($0.status)" } ?? "unknown"), "
          + "\(conversation.rows.count) rows, revision \(conversation.revision)",
        issues: conversation.errors.suffix(3).map(\.message))
    }
    let rows = conversation?.rows ?? []
    rowsByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    transcript.apply(rows: rows.map(\.id))
    transcript.invalidateRowHeights()
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    content.preferredSize(in: limit)
  }
}

private final class DebugStatus: NativeLayoutView {
  let heading = NSTextField(wrappingLabelWithString: "")
  let subtitle = NSTextField(wrappingLabelWithString: "")
  let issues = NSTextField(wrappingLabelWithString: "")
  let content = NativeStack(spacing: 3, insets: ContentInsets(8))

  override init(frame: NSRect) {
    super.init(frame: frame)
    heading.font = .preferredFont(forTextStyle: .headline)
    subtitle.font = .preferredFont(forTextStyle: .caption1)
    subtitle.textColor = .secondaryLabelColor
    issues.font = subtitle.font
    issues.textColor = .systemRed
    for label in [heading, subtitle, issues] { content.append(label) }
    addSubview(content)
  }

  func show(_ title: String, subtitle: String, issues: [String]) {
    heading.stringValue = title
    self.subtitle.stringValue = subtitle
    self.issues.stringValue = issues.joined(separator: "\n")
    self.issues.isHidden = issues.isEmpty
    content.needsLayout = true
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    content.preferredSize(in: limit)
  }
}

private final class DebugEmptyView: NativeLayoutView {
  private let info = NSTextField(labelWithString: "")
  private let progress = NSProgressIndicator()
  private let overlay = NativeStack(.horizontal, spacing: 8)

  override init(frame: NSRect) {
    super.init(frame: frame)
    progress.style = .spinning
    progress.controlSize = .small
    info.textColor = .secondaryLabelColor
    overlay.append(progress, fixed: 16)
    overlay.append(info)
    overlay.isHidden = true
    addSubview(overlay)
  }

  func show(_ title: String?, progress loading: Bool = false) {
    overlay.isHidden = title == nil
    info.stringValue = title ?? ""
    progress.isHidden = !loading
    if loading { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let size = overlay.contentSizeThatFits(width: rect.width)
    overlay.place(
      in: CGRect(
        x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
        width: size.width, height: size.height))
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The upper and lower tables use separate pools of reusable cells.
final class CoreDebugRow: NativeLayoutView {
  private let heading = NSTextField(labelWithString: "")
  private let detail = NSTextField(wrappingLabelWithString: "")
  private let content = NativeStack(spacing: 2, insets: ContentInsets(3))

  override init(frame: NSRect) {
    super.init(frame: frame)
    heading.lineBreakMode = .byTruncatingTail
    content.append(heading)
    content.append(detail)
    addSubview(content)
  }

  func update(_ session: SessionSummary) {
    setAccessibilityIdentifier("debug.session.\(session.id)")
    heading.stringValue = session.title
    detail.maximumNumberOfLines = 1
    detail.font = .preferredFont(forTextStyle: .caption1)
    detail.textColor = .secondaryLabelColor
    detail.stringValue = "\(session.status) - \(session.agentName)"
    content.needsLayout = true
  }

  func update(_ row: Row) {
    setAccessibilityIdentifier("debug.row.\(row.id)")
    let font = NSFont.preferredFont(forTextStyle: .caption1)
    let title = NSMutableAttributedString(
      string: "\(row.role)",
      attributes: [.font: NSFont.boldSystemFont(ofSize: font.pointSize)])
    if let activity = row.activity {
      title.append(
        NSAttributedString(
          string: "  \(activity.kind): \(activity.title)",
          attributes: [.font: font]))
    }
    if row.isStreaming {
      title.append(
        NSAttributedString(
          string: "  streaming",
          attributes: [.font: font, .foregroundColor: NSColor.systemOrange]))
    }
    heading.attributedStringValue = title
    detail.stringValue = row.text
    detail.maximumNumberOfLines = 8
    detail.isSelectable = true
    content.needsLayout = true
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    content.preferredSize(in: limit)
  }
}

extension CoreDebugView {
  static func describe(_ phase: ConnectionPhase) -> String {
    switch phase {
    case .disconnected: "disconnected"
    case .discovering(let url): "discovering \(url)"
    case .signInRequired(let url, _, _, let methods, _): "sign-in required at \(url) (\(methods))"
    case .signingIn(let url): "signing in to \(url)"
    case .awaitingBrowserLogin(let url, _): "waiting for browser sign-in at \(url)"
    case .connecting(let url): "connecting to \(url)"
    case .connected(let server): "connected to \(server.baseUrl) as \(server.userId)"
    case .failed(let url, let error): "failed \(url): \(error.message)"
    }
  }

  static func describe(_ state: LinkState) -> String {
    switch state {
    case .idle: "idle"
    case .connecting: "connecting"
    case .live: "live"
    case .reconnecting(let reason, let failures, let delay):
      "reconnecting in \(delay) ms after \(failures) failures: \(reason.message)"
    case .closed: "closed"
    case .stopped: "stopped"
    case .failed(let error): "failed: \(error.message)"
    }
  }
}
