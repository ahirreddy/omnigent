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

struct DiffView {
  let diff: DiffSummary
  var maxLines = 400
  var showAll: (() -> Void)?
  var codeFont = Theme.codeFont
  var wrapsLines = false
  var fileNames: String {
    diff.files.isEmpty
      ? String(localized: "Diff") : diff.files.map { DecisionPath($0).name }.joined(separator: ", ")
  }
  var patchText: String { diff.lines.map(\.text).joined(separator: "\n") }
}

extension DiffView: NativeControlConfiguration {
  typealias Control = NativeToolDiffPanel
  typealias Coordinator = Void
  func makeControl(context: Context) -> NativeToolDiffPanel { NativeToolDiffPanel(frame: .zero) }
  func refresh(_ panel: NativeToolDiffPanel, context: Context) {
    panel.show(self, in: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control panel: NativeToolDiffPanel, context: Context)
    -> CGSize?
  { panel.size(fitting: proposal.width) }
}

struct ToolGroupView: Equatable {
  let entries: [ToolEntry]
  var summarizesSingleCall = false
  func makeView(in context: NativeViewContext) -> NativeView {
    guard let first = entries.first else { return NativeSlot(frame: .zero) }
    if entries.count == 1 && !summarizesSingleCall {
      return ToolRowView(entry: first).makeView(in: context)
    }
    let item: TranscriptItem =
      summarizesSingleCall
      ? .toolFragment(.summary(entries)) : .tools(id: Self.disclosureKey(entries), entries: entries)
    let row = TranscriptTableRow(
      .segment(.init(segment: .item(item), decorations: [:], duration: nil)))
    return TranscriptInlineStep(.summary(row), in: context)
  }
  static func disclosureKey(_ entries: [ToolEntry]) -> String { "tools-\(entries.first?.id ?? "")" }
  static func title(_ entries: [ToolEntry], isRunning: Bool) -> String {
    isRunning ? "Working with \(entries.count) tools" : ToolRunSummary.text(for: entries)
  }
}

struct ToolRowView {
  let entry: ToolEntry
  func makeView(in context: NativeViewContext) -> NativeView {
    TranscriptInlineStep(.tool(TranscriptToolMember(entry)), in: context)
  }
}

extension ToolTitle {
  func fileAction(using fileLinks: WorkspaceFileLinks?) -> ToolFileAction? {
    guard let file, let fileLinks, let target = fileLinks.toolFileTarget(file.path) else {
      return nil
    }
    return ToolFileAction(verb: file.verb, path: target.path) {
      guard let current = fileLinks.toolFileTarget(file.path) else { return }
      fileLinks.open(current)
    }
  }
}

extension ToolEntry {
  nonisolated enum SpecializedCard {
    case outbound(OutboundSessionMessage)
    case routing(Activity)
  }
  nonisolated var specializedCard: SpecializedCard? {
    if let message = OutboundSessionMessage(entry: self) { return .outbound(message) }
    if let activity = call?.activity, SmartRoutingPlan.toolNames.contains(activity.title) {
      return .routing(activity)
    }
    return nil
  }
  var disclosureKey: String { "tool-\(id)" }
  var cardSubtitle: String {
    let text = call?.activity?.summary ?? primary?.activity?.summary ?? ""
    return text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
  }
  var inputFields: [ToolField] {
    call?.activity?.detail("arguments").map(ToolFieldValue.fields(json:)) ?? []
  }
  var rawInputSections: [DetailSection] {
    guard let activity = call?.activity else { return [] }
    let sections = activity.details.filter { !OutboundSessionMessage.isMetadata($0.id) }
    if sections.isEmpty, !activity.summary.isEmpty {
      return [DetailSection(id: "summary", title: "Input", text: activity.summary, isCode: true)]
    }
    return sections
  }
  var rawResultSections: [DetailSection] {
    result?.activity?.details.filter { !OutboundSessionMessage.isMetadata($0.id) } ?? []
  }
  var cardDiff: (summary: DiffSummary, isInput: Bool)? {
    let output = result?.activity?.detail("output")
    if let call = call?.activity, let arguments = call.detail("arguments"),
      let diff = ToolEditDiff.diff(tool: call.title, arguments: arguments, output: output)
    {
      return (diff, true)
    }
    return output.flatMap(DiffSummary.find(in:)).map { ($0, false) }
  }
}

struct ToolRowDetails {
  let entry: ToolEntry
  let found: (summary: DiffSummary, isInput: Bool)?
  func makeView(in context: NativeViewContext) -> NativeView {
    NativeToolBody(self, context: context)
  }
}

private final class NativeToolBody: NativeLayoutView {
  private let model: ToolRowDetails
  private let panel: TranscriptToolDetails
  private let style: TranscriptNativeTextStyle
  init(_ model: ToolRowDetails, context: NativeViewContext) {
    self.model = model
    let disclosures = context.transcriptDisclosures ?? TranscriptDisclosures()
    style = TranscriptTableEnvironment.styled(context, disclosures: disclosures)
    panel = TranscriptToolDetails(style: style, disclosures: disclosures)
    super.init(frame: .zero)
    addSubview(panel)
    panel.sizeChanged = { [weak self] in self?.invalidateMeasurement() }
  }
  required init?(coder: NSCoder) { nil }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? Theme.transcriptWidth
    panel.show(model.entry, diff: model.found, width: width, styleSerial: style.serial)
    return CGSize(width: width, height: panel.idealHeight)
  }
}

nonisolated struct ToolTitle {
  let body: String
  var lineCountLabel: String?
  var file: (verb: String, path: String)?
  var label: String { lineCountLabel.map { "\(body) \($0)" } ?? body }
  private static let titleCharacters = 200
  static func text(tool: String, arguments: String?) -> String {
    formatted(tool: tool, arguments: arguments).label
  }
  static func formatted(tool: String, arguments: String?) -> Self {
    let (server, name) = split(tool)
    var values = object(arguments)
    if server == nil, let arguments {
      if values.isEmpty {
        let source = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if source.first != "{", source.first != "[" {
          let displayed = CLIToolArguments(source)
          for field in displayed.fields { values[field.key] = field.value }
          if name == "apply_patch", source.hasPrefix("changes: "),
            source.split(separator: "\n").last?.hasPrefix("path: ") == true
          {
            let changes = displayed.items("changes")
            if changes.allSatisfy({ $0["path"] != nil }) { values["changes"] = changes }
          }
        }
      }
      if ToolRunSummary.category(of: name) == .shell {
        for key in ["command", "cmd", "script"] {
          let command =
            values[key] as? String ?? (values[key] as? [String])?.joined(separator: "\n")
          if let command, !command.isEmpty { return commandTitle(command) }
        }
      }
    }
    if server == nil, let file = fileArgument(name, arguments: values) {
      let title = "\(file.verb) \(file.path)"
      let firstLine = title.prefix { !$0.isNewline }
      return Self(body: String(firstLine.prefix(titleCharacters)), file: file)
    }
    let formatted = server == nil ? format(name, arguments: values) : nil
    let title = formatted ?? humanized(name, server: server)
    let firstLine = title.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? title
    return Self(body: String(firstLine.prefix(titleCharacters)))
  }
  private static func commandTitle(_ command: String) -> Self {
    let lines = CLIToolCall.script(command).split(separator: "\n").map {
      $0.trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
    var first = lines.first { !$0.hasPrefix("#") } ?? lines.first ?? ""
    if first.hasSuffix("\\") { first = first.dropLast().trimmingCharacters(in: .whitespaces) }
    let extra = max(0, lines.count - 1)
    let lineCountLabel = extra > 0 ? "+\(extra) line\(extra == 1 ? "" : "s")" : nil
    let available = titleCharacters - 2 - (lineCountLabel.map { $0.count + 1 } ?? 0)
    return Self(body: "$ " + first.prefix(max(0, available)), lineCountLabel: lineCountLabel)
  }
  static func split(_ name: String) -> (server: String?, tool: String) {
    let bare = name.hasPrefix("mcp__") ? String(name.dropFirst("mcp__".count)) : name
    guard let separator = bare.range(of: "__") else { return (nil, name) }
    let server = String(bare[..<separator.lowerBound])
    let tool = String(bare[separator.upperBound...])
    let isAlphanumeric = { (character: Character?) in
      character?.isLetter == true || character?.isNumber == true
    }
    guard isAlphanumeric(server.first), isAlphanumeric(server.last), isAlphanumeric(tool.first)
    else { return (nil, name) }
    return server == "omnigent" ? split(tool) : (server, tool)
  }
  static func humanized(_ tool: String, server: String? = nil) -> String {
    var words = identifierWords(tool)
    if words.count > 1, words.first == "sys" { words.removeFirst() }
    let serverWords = server.map(identifierWords) ?? []
    var shared = 0
    while shared < serverWords.count, shared < words.count - 1, words[shared] == serverWords[shared]
    { shared += 1 }
    words.removeFirst(shared)
    if words.count > 1, let last = words.last, trailingVerbs.contains(last),
      !trailingVerbs.contains(words[0]), !leadingVerbs.contains(words[0])
    {
      words = [last] + words.dropLast()
    }
    let label = sentenceCase(words)
    return label.isEmpty ? tool : label
  }
  static func unwrappedShellCommand(_ command: String) -> String {
    let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
    let wrapper = #/^(?:\S+\/)?(?:bash|zsh|sh|dash|fish)\s+-l?c\s+(?<word>[\s\S]+)$/#
    guard let match = trimmed.wholeMatch(of: wrapper) else { return trimmed }
    let word = String(match.word).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let inner = shellWord(word)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !inner.isEmpty
    else { return trimmed }
    return inner
  }
  private static func format(_ name: String, arguments: [String: Any]) -> String? {
    if let label = labels[name] { return label }
    let text = { (key: String) in (arguments[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    if let (verb, keys) = argumentTitles[name] {
      return keys.lazy.compactMap(text).first.map { "\(verb) \($0)" }
    }
    let quoted = text("query").map { "\"\($0)\"" }
    return switch name {
    case "sys_os_shell", "bash": text("command").map { "$ \($0)" }
    case "shell": text("command").map { "$ \(unwrappedShellCommand($0))" }
    case "Bash": text("description") ?? text("command").map { "$ \($0)" }
    case "WebSearch", "web_search": quoted.map { "Web search: \($0)" }
    case "web_fetch": (quoted ?? text("url")).map { "Web fetch: \($0)" }
    case "Task": text("description").map { "Sub-agent: \($0)" } ?? "Run sub-agent"
    case "apply_patch": patchTitle(arguments["changes"])
    default: nil
    }
  }
  private static func fileArgument(_ name: String, arguments: [String: Any]) -> (
    verb: String, path: String
  )? {
    if name == "apply_patch", let changes = arguments["changes"] as? [[String: Any]],
      changes.count == 1, let path = changes.first?["path"] as? String, !path.isEmpty
    {
      return ("Edit", path)
    }
    guard let (verb, keys) = fileArguments[name],
      let path = keys.lazy.compactMap({ arguments[$0] as? String }).first(where: { !$0.isEmpty })
    else { return nil }
    return (verb, path)
  }
  private static let fileArguments: [String: (verb: String, keys: [String])] = [
    "sys_os_read": ("Read", ["path"]), "sys_os_write": ("Write", ["path"]),
    "sys_os_edit": ("Edit", ["path"]), "Read": ("Read", ["file_path"]),
    "Write": ("Write", ["file_path"]), "Edit": ("Edit", ["file_path"]),
    "MultiEdit": ("Edit", ["file_path"]), "NotebookEdit": ("Edit", ["notebook_path"]),
    "read": ("Read", ["filePath", "path"]), "write": ("Write", ["filePath", "path"]),
    "edit": ("Edit", ["filePath", "path"]), "view_image": ("View image", ["path"]),
  ]
  private static let argumentTitles: [String: (verb: String, keys: [String])] = [
    "Grep": ("Search:", ["pattern"]), "Glob": ("Find files:", ["pattern"]),
    "WebFetch": ("Web fetch:", ["url"]), "sys_session_send": ("Send to session:", ["session_id"]),
  ]
  private static func patchTitle(_ changes: Any?) -> String? {
    guard let changes = changes as? [Any], !changes.isEmpty else { return nil }
    return "Edit \(changes.count) files"
  }
  private static let labels = [
    "TodoWrite": "Update todos", "sys_read_inbox": "Read inbox", "list_tasks": "List tasks",
    "sys_session_list": "List child sessions", "sys_agent_list": "List agents",
    "sys_terminal_list": "List terminals",
  ]
  static func object(_ arguments: String?) -> [String: Any] {
    guard let data = arguments?.data(using: .utf8) else { return [:] }
    do { return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:] } catch {
      return [:]
    }
  }
  private static func shellWord(_ text: String) -> String? {
    var decoded = ""
    var rest = Substring(text)
    while let first = rest.first {
      if first == "'" {
        let body = rest.dropFirst()
        guard let end = body.firstIndex(of: "'") else { return nil }
        decoded += body[..<end]
        rest = body[body.index(after: end)...]
      } else if first == "\"" {
        guard let (inner, after) = doubleQuoted(rest.dropFirst()) else { return nil }
        decoded += inner
        rest = after
      } else if first == "\\" {
        guard let escaped = rest.dropFirst().first else { return nil }
        decoded.append(escaped)
        rest = rest.dropFirst(2)
      } else if first.isWhitespace {
        return nil
      } else {
        decoded.append(first)
        rest = rest.dropFirst()
      }
    }
    return decoded
  }
  private static func doubleQuoted(_ text: Substring) -> (String, Substring)? {
    var decoded = ""
    var rest = text
    while let first = rest.first {
      rest = rest.dropFirst()
      if first == "\"" { return (decoded, rest) }
      if first == "\\", let next = rest.first {
        if !"\\\"$`".contains(next) { decoded.append(first) }
        decoded.append(next)
        rest = rest.dropFirst()
      } else {
        decoded.append(first)
      }
    }
    return nil
  }
  private static func identifierWords(_ identifier: String) -> [String] {
    identifier.replacing(#/(?<lower>[a-z0-9])(?<upper>[A-Z])/#) { "\($0.lower) \($0.upper)" }
      .replacing(#/(?<run>[A-Z]+)(?<next>[A-Z][a-z])/#) { "\($0.run) \($0.next)" }.split {
        $0.isWhitespace || $0 == "_" || $0 == "." || $0 == "-"
      }.map { $0.lowercased() }
  }
  private static func sentenceCase(_ words: [String]) -> String {
    words.enumerated().map { index, word in
      if let acronym = acronyms[word] { return acronym }
      return index == 0 ? word.prefix(1).uppercased() + word.dropFirst() : word
    }.joined(separator: " ")
  }
  private static let acronyms = [
    "ai": "AI", "api": "API", "cli": "CLI", "csv": "CSV", "db": "DB", "html": "HTML",
    "http": "HTTP", "id": "ID", "ids": "IDs", "json": "JSON", "llm": "LLM", "mcp": "MCP",
    "os": "OS", "pdf": "PDF", "pr": "PR", "prs": "PRs", "sdk": "SDK", "sql": "SQL", "ssh": "SSH",
    "ui": "UI", "uri": "URI", "url": "URL", "urls": "URLs",
  ]
  private static let trailingVerbs: Set = [
    "add", "cancel", "close", "create", "delete", "get", "launch", "read", "remove", "rename",
    "send", "set", "start", "stop", "update", "write",
  ]
  private static let leadingVerbs: Set = [
    "apply", "check", "edit", "execute", "fetch", "find", "list", "load", "manage", "merge", "open",
    "poll", "post", "query", "reply", "resolve", "run", "search", "submit",
  ]
}

nonisolated extension Activity {
  var displayTitle: String { formattedTitle.label }
  var formattedTitle: ToolTitle {
    kind == .toolCall
      ? ToolTitle.formatted(tool: title, arguments: detail("arguments") ?? summary)
      : ToolTitle(body: title)
  }
}

nonisolated enum ToolRunFragment: Hashable, Sendable {
  case summary([ToolEntry])
  case execution(ToolEntry)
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
}

nonisolated struct ToolRunPresentation {
  private var watched: Set<String> = []
  private var starts: [String: Date] = [:]
  private var finishes: [String: Date] = [:]
  mutating func segments(
    for rows: [Row], timestamps: [String: Date], isRunning: Bool, closesLastTurn: Bool = false,
    now: Date = Date()
  ) -> [TurnSegment] {
    let items = TranscriptLayout.items(for: rows)
    let latest = items.last(where: { !$0.isActivityMarker })
    if !closesLastTurn, case .tools(let id, let entries) = latest,
      isRunning || entries.contains(where: { $0.call?.isStreaming == true && $0.isRunning })
    {
      watched.insert(id)
    }
    let presented = items.flatMap { item -> [TranscriptItem] in
      guard case .tools(let id, let entries) = item else { return [item] }
      let tail = watched.contains(id)
      guard tail || entries.contains(where: { $0.isPersistent }) else { return [item] }
      let timed = entries.map { initial in
        var entry = timedEntry(initial, timestamps: timestamps, watching: tail, now: now)
        let sameResponse =
          entry.call?.responseId != nil && entry.call?.responseId == latest?.responseID
        entry.isInLiveTurn =
          !closesLastTurn && (isRunning || entry.call?.isStreaming == true)
          && (item.id == latest?.id || sameResponse)
        return entry
      }
      return Self.fragments(timed, showsTail: tail).map { .toolFragment($0) }
    }
    return TurnLayout.segments(presented, isRunning: isRunning, closesLastTurn: closesLastTurn)
  }
  private mutating func timedEntry(
    _ initial: ToolEntry, timestamps: [String: Date], watching: Bool, now: Date
  ) -> ToolEntry {
    guard let call = initial.call else { return initial }
    var entry = initial
    if watching, initial.isRunning, initial.result == nil, starts[call.id] == nil {
      starts[call.id] = now
    }
    if let result = initial.result {
      if call.createdAt != nil, result.createdAt != nil { return entry }
      if let start = timestamps[call.id], let finish = timestamps[result.id] {
        entry.call?.createdAt = start
        entry.result?.createdAt = finish
        return entry
      }
      guard let start = starts[call.id] else { return entry }
      if finishes[call.id] == nil { finishes[call.id] = now }
      entry.call?.createdAt = start
      entry.result?.createdAt = finishes[call.id]
    } else if call.createdAt == nil {
      entry.call?.createdAt = timestamps[call.id] ?? starts[call.id]
    }
    return entry
  }
  static func fragments(_ entries: [ToolEntry], showsTail: Bool) -> [ToolRunFragment] {
    let tailStart = showsTail ? max(0, entries.count - 3) : entries.count
    var result: [ToolRunFragment] = []
    var older: [ToolEntry] = []
    for (index, entry) in entries.enumerated() {
      if index >= tailStart || entry.isPersistent || (showsTail && entry.isRunning) {
        if !older.isEmpty {
          result.append(.summary(older))
          older.removeAll(keepingCapacity: true)
        }
        result.append(.execution(entry))
      } else {
        older.append(entry)
      }
    }
    if !older.isEmpty { result.append(.summary(older)) }
    return result
  }
}

extension ToolEntry {
  nonisolated fileprivate var isPersistent: Bool {
    guard let name = call?.activity?.title else { return false }
    if SmartRoutingPlan.toolNames.contains(name) { return true }
    let nameWithoutServer = JournalWrite.ownTool(name)
    if nameWithoutServer == "sys_session_send" { return true }
    return OutboundSessionMessage(entry: self) != nil
  }
}

struct ToolRunFragmentView {
  let fragment: ToolRunFragment
  func makeView(in context: NativeViewContext) -> NativeView {
    switch fragment {
    case .summary(let entries):
      ToolGroupView(entries: entries, summarizesSingleCall: true).makeView(in: context)
    case .execution(let entry): ToolRowView(entry: entry).makeView(in: context)
    }
  }
}

extension TranscriptView {
  static func segments(for state: ConversationViewState) -> [TurnSegment] {
    var toolRuns = ToolRunPresentation()
    return toolRuns.segments(
      for: state.rows, timestamps: state.timestamps, isRunning: state.header.status == .running)
  }
}

nonisolated enum ToolFieldValue: Hashable, Sendable {
  case scalar(String)
  case empty
  case fields([ToolField])
  case code(String)
  static let fieldLimit = 4_000
  static func fields(json text: String) -> [ToolField] {
    guard text.count <= fieldLimit, let data = text.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
      case .fields(let fields) = value(object, depth: 0)
    else { return [] }
    return fields
  }
  static func value(_ object: Any, depth: Int) -> Self {
    switch object {
    case is NSNull: return .empty
    case let text as String: return .scalar(text)
    // swiftlint:disable:next legacy_objc_type
    case let number as NSNumber:
      let isFlag = CFGetTypeID(number) == CFBooleanGetTypeID()
      return .scalar(isFlag ? (number.boolValue ? "true" : "false") : number.stringValue)
    case let dictionary as [String: Any] where depth < 2:
      return .fields(
        dictionary.keys.sorted().map { key in
          ToolField(key: key, value: value(dictionary[key] as Any, depth: depth + 1))
        })
    // swiftlint:disable:next legacy_objc_type
    case let list as [Any] where list.allSatisfy({ $0 is String || $0 is NSNumber }):
      return .scalar(list.map { "\(value($0, depth: depth + 1).text)" }.joined(separator: ", "))
    default:
      let data = try? JSONSerialization.data(
        withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed])
      return .code(data.flatMap { String(data: $0, encoding: .utf8) } ?? "\(object)")
    }
  }
  var text: String {
    switch self {
    case .scalar(let text), .code(let text): text
    case .empty: "null"
    case .fields(let fields): fields.map { "\($0.key): \($0.value.text)" }.joined(separator: ", ")
    }
  }
}

nonisolated struct ToolField: Hashable, Sendable, Identifiable {
  let key: String
  let value: ToolFieldValue
  var id: String { key }
}

nonisolated enum ToolFieldOutput: Equatable {
  case grid([ToolField])
  case empty
  case text(String)
  case code(String)
  init(_ output: String) {
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    let fields = ToolFieldValue.fields(json: trimmed)
    if !fields.isEmpty {
      self = .grid(fields)
    } else if trimmed.isEmpty {
      self = .empty
    } else if !trimmed.contains("\n"), trimmed.count <= 200 {
      self = .text(trimmed)
    } else {
      self = .code(output)
    }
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
    if total < 3_600 { return "\(total / 60)m \(total % 60)s" }
    return "\(total / 3_600)h \(total / 60 % 60)m"
  }
}

nonisolated struct ToolGroupTiming {
  let start: Date
  let lastResult: Date?
  let runs: Bool
  init?(_ entries: [ToolEntry]) {
    var first: Date?
    var last: Date?
    var running = false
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
    let end = runs ? max(now, lastResult ?? now) : lastResult
    guard let end, end >= start else { return nil }
    return ToolExecutionTime.label(end.timeIntervalSince(start))
  }
}

nonisolated enum ToolEditDiff {
  private static let writeTools: Set = ["write", "sys_os_write"]
  private static let createdPrefixes = [
    "File created successfully at", "Created file successfully: ",
  ]
  static func diff(tool: String, arguments: String, output: String?) -> DiffSummary? {
    if writeTools.contains(baseName(tool)) {
      return writeDiff(arguments: arguments, output: output)
    }
    return ToolInputPreview.diff(in: arguments)
  }
  private static func baseName(_ tool: String) -> String {
    let name = tool.lowercased()
    return name.components(separatedBy: "__").last ?? name
  }
  private static func writeDiff(arguments: String, output: String?) -> DiffSummary? {
    guard let data = arguments.data(using: .utf8) else { return nil }
    let object: Any
    do { object = try JSONSerialization.jsonObject(with: data) } catch { return nil }
    guard let dictionary = object as? [String: Any], let content = dictionary["content"] as? String
    else { return nil }
    let path = ["file_path", "path", "filePath"].lazy.compactMap { dictionary[$0] as? String }.first
    let lines = content.isEmpty ? [] : content.components(separatedBy: "\n")
    let created = output.map(writeCreated) ?? false
    var diffLines: [DiffSummary.Line] = []
    if let path { diffLines.append(DiffSummary.Line(kind: .header, text: "+++ b/\(path)")) }
    diffLines += lines.map {
      created
        ? DiffSummary.Line(kind: .added, text: "+" + $0)
        : DiffSummary.Line(kind: .context, text: $0)
    }
    guard !diffLines.isEmpty else { return nil }
    return DiffSummary(
      files: path.map { [$0] } ?? [], added: created ? lines.count : 0, removed: 0, lines: diffLines
    )
  }
  private static func writeCreated(_ output: String) -> Bool {
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    if createdPrefixes.contains(where: trimmed.hasPrefix) { return true }
    return trimmed.hasPrefix("{")
      && (trimmed.contains("\"created\": true") || trimmed.contains("\"created\":true"))
  }
}

nonisolated struct OutboundSessionMessage {
  enum Status {
    case sending, sent, refused, unconfirmed
    var verb: String {
      switch self {
      case .sending: "Sending to"
      case .sent: "To"
      case .refused: "Not sent to"
      case .unconfirmed: "Could not confirm send to"
      }
    }
    var symbol: String {
      switch self {
      case .sending: "clock"
      case .sent: "arrow.turn.up.right"
      case .refused: "xmark.circle"
      case .unconfirmed: "exclamationmark.triangle"
      }
    }
  }
  let recipient: String
  let body: String
  let status: Status
  let error: String?
  func detail(expanded: Bool) -> String? {
    switch status {
    case .sent: expanded ? nil : SessionOrigin.preview(body)
    case .unconfirmed: "don't resend automatically"
    case .refused: error
    case .sending: nil
    }
  }
  func showsDuration(for entry: ToolEntry) -> Bool {
    status == .sending || (status != .sent && entry.result != nil)
  }
  private struct Input: Decodable {
    var message: String
    var sessionId: String?
    var placement: String?
  }
  private enum ReceiptKey: CodingKey { case queued, denied, delivery, error, reason }
  private struct Acknowledgement: Decodable {
    let outcome: (Status, String?)
    init(from decoder: any Decoder) throws {
      let fields = try decoder.container(keyedBy: ReceiptKey.self)
      let error = try fields.decodeIfPresent(String.self, forKey: .error)
      let denied = (try? fields.decode(Bool.self, forKey: .denied)) == true
      if denied || (try? fields.decode(String.self, forKey: .delivery)) == "refused" {
        let reason = try fields.decodeIfPresent(String.self, forKey: .reason)
        outcome = (.refused, error ?? reason)
      } else {
        let acknowledged = (try? fields.decode(Bool.self, forKey: .queued)) != nil
        outcome = (acknowledged && error == nil ? .sent : .unconfirmed, error)
      }
    }
  }
  private struct Handle: Decodable {
    var conversationId: String
    var initialMessage: Acknowledgement?
    var error: String?
  }
  private static let argumentsID = "session-message-input"
  private static let receiptID = "session-message-receipt"
  static func isMetadata(_ id: String) -> Bool { id == argumentsID || id == receiptID }
  init?(entry: ToolEntry) {
    guard let activity = entry.call?.activity, activity.kind == .toolCall,
      let tool = JournalWrite.ownTool(activity.title),
      tool == "sys_session_message" || tool == "sys_session_create",
      let input = Self.decode(Input.self, activity.detail(Self.argumentsID)),
      !input.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    body = input.message
    let receipt = entry.result?.activity?.detail(Self.receiptID)
    if tool == "sys_session_create" {
      guard let placement = input.placement, ["same_host", "host", "managed"].contains(placement),
        let handle = Self.decode(Handle.self, receipt),
        !handle.conversationId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      recipient = handle.conversationId
      (status, error) =
        handle.initialMessage?.outcome ?? (handle.error == nil ? .sent : .unconfirmed, handle.error)
    } else {
      guard let session = input.sessionId,
        !session.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      recipient = session
      if let acknowledgement = Self.decode(Acknowledgement.self, receipt) {
        (status, error) = acknowledgement.outcome
      } else if let result = entry.result {
        let output = result.activity?.detail("output") ?? result.text
        (status, error) = (.unconfirmed, JournalWrite.reportsError(output) ? output : nil)
      } else {
        (status, error) = (entry.isInLiveTurn && entry.isRunning ? .sending : .unconfirmed, nil)
      }
    }
  }
  private static func decode<T: Decodable>(_ type: T.Type, _ source: String?) -> T? {
    guard let source else { return nil }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try? decoder.decode(type, from: Data(source.utf8))
  }
}

nonisolated struct SmartRoutingPlan: Hashable, Sendable {
  struct Task: Hashable, Sendable {
    let title: String
    let agent: String
    let model: String?
    let rationale: String
  }
  static let toolNames: Set<String> = ["sys_advise_models", "mcp__omnigent__sys_advise_models"]
  let tasks: [Task]
  let isSized: Bool
  let sizedCount: Int
  static func read(arguments: String?, output: String?) -> Self {
    let planned = plannedTasks(arguments)
    let recommendations = output.flatMap(Self.recommendations)
    let rows = planned.isEmpty ? (recommendations ?? []).map { ($0.title, "") } : planned
    let byTitle = Dictionary(
      (recommendations ?? []).map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })
    let tasks = rows.map { title, agent in
      let recommendation = byTitle[title]
      let recommendedAgent = recommendation?.agent ?? ""
      return Task(
        title: title, agent: recommendedAgent.isEmpty ? agent : recommendedAgent,
        model: recommendation?.model, rationale: recommendation?.rationale ?? "")
    }
    return Self(
      tasks: tasks, isSized: recommendations != nil, sizedCount: recommendations?.count ?? 0)
  }
  func status(judging: Bool) -> String {
    let noun = tasks.count == 1 ? "task" : "tasks"
    if judging { return "Weighing \(tasks.count) \(noun)…" }
    return isSized ? "· sized \(sizedCount) \(noun)" : "· unavailable"
  }
  static let missingDecision = "No routing decision was recorded for this fan-out."
  static func shortModelName(_ model: String) -> String {
    let lower = model.lowercased()
    if let family = ["haiku", "sonnet", "opus"].first(where: { lower.contains($0) }) {
      return family
    }
    return lower.hasPrefix("databricks-") ? String(model.dropFirst("databricks-".count)) : model
  }
  private static func plannedTasks(_ arguments: String?) -> [(String, String)] {
    guard let arguments, let object = json(arguments) as? [String: Any],
      let tasks = object["tasks"] as? [Any]
    else { return [] }
    return tasks.compactMap { entry in
      guard let task = entry as? [String: Any], let title = task["title"] as? String, !title.isEmpty
      else { return nil }
      let agents = (task["agents"] as? [Any] ?? []).compactMap {
        ($0 as? [String: Any])?["agent"] as? String
      }
      return (title, agents.filter { !$0.isEmpty }.joined(separator: ", "))
    }
  }
  private struct Recommendation {
    let title: String
    let model: String
    let rationale: String
    let agent: String
  }
  // swiftlint:disable discouraged_optional_collection
  private static func recommendations(_ output: String) -> [Recommendation]? {
    var payload = json(output)
    if let blocks = payload as? [Any] {
      let text = blocks.lazy.compactMap { block -> String? in
        guard let block = block as? [String: Any], block["type"] as? String == "text" else {
          return nil
        }
        return block["text"] as? String
      }.first
      payload = text.flatMap(json)
    }
    guard let object = payload as? [String: Any], let list = object["recommendations"] as? [Any]
    else { return nil }
    return list.compactMap { entry in
      guard let item = entry as? [String: Any], let title = item["title"] as? String,
        !title.isEmpty, let model = item["model"] as? String, !model.isEmpty
      else { return nil }
      return Recommendation(
        title: title, model: model, rationale: item["rationale"] as? String ?? "",
        agent: item["agent"] as? String ?? "")
    }
  }
  // swiftlint:enable discouraged_optional_collection
  private static func json(_ text: String) -> Any? {
    text.data(using: .utf8).flatMap {
      try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed])
    }
  }
}
