import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentStores

struct CoreDebugToggle { let toggle: () -> Void }

extension NativeViewContext {
  private enum CoreDebug: NativeContextKey { static let defaultValue: CoreDebugToggle? = nil }
  var coreDebug: CoreDebugToggle? {
    get { self[CoreDebug.self] }
    set { self[CoreDebug.self] = newValue }
  }
}

struct DebugCommands {
  @WindowCommandValue(\.coreDebug) private var coreDebug
  static var isEnabled: Bool {
    #if DEBUG
      isEnabled(isDebugBuild: true, defaults: .standard)
    #else
      isEnabled(isDebugBuild: false, defaults: .standard)
    #endif
  }
  static func isEnabled(isDebugBuild: Bool, defaults: UserDefaults) -> Bool {
    isDebugBuild || defaults.bool(forKey: "OmnigentDebugMenu")
  }
  func menu() -> NSMenu {
    DesktopMenu("Debug") {
      $0.desktopAction(
        "Show Core Inspector", key: "d", modifiers: [.command, .option, .shift],
        perform: coreDebug?.toggle)
    }
  }
}

class DebugStackView: NativeLayoutView {
  let content: NativeStack
  init(spacing: CGFloat = 0, insets: ContentInsets = .zero) {
    content = NativeStack(spacing: spacing, insets: insets)
    super.init(frame: .zero)
    addSubview(content)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    content.preferredSize(in: limit)
  }
}

final class CoreDebugView: DebugStackView {
  private let store: ConnectionStore
  private let status = DebugStatus()
  private let current = DebugStatus()
  private let sessions = NativeListView<Int, String>(style: .plain, rowHeight: .fixed(40))
  private let transcript = NativeListView<Int, String>(style: .plain)
  private let sessionsEmpty = DebugEmptyView()
  private let transcriptEmpty = DebugEmptyView()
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
    super.init()
    status.heading.setAccessibilityIdentifier("debug.phase")
    current.subtitle.setAccessibilityIdentifier("debug.conversation.status")
    configureTable(sessions, id: "debug.sessions", empty: sessionsEmpty) { [weak self] row, id in
      if let session = self?.visibleByID[id] { row.update(session) }
    }
    sessions.selectionMode = .single(allowsEmpty: true)
    sessions.onSelectionChanged = { [weak self] selected in
      guard let self, !syncingSessions, selected.first != selection else { return }
      select(selected.first)
    }
    configureTable(transcript, id: "debug.rows", empty: transcriptEmpty) { [weak self] row, id in
      if let item = self?.rowsByID[id] { row.update(item) }
    }
    transcript.highlightStyle = .none
    transcript.rowHeight = .measured(estimated: 40) { [weak self] id, width in
      guard let self, let row = rowsByID[id] else { return 40 }
      measure.update(row)
      return measure.contentSizeThatFits(width: max(1, width - 8)).height
    }
    content.append(status)
    content.append(sessions, fixed: 180)
    content.append(current)
    content.append(transcript, share: 1)
    connection.observe { [weak self] in
      self?.status.show(
        "Core: \(Self.describe(store.phase))",
        subtitle: "Updates socket: \(Self.describe(store.updatesLink))",
        issues: store.issues.suffix(3).map(\.error.message))
    }
    list.observe { [weak self] in self?.showSessions() }
    select(UserDefaults.standard.string(forKey: "OmnigentCoreDebugSession"))
  }

  private func configureTable(
    _ table: NativeListView<Int, String>, id: String, empty: NSView,
    configure: @escaping (CoreDebugRow, String) -> Void
  ) {
    table.tableView.setAccessibilityIdentifier(id)
    table.scrollView?.borderType = .lineBorder
    (table.emptyView, table.makeRow) = (empty, { _ in CoreDebugRow() })
    table.configureRow = { view, rowID, _ in
      if let row = view as? CoreDebugRow { configure(row, rowID) }
    }
  }
  private static func index<Item>(_ items: [Item], id: (Item) -> String) -> [String: Item] {
    Dictionary(items.map { (id($0), $0) }, uniquingKeysWith: { _, latest in latest })
  }
  private func showSessions() {
    syncingSessions = true
    defer { syncingSessions = false }
    let visible = store.sessionList.visible
    visibleByID = Self.index(visible, id: \.id)
    sessionsEmpty.show(
      store.sessionList.isLoaded ? (visible.isEmpty ? "No sessions" : nil) : "Loading sessions",
      progress: !store.sessionList.isLoaded)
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
      showConversation(id.flatMap { store.conversations[$0] })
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
    rowsByID = Self.index(rows, id: \.id)
    transcript.apply(rows: rows.map(\.id))
    transcript.invalidateRowHeights()
    invalidateMeasurement()
  }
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

private final class DebugStatus: DebugStackView {
  let heading = NSTextField.make(wrapping: true, font: .preferredFont(forTextStyle: .headline))
  let subtitle = NSTextField.make(
    wrapping: true, font: .preferredFont(forTextStyle: .caption1), color: .secondaryLabelColor)
  let issues = NSTextField.make(
    wrapping: true, font: .preferredFont(forTextStyle: .caption1), color: .systemRed)

  init() {
    super.init(spacing: 3, insets: ContentInsets(8))
    for label in [heading, subtitle, issues] { content.append(label) }
  }
  func show(_ title: String, subtitle: String, issues: [String]) {
    (heading.stringValue, self.subtitle.stringValue) = (title, subtitle)
    self.issues.stringValue = issues.joined(separator: "\n")
    self.issues.isHidden = issues.isEmpty
    content.needsLayout = true
    invalidateMeasurement()
  }
}

private final class DebugEmptyView: NativeLayoutView {
  private let info = NSTextField.make(color: .secondaryLabelColor)
  private let progress = NSProgressIndicator.smallSpinner()
  private let overlay = NativeStack(.horizontal, spacing: 8)

  override init(frame: NSRect) {
    super.init(frame: frame)
    overlay.append(progress, fixed: 16)
    overlay.append(info)
    overlay.isHidden = true
    addSubview(overlay)
  }
  func show(_ title: String?, progress loading: Bool = false) {
    (overlay.isHidden, info.stringValue, progress.isHidden) = (title == nil, title ?? "", !loading)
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

final class CoreDebugRow: DebugStackView {
  private let heading = NSTextField.make()
  private let detail = NSTextField.make(wrapping: true)

  init() {
    super.init(spacing: 2, insets: ContentInsets(3))
    heading.lineBreakMode = .byTruncatingTail
    content.append(heading)
    content.append(detail)
  }
  func update(_ session: SessionSummary) {
    setAccessibilityIdentifier("debug.session.\(session.id)")
    (heading.stringValue, detail.maximumNumberOfLines) = (session.title, 1)
    detail.font = .preferredFont(forTextStyle: .caption1)
    detail.textColor = .secondaryLabelColor
    detail.stringValue = "\(session.status) - \(session.agentName)"
    content.needsLayout = true
  }
  func update(_ row: Row) {
    setAccessibilityIdentifier("debug.row.\(row.id)")
    let font = NSFont.preferredFont(forTextStyle: .caption1)
    let title = NSMutableAttributedString(
      string: "\(row.role)", attributes: [.font: NSFont.boldSystemFont(ofSize: font.pointSize)])
    if let activity = row.activity {
      title.append(
        NSAttributedString(
          string: "  \(activity.kind): \(activity.title)", attributes: [.font: font]))
    }
    if row.isStreaming {
      title.append(
        NSAttributedString(
          string: "  streaming", attributes: [.font: font, .foregroundColor: NSColor.systemOrange]))
    }
    heading.attributedStringValue = title
    (detail.stringValue, detail.maximumNumberOfLines, detail.isSelectable) = (row.text, 8, true)
    content.needsLayout = true
  }
}
