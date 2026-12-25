import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

nonisolated struct ToolEntry: Hashable, Sendable, Identifiable {
  var call: Row?
  var result: Row?
  var isInLiveTurn = false
  var id: String { call?.id ?? result?.id ?? "" }
  var attachments: [Attachment] { (call?.attachments ?? []) + (result?.attachments ?? []) }
  var primary: Row? { call ?? result }
  var isRunning: Bool {
    let latest = result ?? call
    if latest?.isStreaming == true { return true }
    let status = latest?.activity?.status?.lowercased()
    if result == nil, call?.activity?.kind == .toolCall {
      return status == nil || status == "in_progress" || status == "running"
    }
    return status == "in_progress" || status == "running"
  }
  var isFailure: Bool { call?.activity?.isFailure == true || result?.activity?.isFailure == true }
}

nonisolated enum TranscriptItem: Hashable, Sendable, Identifiable {
  case message(Row)
  case tools(id: String, entries: [ToolEntry])
  case activity(Row)
  case toolFragment(ToolRunFragment)
  var id: String {
    switch self {
    case .message(let row), .activity(let row): row.id
    case .toolFragment(let fragment): fragment.id
    case .tools(let id, _): "tools:\(id)"
    }
  }
  var rowIDs: [String] { rows.map(\.id) }
  var rows: [Row] {
    switch self {
    case .message(let row), .activity(let row): [row]
    case .toolFragment(let fragment):
      fragment.entries.flatMap { [$0.call, $0.result].compactMap(\.self) }
    case .tools(_, let entries): entries.flatMap { [$0.call, $0.result].compactMap(\.self) }
    }
  }
}

nonisolated enum TranscriptLayout {
  static let toolKinds: Set<ActivityKind> = [.toolCall, .toolResult, .nativeTool]
  static func items(for rows: [Row]) -> [TranscriptItem] {
    var items: [TranscriptItem] = []
    items.reserveCapacity(rows.count)
    var group: [ToolEntry] = []
    let (results, pairedResultIDs) = pairedResults(rows)
    func flush() {
      let shown = group.filter { !JournalWrite.repeatsMarker($0) }
      if let first = shown.first { items.append(.tools(id: first.id, entries: shown)) }
      group.removeAll(keepingCapacity: true)
    }
    for row in rows where !row.isActivityOnly {
      guard row.role == .tool, let activity = row.activity else {
        flush()
        items.append(row.role == .tool ? .activity(row) : .message(row))
        continue
      }
      guard toolKinds.contains(activity.kind) else {
        flush()
        items.append(.activity(row))
        continue
      }
      if activity.kind == .toolResult {
        if !pairedResultIDs.contains(row.id) { group.append(ToolEntry(call: nil, result: row)) }
      } else {
        group.append(ToolEntry(call: row, result: results[row.id]))
      }
    }
    flush()
    return items
  }
  private static func pairedResults(_ rows: [Row]) -> ([String: Row], Set<String>) {
    var pending: [String: [String: String]] = [:]
    var results: [String: Row] = [:]
    var paired: Set<String> = []
    for row in rows where row.role == .tool && !row.isActivityOnly {
      guard let call = row.callId, let kind = row.activity?.kind else { continue }
      let response = row.responseId ?? ""
      if kind == .toolCall || kind == .nativeTool {
        pending[call, default: [:]][response] = row.id
      } else if kind == .toolResult, let calls = pending[call] {
        let match = calls[response] != nil ? response : calls.count == 1 ? calls.keys.first : nil
        if let match, match == response || match.isEmpty || response.isEmpty,
          let id = pending[call]?.removeValue(forKey: match)
        {
          results[id] = row
          paired.insert(row.id)
          if pending[call]?.isEmpty == true { pending.removeValue(forKey: call) }
        }
      }
    }
    return (results, paired)
  }
}

nonisolated enum JournalWrite {
  static let marked: Set<String> = ["sys_journal_write_status", "sys_journal_write_plan"]
  static func repeatsMarker(_ entry: ToolEntry) -> Bool {
    guard let call = entry.call, call.activity?.kind == .toolCall,
      let name = call.activity?.title, let tool = ownTool(name), marked.contains(tool)
    else { return false }
    guard let result = entry.result else { return entry.isRunning }
    if entry.isFailure { return false }
    return !reportsError(result.activity?.detail("output") ?? result.text)
  }
  static func ownTool(_ name: String) -> String? {
    let bare = name.hasPrefix("mcp__") ? String(name.dropFirst("mcp__".count)) : name
    guard let separator = bare.range(of: "__"), separator.lowerBound > bare.startIndex else {
      return name
    }
    let server = bare[..<separator.lowerBound]
    guard server.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
      return name
    }
    return server == "omnigent" ? ownTool(String(bare[separator.upperBound...])) : nil
  }
  static func reportsError(_ output: String) -> Bool {
    let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.first == "{", let data = text.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    {
      if let error = object["error"] as? String { return !error.isEmpty }
      if object["error"] is [String: Any] { return true }
      return object["error"] as? Bool == true || object["isError"] as? Bool == true
    }
    if text.hasPrefix("<tool_use_error>") { return true }
    let errorLead = /^(?:(?:error|fatal)\s*:|mcp error\b|error (?:executing|calling|running)\b)/
    return text.lowercased().firstMatch(of: errorLead) != nil
  }
}

nonisolated enum DiffLineKind: Hashable, Sendable {
  case added
  case removed
  case context
  case header
}

nonisolated struct DiffSummary: Hashable, Sendable {
  struct Line: Hashable, Sendable {
    let kind: DiffLineKind
    let text: String
  }
  var files: [String]
  var added: Int
  var removed: Int
  var lines: [Line]
  static func find(in text: String) -> Self? {
    if let summary = parse(text) { return summary }
    guard text.first == "{" || text.first == "[", let data = text.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data)
    else { return nil }
    return strings(in: object).lazy.compactMap(parse).first
  }
  private static func strings(in value: Any) -> [String] {
    switch value {
    case let string as String: [string]
    case let array as [Any]: array.flatMap(strings)
    case let dictionary as [String: Any]:
      dictionary.keys.sorted().flatMap { key in
        dictionary[key].map(strings) ?? []
      }
    default: []
    }
  }
  static func parse(_ text: String) -> Self? {
    let isPatch = text.contains("*** Begin Patch")
    let isUnified =
      text.hasPrefix("diff --git") || text.hasPrefix("--- ") || text.contains("\n@@ ")
      || text.hasPrefix("@@ ")
    guard isPatch || isUnified else { return nil }
    var files: [String] = []
    var added = 0
    var removed = 0
    var lines: [Line] = []
    for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(raw)
      if let path = filePath(line) {
        files.append(path)
        lines.append(Line(kind: .header, text: line))
      } else if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff --git")
        || line.hasPrefix("index ") || line.hasPrefix("*** ")
      {
        lines.append(Line(kind: .header, text: line))
      } else if line.hasPrefix("@@") {
        lines.append(Line(kind: .header, text: line))
      } else if line.hasPrefix("+") {
        added += 1
        lines.append(Line(kind: .added, text: line))
      } else if line.hasPrefix("-") {
        removed += 1
        lines.append(Line(kind: .removed, text: line))
      } else {
        lines.append(Line(kind: .context, text: line))
      }
    }
    guard added + removed > 0 else { return nil }
    return Self(files: files, added: added, removed: removed, lines: lines)
  }
  static func filePath(_ line: String) -> String? {
    for prefix in ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "+++ b/"]
    where line.hasPrefix(prefix) { return String(line.dropFirst(prefix.count)) }
    return nil
  }
}

nonisolated enum TurnSegment: Hashable, Sendable, Identifiable {
  case item(TranscriptItem)
  case worked(id: String, responseID: String?, items: [TranscriptItem], isLive: Bool)
  var id: String {
    switch self {
    case .item(let item): item.id
    case .worked(let id, _, _, _): "worked:\(id)"
    }
  }
}

nonisolated enum TurnLayout {
  static func segments(
    _ items: [TranscriptItem], isRunning: Bool, closesLastTurn: Bool = false
  ) -> [TurnSegment] {
    var result: [TurnSegment] = []
    var turn: [TranscriptItem] = []
    func flush(isLast: Bool) {
      guard !turn.isEmpty else { return }
      let isLive = isLast && (isRunning || turn.contains(where: \.isStreaming))
      result += fold(turn, isLive: isLive)
      turn.removeAll(keepingCapacity: true)
    }
    for item in items {
      if item.isTurnBoundary {
        flush(isLast: false)
        result.append(.item(item))
      } else {
        turn.append(item)
      }
    }
    flush(isLast: !closesLastTurn)
    return result
  }

  private enum Piece {
    case visible(TranscriptItem)
    case work([TranscriptItem])
  }
  private static func fold(_ turn: [TranscriptItem], isLive: Bool) -> [TurnSegment] {
    let hasMessage = turn.contains(where: \.isVisibleMessage)
    guard isLive || hasMessage else { return turn.map(TurnSegment.item) }
    guard turn.contains(where: \.isTaskMarker) else { return foldStretch(turn, isLive: isLive) }
    var result: [TurnSegment] = []
    var start = turn.startIndex
    for index in turn.indices where turn[index].isTaskMarker {
      result += foldStretch(Array(turn[start..<index]), isLive: false, showsLatest: false)
      result.append(.item(turn[index]))
      start = index + 1
    }
    return result + foldStretch(Array(turn[start...]), isLive: isLive)
  }
  private static func foldStretch(
    _ turn: [TranscriptItem], isLive: Bool, showsLatest: Bool = true
  ) -> [TurnSegment] {
    let latest = showsLatest ? latestNewsStart(turn) : turn.count
    var pieces: [Piece] = []
    for item in turn[..<latest] {
      if item.isVisibleMessage || item.staysVisible {
        pieces.append(.visible(item))
      } else if case .work(let run) = pieces.last {
        pieces[pieces.count - 1] = .work(run + [item])
      } else {
        pieces.append(.work([item]))
      }
    }
    var wrapUp: [TranscriptItem] = []
    if case .work(let trailing) = pieces.last, trailing.allSatisfy(\.isTrailingWrapUp) {
      wrapUp = trailing
      pieces.removeLast()
    }
    foldMarkerRuns(&pieces)
    mergeWrapUp(wrapUp, into: &pieces)
    let last = pieces.count - 1
    let folded: [TurnSegment] = pieces.enumerated().map { index, piece in
      switch piece {
      case .visible(let item): .item(item)
      case .work(let run):
        .worked(
          id: run[0].id, responseID: run[0].responseID, items: run,
          isLive: isLive && index == last && latest == turn.count)
      }
    }
    return folded + turn[latest...].map(TurnSegment.item)
  }
  private static func latestNewsStart(_ turn: [TranscriptItem]) -> Int {
    var start = turn.count
    while start > 0, turn[start - 1].isMarkerOrUncommitted { start -= 1 }
    return turn[start...].firstIndex(where: \.isActivityMarker) ?? turn.count
  }
  private static func foldMarkerRuns(_ pieces: inout [Piece]) {
    func isMarkerRun(_ piece: Piece) -> Bool {
      if case .work(let run) = piece { return run.allSatisfy(\.isActivityMarker) }
      return false
    }
    func isWork(_ piece: Piece) -> Bool {
      if case .work = piece { return !isMarkerRun(piece) }
      return false
    }
    guard pieces.contains(where: isMarkerRun) else { return }
    var index = 0
    while index < pieces.count {
      guard isMarkerRun(pieces[index]), case .work(let markers) = pieces[index] else {
        index += 1
        continue
      }
      pieces.remove(at: index)
      if let earlier = pieces[..<index].lastIndex(where: isWork),
        case .work(let run) = pieces[earlier]
      {
        pieces[earlier] = .work(run + markers)
      } else if let later = pieces.firstIndex(where: isWork), case .work(let run) = pieces[later] {
        pieces[later] = .work(markers + run)
      } else {
        pieces.insert(contentsOf: markers.map(Piece.visible), at: index)
        index += markers.count
      }
    }
  }
  private static func mergeWrapUp(_ wrapUp: [TranscriptItem], into pieces: inout [Piece]) {
    guard !wrapUp.isEmpty else { return }
    if let earlier = pieces.lastIndex(where: { if case .work = $0 { true } else { false } }),
      case .work(let run) = pieces[earlier]
    {
      pieces[earlier] = .work(run + wrapUp)
    } else {
      pieces.append(.work(wrapUp))
    }
  }
  static func duration(_ seconds: TimeInterval) -> String {
    let total = seconds.isFinite ? Int(min(max(seconds.rounded(), 0), 0x1p53)) : 0
    let hours = total / 3_600
    let minutes = (total % 3_600) / 60
    let secs = total % 60
    if hours > 0 { return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h" }
    if minutes > 0 { return secs > 0 ? "\(minutes)m \(secs)s" : "\(minutes)m" }
    return "\(secs)s"
  }
}

nonisolated enum ToolRunSummary {
  enum Category: CaseIterable {
    case shell
    case list
    case read
    case edit
    case search
  }
  static func category(of title: String) -> Category? {
    let (server, tool) = ToolTitle.split(title)
    guard server == nil else { return nil }
    let name = tool.lowercased()
    let shell = [
      "bash", "shell", "local_shell", "exec", "exec_command", "shell_command", "sys_os_shell",
      "run_command",
      "terminal",
    ]
    let list = ["ls", "list", "glob", "list_dir", "list_files"]
    let read = ["read", "view", "cat", "read_file", "sys_os_read", "open"]
    let edit = [
      "edit", "write", "apply_patch", "patch", "notebookedit", "multiedit", "str_replace",
      "sys_os_edit", "sys_os_write",
      "update",
    ]
    let search = [
      "grep", "search", "find", "web_search", "websearch", "rg", "codebase_search",
    ]
    if shell.contains(where: { name == $0 || name.hasPrefix("\($0)(") }) { return .shell }
    if list.contains(name) { return .list }
    if read.contains(name) { return .read }
    if edit.contains(name) { return .edit }
    if search.contains(name) { return .search }
    return nil
  }
  static func text(for titles: [String]) -> String { label(titles.map(category(of:))) }
  static func text(for entries: [ToolEntry]) -> String {
    label(
      entries.map { entry in
        guard let activity = entry.primary?.activity else { return nil }
        let (server, name) = ToolTitle.split(activity.title)
        if server == nil, name.lowercased() == "glob" { return .search }
        let category = Self.category(of: activity.title)
        guard category == .shell else { return category }
        let fields = CLIToolArguments(activity.detail("arguments") ?? activity.summary)
        guard let raw = fields.value(["command", "cmd", "script"]) else { return category }
        let command = CLIToolCall.script(raw)
        if command == "ls" || command.hasPrefix("ls ") { return .list }
        if command == "cat" || command.hasPrefix("cat ") { return .read }
        return category
      })
  }
  private static func label(_ categories: [Category?]) -> String {
    var counts: [Category: Int] = [:]
    var other = 0
    for category in categories {
      if let category {
        counts[category, default: 0] += 1
      } else {
        other += 1
      }
    }
    var phrases: [String] = []
    for category in Category.allCases {
      guard let count = counts[category] else { continue }
      phrases.append(phrase(category, count))
    }
    if phrases.isEmpty { return other == 1 ? "Called 1 tool" : "Called \(other) tools" }
    if other > 0 {
      phrases.append(other == 1 ? "called 1 other tool" : "called \(other) other tools")
    }
    let joined = phrases.joined(separator: ", ")
    return joined.prefix(1).uppercased() + joined.dropFirst()
  }
  private static func phrase(_ category: Category, _ count: Int) -> String {
    let plural = count != 1
    switch category {
    case .shell: return "ran \(count) shell command\(plural ? "s" : "")"
    case .list: return "listed \(count) director\(plural ? "ies" : "y")"
    case .read: return "read \(count) file\(plural ? "s" : "")"
    case .edit: return "edited \(count) file\(plural ? "s" : "")"
    case .search: return "ran \(count) search\(plural ? "es" : "")"
    }
  }
}

extension TranscriptItem {
  nonisolated var isUserMessage: Bool {
    if case .message(let row) = self { return row.role == .user }
    return false
  }
  nonisolated var isSystemNotice: Bool {
    if case .activity(let row) = self { return row.activity?.kind == .systemNotice }
    return false
  }
  nonisolated var isTurnBoundary: Bool {
    if case .activity(let row) = self, row.activity?.kind == .answeredDecision { return true }
    return isUserMessage || isSystemNotice
  }
  nonisolated var isTaskMarker: Bool {
    if case .activity(let row) = self { return row.activity?.kind == .taskMarker }
    return false
  }
  nonisolated var isActivityMarker: Bool {
    if case .activity(let row) = self {
      return row.activity?.kind == .subagentMarker || row.activity?.kind == .taskMarker
    }
    return false
  }
  nonisolated var isMarkerOrUncommitted: Bool {
    if isActivityMarker { return true }
    let rows = rows
    return !rows.isEmpty && rows.allSatisfy(\.isEphemeral)
      && !rows.contains { $0.activity?.isFailure == true }
  }
  nonisolated var isVisibleMessage: Bool {
    if case .message(let row) = self {
      return row.role == .assistant && (!row.text.isEmpty || row.isStreaming)
    }
    return false
  }
  nonisolated var isReasoning: Bool {
    if case .activity(let row) = self { return row.activity?.kind == .reasoning }
    return false
  }
  nonisolated var isTrailingWrapUp: Bool {
    if case .tools(_, let entries) = self {
      return !entries.isEmpty && entries.allSatisfy { $0.primary?.activity?.title == "turn_diff" }
    }
    return isReasoning
  }
  nonisolated var isStreaming: Bool {
    switch self {
    case .message(let row), .activity(let row): row.isStreaming
    case .toolFragment(let fragment): fragment.entries.contains(where: \.isRunning)
    case .tools(_, let entries): entries.contains(where: \.isRunning)
    }
  }
  nonisolated var staysVisible: Bool {
    if case .toolFragment = self { return true }
    if case .activity(let row) = self {
      return row.activity?.kind == .error || row.activity?.kind == .sidechat
    }
    return false
  }
  nonisolated var responseID: String? {
    switch self {
    case .message(let row), .activity(let row): row.responseId
    case .toolFragment(let fragment): fragment.entries.first?.primary?.responseId
    case .tools(_, let entries): entries.first?.primary?.responseId
    }
  }
}

extension TurnLayout {
  static func workDurations(
    _ segments: [TurnSegment], byResponse: [String: TimeInterval], timestamps: [String: Date]
  ) -> [String: TimeInterval] {
    var result: [String: TimeInterval] = [:]
    for turn in segments.split(whereSeparator: \.isTurnBoundary) {
      if turn.contains(where: { $0.taskMarkerRow != nil }) {
        timeTaskStretches(turn, timestamps: timestamps, into: &result)
      } else {
        for case .worked(let id, let response?, _, _) in turn {
          result[id] = byResponse[response]
        }
      }
    }
    return result
  }
  private static func timeTaskStretches(
    _ turn: ArraySlice<TurnSegment>, timestamps: [String: Date],
    into result: inout [String: TimeInterval]
  ) {
    guard let first = turn.first?.items.first?.rows.first,
      let last = turn.last?.items.last?.rows.last
    else { return }
    let serverClock = first.createdAt != nil && last.createdAt != nil
    func stamp(_ row: Row) -> Date? { serverClock ? row.createdAt : timestamps[row.id] }
    var start = stamp(first)
    var work: [String] = []
    func finish(at end: Date?) {
      if work.count == 1, let start, let end, end >= start {
        result[work[0]] = end.timeIntervalSince(start)
      }
      start = end
      work.removeAll(keepingCapacity: true)
    }
    for segment in turn {
      if let marker = segment.taskMarkerRow {
        finish(at: stamp(marker))
      } else if case .worked(let id, _, _, _) = segment {
        work.append(id)
      }
    }
    if !turn.contains(where: \.isStreaming) { finish(at: stamp(last)) }
  }
}

extension TurnSegment {
  fileprivate var taskMarkerRow: Row? {
    guard case .item(.activity(let row)) = self, row.activity?.kind == .taskMarker else {
      return nil
    }
    return row
  }
}

nonisolated struct TranscriptSends: Equatable {
  var sessionID: String
  var count: Int
  init(_ state: ConversationViewState) {
    self.init(sessionID: state.header.id, count: state.sendCount)
  }
  init(sessionID: String, count: Int) {
    (self.sessionID, self.count) = (sessionID, count)
  }
  func hasNewSend(since previous: Self) -> Bool {
    sessionID == previous.sessionID && count > previous.count
  }
}

@MainActor
enum AssistiveClientNotice {
  private(set) static var isWritten = false
  static func write(usesTable: Bool = false) {
    guard !isWritten else { return }
    isWritten = true
    HangLog.write(
      usesTable
        ? "transcript table: assistive access uses text for offscreen rows"
        : "transcript: an assistive client reads the window, every row is built")
  }
}

struct TurnSegmentView: Equatable {
  let entry: SegmentEntry
  func makeView(in context: NativeViewContext) -> NativeView {
    switch entry.segment {
    case .item(let item):
      TranscriptItemView(item: item, decorations: entry.decorations).makeView(in: context)
    case .worked(_, _, let items, let isLive):
      WorkedFold(
        items: items, isLive: isLive, duration: entry.duration, decorations: entry.decorations
      ).makeView(in: context)
    }
  }
}

/// Scrollable conversation transcript view supporting chat and CLI styles.
@MainActor public struct TranscriptView {
  private let state: ConversationViewState
  private let liveRows: LiveTranscriptRows?
  private let actions: ConversationActions
  private let scrollToLatestRequest: Int

  /// Creates a transcript view for `state`.
  public init(
    state: ConversationViewState, actions: ConversationActions = ConversationActions(),
    scrollToLatestRequest: Int = 0
  ) {
    self.init(
      state: state, liveRows: nil, actions: actions, scrollToLatestRequest: scrollToLatestRequest)
  }
  init(
    state: ConversationViewState, liveRows: LiveTranscriptRows?, actions: ConversationActions,
    scrollToLatestRequest: Int
  ) {
    (self.state, self.liveRows, self.actions) = (state, liveRows, actions)
    self.scrollToLatestRequest = scrollToLatestRequest
  }

  /// Creates the native scrolling surface and its row controller.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = TableTranscriptView(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates a mounted transcript without replacing its scroll view.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let view = view as? TableTranscriptView else { return }
    view.show(
      state: state, liveRows: liveRows, actions: actions,
      scrollToLatestRequest: scrollToLatestRequest, in: context)
  }
}

@MainActor
final class TranscriptEnvironmentRelay {
  private let relay = FocusedActionsRelay<ConversationActions>()
  private var openLink: (@MainActor (URL) -> Void)?
  private(set) lazy var openURL: @MainActor (URL) -> Void = { [weak self] url in
    let open = self?.openLink ?? NativeViewContext().openURL
    open(url)
  }
  func context(in base: NativeViewContext) -> NativeViewContext {
    var context = base
    context.conversationActions = actions
    context.openURL = openURL
    context[TranscriptActionSource.self] = TranscriptActionSource(
      owner: ObjectIdentifier(self), generation: publications)
    return context
  }
  var publications: Int { relay.publications }
  private(set) var actions = ConversationActions()
  func publish(_ actions: ConversationActions) -> ConversationActions {
    openLink = actions.openURL
    self.actions = relay.publish(actions) ?? actions
    return self.actions
  }
}

struct TranscriptActionSource: NativeContextKey, Equatable {
  static let defaultValue: Self? = nil
  let owner: ObjectIdentifier
  let generation: Int
}
