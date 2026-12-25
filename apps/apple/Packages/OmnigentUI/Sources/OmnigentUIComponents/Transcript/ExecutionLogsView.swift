import CoreGraphics
public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One raw item in a session's execution log.
nonisolated public struct ExecutionLogItem: Hashable, Sendable {
  /// Its id, when it has one.
  public var id: String?
  /// The item on one line.
  public var compact: String
  /// The item indented.
  public var pretty: String

  /// Creates an execution log item.
  public init(id: String?, compact: String, pretty: String) {
    (self.id, self.compact, self.pretty) = (id, compact, pretty)
  }
}

/// A page of execution log items with its continuation cursor.
nonisolated public struct ExecutionLogPage: Hashable, Sendable {
  /// The items.
  public var items: [ExecutionLogItem]
  /// Where the next page starts; `nil` on the last.
  public var next: String?

  /// Creates a page of execution log items.
  public init(items: [ExecutionLogItem], next: String?) { (self.items, self.next) = (items, next) }
}

/// Where the execution logs come from: the session and its sub-agents, read a page at a time.
public struct ExecutionLogSource {
  /// A session whose items can be read.
  public struct Session: Hashable, Identifiable {
    /// Its id.
    public var id: String
    /// "main", or the sub-agent's title.
    public var title: String
    /// The session itself, not a sub-agent.
    public var isMain: Bool

    /// Creates a log session descriptor.
    public init(id: String, title: String, isMain: Bool) {
      (self.id, self.title, self.isMain) = (id, title, isMain)
    }
  }

  /// The session first, then its sub-agents.
  public var sessions: [Session]
  /// Reads a session's page after a cursor: the page, or why it failed.
  public var read: @MainActor (String, String?) async -> Result<ExecutionLogPage, LogReadFailure>
  /// The session's agent is working, so the items are read again every few seconds.
  public var isRunning: @MainActor () -> Bool
  /// Reads live stream events after an index, or `nil` to offer only stored items.
  public var stream: (@MainActor (String, UInt64?) -> [ExecutionStreamEvent])?

  /// Creates an execution log source.
  public init(
    sessions: [Session],
    read: @escaping @MainActor (String, String?) async -> Result<ExecutionLogPage, LogReadFailure>,
    isRunning: @escaping @MainActor () -> Bool,
    stream: (@MainActor (String, UInt64?) -> [ExecutionStreamEvent])? = nil
  ) {
    (self.sessions, self.read, self.isRunning, self.stream) = (sessions, read, isRunning, stream)
  }
}

/// Failure returned when reading session logs or cost metadata.
nonisolated public struct LogReadFailure: Error, Hashable, Sendable {
  /// What to show.
  public var message: String

  /// Creates a log read failure.
  public init(message: String) { self.message = message }
}

/// Session execution logs panel displaying stored raw JSON items and optional live SSE events.
public struct ExecutionLogsView {
  private let source: ExecutionLogSource
  private let close: @MainActor () -> Void

  /// Creates the viewer with its log source and dismissal action.
  public init(source: ExecutionLogSource, close: @escaping @MainActor () -> Void) {
    (self.source, self.close) = (source, close)
  }

  /// Builds the session selector, mode switch and log rows.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let column = NativeStack(.vertical, spacing: Theme.Spacing.small)
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(10), alignment: .center)
    let sessionID = NativeValue.local(source.sessions.first?.id ?? "")
    let mode = NativeValue.local(0)
    if source.sessions.count > 1 {
      line.append(
        ObservedContent {
          sessionID.value
        } render: { selected in
          let title = source.sessions.first { $0.id == selected }?.title ?? "Session"
          return contentMenu(title, symbol: "chevron.down", iconOnly: false, in: context) {
            source.sessions.map { option in
              .action(
                .init(
                  title: option.title,
                  symbol: option.id == sessionID.value
                    ? "checkmark" : option.isMain ? "bubble.left" : "cpu"
                ) { sessionID.value = option.id })
            }
          }.named("execution-logs-session")
        }, share: 1)
    } else {
      line.appendSpace()
    }
    if source.stream != nil {
      line.append(
        ContentSegments("View", labels: ["Items", "SSE"], selection: mode, in: context).named(
          "execution-logs-mode"))
    }
    line.append(ContentAction("Done", in: context, action: close))
    column.append(line)
    column.append(
      ObservedContent {
        let session = sessionID.value
        if mode.value == 1, let stream = source.stream {
          return ExecutionStreamLogView(sessionID: session, read: stream).makeView(in: context)
        }
        let reader = LogPageReader(source: source, sessionID: session)
        let table = ExecutionLogList(stream: false, in: context)
        table.identify("execution-logs")
        reader.table = table
        table.more = { reader.loadMore() }
        table.follow { await reader.follow() }
        return table
      }, share: 1)
    return column
  }
}

private final class LogPageReader {
  let source: ExecutionLogSource
  let sessionID: String
  weak var table: ExecutionLogList?
  private var items: [ExecutionLogItem] = []
  private var cursor: String?
  private var pages = 0
  private var loading = false
  private var pageRead: Task<Void, Never>?
  init(source: ExecutionLogSource, sessionID: String) {
    (self.source, self.sessionID) = (source, sessionID)
  }
  func follow() async {
    guard let context = table?.context else { return }
    table?.empty = LoadingCaptionView(title: "Loading…")
    defer { pageRead?.cancel() }
    while !Task.isCancelled {
      if !loading { await read(in: context, append: false) }
      repeat {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
      } while !source.isRunning()
    }
  }
  func loadMore() {
    guard let context = table?.context, !loading, cursor != nil else { return }
    pageRead?.cancel()
    pageRead = Task { [weak self] in await self?.read(in: context, append: true) }
  }
  private func read(in context: NativeViewContext, append: Bool) async {
    guard !Task.isCancelled, !loading else { return }
    loading = true
    defer { loading = false }
    var partial: [ExecutionLogItem] = []
    var position = append ? cursor : nil
    var count = 0
    repeat {
      let response = await source.read(sessionID, position)
      guard !Task.isCancelled else { return }
      switch response {
      case .success(let page):
        partial += page.items
        position = page.next != position ? page.next : nil
        count += 1
      case .failure(let error):
        table?.showFailure(error.message) { [weak self] in
          guard let self else { return }
          self.pageRead = Task { await self.read(in: context, append: append) }
        }
        return
      }
    } while !append && count < pages && position != nil
    cursor = position
    pages = append ? pages + count : count
    if append { partial = items + partial }
    table?.empty = contentCaption("No Items", symbol: "doc.text", in: context)
    table?.clearFailure()
    guard partial != items || (cursor != nil) != table?.hasMore else { return }
    items = partial
    table?.hasMore = cursor != nil
    table?.replace(
      items.enumerated().map { index, item in
        .init(number: UInt64(index + 1), timestamp: nil, compact: item.compact, pretty: item.pretty)
      })
  }
}

final class ExecutionLogList: NativeSlot {
  struct Entry {
    let number: UInt64
    let timestamp: String?
    let compact: String
    let pretty: String
  }
  let context: NativeViewContext
  private let stream: Bool
  private let message = NativeSlot(frame: .zero)
  private let list: NativeListView<Int, UInt64>
  private var entries = [Entry]()
  private var entriesByNumber = [UInt64: Entry]()
  private var opened = Set<UInt64>()
  private var heights = [UInt64: CGFloat]()
  private var lastWidth: CGFloat = 0
  private var watcher: Task<Void, Never>?
  private var storedEmpty: NativeView?
  private var hasFailure = false
  var empty: NativeView? {
    get { storedEmpty }
    set {
      storedEmpty = newValue
      list.emptyView = hasFailure && entries.isEmpty ? nil : newValue
    }
  }
  var more: (() -> Void)?
  var hasMore = false
  #if os(macOS)
    private static let collapsedHeight: CGFloat = 30
    private func configurePlatformList() {}
  #else
    private static let collapsedHeight: CGFloat = 44
    private func configurePlatformList() { list.showsSeparators = true }
  #endif

  init(stream: Bool, in context: NativeViewContext) {
    (self.stream, self.context) = (stream, context)
    list = NativeListView(style: .plain, scrolls: true, rowHeight: .fixed(Self.collapsedHeight))
    super.init(frame: .zero)
    (list.selectionMode, list.highlightStyle, list.allowsInnerControlFocus) = (.none, .none, true)
    configurePlatformList()
    list.rowHeight = .measured(estimated: Self.collapsedHeight) { [weak self] number, width in
      self?.height(for: number, width: width) ?? Self.collapsedHeight
    }
    list.makeRow = { _ in NativeSlot(frame: .zero) }
    list.configureRow = { [weak self] view, number, _ in
      guard let self, let slot = view as? NativeSlot else { return }
      slot.content = cell(for: number)
    }
    list.onRowDisplayed = { [weak self] number in
      guard let self, hasMore, number == entries.last?.number else { return }
      Task { [weak self] in self?.more?() }
    }
    list.onWidthChanged = { [weak self] _, width in
      guard let self, lastWidth != width else { return }
      lastWidth = width
      heights.removeAll(keepingCapacity: true)
    }
    let columnView = NativeStack(.vertical)
    columnView.append(message)
    columnView.append(list, share: 1)
    content = columnView
  }
  required init?(coder: NSCoder) { nil }
  func follow(_ read: @escaping @MainActor () async -> Void) {
    attachmentDidChange = { [weak self] mounted in
      self?.watcher?.cancel()
      self?.watcher = mounted ? Task { await read() } : nil
    }
  }
  func showFailure(_ failure: String, retry: @escaping @MainActor () -> Void) {
    hasFailure = true
    let line = NativeStack(.horizontal, spacing: 8, insets: .init(10), alignment: .center)
    line.append(
      contentCaption(
        "Failed to Load Items\n\(failure)", symbol: "exclamationmark.triangle", in: context,
        color: Theme.failure.resolve(in: context)), share: 1)
    line.append(ContentAction("Retry", in: context, action: retry))
    message.content = line
    if entries.isEmpty { list.emptyView = nil }
  }
  func clearFailure() {
    hasFailure = false
    message.content = nil
    list.emptyView = storedEmpty
  }
  func replace(_ rows: [Entry]) {
    entries = rows
    entriesByNumber = Dictionary(
      rows.map { ($0.number, $0) }, uniquingKeysWith: { _, latest in latest })
    heights.removeAll(keepingCapacity: true)
    if !opened.isEmpty { opened.formIntersection(rows.map(\.number)) }
    list.emptyView = hasFailure && rows.isEmpty ? nil : storedEmpty
    list.apply(rows: rows.map(\.number))
    if stream && !rows.isEmpty { Task { [weak self] in self?.list.scrollToBottom() } }
  }
  private func height(for number: UInt64, width: CGFloat) -> CGFloat {
    guard opened.contains(number) else { return Self.collapsedHeight }
    if let cached = heights[number] { return cached }
    guard let view = cell(for: number) else { return Self.collapsedHeight }
    let measured = view.contentSizeThatFits(width: max(1, width)).height
    heights[number] = measured
    return measured
  }
  private func cell(for number: UInt64) -> NativeView? {
    guard let entry = entriesByNumber[number] else { return nil }
    let expanded = opened.contains(entry.number)
    let line = NativeStack(
      .horizontal, spacing: 6, insets: .init(horizontal: 12, vertical: 0), alignment: .center)
    let font = NativeFont.monospacedSystemFont(
      ofSize: context.font(.callout).pointSize, weight: .regular)
    line.append(contentIcon(expanded ? "chevron.down" : "chevron.right", size: 12))
    let title = "#\(entry.number)" + (entry.timestamp.map { " \($0)" } ?? "")
    line.append(contentLabel(title, font: font, color: .secondaryText, lines: 1))
    if !expanded { line.append(contentLabel(entry.compact, font: font, lines: 1), share: 1) }
    let action = PressableContent(line, label: title, in: context) { [weak self] in
      self?.toggle(entry.number)
    }
    action.button.identify(stream ? "execution-log-event" : "execution-log-entry")
    let column = NativeStack(.vertical)
    column.append(action, fixed: Self.collapsedHeight)
    if expanded {
      let detail = NativeSelectableText(entry.pretty, font: font)
      column.append(
        NativeStack(.vertical, insets: .init(horizontal: 18, vertical: 4), views: [detail]))
    }
    return column
  }
  private func toggle(_ number: UInt64) {
    guard entriesByNumber[number] != nil else { return }
    if !opened.insert(number).inserted { opened.remove(number) }
    heights[number] = nil
    if let slot = list.visibleRowView(for: number) as? NativeSlot {
      slot.content = cell(for: number)
    }
    list.invalidateRowHeights([number])
  }
}

/// Live execution stream entry emitted for a session.
nonisolated public struct ExecutionStreamEvent: Hashable, Sendable, Identifiable {
  /// Its place in the session's log, from 0.
  public var index: UInt64
  /// When it arrived.
  public var receivedAt: Date
  /// The event on one line.
  public var compact: String
  /// The event indented.
  public var pretty: String

  /// Its place in the log.
  public var id: UInt64 { index }

  /// Creates a stream log event.
  public init(index: UInt64, receivedAt: Date, compact: String, pretty: String) {
    (self.index, self.receivedAt, self.compact, self.pretty) = (index, receivedAt, compact, pretty)
  }
}

struct ExecutionStreamLogView {
  let sessionID: String
  let read: @MainActor (String, UInt64?) -> [ExecutionStreamEvent]
  static let limit = 500
  func makeView(in context: NativeViewContext) -> NativeView {
    let table = ExecutionLogList(stream: true, in: context)
    table.identify("execution-logs-stream")
    table.empty = contentCaption(
      "No SSE Events Yet\nEvents are captured while the agent runs.",
      symbol: "dot.radiowaves.left.and.right", in: context)
    table.follow { [weak table] in
      var events = [ExecutionStreamEvent]()
      while !Task.isCancelled {
        let incoming = read(sessionID, events.last?.index)
        if !incoming.isEmpty {
          events = Self.merged(events, incoming)
          table?.replace(
            events.map { event in
              .init(
                number: event.index &+ 1, timestamp: Self.time(event.receivedAt),
                compact: event.compact, pretty: event.pretty)
            })
        }
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
    }
    return table
  }
  static func merged(_ shown: [ExecutionStreamEvent], _ newer: [ExecutionStreamEvent])
    -> [ExecutionStreamEvent]
  {
    guard let first = newer.first else { return shown }
    let restarted = shown.last.map { first.index <= $0.index } ?? false
    return Array(((restarted ? [] : shown) + newer).suffix(limit))
  }
  static func time(_ date: Date) -> String { timeFormatter.string(from: date) }
  private static let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss.SSS"
    return formatter
  }()
}

struct TerminalPane {
  let status: TerminalStatus
  var keepsPanes = false
  let resume: (@MainActor () -> Void)?
  var showsPanes: Bool { status == .ready || status == .none || keepsPanes }
  func stateView(in context: NativeViewContext) -> NativeView? {
    let column = NativeStack(.vertical, spacing: Theme.Spacing.medium, alignment: .center)
    column.appendSpace()
    switch status {
    case .ready, .none: return nil
    case .startingUp(let stage):
      column.append(LoadingCaptionView(title: stage.map { "\($0)…" } ?? "Starting up…"))
      column.append(context.formDetail("The terminal will connect automatically."))
      column.identify("terminal-starting")
    case .sandboxOffline, .harnessNotRunning, .resuming:
      let sandbox = status != .harnessNotRunning
      for view in [
        contentIcon("powersleep", size: 32), contentLabel(message, font: context.font(.headline)),
        context.formDetail(
          sandbox
            ? "Resume it to reconnect the terminal."
            : "Resume the session to reconnect the terminal."),
      ] { column.append(view) }
      if let resume {
        let button = ContentAction(
          status == .resuming ? "Resuming…" : resumeTitle, in: context, action: resume)
        button.isEnabled = status != .resuming
        column.append(button)
      }
      column.identify("terminal-offline")
    }
    column.appendSpace()
    return column
  }
  func band(in context: NativeViewContext) -> NativeView? {
    guard showsPanes, status != .ready, status != .none else { return nil }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: Theme.Spacing.small), alignment: .center)
    row.appendSpace()
    if status == .sandboxOffline || status == .harnessNotRunning {
      row.append(contentCaption(message, symbol: "powersleep", in: context))
      if let resume { row.append(ContentAction(resumeTitle, in: context, action: resume)) }
    } else {
      row.append(LoadingCaptionView(title: status == .resuming ? "Resuming…" : "Starting up…"))
    }
    row.appendSpace()
    return NativeStack(.vertical, views: [row, contentDivider()]).named("terminal-state-band")
  }
  private var message: String {
    status == .harnessNotRunning ? "The harness is not running." : "The sandbox is offline."
  }
  private var resumeTitle: String {
    status == .sandboxOffline ? "Resume sandbox" : "Resume session"
  }
}

struct AgentInfoPopover {
  let info: AgentInfo
  func makeView(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large),
      views: [contentLabel(info.name, font: context.font(.headline))])
    if !info.tools.isEmpty {
      column.append(context.formHeading("Tools"))
      column.append(
        FlowLayout(
          spacing: Theme.Spacing.extraSmall,
          views: info.tools.map {
            contentCaption($0, symbol: "wrench.and.screwdriver", in: context)
          }))
    }
    if !info.policies.isEmpty {
      column.append(context.formHeading("Policies"))
      for policy in info.policies {
        column.append(contentCaption(policy, symbol: "hand.raised", in: context))
      }
    }
    return NativeScrollPane(content: SizedContent(column, width: 300))
  }
}

/// Sample session console for the demo workspace.
public struct TerminalPlaceholderView {
  private let harness: String?

  /// Creates the placeholder for `harness`.
  public init(harness: String?) { self.harness = harness }

  /// The mock terminal.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let name = HarnessAppearance(harness: harness).label
    let lines: [(String, NativeColor)] = [
      ("\u{256D}\u{2500} \(name) \u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}", .cyan),
      ("\u{2502} cwd: /workspace/omnigent", .gray),
      (
        "\u{2570}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}",
        .cyan
      ), ("", .white), ("> refactor the token refresh and add tests", .white), ("", .white),
      ("\u{25CF} Read(client-core/crates/omnigent-core/src/auth/refresh.rs)", .green),
      ("  \u{23BF} Read 182 lines", .gray),
      ("\u{25CF} Bash(cargo test -p omnigent-core auth)", .green),
      ("  \u{23BF} test result: FAILED. 41 passed; 1 failed", .red),
      ("\u{25CF} Update(auth/refresh.rs)", .green), ("  \u{23BF} +4 -3", .gray), ("", .white),
      ("\u{2733} Re-running the expiry test\u{2026} (esc to interrupt)", .orange), ("", .white),
      ("Terminal surface placeholder. The app supplies the real terminal view.", .gray),
    ]
    let font = NativeFont.monospaced(size: context.font(.callout).pointSize)
    let column = NativeStack(
      .vertical, spacing: Theme.Spacing.tiny, insets: .init(Theme.Spacing.large),
      views: lines.map {
        contentLabel($0.0.isEmpty ? " " : $0.0, font: font, color: $0.1, selectable: true)
      })
    let body = NativeScrollPane(content: column)
    body.setSurface(background: NativeColor(hex: 0x141419))
    body.describeContent("Terminal placeholder for \(name)")
    return body
  }
}
