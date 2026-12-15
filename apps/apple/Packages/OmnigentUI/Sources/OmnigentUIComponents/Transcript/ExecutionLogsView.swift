public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One stored item, as raw JSON.
nonisolated public struct ExecutionLogItem: Hashable, Sendable {
  /// Its id, when it has one.
  public var id: String?
  /// The item on one line.
  public var compact: String
  /// The item indented.
  public var pretty: String

  /// Creates an item.
  /// - Parameters:
  ///   - id: Its id.
  ///   - compact: One line.
  ///   - pretty: Indented.
  public init(id: String?, compact: String, pretty: String) {
    self.id = id
    self.compact = compact
    self.pretty = pretty
  }
}

/// A page of items, oldest first.
nonisolated public struct ExecutionLogPage: Hashable, Sendable {
  /// The items.
  public var items: [ExecutionLogItem]
  /// Where the next page starts; `nil` on the last.
  public var next: String?

  /// Creates a page.
  /// - Parameters:
  ///   - items: The items.
  ///   - next: The next page's start.
  public init(items: [ExecutionLogItem], next: String?) {
    self.items = items
    self.next = next
  }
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

    /// Creates a session.
    /// - Parameters:
    ///   - id: Its id.
    ///   - title: Its title.
    ///   - isMain: The session itself.
    public init(id: String, title: String, isMain: Bool) {
      self.id = id
      self.title = title
      self.isMain = isMain
    }
  }

  /// The session first, then its sub-agents.
  public var sessions: [Session]
  /// Reads a session's page after a cursor: the page, or why it failed.
  public var read: @MainActor (String, String?) async -> Result<ExecutionLogPage, LogReadFailure>
  /// The session's agent is working, so the items are read again every few seconds.
  public var isRunning: @MainActor () -> Bool
  /// Reads the events a session's live stream delivered after an index; `nil` offers only the
  /// stored items.
  public var stream: (@MainActor (String, UInt64?) -> [ExecutionStreamEvent])?

  /// Creates a source.
  /// - Parameters:
  ///   - sessions: The session and its sub-agents.
  ///   - read: Reads a page.
  ///   - isRunning: The agent is working.
  ///   - stream: Reads the live stream's events.
  public init(
    sessions: [Session],
    read: @escaping @MainActor (String, String?) async -> Result<ExecutionLogPage, LogReadFailure>,
    isRunning: @escaping @MainActor () -> Bool,
    stream: (@MainActor (String, UInt64?) -> [ExecutionStreamEvent])? = nil
  ) {
    self.sessions = sessions
    self.read = read
    self.isRunning = isRunning
    self.stream = stream
  }
}

/// Why items could not be read.
nonisolated public struct LogReadFailure: Error, Hashable, Sendable {
  /// What to show.
  public var message: String

  /// Creates a failure.
  /// - Parameter message: What to show.
  public init(message: String) { self.message = message }
}

/// A session's execution logs (the web's `ExecutionLogsPanel`): every stored item as raw JSON,
/// numbered from the oldest, one line each until opened, for the session or one of its
/// sub-agents. While the agent works the items are read again every three seconds. The SSE view
/// shows the live stream's events instead.
public struct ExecutionLogsView {
  private let source: ExecutionLogSource
  private let close: @MainActor () -> Void

  /// Creates the viewer with its log source and dismissal action.
  public init(source: ExecutionLogSource, close: @escaping @MainActor () -> Void) {
    self.source = source
    self.close = close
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
        ContentSegments(
          "View", labels: ExecutionLogMode.allCases.map(\.title),
          selection: mode, in: context
        ).named("execution-logs-mode"))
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
    self.source = source
    self.sessionID = sessionID
  }

  func follow() async {
    guard let context = table?.context else { return }
    table?.empty = LoadingCaptionView(title: "Loading…")
    defer { pageRead?.cancel() }
    while !Task.isCancelled {
      if !loading {
        await read(in: context, append: false)
      }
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
