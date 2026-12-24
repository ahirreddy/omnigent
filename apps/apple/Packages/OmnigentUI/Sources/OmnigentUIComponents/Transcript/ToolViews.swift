import CoreFoundation
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct DiffCountsView {
  let added: Int
  let removed: Int
  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    let font = context.font(.caption1, weight: .medium)
    if added > 0 {
      line.append(
        contentLabel(
          "+\(added)", font: font, color: ThemeColor.diffAdded.resolve(in: context), lines: 1))
    }
    if removed > 0 {
      line.append(
        contentLabel(
          "−\(removed)", font: font, color: ThemeColor.diffRemoved.resolve(in: context), lines: 1))
    }
    line.describeContent("\(added) lines added, \(removed) removed")
    return line
  }
}

/// A unified diff with tinted added and removed lines, its files named basename first.
struct DiffView {
  let diff: DiffSummary
  var maxLines = 400
  /// Shows the folded lines; `nil` only names how many there are.
  var showAll: (() -> Void)?
  var codeFont = Theme.codeFont
  /// Long lines wrap instead of scrolling sideways (phones).
  var wrapsLines = false

  var fileNames: String {
    diff.files.isEmpty
      ? String(localized: "Diff") : diff.files.map { DecisionPath($0).name }.joined(separator: ", ")
  }

  var patchText: String { diff.lines.map(\.text).joined(separator: "\n") }
}

#if os(macOS)
  extension DiffView: NativeControlConfiguration {
    typealias Control = MacToolDiffPanel
    typealias Coordinator = Void
    func makeControl(context: Context) -> MacToolDiffPanel { MacToolDiffPanel() }

    func refresh(_ panel: MacToolDiffPanel, context: Context) {
      panel.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: MacToolDiffPanel, context: Context)
      -> CGSize?
    {
      let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? nsView.naturalWidth
      return CGSize(width: width, height: nsView.height(for: width))
    }
  }
#else
  extension DiffView: NativeControlConfiguration {
    typealias Control = MobileToolDiffPanel
    typealias Coordinator = Void
    func makeControl(context: Context) -> MobileToolDiffPanel { MobileToolDiffPanel() }

    func refresh(_ panel: MobileToolDiffPanel, context: Context) {
      panel.show(self, in: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control panel: MobileToolDiffPanel, context: Context
    ) -> CGSize? {
      panel.size(fitting: proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil })
    }
  }
#endif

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
      ? .toolFragment(.summary(entries))
      : .tools(id: Self.disclosureKey(entries), entries: entries)
    let row = TranscriptTableRow(
      .segment(.init(segment: .item(item), decorations: [:], duration: nil)))
    return TranscriptInlineStep(.summary(row), in: context)
  }

  static func disclosureKey(_ entries: [ToolEntry]) -> String {
    "tools-\(entries.first?.id ?? "")"
  }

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
    guard let file, let fileLinks, let target = fileLinks.toolFileTarget(file.path)
    else { return nil }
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

  /// The edit the call's arguments describe, else a diff in its output.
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

/// The expanded body is shared by tool cards in both transcript renderers.
struct ToolRowDetails {
  let entry: ToolEntry
  let found: (summary: DiffSummary, isInput: Bool)?

  func makeView(in context: NativeViewContext) -> NativeView {
    NativeToolBody(self, context: context)
  }
}

/// Uses the same live segmented control, patch, fields and attachment views as the list cells.
private final class NativeToolBody: NativeLayoutView {
  #if os(macOS)
    private typealias Panel = MacToolDetails
  #else
    private typealias Panel = MobileToolDetails
  #endif
  private let model: ToolRowDetails
  private let panel: Panel
  private let style: TranscriptNativeTextStyle

  init(_ model: ToolRowDetails, context: NativeViewContext) {
    self.model = model
    let disclosures = context.transcriptDisclosures ?? TranscriptDisclosures()
    style = TranscriptTableEnvironment.styled(context, disclosures: disclosures)
    panel = Panel(style: style, disclosures: disclosures)
    super.init(frame: .zero)
    addSubview(panel)
    panel.sizeChanged = { [weak self] in self?.invalidateMeasurement() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? Theme.transcriptWidth
    #if os(macOS)
      panel.show(model.entry, diff: model.found, width: width, styleSerial: style.serial)
    #else
      panel.show(model.entry, diff: model.found, width: width)
    #endif
    return CGSize(width: width, height: panel.idealHeight)
  }
}

// MARK: - ToolTitle

/// A tool call's title as a person reads it, as the web's `toolTitle` does: "Read notes.md",
/// "$ ls -la", "Turn diff". The raw name stays on the activity, where layout rules match it.
nonisolated struct ToolTitle {
  let body: String
  var lineCountLabel: String?
  var file: (verb: String, path: String)?

  var label: String { lineCountLabel.map { "\(body) \($0)" } ?? body }

  private static let titleCharacters = 200

  /// The title of a call to `tool`.
  /// - Parameters:
  ///   - tool: The tool's raw name.
  ///   - arguments: The call's arguments (JSON), when known.
  /// - Returns: A formatted title, else the name as a sentence-case label.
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

  /// A script's first non-comment command and its remaining nonblank line count.
  private static func commandTitle(_ command: String) -> Self {
    let lines = CLIToolCall.script(command).split(separator: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    var first = lines.first { !$0.hasPrefix("#") } ?? lines.first ?? ""
    if first.hasSuffix("\\") { first = first.dropLast().trimmingCharacters(in: .whitespaces) }
    let extra = max(0, lines.count - 1)
    let lineCountLabel = extra > 0 ? "+\(extra) line\(extra == 1 ? "" : "s")" : nil
    let available = titleCharacters - 2 - (lineCountLabel.map { $0.count + 1 } ?? 0)
    return Self(body: "$ " + first.prefix(max(0, available)), lineCountLabel: lineCountLabel)
  }

  /// Splits `mcp__linear__get_issue` and `linear__get_issue` into server and tool. Omnigent's own
  /// MCP server carries the built-in tools, so its name is dropped.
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

  /// `manage_todo_list` as "Manage todo list": without `sys_`, a repeat of the server's name or a
  /// trailing verb out of place (`sys_timer_set` reads "Set timer").
  static func humanized(_ tool: String, server: String? = nil) -> String {
    var words = identifierWords(tool)
    if words.count > 1, words.first == "sys" { words.removeFirst() }
    let serverWords = server.map(identifierWords) ?? []
    var shared = 0
    while shared < serverWords.count, shared < words.count - 1, words[shared] == serverWords[shared]
    {
      shared += 1
    }
    words.removeFirst(shared)
    if words.count > 1, let last = words.last, trailingVerbs.contains(last),
      !trailingVerbs.contains(words[0]), !leadingVerbs.contains(words[0])
    {
      words = [last] + words.dropLast()
    }
    let label = sentenceCase(words)
    return label.isEmpty ? tool : label
  }

  /// Peels Codex's login-shell wrapper off a command: `/bin/bash -lc 'ls'` is `ls`. Anything after
  /// the wrapper that is not exactly one shell word stays as it was.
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

  /// A tool's explicit file operand. Patterns, commands and multi-file patches have no single target.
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
    "edit": ("Edit", ["filePath", "path"]),
    "view_image": ("View image", ["path"]),
  ]

  private static let argumentTitles: [String: (verb: String, keys: [String])] = [
    "Grep": ("Search:", ["pattern"]),
    "Glob": ("Find files:", ["pattern"]), "WebFetch": ("Web fetch:", ["url"]),
    "sys_session_send": ("Send to session:", ["session_id"]),
  ]

  /// The number of changes in a patch without a single named file.
  private static func patchTitle(_ changes: Any?) -> String? {
    guard let changes = changes as? [Any], !changes.isEmpty else { return nil }
    return "Edit \(changes.count) files"
  }

  private static let labels = [
    "TodoWrite": "Update todos", "sys_read_inbox": "Read inbox", "list_tasks": "List tasks",
    "sys_session_list": "List child sessions", "sys_agent_list": "List agents",
    "sys_terminal_list": "List terminals",
  ]

  /// A call's arguments as a JSON object; empty for anything else.
  static func object(_ arguments: String?) -> [String: Any] {
    guard let data = arguments?.data(using: .utf8) else { return [:] }
    do {
      return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    } catch {
      // A truncated preview or plain text names nothing: the title falls back to the tool's name.
      return [:]
    }
  }

  /// One shell word decoded (`'it'\''s'`, `"a \"b\""`, `ls`), or `nil` when it is more than one.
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
    identifier
      .replacing(#/(?<lower>[a-z0-9])(?<upper>[A-Z])/#) { "\($0.lower) \($0.upper)" }
      .replacing(#/(?<run>[A-Z]+)(?<next>[A-Z][a-z])/#) { "\($0.run) \($0.next)" }
      .split { $0.isWhitespace || $0 == "_" || $0 == "." || $0 == "-" }
      .map { $0.lowercased() }
  }

  private static func sentenceCase(_ words: [String]) -> String {
    words.enumerated().map { index, word in
      if let acronym = acronyms[word] { return acronym }
      return index == 0 ? word.prefix(1).uppercased() + word.dropFirst() : word
    }
    .joined(separator: " ")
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
  /// The title to show: a tool call's reads as a person would say it, anything else as reported.
  var displayTitle: String { formattedTitle.label }

  var formattedTitle: ToolTitle {
    kind == .toolCall
      ? ToolTitle.formatted(tool: title, arguments: detail("arguments") ?? summary)
      : ToolTitle(body: title)
  }
}

// MARK: - ToolRunPresentation

/// One line of a tool run the reader watched. A summary and its first execution have distinct IDs.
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

/// Remembers the runs this transcript saw live so completing a call or receiving the final
/// reply updates its status in place. A newly opened transcript can still fold old turns.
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
    if !closesLastTurn,
      case .tools(let id, let entries) = latest,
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
      return Self.fragments(timed, showsTail: tail).map {
        .toolFragment($0)
      }
    }
    return TurnLayout.segments(presented, isRunning: isRunning, closesLastTurn: closesLastTurn)
  }

  /// Prefer a pair of server timestamps. A call observed live also has a local receipt clock,
  /// used at both ends when the server did not timestamp the pair.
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

  /// The web's three-call live tail. An earlier call still running or routing a session stays
  /// on its own line. Only contiguous older calls share a summary.
  static func fragments(
    _ entries: [ToolEntry], showsTail: Bool
  ) -> [ToolRunFragment] {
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
  /// The transcript after turn folding.
  static func segments(for state: ConversationViewState) -> [TurnSegment] {
    var toolRuns = ToolRunPresentation()
    return toolRuns.segments(
      for: state.rows, timestamps: state.timestamps, isRunning: state.header.status == .running)
  }
}

// MARK: - ToolFieldsView

/// A tool call's input or result as the web's Fields view shows it: a JSON object's keys
/// beside their values, short text inline, anything else as code.
nonisolated enum ToolFieldValue: Hashable, Sendable {
  /// Text, a number or a flag, as written.
  case scalar(String)
  /// `null`.
  case empty
  /// An object's fields, in order.
  case fields([ToolField])
  /// Anything else (a list, a deep object), as two-space JSON.
  case code(String)

  /// The longest JSON the fields show; longer output stays code, as the web's preview limit.
  static let fieldLimit = 4_000

  /// `text` as fields when it is a JSON object that fits, else none.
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
      // JSONSerialization drops key order; sorted keys read the same every time.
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

  /// The value as one line of text.
  var text: String {
    switch self {
    case .scalar(let text), .code(let text): text
    case .empty: "null"
    case .fields(let fields): fields.map { "\($0.key): \($0.value.text)" }.joined(separator: ", ")
    }
  }
}

/// One labeled value.
nonisolated struct ToolField: Hashable, Sendable, Identifiable {
  let key: String
  let value: ToolFieldValue
  var id: String { key }
}

/// How the Fields tab presents a result, keeping the original bytes for code and copying.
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

// MARK: - ToolExecutionTime

/// The clock alongside an execution. A completed call keeps the span between its two records.
struct ToolExecutionTime {
  let entry: ToolEntry

  func makeView(in context: NativeViewContext) -> NativeView {
    ElapsedTimeline(
      start: entry.isRunning ? entry.call?.createdAt : nil, font: context.font(.caption1)
    ) { now in
      Self.duration(of: entry, now: now).map(Self.label) ?? ""
    }
  }

  nonisolated static func duration(of entry: ToolEntry, now: Date) -> TimeInterval? {
    guard let start = entry.call?.createdAt, start.timeIntervalSince1970 > 0,
      let end = entry.result?.createdAt ?? (entry.isRunning ? now : nil), end >= start
    else { return nil }
    return end.timeIntervalSince(start)
  }

  nonisolated static func label(_ seconds: TimeInterval) -> String {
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

/// Wall time from the first command's start to the last result, including overlapping calls.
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
    self.start = first
    lastResult = last
    runs = running
  }

  func label(at now: Date) -> String? {
    let end = runs ? max(now, lastResult ?? now) : lastResult
    guard let end, end >= start else { return nil }
    return ToolExecutionTime.label(end.timeIntervalSince(start))
  }
}

// MARK: - ToolEditDiff

/// The change a file-edit tool call made, read from its arguments as the web's `toolEditDiff`
/// does: edit pairs and patches through ``ToolInputPreview``, and a full-file write as its
/// content, counted as added only when the output says the write created the file.
nonisolated enum ToolEditDiff {
  /// Claude `Write`, Omnigent `sys_os_write`, Pi and OpenCode `write`.
  private static let writeTools: Set = ["write", "sys_os_write"]
  private static let createdPrefixes = [
    "File created successfully at", "Created file successfully: ",
  ]

  /// The diff a call's arguments describe, or `nil` when they carry no change.
  /// - Parameters:
  ///   - tool: The tool's name.
  ///   - arguments: The call's arguments (JSON).
  ///   - output: The call's output, when it finished.
  /// - Returns: The diff.
  static func diff(tool: String, arguments: String, output: String?) -> DiffSummary? {
    if writeTools.contains(baseName(tool)) {
      return writeDiff(arguments: arguments, output: output)
    }
    return ToolInputPreview.diff(in: arguments)
  }

  /// `omnigent__write` and `mcp__server__write` name the same tool as `write`.
  private static func baseName(_ tool: String) -> String {
    let name = tool.lowercased()
    return name.components(separatedBy: "__").last ?? name
  }

  private static func writeDiff(arguments: String, output: String?) -> DiffSummary? {
    guard let data = arguments.data(using: .utf8) else { return nil }
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      // A truncated argument preview: there is no content to show as a diff.
      return nil
    }
    guard let dictionary = object as? [String: Any],
      let content = dictionary["content"] as? String
    else { return nil }
    let path = ["file_path", "path", "filePath"].lazy.compactMap { dictionary[$0] as? String }
      .first
    let lines = content.isEmpty ? [] : content.components(separatedBy: "\n")
    let created = output.map(writeCreated) ?? false
    var diffLines: [DiffSummary.Line] = []
    if let path {
      diffLines.append(DiffSummary.Line(kind: .header, text: "+++ b/\(path)"))
    }
    diffLines += lines.map {
      created
        ? DiffSummary.Line(kind: .added, text: "+" + $0)
        : DiffSummary.Line(kind: .context, text: $0)
    }
    guard !diffLines.isEmpty else { return nil }
    return DiffSummary(
      files: path.map { [$0] } ?? [], added: created ? lines.count : 0, removed: 0,
      lines: diffLines)
  }

  /// Whether a write's output says the file did not exist before (Claude, OpenCode, Omnigent).
  private static func writeCreated(_ output: String) -> Bool {
    let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
    if createdPrefixes.contains(where: trimmed.hasPrefix) { return true }
    return trimmed.hasPrefix("{")
      && (trimmed.contains("\"created\": true") || trimmed.contains("\"created\":true"))
  }
}
