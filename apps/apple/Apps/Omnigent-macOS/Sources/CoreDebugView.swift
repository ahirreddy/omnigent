import AppKit
import Foundation
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalUI
import OmnigentUIComponents
import OmnigentWorkspaceUI

struct CoreDebugToggle { let toggle: () -> Void }
struct HostManagerAction {
  let open: @MainActor () -> Void
  init(server: URL, in context: NativeViewContext) {
    let connect: (@MainActor () async -> String?)? =
      if let act = context.useThisMachine { { await act(server) } } else { nil }
    open = {
      context.presentSheet("Manage Hosts", size: CGSize(width: 720, height: 600), showsDone: false)
      { sheet in
        ConnectHostSheet(
          serverURL: server.absoluteString, useThisMachine: connect, close: sheet.dismiss
        ).makeView(in: sheet)
      }
    }
  }
}

extension NativeViewContext {
  private enum CoreDebugKey: NativeContextKey { static let defaultValue: CoreDebugToggle? = nil }
  private enum HostManagerKey: NativeContextKey {
    static let defaultValue: HostManagerAction? = nil
  }
  var coreDebug: CoreDebugToggle? {
    get { self[CoreDebugKey.self] }
    set { self[CoreDebugKey.self] = newValue }
  }
  var showHostManager: HostManagerAction? {
    get { self[HostManagerKey.self] }
    set { self[HostManagerKey.self] = newValue }
  }
}

struct DesktopMenuCommands {
  @WindowCommandValue(\.showHostManager) private var showHostManager
  @WindowCommandValue(\.serverWindow) private var serverWindow
  @WindowCommandValue(\.transcriptWindow) private var transcript
  @WindowCommandValue(\.transcriptFind) private var chatFind
  @WindowCommandValue(\.tabCommands) private var tabs
  let actions: DesktopCommandActions
  static func action(if enabled: Bool, _ perform: @escaping @MainActor () -> Void)
    -> (@MainActor () -> Void)?
  { enabled ? perform : nil }
  func install(services: AppServices) {
    let workspace = OmnigentCommands(
      context: { [weak services] in
        guard var ctx = NativeViewContext.activeWorkspace else { return nil }
        ctx.tabCommands = services?.menuTabCommands(in: NSApp.keyWindow) ?? ctx.tabCommands
        return ctx
      }, closeWindow: { NSApp.keyWindow?.performClose(nil) })
    var additions = OmnigentDesktopCommands.Additions()
    additions.file = { menu in
      workspace.append(.newTab, to: menu)
      if AppEdition.current == .developerID {
        menu.desktopAction("Manage Hosts…", perform: showHostManager?.open)
      }
      menu.addItem(.separator())
      workspace.append(.close, to: menu)
    }
    additions.view = { menu in
      menu.addItem(.separator())
      TranscriptCommands(textSizeShortcuts: serverWindow?.actions.zoom == nil).append(to: menu)
      let enabled =
        transcript != nil || serverWindow?.actions.zoom != nil
        || TerminalSurfaceController.focusedSurface != nil
      menu.desktopAction(
        "Reset Text Size", key: "0", modifiers: .control,
        perform: Self.action(if: enabled) {
          if let terminal = TerminalSurfaceController.focusedSurface {
            terminal.perform("reset_font_size")
          } else if let zoom = serverWindow?.actions.zoom {
            zoom.reset()
          } else {
            transcript?.resetTextSize()
          }
        })
      menu.desktopAction(
        "Show Browser", key: "b", modifiers: [.command, .option], perform: tabs?.openBrowser)
      workspace.append(.sessionList, to: menu)
      workspace.append(.split, to: menu)
    }
    additions.menus =
      [
        BrowserTabMenu(includesFindAndZoom: false) {
          NativeViewContext.activeWorkspace?.activeBrowserTab
        },
        workspace.menu("Tab", groups: [.tabs, .aliases]),
        workspace.menu("Navigate", groups: [.navigate]),
        workspace.menu("Conversation", groups: [.conversation]),
      ] + (DebugCommands.isEnabled ? [DebugCommands().menu()] : [])
    OmnigentDesktopCommands(
      actions: actions,
      find: {
        if let table = DataTableFindActions.active(in: NSApp.keyWindow) {
          return ServerWindowRoot.find(table)
        }
        guard let search = chatFind else { return nil }
        return ServerWindowActions.Find(
          show: { search.show(selection: ServerWindowActions.Find.selectedText) },
          next: { search.step(forward: true) }, previous: { search.step(forward: false) },
          useSelection: {
            if let text = ServerWindowActions.Find.selectedText { search.show(selection: text) }
          })
      }
    ).install(including: additions)
  }
}

struct DebugCommands {
  @WindowCommandValue(\.coreDebug) private var coreDebug
  static var isEnabled: Bool {
    #if DEBUG
      true
    #else
      UserDefaults.standard.bool(forKey: "OmnigentDebugMenu")
    #endif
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
  private let (status, current, measure) = (DebugStatus(), DebugStatus(), CoreDebugRow())
  private let (sessions, transcript) = (
    NativeListView<Int, String>(style: .plain, rowHeight: .fixed(40)),
    NativeListView<Int, String>(style: .plain)
  )
  private let (sessionsEmpty, transcriptEmpty) = (DebugEmptyView(), DebugEmptyView())
  private let (connection, list, conversation) = (
    NativeObservation(), NativeObservation(), NativeObservation()
  )
  private var (selection, syncingSessions): (String?, Bool) = (nil, false)
  private var (visibleByID, rowsByID): ([String: OmnigentCoreFFI.SessionSummary], [String: OmnigentCoreFFI.Row]) = ([:], [:])
  init(connection store: ConnectionStore) {
    self.store = store
    super.init()
    status.heading.setAccessibilityIdentifier("debug.phase")
    current.subtitle.setAccessibilityIdentifier("debug.conversation.status")
    func setup(
      _ table: NativeListView<Int, String>, _ id: String, _ empty: NSView,
      _ update: @escaping (CoreDebugRow, String) -> Void
    ) {
      table.tableView.setAccessibilityIdentifier(id)
      table.scrollView?.borderType = .lineBorder
      (table.emptyView, table.makeRow) = (empty, { _ in CoreDebugRow() })
      table.configureRow = { view, id, _ in if let row = view as? CoreDebugRow { update(row, id) } }
    }
    setup(sessions, "debug.sessions", sessionsEmpty) { [weak self] row, id in
      if let item = self?.visibleByID[id] { row.update(item) }
    }
    sessions.selectionMode = .single(allowsEmpty: true)
    sessions.onSelectionChanged = { [weak self] selected in
      if let self, !syncingSessions, selected.first != selection { select(selected.first) }
    }
    setup(transcript, "debug.rows", transcriptEmpty) { [weak self] row, id in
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
    sessions.setSelection(selection.flatMap { visibleByID[$0] != nil ? [$0] : nil } ?? [])
  }
  private func select(_ id: String?) {
    if selection != id {
      if let selection { store.closeConversation(selection) }
      if let id { _ = store.conversation(id) }
      store.setView(sessionID: id, focused: true)
    }
    selection = id
    showSessions()
    conversation.observe { [weak self] in
      guard let self else { return }
      let conv = id.flatMap { store.conversations[$0] }
      current.isHidden = conv == nil
      transcriptEmpty.show(conv == nil ? "Select a session" : nil)
      if let conv {
        current.show(
          conv.header?.title ?? conv.sessionID,
          subtitle: "stream \(Self.describe(conv.link)), "
            + "status \(conv.header.map { "\($0.status)" } ?? "unknown"), "
            + "\(conv.rows.count) rows, revision \(conv.revision)",
          issues: conv.errors.suffix(3).map(\.message))
      }
      let rows = conv?.rows ?? []
      rowsByID = Self.index(rows, id: \.id)
      transcript.apply(rows: rows.map(\.id))
      transcript.invalidateRowHeights()
      invalidateMeasurement()
    }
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
    (heading.stringValue, self.subtitle.stringValue, self.issues.stringValue) = (
      title, subtitle, issues.joined(separator: "\n")
    )
    self.issues.isHidden = issues.isEmpty
    content.needsLayout = true
    invalidateMeasurement()
  }
}

private final class DebugEmptyView: NativeLayoutView {
  private let (info, progress, overlay) = (
    NSTextField.make(color: .secondaryLabelColor), NSProgressIndicator.smallSpinner(),
    NativeStack(.horizontal, spacing: 8)
  )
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
        x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width,
        height: size.height))
  }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class CoreDebugRow: DebugStackView {
  private let (heading, detail) = (NSTextField.make(), NSTextField.make(wrapping: true))
  init() {
    super.init(spacing: 2, insets: ContentInsets(3))
    heading.lineBreakMode = .byTruncatingTail
    content.append(heading)
    content.append(detail)
  }
  func update(_ session: OmnigentCoreFFI.SessionSummary) {
    setAccessibilityIdentifier("debug.session.\(session.id)")
    (heading.stringValue, detail.maximumNumberOfLines, detail.font, detail.textColor) = (
      session.title, 1, .preferredFont(forTextStyle: .caption1), .secondaryLabelColor
    )
    detail.stringValue = "\(session.status) - \(session.agentName)"
    content.needsLayout = true
  }
  func update(_ row: OmnigentCoreFFI.Row) {
    setAccessibilityIdentifier("debug.row.\(row.id)")
    let font = NSFont.preferredFont(forTextStyle: .caption1)
    let title = NSMutableAttributedString(
      string: "\(row.role)", attributes: [.font: NSFont.boldSystemFont(ofSize: font.pointSize)])
    if let act = row.activity {
      title.append(
        NSAttributedString(string: "  \(act.kind): \(act.title)", attributes: [.font: font]))
    }
    if row.isStreaming {
      title.append(
        NSAttributedString(
          string: "  streaming", attributes: [.font: font, .foregroundColor: NSColor.systemOrange]))
    }
    (heading.attributedStringValue, detail.stringValue, detail.maximumNumberOfLines) = (
      title, row.text, 8
    )
    detail.isSelectable = true
    content.needsLayout = true
  }
}
