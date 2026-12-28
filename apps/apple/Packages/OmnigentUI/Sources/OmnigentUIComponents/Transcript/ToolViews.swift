import CoreFoundation
import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct DiffView: NativeControlConfiguration {
  let diff: DiffSummary
  var maxLines = 400
  var showAll: (() -> Void)?
  var codeFont = Theme.codeFont
  var wrapsLines = false
  typealias Control = NativeToolDiffPanel
  typealias Coordinator = Void
  var fileNames: String { diff.files.isEmpty ? sloc("Diff") : diff.files.map { DecisionPath($0).name }.csvJoined }
  var patchText: String { diff.lines.map(\.text).nlJoined }
  func makeControl(context: Context) -> Control { .init(frame: .zero) }
  func refresh(_ panel: Control, context: Context) { panel.show(self, in: context.environment) }
  func measure(_ prop: ControlSizeLimit, control: Control, context: Context) -> CGSize? { control.size(fitting: prop.width) }
}
struct ToolGroupView: Equatable {
  let entries: [ToolEntry]
  var summarizesSingleCall = false
  func makeView(in ctx: TabCtx) -> NativeView {
    guard let first = entries.first else { return NativeSlot() }
    if entries.count == 1, !summarizesSingleCall { return ToolRowView(entry: first).makeView(in: ctx) }
    let item: TranscriptItem = summarizesSingleCall ? .toolFragment(.summary(entries)) : .tools(id: Self.disclosureKey(entries), entries: entries)
    return TranscriptInlineStep(.summary(TrRow(.segment(SegmentEntry(segment: .item(item), decorations: [:], duration: nil)))), in: ctx)
  }
  static func disclosureKey(_ entries: [ToolEntry]) -> String { "tools-\(entries.first?.id ?? "")" }
  static func title(_ entries: [ToolEntry], isRunning: Bool) -> String {
    isRunning ? "Working with \(entries.count) tools" : ToolRunSummary.text(for: entries)
  }
}
struct ToolRowView {
  let entry: ToolEntry
  func makeView(in ctx: TabCtx) -> NativeView { TranscriptInlineStep(.tool(TranscriptToolMember(entry)), in: ctx) }
}
extension ToolTitle {
  func fileAction(using links: WorkspaceFileLinks?) -> ToolFileAction? {
    guard let file, let target = links?.toolFileTarget(file.path) else { return nil }
    return ToolFileAction(verb: file.verb, path: target.path) { if let cur = links?.toolFileTarget(file.path) { links?.open(cur) } }
  }
}
extension ToolEntry {
  nonisolated enum SpecializedCard {
    case outbound(OutboundSessionMessage), routing(Activity)
  }
  nonisolated var specializedCard: SpecializedCard? {
    let names = SmartRoutingPlan.toolNames
    return OutboundSessionMessage(entry: self).map(SpecializedCard.outbound)
      ?? call?.activity.flatMap { names.contains($0.title) ? .routing($0) : nil }
  }
  var disclosureKey: String { "tool-\(id)" }
  var cardSubtitle: String { (call?.activity?.summary ?? primary?.activity?.summary ?? "").split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "" }
  var inputFields: [ToolField] { call?.activity?.detail("arguments").map(ToolFieldValue.fields(json:)) ?? [] }
  var rawInputSections: [DetailSection] {
    guard let act = call?.activity else { return [] }
    let secs = act.details.filter { !OutboundSessionMessage.isMetadata($0.id) }
    return secs.isEmpty && !act.summary.isEmpty ? [DetailSection(id: "summary", title: "Input", text: act.summary, isCode: true)] : secs
  }
  var rawResultSections: [DetailSection] { result?.activity?.details.filter { !OutboundSessionMessage.isMetadata($0.id) } ?? [] }
  var cardDiff: (summary: DiffSummary, isInput: Bool)? {
    let out = result?.activity?.detail("output")
    if let call = call?.activity, let args = call.detail("arguments"), let diff = ToolEditDiff.diff(tool: call.title, arguments: args, output: out) {
      return (diff, true)
    }
    return out.flatMap(DiffSummary.find(in:)).map { ($0, false) }
  }
  nonisolated fileprivate var isPersistent: Bool {
    guard let name = call?.activity?.title else { return false }
    return SmartRoutingPlan.toolNames.contains(name) || JournalWrite.ownTool(name) == "sys_session_send" || OutboundSessionMessage(entry: self) != nil
  }
}
struct ToolRowDetails {
  let entry: ToolEntry
  let found: (summary: DiffSummary, isInput: Bool)?
  func makeView(in ctx: TabCtx) -> NativeView { NativeToolBody(self, context: ctx) }
}
private final class NativeToolBody: NativeLayoutView {
  private let (model, panel, style): (ToolRowDetails, TranscriptToolDetails, TranscriptNativeTextStyle)
  init(_ model: ToolRowDetails, context: TabCtx) {
    let disc = context.transcriptDisclosures ?? TranscriptDisclosures()
    let styled = TrEnv.styled(context, disclosures: disc)
    (self.model, style, panel) = (model, styled, TranscriptToolDetails(style: styled, disclosures: disc))
    super.init(frame: .zero)
    addSubview(panel)
    panel.sizeChanged = { [weak self] in self?.invalidateMeasurement() }
  }
  required init?(coder: NSCoder) { nil }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? Theme.transcriptWidth
    panel.show(model.entry, diff: model.found, width: width, styleSerial: style.serial)
    return cgSize(width, panel.idealHeight)
  }
}
nonisolated struct ToolTitle {
  let body: String
  var lineCountLabel: String?
  var file: (verb: String, path: String)?
  var label: String { lineCountLabel.map { "\(body) \($0)" } ?? body }
  private static let titleCharacters = 200
  static func text(tool: String, arguments args: String?) -> String { formatted(tool: tool, arguments: args).label }
  static func formatted(tool: String, arguments: String?) -> Self {
    let (server, name) = split(tool)
    var vals = object(arguments)
    if server == nil {
      if let arguments, vals.isEmpty {
        let src = arguments.trimmed
        if src.first != "{", src.first != "[" {
          let displayed = CLIToolArguments(src)
          for field in displayed.fields { vals[field.key] = field.value }
          if name == "apply_patch", src.hasPrefix("changes: "), src.split(separator: "\n").last?.hasPrefix("path: ") == true {
            let changes = displayed.items("changes")
            if changes.allSatisfy({ $0["path"] != nil }) { vals["changes"] = changes }
          }
        }
      }
      if ToolRunSummary.category(of: name) == .shell {
        for key in ["command", "cmd", "script"] {
          guard let cmd = vals[key] as? String ?? (vals[key] as? [String])?.nlJoined, !cmd.isEmpty else { continue }
          let lines = CLIToolCall.script(cmd).split(separator: "\n").map(\.trimmedSpaces).filter { !$0.isEmpty }
          var first = lines.first { !$0.hasPrefix("#") } ?? lines.first ?? ""
          if first.hasSuffix("\\") { first = first.dropLast().trimmedSpaces }
          let extra = max(0, lines.count - 1)
          let count = extra > 0 ? "+\(extra) line\(extra == 1 ? "" : "s")" : nil
          let avail = titleCharacters - 2 - (count.map { $0.count + 1 } ?? 0)
          return Self(body: "$ " + first.prefix(max(0, avail)), lineCountLabel: count)
        }
      }
      let file: (verb: String, path: String)? =
        if name == "apply_patch", let changes = vals["changes"] as? [[String: Any]], changes.count == 1, let path = changes.first?["path"] as? String, !path.isEmpty {
          ("Edit", path)
        } else {
          fileArguments[name].flatMap { verb, keys in keys.lazy.compactMap { vals[$0] as? String }.first { !$0.isEmpty }.map { (verb, $0) } }
        }
      if let file { return Self(body: String("\(file.verb) \(file.path)".prefix { !$0.isNewline }.prefix(titleCharacters)), file: file) }
    }
    let text = { (key: String) in (vals[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    let named: String? =
      if server != nil { nil } else if let label = labels[name] {
        label
      } else if let (verb, keys) = argumentTitles[name] {
        keys.lazy.compactMap(text).first.map { "\(verb) \($0)" }
      } else {
        switch name {
        case "shell": text("command").map { "$ \(unwrappedShellCommand($0))" }
        case "Bash": text("description") ?? text("command").map { "$ \($0)" }
        case "WebSearch", "web_search": text("query").map { "Web search: \"\($0)\"" }
        case "web_fetch": (text("query").map { "\"\($0)\"" } ?? text("url")).map { "Web fetch: \($0)" }
        case "Task": text("description").map { "Sub-agent: \($0)" } ?? "Run sub-agent"
        case "apply_patch": (vals["changes"] as? [Any]).flatMap { $0.isEmpty ? nil : "Edit \($0.count) files" }
        default: nil
        }
      }
    let title = named ?? humanized(name, server: server)
    return Self(body: String((title.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? title).prefix(titleCharacters)))
  }
  static func split(_ name: String) -> (server: String?, tool: String) {
    let bare = name.hasPrefix("mcp__") ? String(name.dropFirst(5)) : name
    guard let sep = bare.range(of: "__") else { return (nil, name) }
    let (server, tool) = (String(bare[..<sep.lowerBound]), String(bare[sep.upperBound...]))
    let ok: (Character?) -> Bool = { $0?.isLetter == true || $0?.isNumber == true }
    guard ok(server.first), ok(server.last), ok(tool.first) else { return (nil, name) }
    return server == "omnigent" ? split(tool) : (server, tool)
  }
  static func humanized(_ tool: String, server: String? = nil) -> String {
    var words = identifierWords(tool)
    if words.count > 1, words.first == "sys" { words.removeFirst() }
    let srvWords = server.map(identifierWords) ?? []
    var shared = 0
    while shared < srvWords.count, shared < words.count - 1, words[shared] == srvWords[shared] { shared += 1 }
    words.removeFirst(shared)
    if words.count > 1, let last = words.last, trailingVerbs.contains(last), !trailingVerbs.contains(words[0]), !leadingVerbs.contains(words[0]) {
      words = [last] + words.dropLast()
    }
    let label = words.enumerated().map { idx, word in acronyms[word] ?? (idx == 0 ? word.prefix(1).uppercased() + word.dropFirst() : word) }.joined(separator: " ")
    return label.isEmpty ? tool : label
  }
  static func unwrappedShellCommand(_ command: String) -> String {
    let trimmed = command.trimmed
    guard var rest = shellWrapperPayload(trimmed) else { return trimmed }
    var decoded = ""
    while let first = rest.first {
      if first == "'" {
        let body = rest.dropFirst()
        guard let end = body.utf8.firstIndex(of: 0x27) else { return trimmed }
        (decoded, rest) = (decoded + body[..<end], body[body.utf8.index(after: end)...])
      } else if first == "\"" {
        rest = rest.dropFirst()
        var closed = false
        while let char = rest.first {
          rest = rest.dropFirst()
          if char == "\"" {
            closed = true
            break
          }
          if char == "\\", let next = rest.first {
            decoded.append(!"\\\"$`".contains(next) ? "\(char)\(next)" : "\(next)")
            rest = rest.dropFirst()
          } else {
            decoded.append(char)
          }
        }
        guard closed else { return trimmed }
      } else if first == "\\" {
        guard let escaped = rest.dropFirst().first else { return trimmed }
        decoded.append(escaped)
        rest = rest.dropFirst(2)
      } else if first.isWhitespace {
        return trimmed
      } else {
        decoded.append(first)
        rest = rest.dropFirst()
      }
    }
    let inner = decoded.trimmed
    return inner.isEmpty ? trimmed : inner
  }
  private static func shellWrapperPayload(_ trimmed: String) -> Substring? {
    guard let afterShell = trimmed.firstIndex(where: \.isWhitespace) else { return nil }
    let shellToken = trimmed[..<afterShell]
    let shellName: Substring
    if let slash = shellToken.lastIndex(of: "/") {
      guard slash > shellToken.startIndex else { return nil }
      shellName = shellToken[shellToken.index(after: slash)...]
    } else {
      shellName = shellToken
    }
    guard shellName == "bash" || shellName == "zsh" || shellName == "sh" || shellName == "dash" || shellName == "fish" else { return nil }
    guard let flagStart = trimmed[afterShell...].firstIndex(where: { !$0.isWhitespace }) else { return nil }
    guard let afterFlag = trimmed[flagStart...].firstIndex(where: \.isWhitespace) else { return nil }
    let flag = trimmed[flagStart..<afterFlag]
    guard flag == "-c" || flag == "-lc" else { return nil }
    guard let payloadStart = trimmed[afterFlag...].firstIndex(where: { !$0.isWhitespace }) else { return nil }
    return trimmed[payloadStart...]
  }
  private static let fileArguments: [String: (verb: String, keys: [String])] = [
    "sys_os_read": ("Read", ["path"]), "sys_os_write": ("Write", ["path"]), "sys_os_edit": ("Edit", ["path"]),
    "Read": ("Read", ["file_path"]), "Write": ("Write", ["file_path"]), "Edit": ("Edit", ["file_path"]),
    "MultiEdit": ("Edit", ["file_path"]), "NotebookEdit": ("Edit", ["notebook_path"]),
    "read": ("Read", ["filePath", "path"]), "write": ("Write", ["filePath", "path"]),
    "edit": ("Edit", ["filePath", "path"]), "view_image": ("View image", ["path"]),
  ]
  private static let argumentTitles: [String: (verb: String, keys: [String])] = [
    "Grep": ("Search:", ["pattern"]), "Glob": ("Find files:", ["pattern"]), "WebFetch": ("Web fetch:", ["url"]),
    "sys_session_send": ("Send to session:", ["session_id"]), "sys_os_shell": ("$", ["command"]), "bash": ("$", ["command"]),
  ]
  private static let labels = [
    "TodoWrite": "Update todos", "sys_read_inbox": "Read inbox", "list_tasks": "List tasks",
    "sys_session_list": "List child sessions", "sys_agent_list": "List agents", "sys_terminal_list": "List terminals",
  ]
  static func object(_ arguments: String?) -> [String: Any] {
    arguments?.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
  }
  private static func identifierWords(_ id: String) -> [String] {
    id.replacing(#/(?<lower>[a-z0-9])(?<upper>[A-Z])/#) { "\($0.lower) \($0.upper)" }
      .replacing(#/(?<run>[A-Z]+)(?<next>[A-Z][a-z])/#) { "\($0.run) \($0.next)" }
      .split { $0.isWhitespace || "_.-".contains($0) }.map { $0.lowercased() }
  }
  private static let acronyms = [
    "ai": "AI", "api": "API", "cli": "CLI", "csv": "CSV", "db": "DB", "html": "HTML", "http": "HTTP",
    "id": "ID", "ids": "IDs", "json": "JSON", "llm": "LLM", "mcp": "MCP", "os": "OS", "pdf": "PDF",
    "pr": "PR", "prs": "PRs", "sdk": "SDK", "sql": "SQL", "ssh": "SSH", "ui": "UI", "uri": "URI", "url": "URL", "urls": "URLs",
  ]
  private static let trailingVerbs: Set = [
    "add", "cancel", "close", "create", "delete", "get", "launch", "read", "remove", "rename", "send", "set", "start", "stop", "update", "write",
  ]
  private static let leadingVerbs: Set = [
    "apply", "check", "edit", "execute", "fetch", "find", "list", "load", "manage", "merge", "open", "poll", "post", "query", "reply", "resolve", "run", "search", "submit",
  ]
}
nonisolated extension Activity {
  var displayTitle: String { formattedTitle.label }
  var formattedTitle: ToolTitle { kind == .toolCall ? ToolTitle.formatted(tool: title, arguments: detail("arguments") ?? summary) : ToolTitle(body: title) }
}
nonisolated enum ToolRunFragment: Hashable, Sendable {
  case summary([ToolEntry]), execution(ToolEntry)
  var id: String {
    switch self {
    case .summary(let entries): "tool-summary:\(entries.first?.id ?? "")"
    case .execution(let entry): "tool:\(entry.id)"
    }
  }
  var entries: [ToolEntry] {
    switch self {
    case .summary(let entries): entries
    case .execution(let entry): [entry]
    }
  }
  @MainActor func makeView(in ctx: TabCtx) -> NativeView {
    switch self {
    case .summary(let entries): ToolGroupView(entries: entries, summarizesSingleCall: true).makeView(in: ctx)
    case .execution(let entry): ToolRowView(entry: entry).makeView(in: ctx)
    }
  }
}
nonisolated struct ToolRunPresentation {
  private var watched: Set<String> = []
  private var unfoldedTurns: Set<String> = []
  private var (starts, finishes) = ([:] as [String: Date], [:] as [String: Date])
  mutating func segments(for rows: [Row], timestamps: [String: Date], isRunning: Bool, closesLastTurn: Bool = false, now: Date = Date()) -> [TurnSegment] {
    let items = TranscriptLayout.items(for: rows)
    let latest = items.last { !$0.isActivityMarker }
    if !closesLastTurn {
      let boundary = items.lastIndex(where: \.isTurnBoundary)
      let tailStart = boundary.map { $0 + 1 } ?? items.startIndex
      let tail = items[tailStart...]
      if isRunning || tail.contains(where: \.isStreaming) {
        for case .tools(let id, _) in tail { watched.insert(id) }
      }
    }
    let presented = items.flatMap { item -> [TranscriptItem] in
      guard case .tools(let id, let entries) = item else { return [item] }
      let tail = watched.contains(id)
      guard tail || entries.contains(where: \.isPersistent) else { return [item] }
      let timed = entries.map { initial -> ToolEntry in
        var entry = initial
        if let call = initial.call {
          let cid = call.id
          if tail, initial.isRunning, initial.result == nil, starts[cid] == nil { starts[cid] = now }
          if let res = initial.result, call.createdAt == nil || res.createdAt == nil {
            if let start = timestamps[cid], let finish = timestamps[res.id] {
              entry.call?.createdAt = start
              entry.result?.createdAt = finish
            } else if let start = starts[cid] {
              let finish = finishes[cid] ?? now
              finishes[cid] = finish
              entry.call?.createdAt = start
              entry.result?.createdAt = finish
            }
          } else if initial.result == nil, call.createdAt == nil {
            entry.call?.createdAt = timestamps[cid] ?? starts[cid]
          }
        }
        let sameResp = entry.call?.responseId != nil && entry.call?.responseId == latest?.responseID
        entry.isInLiveTurn = !closesLastTurn && (isRunning || entry.call?.isStreaming == true) && (item.id == latest?.id || sameResp)
        return entry
      }
      return Self.fragments(timed, showsTail: tail).map(TranscriptItem.toolFragment)
    }
    if !closesLastTurn {
      let boundary = presented.lastIndex(where: \.isTurnBoundary)
      let tailStart = boundary.map { $0 + 1 } ?? presented.startIndex
      let tail = presented[tailStart...]
      if let first = tail.first, isRunning || tail.contains(where: \.isStreaming) {
        unfoldedTurns.insert(first.id)
      }
    }
    return TurnLayout.segments(presented, isRunning: isRunning, closesLastTurn: closesLastTurn, unfoldedTurns: unfoldedTurns)
  }
  static func fragments(_ entries: [ToolEntry], showsTail: Bool) -> [ToolRunFragment] {
    let tailStart = showsTail ? max(0, entries.count - 3) : entries.count
    var (out, older) = ([] as [ToolRunFragment], [] as [ToolEntry])
    for (idx, entry) in entries.enumerated() {
      guard idx >= tailStart || entry.isPersistent || (showsTail && entry.isRunning) else {
        older.append(entry)
        continue
      }
      if !older.isEmpty {
        out.append(.summary(older))
        older.removeAll(keepingCapacity: true)
      }
      out.append(.execution(entry))
    }
    if !older.isEmpty { out.append(.summary(older)) }
    return out
  }
}
extension TranscriptView {
  static func segments(for state: ConvState) -> [TurnSegment] {
    var toolRuns = ToolRunPresentation()
    return toolRuns.segments(for: state.rows, timestamps: state.timestamps, isRunning: state.header.status == .running)
  }
}
nonisolated enum ToolFieldValue: Hashable, Sendable {
  case scalar(String), empty, fields([ToolField]), code(String)
  static let fieldLimit = 4_000
  static func fields(json text: String) -> [ToolField] {
    guard text.count <= fieldLimit, let data = text.data(using: .utf8),
      let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
      case .fields(let fields) = value(obj, depth: 0)
    else { return [] }
    return fields
  }
  static func value(_ object: Any, depth: Int) -> Self {
    switch object {
    case is NSNull: return .empty
    case let text as String: return .scalar(text)
    // swiftlint:disable:next legacy_objc_type
    case let num as NSNumber:
      return .scalar(CFGetTypeID(num) == CFBooleanGetTypeID() ? (num.boolValue ? "true" : "false") : num.stringValue)
    case let dict as [String: Any] where depth < 2:
      return .fields(dict.keys.sorted().map { .init(key: $0, value: value(dict[$0] as Any, depth: depth + 1)) })
    // swiftlint:disable:next legacy_objc_type
    case let list as [Any] where list.allSatisfy({ $0 is String || $0 is NSNumber }):
      return .scalar(list.map { value($0, depth: depth + 1).text }.csvJoined)
    default:
      let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
      return .code(data.flatMap { String(data: $0, encoding: .utf8) } ?? "\(object)")
    }
  }
  var text: String {
    switch self {
    case .scalar(let text), .code(let text): text
    case .empty: "null"
    case .fields(let fields): fields.map { "\($0.key): \($0.value.text)" }.csvJoined
    }
  }
}
nonisolated struct ToolField: Hashable, Sendable, Identifiable {
  let key: String
  let value: ToolFieldValue
  var id: String { key }
}
nonisolated enum ToolFieldOutput: Equatable {
  case grid([ToolField]), empty, text(String), code(String)
  init(_ output: String) {
    let trimmed = output.trimmed
    let fields = ToolFieldValue.fields(json: trimmed)
    self = !fields.isEmpty ? .grid(fields) : trimmed.isEmpty ? .empty : (!trimmed.contains("\n") && trimmed.count <= 200 ? .text(trimmed) : .code(output))
  }
}
nonisolated enum ToolExecutionTime {
  static func duration(of entry: ToolEntry, now: Date) -> TimeInterval? {
    guard let start = entry.call?.createdAt, start.timeIntervalSince1970 > 0,
      let end = entry.result?.createdAt ?? (entry.isRunning ? now : nil), end >= start
    else { return nil }
    return end.timeIntervalSince(start)
  }
  static func label(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0ms" }
    if seconds < 1 { return "\(max(1, Int((seconds * 1_000).rounded())))ms" }
    if seconds < 10 {
      let tenths = Int((seconds * 10).rounded())
      return "\(tenths / 10).\(tenths % 10)s"
    }
    let total = Int(min(seconds.rounded(), 0x1p53))
    if seconds < 60 { return "\(total)s" }
    return total < 3_600 ? "\(total / 60)m \(total % 60)s" : "\(total / 3_600)h \(total / 60 % 60)m"
  }
}
nonisolated struct ToolGroupTiming {
  let start: Date
  let lastResult: Date?
  let runs: Bool
  init?(_ entries: [ToolEntry]) {
    var (first, last, running) = (nil as Date?, nil as Date?, false)
    for entry in entries {
      guard let start = entry.call?.createdAt, start.timeIntervalSince1970 > 0 else { return nil }
      first = min(start, first ?? start)
      if let end = entry.result?.createdAt, end >= start {
        last = max(end, last ?? end)
      } else if entry.isRunning, entry.result == nil {
        running = true
      } else {
        return nil
      }
    }
    guard let first else { return nil }
    (self.start, lastResult, runs) = (first, last, running)
  }
  func label(at now: Date) -> String? {
    (runs ? max(now, lastResult ?? now) : lastResult).flatMap { $0 >= start ? ToolExecutionTime.label($0.timeIntervalSince(start)) : nil }
  }
}
nonisolated enum ToolEditDiff {
  static func diff(tool: String, arguments: String, output: String?) -> DiffSummary? {
    let base = tool.lowercased().components(separatedBy: "__").last ?? tool.lowercased()
    guard base == "write" || base == "sys_os_write" else { return ToolInputPreview.diff(in: arguments) }
    let dict = ToolTitle.object(arguments)
    guard let content = dict["content"] as? String else { return nil }
    let path = ["file_path", "path", "filePath"].lazy.compactMap { dict[$0] as? String }.first
    let (lines, out) = (content.isEmpty ? [] : content.rawLines.map(String.init), output?.trimmed ?? "")
    let created = ["File created successfully at", "Created file successfully: "].contains(where: out.hasPrefix)
      || (out.hasPrefix("{") && (out.contains("\"created\": true") || out.contains("\"created\":true")))
    let kind: DiffLineKind = created ? .added : .context
    let diffLines = (path.map { [DiffSummary.Line(kind: .header, text: "+++ b/\($0)")] } ?? [])
      + lines.map { DiffSummary.Line(kind: kind, text: created ? "+" + $0 : $0) }
    return diffLines.isEmpty ? nil : DiffSummary(files: path.map { [$0] } ?? [], added: created ? lines.count : 0, removed: 0, lines: diffLines)
  }
}
nonisolated struct OutboundSessionMessage {
  enum Status {
    case sending, sent, refused, unconfirmed
    private static let table: [Self: (String, String)] = [
      .sending: ("Sending to", "clock"), .sent: ("To", "arrow.turn.up.right"), .refused: ("Not sent to", "xmark.circle"),
    ]
    private var meta: (String, String) { Self.table[self] ?? ("Could not confirm send to", "exclamationmark.triangle") }
    var verb: String { meta.0 }
    var symbol: String { meta.1 }
  }
  let recipient, body: String
  let status: Status
  let error: String?
  func detail(expanded: Bool) -> String? {
    status == .sent ? (expanded ? nil : SessionOrigin.preview(body))
      : status == .unconfirmed ? "don't resend automatically" : (status == .refused ? error : nil)
  }
  func showsDuration(for entry: ToolEntry) -> Bool { status == .sending || (status != .sent && entry.result != nil) }
  private struct Input: Decodable {
    var message: String
    var sessionId, placement: String?
  }
  private enum ReceiptKey: CodingKey { case queued, denied, delivery, error, reason }
  private struct Acknowledgement: Decodable {
    let outcome: (Status, String?)
    init(from decoder: any Decoder) throws {
      let fields = try decoder.container(keyedBy: ReceiptKey.self)
      let err = try fields.decodeIfPresent(String.self, forKey: .error)
      let refused = (try? fields.decode(Bool.self, forKey: .denied)) == true || (try? fields.decode(String.self, forKey: .delivery)) == "refused"
      let queued = (try? fields.decode(Bool.self, forKey: .queued)) != nil
      let reason = refused && err == nil ? try fields.decodeIfPresent(String.self, forKey: .reason) : nil
      outcome = refused ? (.refused, err ?? reason) : (queued && err == nil ? .sent : .unconfirmed, err)
    }
  }
  private struct Handle: Decodable {
    var conversationId: String
    var initialMessage: Acknowledgement?
    var error: String?
  }
  private static let (argumentsID, receiptID) = ("session-message-input", "session-message-receipt")
  static func isMetadata(_ id: String) -> Bool { id == argumentsID || id == receiptID }
  init?(entry: ToolEntry) {
    guard let act = entry.call?.activity, act.kind == .toolCall, let tool = JournalWrite.ownTool(act.title),
      tool == "sys_session_message" || tool == "sys_session_create",
      let input = Self.decode(Input.self, act.detail(Self.argumentsID)), !input.message.trimmed.isEmpty
    else { return nil }
    body = input.message
    let receipt = entry.result?.activity?.detail(Self.receiptID)
    if tool == "sys_session_create" {
      guard let place = input.placement, ["same_host", "host", "managed"].contains(place),
        let handle = Self.decode(Handle.self, receipt), !handle.conversationId.trimmed.isEmpty
      else { return nil }
      recipient = handle.conversationId
      (status, error) = handle.initialMessage?.outcome ?? (handle.error == nil ? .sent : .unconfirmed, handle.error)
      return
    }
    guard let session = input.sessionId, !session.trimmed.isEmpty else { return nil }
    recipient = session
    if let ack = Self.decode(Acknowledgement.self, receipt) {
      (status, error) = ack.outcome
    } else if let res = entry.result {
      let out = res.activity?.detail("output") ?? res.text
      (status, error) = (.unconfirmed, JournalWrite.reportsError(out) ? out : nil)
    } else {
      (status, error) = (entry.isInLiveTurn && entry.isRunning ? .sending : .unconfirmed, nil)
    }
  }
  private static func decode<T: Decodable>(_ type: T.Type, _ src: String?) -> T? {
    guard let src else { return nil }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try? decoder.decode(type, from: Data(src.utf8))
  }
}
nonisolated struct SmartRoutingPlan: Hashable, Sendable {
  struct Task: Hashable, Sendable {
    let title, agent, rationale: String
    let model: String?
  }
  static let toolNames: Set<String> = ["sys_advise_models", "mcp__omnigent__sys_advise_models"]
  static let missingDecision = "No routing decision was recorded for this fan-out."
  let tasks: [Task]
  let isSized: Bool
  let sizedCount: Int
  static func read(arguments: String?, output: String?) -> Self {
    let planned: [(String, String)] = (arguments.flatMap(json) as? [String: Any]).flatMap { $0["tasks"] as? [Any] }?.compactMap {
      guard let task = $0 as? [String: Any], let title = task["title"] as? String, !title.isEmpty else { return nil }
      let agents = (task["agents"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["agent"] as? String }
      return (title, agents.filter { !$0.isEmpty }.csvJoined)
    } ?? []
    let recs = output.flatMap(Self.recommendations)
    let byTitle = (recs ?? []).keyed(by: \.title)
    let tasks = (planned.isEmpty ? (recs ?? []).map { ($0.title, "") } : planned).map { title, agent in
      let rec = byTitle[title]
      return Task(title: title, agent: rec?.agent.isEmpty == false ? (rec?.agent ?? agent) : agent, rationale: rec?.rationale ?? "", model: rec?.model)
    }
    return Self(tasks: tasks, isSized: recs != nil, sizedCount: recs?.count ?? 0)
  }
  func status(judging: Bool) -> String {
    let noun = tasks.count == 1 ? "task" : "tasks"
    return judging ? "Weighing \(tasks.count) \(noun)…" : (isSized ? "· sized \(sizedCount) \(noun)" : "· unavailable")
  }
  static func shortModelName(_ model: String) -> String {
    let lower = model.lowercased()
    return ["haiku", "sonnet", "opus"].first(where: lower.contains) ?? (lower.hasPrefix("databricks-") ? String(model.dropFirst(11)) : model)
  }
  private struct Recommendation { let title, model, rationale, agent: String }
  // swiftlint:disable discouraged_optional_collection
  private static func recommendations(_ output: String) -> [Recommendation]? {
    var payload = json(output)
    if let blocks = payload as? [Any] {
      payload = blocks.lazy.compactMap { ($0 as? [String: Any]).flatMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil } }.first.flatMap(json)
    }
    guard let obj = payload as? [String: Any], let list = obj["recommendations"] as? [Any] else { return nil }
    return list.compactMap { entry in
      guard let item = entry as? [String: Any], let title = item["title"] as? String, !title.isEmpty,
        let model = item["model"] as? String, !model.isEmpty
      else { return nil }
      return Recommendation(title: title, model: model, rationale: item["rationale"] as? String ?? "", agent: item["agent"] as? String ?? "")
    }
  }
  // swiftlint:enable discouraged_optional_collection
  private static func json(_ text: String) -> Any? {
    text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }
  }
}
