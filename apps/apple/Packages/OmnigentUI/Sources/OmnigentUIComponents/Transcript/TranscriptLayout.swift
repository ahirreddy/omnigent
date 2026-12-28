import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  extension NSView {
    func track(
      _ slot: inout NSTrackingArea?, rect: NSRect = .zero,
      options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect]
    ) {
      guard slot?.rect != rect || slot?.options != options else { return }
      if let slot { removeTrackingArea(slot) }
      let area = NSTrackingArea(rect: rect, options: options, owner: self)
      slot = area
      addTrackingArea(area)
    }
  }
#else
  public import UIKit
#endif
typealias AttrStr = NSAttributedString
typealias MutAttrStr = NSMutableAttributedString
typealias AttrMap = [NSAttributedString.Key: Any]
typealias ConvState = ConversationViewState
nonisolated let singleUnderline = NSUnderlineStyle.single.rawValue
nonisolated func nsRange(_ loc: Int, _ len: Int) -> NSRange { NSRange(location: loc, length: len) }
nonisolated func cgRect(_ posX: CGFloat, _ posY: CGFloat, _ wid: CGFloat, _ hgt: CGFloat) -> CGRect { CGRect(x: posX, y: posY, width: wid, height: hgt) }
nonisolated func cgSize(_ wid: CGFloat, _ hgt: CGFloat) -> CGSize { .init(width: wid, height: hgt) }
nonisolated func cgPoint(_ posX: CGFloat, _ posY: CGFloat) -> CGPoint { CGPoint(x: posX, y: posY) }
struct TypeKey<Value>: NativeContextKey { static var defaultValue: Value? { nil } }
@MainActor func pauseFor(_ dur: Duration) async -> Bool { (try? await Task.sleep(for: Theme.Timing.pause(dur))) != nil }
nonisolated extension StringProtocol {
  var rawLines: [SubSequence] { split(separator: "\n", omittingEmptySubsequences: false) }
}
nonisolated extension Sequence where Element: StringProtocol {
  var nlJoined: String { joined(separator: "\n") }
  var csvJoined: String { joined(separator: ", ") }
}
extension NativeView {
  func a11y(id: String? = nil, label: String? = nil, value: String? = nil, help: String? = nil, role: NativeAccessibilityRole? = nil) {
    configureAccessibility(id: id, label: label, value: value, help: help, role: role)
  }
}
protocol SlotContent {
  @MainActor func makeView(in ctx: TabCtx) -> NativeView
  @MainActor func update(_ view: NativeView, in ctx: TabCtx)
}
extension NativeSlot {
  func show<Item: SlotContent>(_ item: Item?, in ctx: TabCtx) {
    guard let item else {
      content = nil
      return
    }
    mountOrUpdate(make: { item.makeView(in: ctx) }, update: { item.update($0, in: ctx) })
  }
}
extension TabCtx {
  func disc(_ key: String) -> NativeValue<Bool> { RowDisclosure(self).binding(key) }
}
extension NativeStack {
  @discardableResult func card(_ style: ThemeBackdrop.Style = .card(), radius: CGFloat = Theme.Radius.medium, in ctx: TabCtx) -> Self {
    backdrop = ThemeBackdrop(style, in: ctx, radius: radius)
    return self
  }
}
extension NSAttributedString {
  nonisolated static func styled(_ txt: String, font: NativeFont? = nil, color: NativeColor? = nil) -> AttrStr {
    var attrs: AttrMap = [:]
    if let font { attrs[.font] = font }
    if let color { attrs[.foregroundColor] = color }
    return AttrStr(string: txt, attributes: attrs)
  }
}
extension NSMutableAttributedString {
  nonisolated func add(_ txt: String, font: NativeFont? = nil, color: NativeColor? = nil) { append(.styled(txt, font: font, color: color)) }
}
nonisolated struct ToolEntry: Hashable, Sendable, Identifiable {
  var call, result: Row?
  var isInLiveTurn = false
  var id: String { call?.id ?? result?.id ?? "" }
  var attachments: [Attachment] { (call?.attachments ?? []) + (result?.attachments ?? []) }
  var primary: Row? { call ?? result }
  var isRunning: Bool {
    let latest = result ?? call
    if latest?.isStreaming == true { return true }
    let status = latest?.activity?.status?.lowercased()
    if result == nil, call?.activity?.kind == .toolCall, status == nil { return true }
    return status == "in_progress" || status == "running"
  }
  var isFailure: Bool { call?.activity?.isFailure == true || result?.activity?.isFailure == true }
}
nonisolated enum TranscriptItem: Hashable, Sendable, Identifiable {
  case message(Row), tools(id: String, entries: [ToolEntry]), activity(Row), toolFragment(ToolRunFragment)
  var id: String {
    switch self {
    case .message(let row), .activity(let row): row.id
    case .toolFragment(let frag): frag.id
    case .tools(let id, _): "tools:\(id)"
    }
  }
  private var singleRow: Row? {
    switch self {
    case .message(let row), .activity(let row): row
    default: nil
    }
  }
  private var toolEntries: [ToolEntry]? {
    switch self {
    case .toolFragment(let frag): frag.entries
    case .tools(_, let entries): entries
    default: nil
    }
  }
  var rowIDs: [String] { rows.map(\.id) }
  var rows: [Row] { singleRow.map { [$0] } ?? toolEntries?.flatMap { [$0.call, $0.result].compactMap(\.self) } ?? [] }
  private var actKind: ActivityKind? { if case .activity(let row) = self { row.activity?.kind } else { nil } }
  private var msgRow: Row? { if case .message(let row) = self { row } else { nil } }
  var isUserMessage: Bool { msgRow?.role == .user }
  var isSystemNotice: Bool { actKind == .systemNotice }
  var isTurnBoundary: Bool { isUserMessage || isSystemNotice || actKind == .answeredDecision }
  var isTaskMarker: Bool { actKind == .taskMarker }
  var isActivityMarker: Bool { actKind == .subagentMarker || actKind == .taskMarker }
  var isReasoning: Bool { actKind == .reasoning }
  var isMarkerOrUncommitted: Bool {
    if isActivityMarker { return true }
    let all = rows
    return !all.isEmpty && all.allSatisfy(\.isEphemeral) && !all.contains { $0.activity?.isFailure == true }
  }
  var isVisibleMessage: Bool { msgRow.map { $0.role == .assistant && (!$0.text.isEmpty || $0.isStreaming) } == true }
  var isTrailingWrapUp: Bool {
    if case .tools(_, let list) = self { return !list.isEmpty && list.allSatisfy { $0.primary?.activity?.title == "turn_diff" } }
    return isReasoning
  }
  var isStreaming: Bool { singleRow?.isStreaming ?? toolEntries?.contains(where: \.isRunning) ?? false }
  var staysVisible: Bool {
    if case .toolFragment = self { return true }
    return actKind == .error || actKind == .sidechat
  }
  var responseID: String? { singleRow?.responseId ?? toolEntries?.first?.primary?.responseId }
}
nonisolated enum TranscriptLayout {
  static let toolKinds: Set<ActivityKind> = [.toolCall, .toolResult, .nativeTool]
  static func items(for rows: [Row]) -> [TranscriptItem] {
    var pending: [String: [String: String]] = [:]
    var (results, paired) = ([:] as [String: Row], Set<String>())
    for row in rows where row.role == .tool && !row.isActivityOnly {
      guard let call = row.callId, let kind = row.activity?.kind else { continue }
      let resp = row.responseId ?? ""
      if kind == .toolCall || kind == .nativeTool {
        pending[call, default: [:]][resp] = row.id
      } else if kind == .toolResult, let calls = pending[call] {
        let match = calls[resp] != nil ? resp : (calls.count == 1 ? calls.keys.first : nil)
        if let match, match == resp || match.isEmpty || resp.isEmpty, let id = pending[call]?.removeValue(forKey: match) {
          (results[id], _) = (row, paired.insert(row.id))
          if pending[call]?.isEmpty == true { pending.removeValue(forKey: call) }
        }
      }
    }
    var (items, group) = ([] as [TranscriptItem], [] as [ToolEntry])
    items.reserveCapacity(rows.count)
    func flush() {
      let shown = group.filter { !JournalWrite.repeatsMarker($0) }
      if let first = shown.first { items.append(.tools(id: first.id, entries: shown)) }
      group.removeAll(keepingCapacity: true)
    }
    for row in rows where !row.isActivityOnly {
      if row.role == .assistant, row.isStreaming, row.text.isEmpty, row.attachments.isEmpty, row.activity == nil {
        continue
      }
      guard row.role == .tool, let act = row.activity, toolKinds.contains(act.kind) else {
        flush()
        items.append(row.role == .tool ? .activity(row) : .message(row))
        continue
      }
      if act.kind != .toolResult {
        group.append(ToolEntry(call: row, result: results[row.id]))
      } else if !paired.contains(row.id) {
        group.append(ToolEntry(call: nil, result: row))
      }
    }
    flush()
    return items
  }
}
nonisolated enum JournalWrite {
  static let marked: Set<String> = ["sys_journal_write_status", "sys_journal_write_plan"]
  static func repeatsMarker(_ entry: ToolEntry) -> Bool {
    guard let call = entry.call, call.activity?.kind == .toolCall, let name = call.activity?.title,
      let tool = ownTool(name), marked.contains(tool)
    else { return false }
    guard let result = entry.result else { return entry.isRunning }
    return !entry.isFailure && !reportsError(result.activity?.detail("output") ?? result.text)
  }
  private static func firstDoubleUnderscore(in slice: Substring) -> Substring.Index? {
    let bytes = slice.utf8
    var idx = bytes.startIndex
    while idx < bytes.endIndex {
      let next = bytes.index(after: idx)
      if bytes[idx] == 95, next < bytes.endIndex, bytes[next] == 95 { return idx }
      idx = next
    }
    return nil
  }
  static func ownTool(_ name: String) -> String? { ownTool(name[...]) }
  private static func ownTool(_ slice: Substring) -> String? {
    let bare = slice.utf8.starts(with: "mcp__".utf8) ? slice.dropFirst(5) : slice
    guard let sep = firstDoubleUnderscore(in: bare), sep > bare.startIndex else { return String(slice) }
    let srv = bare[..<sep]
    guard srv.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return String(slice) }
    if srv == "omnigent" {
      let after = bare.utf8.index(sep, offsetBy: 2)
      return ownTool(bare[after...])
    }
    return nil
  }
  static func reportsError(_ output: String) -> Bool {
    let text = output.trimmed
    let obj = text.first == "{" ? ToolTitle.object(text) : [:]
    if !obj.isEmpty {
      if let err = obj["error"] as? String { return !err.isEmpty }
      return obj["error"] is [String: Any] || obj["error"] as? Bool == true || obj["isError"] as? Bool == true
    }
    if text.hasPrefix("<tool_use_error>") { return true }
    let lead = /^(?:(?:error|fatal)\s*:|mcp error\b|error (?:executing|calling|running)\b)/
    return text.lowercased().firstMatch(of: lead) != nil
  }
}
nonisolated enum DiffLineKind: Hashable, Sendable { case added, removed, context, header }
nonisolated struct DiffSummary: Hashable, Sendable {
  struct Line: Hashable, Sendable {
    let kind: DiffLineKind
    let text: String
  }
  var files: [String]
  var added, removed: Int
  var lines: [Line]
  static func find(in text: String) -> Self? {
    if let summary = parse(text) { return summary }
    guard text.first == "{" || text.first == "[", let data = text.data(using: .utf8),
      let obj = try? JSONSerialization.jsonObject(with: data)
    else { return nil }
    return strings(in: obj).lazy.compactMap(parse).first
  }
  private static func strings(in value: Any) -> [String] {
    switch value {
    case let str as String: [str]
    case let arr as [Any]: arr.flatMap(strings)
    case let dict as [String: Any]: dict.keys.sorted().flatMap { dict[$0].map(strings) ?? [] }
    default: []
    }
  }
  private static let headerLeads = ["+++", "---", "diff --git", "index ", "*** ", "@@"]
  private static let beginPatchBytes = Array("*** Begin Patch".utf8)
  private static let hunkHeaderBytes = Array("\n@@ ".utf8)
  private static let diffGitBytes = Array("diff --git".utf8)
  private static let minusHeaderBytes = Array("--- ".utf8)
  private static let atHeaderBytes = Array("@@ ".utf8)
  private static func containsUTF8(_ haystack: String.UTF8View, _ needle: [UInt8]) -> Bool {
    guard let first = needle.first, needle.count <= haystack.count else { return false }
    var idx = haystack.startIndex
    let limit = haystack.index(haystack.endIndex, offsetBy: -(needle.count - 1))
    while idx < limit {
      if haystack[idx] == first {
        var cur = haystack.index(after: idx)
        var pos = 1
        while pos < needle.count, haystack[cur] == needle[pos] {
          haystack.formIndex(after: &cur)
          pos += 1
        }
        if pos == needle.count { return true }
      }
      haystack.formIndex(after: &idx)
    }
    return false
  }
  static func parse(_ text: String) -> Self? {
    let utf8 = text.utf8
    guard utf8.starts(with: diffGitBytes) || utf8.starts(with: minusHeaderBytes) || utf8.starts(with: atHeaderBytes)
      || containsUTF8(utf8, hunkHeaderBytes) || containsUTF8(utf8, beginPatchBytes)
    else { return nil }
    var (files, added, removed, lines) = ([] as [String], 0, 0, [] as [Line])
    for raw in text.rawLines {
      let line = String(raw)
      let kind: DiffLineKind
      if let path = filePath(line) {
        files.append(path)
        kind = .header
      } else {
        kind = headerLeads.contains { line.hasPrefix($0) } ? .header : (line.hasPrefix("+") ? .added : (line.hasPrefix("-") ? .removed : .context))
        if kind == .added { added += 1 } else if kind == .removed { removed += 1 }
      }
      lines.append(Line(kind: kind, text: line))
    }
    return added + removed > 0 ? Self(files: files, added: added, removed: removed, lines: lines) : nil
  }
  static func filePath(_ line: String) -> String? {
    ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "+++ b/"].first(where: line.hasPrefix).map { String(line.dropFirst($0.count)) }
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
  fileprivate var taskMarkerRow: Row? { if case .item(.activity(let row)) = self, row.activity?.kind == .taskMarker { row } else { nil } }
}
nonisolated enum TurnLayout {
  static func segments(
    _ items: [TranscriptItem], isRunning: Bool, closesLastTurn: Bool = false,
    unfoldedTurns: Set<String> = []
  ) -> [TurnSegment] {
    var (result, turn) = ([] as [TurnSegment], [] as [TranscriptItem])
    func flush(isLast: Bool) {
      guard !turn.isEmpty else { return }
      let live = isLast && (isRunning || turn.contains(where: \.isStreaming))
      let keepUnfolded = live || turn.first.map { unfoldedTurns.contains($0.id) } == true
      if keepUnfolded || (!live && !turn.contains(where: \.isVisibleMessage)) {
        result += turn.map(TurnSegment.item)
      } else if !turn.contains(where: \.isTaskMarker) {
        result += foldStretch(turn, isLive: false)
      } else {
        var start = turn.startIndex
        for idx in turn.indices where turn[idx].isTaskMarker {
          result += foldStretch(Array(turn[start..<idx]), isLive: false, showsLatest: false)
          result.append(.item(turn[idx]))
          start = idx + 1
        }
        result += foldStretch(Array(turn[start...]), isLive: false)
      }
      turn.removeAll(keepingCapacity: true)
    }
    for item in items {
      if !item.isTurnBoundary {
        turn.append(item)
      } else {
        flush(isLast: false)
        result.append(.item(item))
      }
    }
    flush(isLast: !closesLastTurn)
    return result
  }
  private enum Piece {
    case visible(TranscriptItem), work([TranscriptItem])
    var workRun: [TranscriptItem]? { if case .work(let run) = self { run } else { nil } }
  }
  private static func foldStretch(_ turn: [TranscriptItem], isLive: Bool, showsLatest: Bool = true) -> [TurnSegment] {
    var start = turn.count
    if showsLatest {
      while start > 0, turn[start - 1].isMarkerOrUncommitted { start -= 1 }
      start = turn[start...].firstIndex(where: \.isActivityMarker) ?? turn.count
    }
    var pieces: [Piece] = []
    for item in turn[..<start] {
      if item.isVisibleMessage || item.staysVisible {
        pieces.append(.visible(item))
      } else if let run = pieces.last?.workRun {
        pieces[pieces.count - 1] = .work(run + [item])
      } else {
        pieces.append(.work([item]))
      }
    }
    var wrapUp: [TranscriptItem] = []
    if let trailing = pieces.last?.workRun, trailing.allSatisfy(\.isTrailingWrapUp) {
      wrapUp = trailing
      pieces.removeLast()
    }
    func isMarker(_ piece: Piece) -> Bool { piece.workRun?.allSatisfy(\.isActivityMarker) == true }
    func isWork(_ piece: Piece) -> Bool { piece.workRun != nil && !isMarker(piece) }
    var idx = 0
    while idx < pieces.count {
      guard isMarker(pieces[idx]), let markers = pieces[idx].workRun else {
        idx += 1
        continue
      }
      pieces.remove(at: idx)
      if let prev = pieces[..<idx].lastIndex(where: isWork), let run = pieces[prev].workRun {
        pieces[prev] = .work(run + markers)
      } else if let next = pieces.firstIndex(where: isWork), let run = pieces[next].workRun {
        pieces[next] = .work(markers + run)
      } else {
        pieces.insert(contentsOf: markers.map(Piece.visible), at: idx)
        idx += markers.count
      }
    }
    if !wrapUp.isEmpty {
      if let prev = pieces.lastIndex(where: { $0.workRun != nil }), let run = pieces[prev].workRun {
        pieces[prev] = .work(run + wrapUp)
      } else {
        pieces.append(.work(wrapUp))
      }
    }
    let last = pieces.count - 1
    let folded: [TurnSegment] = pieces.enumerated().map { idx, piece in
      switch piece {
      case .visible(let item): .item(item)
      case .work(let run): .worked(id: run[0].id, responseID: run[0].responseID, items: run, isLive: isLive && idx == last && start == turn.count)
      }
    }
    return folded + turn[start...].map(TurnSegment.item)
  }
  static func duration(_ seconds: TimeInterval) -> String {
    let total = seconds.isFinite ? Int(min(max(seconds.rounded(), 0), 0x1p53)) : 0
    let (hrs, mins, secs) = (total / 3_600, (total % 3_600) / 60, total % 60)
    if hrs > 0 { return mins > 0 ? "\(hrs)h \(mins)m" : "\(hrs)h" }
    return mins > 0 ? (secs > 0 ? "\(mins)m \(secs)s" : "\(mins)m") : "\(secs)s"
  }
  static func workDurations(_ segments: [TurnSegment], byResponse: [String: TimeInterval], timestamps: [String: Date]) -> [String: TimeInterval] {
    var result: [String: TimeInterval] = [:]
    for turn in segments.split(whereSeparator: \.isTurnBoundary) {
      guard turn.contains(where: { $0.taskMarkerRow != nil }) else {
        for case .worked(let id, let resp?, _, _) in turn { result[id] = byResponse[resp] }
        continue
      }
      guard let first = turn.first?.items.first?.rows.first, let last = turn.last?.items.last?.rows.last else { continue }
      let serverClock = first.createdAt != nil && last.createdAt != nil
      func stamp(_ row: Row) -> Date? { serverClock ? row.createdAt : timestamps[row.id] }
      var (start, work) = (stamp(first), [] as [String])
      func finish(at end: Date?) {
        if work.count == 1, let start, let end, end >= start { result[work[0]] = end.timeIntervalSince(start) }
        (start, work) = (end, [])
      }
      for seg in turn {
        if let marker = seg.taskMarkerRow {
          finish(at: stamp(marker))
        } else if case .worked(let id, _, _, _) = seg {
          work.append(id)
        }
      }
      if !turn.contains(where: \.isStreaming) { finish(at: stamp(last)) }
    }
    return result
  }
}
nonisolated enum ToolRunSummary {
  enum Category: CaseIterable { case shell, list, read, edit, search }
  private static let shellNames = [
    "bash", "shell", "local_shell", "exec", "exec_command", "shell_command", "sys_os_shell", "run_command", "terminal",
  ]
  private static let exactMap: [String: Category] = [
    "ls": .list, "list": .list, "glob": .list, "list_dir": .list, "list_files": .list,
    "read": .read, "view": .read, "cat": .read, "read_file": .read, "sys_os_read": .read, "open": .read,
    "edit": .edit, "write": .edit, "apply_patch": .edit, "patch": .edit, "notebookedit": .edit,
    "multiedit": .edit, "str_replace": .edit, "sys_os_edit": .edit, "sys_os_write": .edit, "update": .edit,
    "grep": .search, "search": .search, "find": .search, "web_search": .search, "websearch": .search,
    "rg": .search, "codebase_search": .search,
  ]
  static func category(of title: String) -> Category? {
    let (server, tool) = ToolTitle.split(title)
    guard server == nil else { return nil }
    let name = tool.lowercased()
    return shellNames.contains { name == $0 || name.hasPrefix("\($0)(") } ? .shell : exactMap[name]
  }
  static func text(for titles: [String]) -> String { label(titles.map(category(of:))) }
  static func text(for entries: [ToolEntry]) -> String {
    label(entries.map { entry in
      guard let act = entry.primary?.activity else { return nil }
      let (server, name) = ToolTitle.split(act.title)
      if server == nil, name.lowercased() == "glob" { return .search }
      let cat = Self.category(of: act.title)
      guard cat == .shell, let raw = CLIToolArguments(act.detail("arguments") ?? act.summary).value(["command", "cmd", "script"]) else { return cat }
      let cmd = CLIToolCall.script(raw)
      return cmd == "ls" || cmd.hasPrefix("ls ") ? .list : (cmd == "cat" || cmd.hasPrefix("cat ") ? .read : cat)
    })
  }
  private static func label(_ categories: [Category?]) -> String {
    var (counts, other) = ([:] as [Category: Int], 0)
    for cat in categories { if let cat { counts[cat, default: 0] += 1 } else { other += 1 } }
    var phrases = Category.allCases.compactMap { cat -> String? in
      guard let cnt = counts[cat] else { return nil }
      let many = cnt != 1
      return switch cat {
      case .shell: "ran \(cnt) shell command\(many ? "s" : "")"
      case .list: "listed \(cnt) director\(many ? "ies" : "y")"
      case .read: "read \(cnt) file\(many ? "s" : "")"
      case .edit: "edited \(cnt) file\(many ? "s" : "")"
      case .search: "ran \(cnt) search\(many ? "es" : "")"
      }
    }
    if phrases.isEmpty { return "Called \(other) tool\(other == 1 ? "" : "s")" }
    if other > 0 { phrases.append("called \(other) other tool\(other == 1 ? "" : "s")") }
    let joined = phrases.csvJoined
    return joined.prefix(1).uppercased() + joined.dropFirst()
  }
}
nonisolated struct TranscriptSends: Equatable {
  var sessionID: String
  var count: Int
  init(sessionID: String, count: Int) { (self.sessionID, self.count) = (sessionID, count) }
  init(_ state: ConvState) { self.init(sessionID: state.header.id, count: state.sendCount) }
  func hasNewSend(since prev: Self) -> Bool { sessionID == prev.sessionID && count > prev.count }
}
@MainActor enum AssistiveClientNotice {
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
/// Scrollable conversation transcript view supporting chat and CLI styles.
@MainActor public struct TranscriptView: SlotContent {
  private let state: ConversationViewState
  private let liveRows: LiveTranscriptRows?
  private let actions: ConversationActions
  private let scrollToLatestRequest: Int
  /// Creates a transcript view for `state`.
  public init(state: ConversationViewState, actions: ConversationActions = ConversationActions(), scrollToLatestRequest: Int = 0) {
    self.init(state: state, liveRows: nil, actions: actions, scrollToLatestRequest: scrollToLatestRequest)
  }
  init(state: ConversationViewState, liveRows: LiveTranscriptRows?, actions: ConversationActions, scrollToLatestRequest: Int) {
    (self.state, self.liveRows, self.actions, self.scrollToLatestRequest) = (state, liveRows, actions, scrollToLatestRequest)
  }
  /// Creates the native scrolling surface and its row controller.
  public func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    TableTranscriptView(frame: .zero).tabWith { update($0, in: ctx) }
  }
  /// Updates a mounted transcript without replacing its scroll view.
  public func update(_ view: NativeView, in ctx: NativeViewContext) {
    (view as? TableTranscriptView)?.show(state: state, liveRows: liveRows, actions: actions, scrollToLatestRequest: scrollToLatestRequest, in: ctx)
  }
}
@MainActor final class TranscriptEnvironmentRelay {
  private let relay = FocusedActionsRelay<ConversationActions>()
  private var openLink: (@MainActor (URL) -> Void)?
  private(set) lazy var openURL: @MainActor (URL) -> Void = { [weak self] url in (self?.openLink ?? NativeViewContext().openURL)(url) }
  func context(in base: TabCtx) -> TabCtx {
    var ctx = base
    (ctx.conversationActions, ctx.openURL) = (actions, openURL)
    ctx[TranscriptActionSource.self] = .init(owner: ObjectIdentifier(self), generation: publications)
    return ctx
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
