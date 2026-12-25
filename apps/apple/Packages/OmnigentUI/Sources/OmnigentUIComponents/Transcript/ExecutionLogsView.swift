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
  public func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let sessionID = NativeValue.local(source.sessions.first?.id ?? "")
    let mode = NativeValue.local(0)
    let line = hRow(Gap.small, insets: .init(10))
    if source.sessions.count > 1 {
      let picker = observing(
        { sessionID.value },
        { selected in
          let title = source.sessions.first { $0.id == selected }?.title ?? "Session"
          return contentMenu(title, symbol: "chevron.down", iconOnly: false, in: ctx) {
            source.sessions.map { opt in
              let sym = opt.id == sessionID.value ? "checkmark" : opt.isMain ? "bubble.left" : "cpu"
              return .item(opt.title, symbol: sym) { sessionID.value = opt.id }
            }
          }.named("execution-logs-session")
        })
      line.append(picker, share: 1)
    } else {
      line.appendSpace()
    }
    if source.stream != nil {
      let segs = ContentSegments("View", labels: ["Items", "SSE"], selection: mode, in: ctx)
      line.append(segs.named("execution-logs-mode"))
    }
    line.append(ContentAction("Done", in: ctx, action: close))
    let body = ObservedContent {
      let session = sessionID.value
      if mode.value == 1, let stream = source.stream {
        return ExecutionStreamLogView(sessionID: session, read: stream).makeView(in: ctx)
      }
      let reader = LogPageReader(source: source, sessionID: session)
      let table = ExecutionLogList(stream: false, in: ctx)
      table.identify("execution-logs")
      (reader.table, table.more) = (table, { reader.loadMore() })
      table.follow { await reader.follow() }
      return table
    }
    return NativeStack.columnFilling([line], fill: body)
  }
}
private final class LogPageReader {
  let (source, sessionID): (ExecutionLogSource, String)
  weak var table: ExecutionLogList?
  private var (items, cursor) = ([] as [ExecutionLogItem], nil as String?)
  private var (pages, loading, pageRead) = (0, false, nil as Task<Void, Never>?)
  init(source: ExecutionLogSource, sessionID: String) {
    (self.source, self.sessionID) = (source, sessionID)
  }
  func follow() async {
    guard let ctx = table?.context else { return }
    table?.empty = LoadingCaptionView(title: "Loading…")
    defer { pageRead?.cancel() }
    while !Task.isCancelled {
      if !loading { await read(in: ctx, append: false) }
      repeat {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
      } while !source.isRunning()
    }
  }
  func loadMore() {
    guard let ctx = table?.context, !loading, cursor != nil else { return }
    pageRead?.cancel()
    pageRead = Task { [weak self] in await self?.read(in: ctx, append: true) }
  }
  private func read(in ctx: TabCtx, append: Bool) async {
    guard !Task.isCancelled, !loading else { return }
    loading = true
    defer { loading = false }
    var (partial, position, count) = ([] as [ExecutionLogItem], append ? cursor : nil, 0)
    repeat {
      let response = await source.read(sessionID, position)
      guard !Task.isCancelled else { return }
      switch response {
      case .success(let page):
        (partial, count) = (partial + page.items, count + 1)
        position = page.next != position ? page.next : nil
      case .failure(let err):
        table?.showFailure(err.message) { [weak self] in
          guard let self else { return }
          self.pageRead = Task { await self.read(in: ctx, append: append) }
        }
        return
      }
    } while !append && count < pages && position != nil
    (cursor, pages) = (position, append ? pages + count : count)
    if append { partial = items + partial }
    table?.empty = ctx.note("No Items", "doc.text")
    table?.clearFailure()
    guard partial != items || (cursor != nil) != table?.hasMore else { return }
    items = partial
    table?.hasMore = cursor != nil
    let rows = items.enumerated().map {
      ExecutionLogList.Entry(
        number: UInt64($0 + 1), timestamp: nil, compact: $1.compact, pretty: $1.pretty)
    }
    table?.replace(rows)
  }
}
private final class ExecutionLogList: NativeSlot {
  struct Entry {
    let number: UInt64
    let timestamp: String?
    let compact, pretty: String
  }
  let context: TabCtx
  private let (stream, message): (Bool, NativeSlot)
  private let list: NativeListView<Int, UInt64>
  private var (entries, entriesByNumber) = ([] as [Entry], [:] as [UInt64: Entry])
  private var (opened, heights, lastWidth) = (Set<UInt64>(), [:] as [UInt64: CGFloat], CGFloat(0))
  private var (watcher, hasFailure) = (nil as Task<Void, Never>?, false)
  var empty: NativeView? { didSet { list.emptyView = hasFailure && entries.isEmpty ? nil : empty } }
  var more: (() -> Void)?
  var hasMore = false
  private static let collapsedHeight: CGFloat = platformValue(mac: 30, ios: 44)
  init(stream: Bool, in ctx: TabCtx) {
    (self.stream, self.context, message) = (stream, ctx, NativeSlot())
    list = NativeListView(style: .plain, scrolls: true, rowHeight: .fixed(Self.collapsedHeight))
    super.init(frame: .zero)
    list.configureNonSelectable(separators: platformValue(mac: false, ios: true))
    list.allowsInnerControlFocus = true
    list.rowHeight = .measured(estimated: Self.collapsedHeight) { [weak self] number, width in
      self?.height(for: number, width: width) ?? Self.collapsedHeight
    }
    list.makeRow = { _ in NativeSlot() }
    list.configureRow = { [weak self] view, number, _ in
      if let self, let slot = view as? NativeSlot { slot.content = cell(for: number) }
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
    content = NativeStack.columnFilling([message], fill: list)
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
    let text = "Failed to Load Items\n\(failure)"
    let caption = context.note(text, "exclamationmark.triangle", color: context.tint(Theme.failure))
    message.content = NativeStack.spread(
      caption, [ContentAction("Retry", in: context, action: retry)], spacing: 8, insets: .init(10))
    if entries.isEmpty { list.emptyView = nil }
  }
  func clearFailure() { (hasFailure, message.content, list.emptyView) = (false, nil, empty) }
  func replace(_ rows: [Entry]) {
    (entries, entriesByNumber) = (rows, rows.keyed(by: \.number))
    heights.removeAll(keepingCapacity: true)
    if !opened.isEmpty { opened.formIntersection(rows.map(\.number)) }
    list.emptyView = hasFailure && rows.isEmpty ? nil : empty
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
    let font = monoFont(context.font(.callout).pointSize)
    let title = "#\(entry.number)" + (entry.timestamp.map { " \($0)" } ?? "")
    let icon = contentIcon(expanded ? "chevron.down" : "chevron.right", size: 12)
    let lbl = contentLabel(title, font: font, color: .secondaryText, lines: 1)
    let line = hRow(6, insets: .edges(12, 0), [icon, lbl])
    if !expanded { line.append(contentLabel(entry.compact, font: font, lines: 1), share: 1) }
    let action = PressableContent(line, label: title, in: context) { [weak self] in
      guard let self, entriesByNumber[entry.number] != nil else { return }
      opened.toggle(entry.number)
      heights[entry.number] = nil
      if let slot = list.visibleRowView(for: entry.number) as? NativeSlot {
        slot.content = cell(for: entry.number)
      }
      list.invalidateRowHeights([entry.number])
    }
    action.button.identify(stream ? "execution-log-event" : "execution-log-entry")
    let col = vCol(0)
    col.append(action, fixed: Self.collapsedHeight)
    if expanded {
      col.append(vCol(0, insets: .edges(18, 4), [NativeSelectableText(entry.pretty, font: font)]))
    }
    return col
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
  func makeView(in ctx: TabCtx) -> NativeView {
    let table = ExecutionLogList(stream: true, in: ctx)
    table.identify("execution-logs-stream")
    let note = "No SSE Events Yet\nEvents are captured while the agent runs."
    table.empty = ctx.note(note, "dot.radiowaves.left.and.right")
    table.follow { [weak table] in
      var events: [ExecutionStreamEvent] = []
      while !Task.isCancelled {
        let incoming = read(sessionID, events.last?.index)
        if !incoming.isEmpty {
          events = Self.merged(events, incoming)
          let rows = events.map {
            ExecutionLogList.Entry(
              number: $0.index &+ 1, timestamp: Self.time($0.receivedAt), compact: $0.compact,
              pretty: $0.pretty)
          }
          table?.replace(rows)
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
    let fmt = DateFormatter()
    (fmt.locale, fmt.dateFormat) = (Locale(identifier: "en_US_POSIX"), "HH:mm:ss.SSS")
    return fmt
  }()
}
extension AgentInfo {
  func popoverView(in ctx: TabCtx) -> NativeView {
    let col = vCol(Gap.medium, insets: .large, [ctx.text(name, style: .headline)])
    if !tools.isEmpty {
      col.append(ctx.formHeading("Tools"))
      let chips = tools.map { ctx.note($0, "wrench.and.screwdriver") }
      col.append(FlowLayout(spacing: Gap.extraSmall, views: chips))
    }
    if !policies.isEmpty {
      col.append(ctx.formHeading("Policies"))
      for pol in policies { col.append(ctx.note(pol, "hand.raised")) }
    }
    return NativeScrollPane(content: SizedContent(col, width: 300))
  }
}
/// Sample session console for the demo workspace.
public struct TerminalPlaceholderView {
  private let harness: String?
  /// Creates the placeholder for `harness`.
  public init(harness: String?) { self.harness = harness }
  /// The mock terminal.
  public func makeView(in ctx: NativeViewContext) -> NativeView {
    let name = HarnessAppearance(harness: harness).label
    let lines: [(String, NativeColor)] = [
      ("\u{256D}\u{2500} \(name) \u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}\u{2500}", .cyan),
      ("\u{2502} cwd: /workspace/omnigent", .gray),
      ("\u{2570}\(String(repeating: "\u{2500}", count: 10))", .cyan), ("", .white),
      ("> refactor the token refresh and add tests", .white), ("", .white),
      ("\u{25CF} Read(client-core/crates/omnigent-core/src/auth/refresh.rs)", .green),
      ("  \u{23BF} Read 182 lines", .gray),
      ("\u{25CF} Bash(cargo test -p omnigent-core auth)", .green),
      ("  \u{23BF} test result: FAILED. 41 passed; 1 failed", .red),
      ("\u{25CF} Update(auth/refresh.rs)", .green), ("  \u{23BF} +4 -3", .gray), ("", .white),
      ("\u{2733} Re-running the expiry test\u{2026} (esc to interrupt)", .orange), ("", .white),
      ("Terminal surface placeholder. The app supplies the real terminal view.", .gray),
    ]
    let font = NativeFont.monospaced(size: ctx.font(.callout).pointSize)
    let labels = lines.map {
      contentLabel($0.0.isEmpty ? " " : $0.0, font: font, color: $0.1, selectable: true)
    }
    let body = NativeScrollPane(content: vCol(Gap.tiny, insets: .large, labels))
    body.setSurface(background: NativeColor(hex: 0x141419))
    body.describeContent("Terminal placeholder for \(name)")
    return body
  }
}
