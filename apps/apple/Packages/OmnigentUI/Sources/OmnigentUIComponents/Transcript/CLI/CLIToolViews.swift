import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// One step of the plan a tool call updates.
nonisolated struct CLIPlanStep: Hashable, Sendable {
  enum Status: Hashable, Sendable {
    case pending
    case inProgress
    case completed
  }

  var text: String
  var status: Status
}

/// What a tool call does, read from its name and arguments the way the Codex CLI names it: a
/// command it ran, a file it read, a search, a plan it updated, or a call to some other tool.
nonisolated enum CLIToolCall: Hashable, Sendable {
  /// A shell command: its script, one line or several.
  case command(String)
  case read(String)
  case list(String)
  case search(query: String, path: String?)
  case plan(note: String?, steps: [CLIPlanStep])
  /// A file edit and the path its arguments name; its change is read apart (``ToolEditDiff``).
  case edit(String?)
  /// Any other tool: `server.tool` and its arguments on one line.
  case other(name: String, arguments: String)

  /// The longest one-line arguments a call shows.
  static let argumentCharacters = 160
  private static let pathKeys = [
    "file_path", "path", "filePath", "file", "filename", "notebook_path",
  ]
  private static let queryKeys = ["pattern", "query", "regex"]
  private static let scopeKeys = ["path", "glob", "directory"]

  init(tool: String, arguments: String) {
    let arguments = CLIToolArguments(arguments)
    // Arguments with no fields (a bare command or path) are the subject themselves.
    let firstLine = arguments.bare.split(separator: "\n").first.map(String.init)
    let (server, base) = ToolTitle.split(tool)
    let name = base.isEmpty ? "tool" : base
    let steps = Self.steps(arguments.items("plan") + arguments.items("todos"))
    if !steps.isEmpty {
      self = .plan(note: arguments.value(["explanation"]), steps: steps)
      return
    }
    switch server == nil ? ToolRunSummary.category(of: name) : nil {
    case .shell:
      let script = arguments.value(["command", "cmd", "script"]).map(Self.script)
      self = .command(script ?? (arguments.bare.isEmpty ? name : arguments.bare))
    case .read: self = .read(arguments.value(Self.pathKeys) ?? firstLine ?? name)
    case .list: self = .list(arguments.value(["pattern"] + Self.scopeKeys) ?? firstLine ?? ".")
    case .search:
      self = .search(
        query: arguments.value(Self.queryKeys) ?? firstLine ?? name,
        path: arguments.value(Self.scopeKeys))
    case .edit: self = .edit(arguments.value(Self.pathKeys))
    case nil:
      let fields = arguments.fields.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
      self = .other(
        name: server.map { "\($0).\(name)" } ?? name,
        arguments: Self.oneLine(fields.isEmpty ? arguments.bare : fields))
    }
  }

  /// The line an "Explored" cell shows for a call that only looks around: its verb and what
  /// it looked at.
  var explored: (title: String, target: String)? {
    switch self {
    case .read(let path): ("Read", DecisionPath(path).name)
    case .list(let path): ("List", path)
    case .search(let query, _): ("Search", query)
    case .command, .plan, .edit, .other: nil
    }
  }

  /// A call whose output may be the diff it made: an edit, or a tool this app does not know.
  var reportsChanges: Bool {
    switch self {
    case .edit, .other: true
    case .command, .read, .list, .search, .plan: false
    }
  }

  /// The script a shell call runs, without the login shell some harnesses wrap around it.
  static func script(_ command: String) -> String {
    let words = command.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
    // An argument list reads one word a line: the shell, `-lc`, then the script.
    if words.count == 3, ["-lc", "-c"].contains(words[1]) { return String(words[2]) }
    return ToolTitle.unwrappedShellCommand(command)
  }

  /// The steps of a plan update or a todo list, from its listed objects.
  private static func steps(_ items: [[String: String]]) -> [CLIPlanStep] {
    items.compactMap { item in
      guard let text = item["step"] ?? item["content"] ?? item["title"] else { return nil }
      let status: CLIPlanStep.Status =
        switch item["status"]?.lowercased() {
        case "completed", "done": .completed
        case "in_progress", "active": .inProgress
        default: .pending
        }
      return CLIPlanStep(text: text, status: status)
    }
  }

  /// Arguments on one line, cut at ``argumentCharacters``.
  static func oneLine(_ arguments: String) -> String {
    let line = arguments.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count > argumentCharacters
      ? String(line.prefix(argumentCharacters)) + "\u{2026}" : line
  }
}

/// A tool call as the CLI draws it: what it does, the change it made and its output.
nonisolated struct CLIToolStep: Hashable, Sendable, Identifiable {
  let entry: ToolEntry
  let call: CLIToolCall
  /// The edit the call's arguments describe, else a diff in its output.
  let diff: DiffSummary?

  var id: String { entry.id }

  init(_ entry: ToolEntry) {
    self.entry = entry
    let activity = entry.call?.activity
    let arguments = activity.map { $0.detail("arguments") ?? $0.summary } ?? ""
    call = CLIToolCall(tool: entry.primary?.activity?.title ?? "", arguments: arguments)
    let output = entry.result?.activity?.detail("output")
    let edit = activity.flatMap {
      ToolEditDiff.diff(tool: $0.title, arguments: arguments, output: output)
    }
    diff = edit ?? (call.reportsChanges ? output.flatMap(DiffSummary.find(in:)) : nil)
  }

  /// The result's output section, else its text; `nil` when there is none.
  var output: String? {
    let text = entry.result?.activity?.detail("output") ?? entry.result?.text ?? ""
    let trimmed = text.trimmingCharacters(in: .newlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// What Copy input copies: the command itself, else the arguments as recorded.
  var input: String {
    let recorded = entry.call?.activity?.summary ?? ""
    if case .command(let script) = call, !recorded.isEmpty { return script }
    return recorded
  }
}

/// A run of tool calls as the cells a terminal draws: calls that only look around share one
/// "Explored" cell, every other call has its own.
nonisolated enum CLIToolCell: Hashable, Sendable, Identifiable {
  case explored([CLIToolStep])
  case call(CLIToolStep)

  var id: String {
    switch self {
    case .explored(let steps): "explored:\(steps.first?.id ?? "")"
    case .call(let step): step.id
    }
  }

  static func cells(for entries: [ToolEntry]) -> [Self] {
    var cells: [Self] = []
    for step in entries.map(CLIToolStep.init) {
      if step.call.explored != nil, case .explored(let run) = cells.last {
        cells[cells.count - 1] = .explored(run + [step])
      } else if step.call.explored != nil {
        cells.append(.explored([step]))
      } else {
        cells.append(.call(step))
      }
    }
    return cells
  }
}

/// One line under "Explored": a search, a listing, or the files read one after another.
nonisolated struct CLIExploredLine: Hashable, Sendable, Identifiable {
  var steps: [CLIToolStep]

  var id: String { steps.first?.id ?? "" }

  /// Reads that worked, which the next read joins.
  private var isReads: Bool {
    steps.allSatisfy { step in
      if case .read = step.call { return !step.entry.isFailure }
      return false
    }
  }

  static func lines(for steps: [CLIToolStep]) -> [Self] {
    var lines: [Self] = []
    for step in steps {
      let line = Self(steps: [step])
      if line.isReads, lines.last?.isReads == true {
        lines[lines.count - 1].steps.append(step)
      } else {
        lines.append(line)
      }
    }
    return lines
  }

  /// "Read", "List" or "Search".
  var title: String { steps.first?.call.explored?.title ?? "" }

  /// The files' names, each once, or the listing's path or the search's query.
  var targets: [String] {
    var seen: Set<String> = []
    return steps.compactMap(\.call.explored?.target).filter { seen.insert($0).inserted }
  }

  /// Where a search looked.
  var scope: String? {
    if case .search(_, let path) = steps.first?.call { return path }
    return nil
  }
}

// MARK: - CLIToolArguments

/// A tool call's arguments as the core records them for display: one `key: value` line per
/// field, keys sorted, a nested list's entries on the lines that follow. JSON arguments read
/// the same way.
nonisolated struct CLIToolArguments: Hashable, Sendable {
  /// A field: its key, and its value with any lines that continue it.
  struct Field: Hashable, Sendable {
    var key: String
    var value: String
  }

  /// The top-level fields, in order.
  let fields: [Field]
  /// The arguments when they have no fields: a bare command, path or query.
  let bare: String
  private let text: String

  init(_ arguments: String) {
    let object = ToolTitle.object(arguments)
    guard object.isEmpty else {
      fields = object.keys.sorted().map { Field(key: $0, value: Self.display(object[$0] ?? "")) }
      text = fields.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
      bare = ""
      return
    }
    text = arguments
    let pairs = Self.pairs(text[...])
    // Keys come sorted, so a line whose key does not sort later continues the last value.
    fields = pairs.reduce(into: []) { fields, pair in
      if let last = fields.last, pair.key <= last.key {
        fields[fields.count - 1].value += "\n\(pair.key): \(pair.value)"
      } else {
        fields.append(pair)
      }
    }
    bare = pairs.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
  }

  /// The value of the first of `keys` that has one.
  func value(_ keys: [String]) -> String? {
    keys.lazy.compactMap { key in fields.first { $0.key == key }?.value }.first { !$0.isEmpty }
  }

  /// The objects listed under `key`: each starts where the sorted keys start over.
  func items(_ key: String) -> [[String: String]] {
    let marker = "\(key): "
    // The key opens a line: the text's first, or a later one.
    guard let open = text.range(of: text.hasPrefix(marker) ? marker : "\n" + marker)
    else { return [] }
    var items: [[Field]] = []
    for pair in Self.pairs(text[open.upperBound...]) {
      if let last = items.last?.last, pair.key > last.key {
        items[items.count - 1].append(pair)
      } else {
        items.append([pair])
      }
    }
    return items.map { item in Dictionary(item.map { ($0.key, $0.value) }) { first, _ in first } }
  }

  /// The `key: value` lines of `text`; a line that is not one continues the value before it.
  private static func pairs(_ text: Substring) -> [Field] {
    let line = /(?<key>[A-Za-z_\-][A-Za-z0-9_.\-]*): (?<value>.*)/
    var pairs: [Field] = []
    for row in text.split(separator: "\n", omittingEmptySubsequences: false) {
      if let match = row.wholeMatch(of: line) {
        pairs.append(Field(key: String(match.key), value: String(match.value)))
      } else if !pairs.isEmpty {
        pairs[pairs.count - 1].value += "\n\(row)"
      }
    }
    return pairs
  }

  /// A JSON value as the core's display text writes it.
  private static func display(_ value: Any) -> String {
    switch value {
    case let text as String: text
    case let list as [Any]: list.map(display).joined(separator: "\n")
    case let object as [String: Any]:
      object.keys.sorted().map { "\($0): \(display(object[$0] ?? ""))" }.joined(separator: "\n")
    default: value is NSNull ? "" : "\(value)"
    }
  }
}

// MARK: - CLIToolCells

/// A command as the Codex CLI shows it: colored as shell, its first line beside "Ran".
enum CLIShell {
  nonisolated static func lines(_ script: String) -> [String] {
    script.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }

  static func highlighted(_ text: String, _ palette: CLIPalette) -> AttributedString {
    CodeHighlighting.attributed(text, spans: CodeHighlighting.spans(text, language: "bash")) {
      CLICodeHighlightCache.color($0, palette).color
    }
  }
}

/// "(+3 -1)": added lines green, removed lines red.
nonisolated enum CLIDiffCounts {
  static func append(
    to line: inout CLILineText, added: Int, removed: Int, _ palette: CLIPalette
  ) {
    line.append(" (")
    line.append("+\(added)", palette.added)
    line.append(" ")
    line.append("-\(removed)", palette.failure)
    line.append(")")
  }
}

enum CLIDiffFiles {
  static let previewRows = 12
  static let maxRows = 400

  nonisolated static func rows(of files: [CLIDiffFile], limit: Int) -> [[CLIDiffFile.Row]] {
    var budget = limit
    return files.map { file in
      let rows = Array(file.rows.prefix(budget))
      budget -= rows.count
      return rows
    }
  }
}

struct CLIExploredCell {
  let steps: [CLIToolStep]

  func makeView(in context: NativeViewContext) -> NativeView {
    let running = steps.contains { $0.entry.isRunning }
    var header = CLILineText()
    header.append(running ? "Exploring" : "Explored", bold: true)
    let stack = NativeStack(.vertical, spacing: CLIFontSize(context).lineSpacing)
    stack.append(
      CLIBulletLine(
        line: header, marker: running ? context.cliPalette.marker : nil, isLive: running
      ).makeView(in: context))
    for (index, line) in CLIExploredLine.lines(for: steps).enumerated() {
      stack.append(exploredRow(line, isFirst: index == 0, in: context))
    }
    return stack
  }

  private func exploredRow(_ line: CLIExploredLine, isFirst: Bool, in context: NativeViewContext)
    -> NativeView
  {
    let disclosure = RowDisclosure(context)
    let expanded = disclosure.binding("cli-explored-\(line.id)")
    return ObservedContent {
      let trees: [CLIWorkTree] =
        expanded.value
        ? line.steps.map { step in
          let key = "cli-explored-output-\(line.id)-\(step.id)"
          return CLIWorkTree(
            text: step.output ?? "(no output)", color: context.cliPalette.dim,
            limit: 40, showsAll: disclosure.isExpanded(key), action: key, indent: 2)
        } : []
      let detail = CLIWorkDetail.branch(
        line.text(context.cliPalette), isFirst: isFirst, id: line.id, trees: trees)
      let content = NativeCLIText(.detail(detail), in: context)
      content.onMore = { disclosure.choose(true, for: $0) }
      let actions = CLIToolStep.actions(for: line.steps, isExpanded: expanded.value) {
        expanded.value.toggle()
      }
      return content.cliActions(actions, in: context)
    }.named("tool-\(line.id)")
  }
}

extension CLIExploredLine {
  /// "Read a.swift, b.swift", "Search query in path" or "List path"; a failure says so.
  nonisolated func text(_ palette: CLIPalette) -> CLILineText {
    var text = CLILineText()
    text.append(title, palette.marker)
    for (index, target) in targets.enumerated() {
      text.append(index == 0 ? " " : ", ", palette.dim)
      text.append(target)
    }
    if let scope {
      text.append(" in ", palette.dim)
      text.append(scope)
    }
    if steps.contains(where: \.entry.isFailure) { text.append(" (failed)", palette.failure) }
    return text
  }
}

// MARK: - CLIToolViews

struct CLIToolLines: Equatable {
  let entries: [ToolEntry]

  func makeView(in context: NativeViewContext) -> NativeView {
    let agents = entries.filter(CLIAgentTool.isAgent)
    let stack = NativeStack(.vertical, spacing: CLIMetrics.blockGap)
    for cell in CLIToolCell.cells(for: entries.filter { !CLIAgentTool.isAgent($0) }) {
      switch cell {
      case .explored(let steps): stack.append(CLIExploredCell(steps: steps).makeView(in: context))
      case .call(let step): stack.append(CLIToolLine(step: step).makeView(in: context))
      }
    }
    for entry in agents {
      stack.append(CLIAgentLine(entry: entry, phase: .started).makeView(in: context))
    }
    for entry in agents where !entry.isRunning {
      stack.append(CLIAgentLine(entry: entry, phase: .finished).makeView(in: context))
    }
    return stack.named(entries.first.map { "tool-group-\($0.id)" } ?? "tool-group")
  }
}

nonisolated enum CLIAgentTool {
  static let names: Set<String> = [
    "spawn_agent", "agent", "task", "subagent", "sub_agent", "delegate", "start_agent",
  ]

  static func isAgent(_ entry: ToolEntry) -> Bool {
    names.contains((entry.primary?.activity?.title ?? "").lowercased())
  }
}

/// "Started `/root/sample_list`" or "Completed `/root/sample_list`" for a sub-agent tool.
struct CLIAgentLine {
  enum Phase {
    case started
    case finished
  }

  let entry: ToolEntry
  let phase: Phase

  private var subject: String {
    let summary = entry.call?.activity?.summary ?? entry.primary?.activity?.summary ?? ""
    let first = summary.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
    return first.isEmpty ? (entry.primary?.activity?.title ?? "agent") : first
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let palette = context.cliPalette
    var line = CLILineText()
    switch phase {
    case .started: line.append("Started", bold: true)
    case .finished where entry.isFailure: line.append("Failed", palette.failure, bold: true)
    case .finished: line.append("Completed", bold: true)
    }
    line.append(" ")
    line.append("`\(subject)`", palette.path)
    let output = entry.result?.activity?.detail("output") ?? ""
    // Still while running: the turn's working line is its one live marker.
    return CLIBulletLine(
      line: line, marker: entry.isFailure && phase == .finished ? palette.failure : nil
    )
    .makeView(in: context)
    .cliActions(
      output.isEmpty || phase == .started
        ? []
        : [
          CLIAction(
            title: "Copy result", systemImage: "doc.on.clipboard",
            identifier: "tool-copy-output-\(entry.id)", perform: { Pasteboard.copy(output) })
        ], in: context
    )
    .named("tool-\(entry.id)-\(phase == .started ? "started" : "finished")")
  }
}

extension CLIToolStep {
  /// Show output, Copy input and Copy output for the steps a cell or one of its lines holds.
  @MainActor
  static func actions(
    for steps: [Self], isExpanded: Bool, toggle: @escaping @MainActor () -> Void
  ) -> [CLIAction] {
    let id = steps.first?.id ?? ""
    var actions = [
      CLIAction(
        title: isExpanded ? "Hide output" : "Show output",
        systemImage: isExpanded ? "chevron.up" : "chevron.down",
        identifier: "tool-toggle-\(id)", perform: toggle)
    ]
    let input = steps.map(\.input).filter { !$0.isEmpty }.joined(separator: "\n")
    if !input.isEmpty {
      actions.append(
        CLIAction(
          title: "Copy input", systemImage: "doc.on.doc", identifier: "tool-copy-input-\(id)",
          perform: { Pasteboard.copy(input) }))
    }
    let output = steps.compactMap(\.output).joined(separator: "\n")
    if !output.isEmpty {
      actions.append(
        CLIAction(
          title: "Copy output", systemImage: "doc.on.clipboard",
          identifier: "tool-copy-output-\(id)", perform: { Pasteboard.copy(output) }))
    }
    return actions
  }
}

extension CLIToolStep {
  /// An edit, by its call or the diff it made.
  nonisolated var isEdit: Bool {
    if case .edit = call { return true }
    return diff != nil
  }

  /// The files its diff changes.
  nonisolated var files: [CLIDiffFile] { diff.map(CLIDiffFile.files(in:)) ?? [] }

  /// The line's marker: a failed edit's cross, else the bullet.
  nonisolated var glyph: String { isEdit && entry.isFailure ? CLIBullet.failed : CLIBullet.glyph }

  /// Red for a failure, pulsing while it runs, green for a command or call that worked.
  nonisolated func marker(_ palette: CLIPalette) -> SRGB? {
    if entry.isFailure { return palette.failure }
    if entry.isRunning { return palette.marker }
    if case .plan = call { return nil }
    return isEdit ? nil : palette.added
  }

  /// "Ran git status", "Called server.tool(arguments)", "Updated Plan" or an edit's line.
  func line(_ files: [CLIDiffFile], palette: CLIPalette) -> CLILineText {
    var line = CLILineText()
    if isEdit {
      editLine(&line, files, palette: palette)
    } else if case .command(let script) = call {
      line.append(entry.isRunning ? "Running" : "Ran", bold: true)
      line.append(" ")
      line.append(shell: CLIShell.lines(script).first ?? "", palette)
    } else if case .other(let name, let arguments) = call {
      // A result whose call is not on screen has only its own title to show.
      let verb = entry.isRunning ? "Calling " : "Called "
      line.append(entry.call == nil ? "" : verb, bold: true)
      line.append(name, entry.call == nil ? nil : palette.marker)
      line.append(arguments.isEmpty ? "" : "(")
      line.append(arguments, palette.dim)
      line.append(arguments.isEmpty ? "" : ")")
    } else {
      line.append("Updated Plan", bold: true)
    }
    return line
  }

  /// "Edited App.swift (+3 -1)", "Added notes.md (+2 -0)" or "Edited 2 files (+6 -1)".
  private nonisolated func editLine(
    _ line: inout CLILineText, _ files: [CLIDiffFile], palette: CLIPalette
  ) {
    var subject = files.count > 1 ? "\(files.count) files" : files.first?.path ?? ""
    if case .edit(let path) = call, subject.isEmpty { subject = path ?? "files" }
    if entry.isFailure {
      line.append("Failed to edit \(subject)", palette.failure, bold: true)
      return
    }
    let verb = files.count == 1 ? files[0].verb : "Edited"
    line.append(entry.isRunning ? "Editing" : verb, bold: true)
    line.append(" \(subject)")
    if let diff, diff.added + diff.removed > 0 {
      CLIDiffCounts.append(to: &line, added: diff.added, removed: diff.removed, palette)
    }
  }
}

/// One tool call's cell: its header line, then what it left on the `└` branch: a command's
/// first lines of output, an edit's changed lines, a plan's steps.
struct CLIToolLine {
  /// The output lines a cell shows before "… +N lines".
  static let previewLines = 3
  /// The lines of a command after its first that a cell shows.
  static let commandLines = 2

  let step: CLIToolStep

  private var entry: ToolEntry { step.entry }

  func makeView(in context: NativeViewContext) -> NativeView {
    let expanded = RowDisclosure(context).binding("cli-tool-\(step.id)")
    let files = step.files
    return ObservedContent(
      reading: { expanded.value },
      render: { shown in
        let palette = context.cliPalette
        let stack = NativeStack(.vertical, spacing: CLIFontSize(context).lineSpacing)
        stack.append(
          CLIBulletLine(
            line: step.line(files, palette: palette), marker: step.marker(palette),
            isLive: entry.isRunning, glyph: step.glyph,
            spokenPrefix: entry.isFailure && !step.isEdit ? "Failed: " : ""
          )
          .makeView(in: context))
        if shown, context.transcriptAppearance.outputRendering == .rich {
          appendRich(to: stack, in: context)
        } else {
          appendDetails(files, expanded: expanded, to: stack, in: context)
        }
        if shown {
          let attachments = (entry.call?.attachments ?? []) + (entry.result?.attachments ?? [])
          if !attachments.isEmpty {
            stack.append(AttachmentStrip(attachments: attachments).makeView(in: context))
          }
        }
        let controls = CLIToolStep.actions(for: [step], isExpanded: shown) {
          expanded.value.toggle()
        }
        return stack.cliActions(controls, in: context)
      }
    ).named("tool-\(entry.id)")
  }

  private func appendDetails(
    _ files: [CLIDiffFile], expanded: NativeValue<Bool>, to stack: NativeStack,
    in context: NativeViewContext
  ) {
    func add(_ detail: CLIWorkDetail) {
      let content = NativeCLIText(.detail(detail), in: context)
      content.onMore = { _ in expanded.value = true }
      stack.append(content)
    }
    if case .command(let script) = step.call, !step.isEdit {
      let lines = Array(CLIShell.lines(script).dropFirst())
      if !lines.isEmpty {
        add(
          .commandLines(lines, limit: Self.commandLines, showsAll: expanded.value, action: step.id))
      }
    }
    if case .plan(let note, let steps) = step.call {
      add(.plan(note: note, steps: steps))
    } else if !files.isEmpty, !entry.isFailure {
      add(
        .diff(
          files, limit: expanded.value ? CLIDiffFiles.maxRows : CLIDiffFiles.previewRows,
          action: step.id))
    } else if let output = step.output {
      add(
        .tree(
          CLIWorkTree(
            text: output, color: context.cliPalette.dim, limit: Self.previewLines,
            showsAll: expanded.value, action: step.id)))
    } else if !entry.isRunning {
      add(
        .tree(
          CLIWorkTree(
            text: "(no output)", color: context.cliPalette.dim, limit: 1, showsAll: true,
            action: step.id)))
    }
  }

  private func appendRich(to stack: NativeStack, in context: NativeViewContext) {
    if let diff = step.diff { stack.append(DiffView(diff: diff).makeView(in: context)) }
    for row in [entry.call, entry.result].compactMap(\.self) {
      if let activity = row.activity, !activity.details.isEmpty {
        stack.append(
          DetailSectionsView(sections: activity.details, rowID: row.id).makeView(in: context))
      }
    }
  }
}

// MARK: - CLIDiffRows

/// One file's change as the Codex CLI lists it under an edit: its lines numbered, each added,
/// removed or unchanged, with a gap between two hunks.
nonisolated struct CLIDiffFile: Hashable, Sendable {
  enum Change: Hashable, Sendable {
    case added
    case deleted
    case edited
  }

  struct Row: Hashable, Sendable {
    /// `nil` for the gap between two hunks.
    var kind: DiffLineKind?
    var number: Int?
    var text: String
  }

  var path: String
  var change: Change
  var added = 0
  var removed = 0
  /// A hunk header placed the lines, so they are a change inside the file.
  var hasHunks = false
  var rows: [Row] = []

  /// "Added", "Deleted" or "Edited".
  var verb: String {
    switch change {
    case .added: "Added"
    case .deleted: "Deleted"
    case .edited: "Edited"
    }
  }

  /// The files of `diff`, in order. A change with no file header is one unnamed file.
  static func files(in diff: DiffSummary) -> [Self] {
    // A write's unchanged content is listed as it is, with no column before each line.
    var reader = Reader(hasGutter: diff.added + diff.removed > 0)
    for line in diff.lines { reader.read(line) }
    return reader.files.map(\.settled)
  }

  /// A file whose every line was added and has no hunk to place it is a new file.
  private var settled: Self {
    var file = self
    while file.rows.last?.kind == .context, file.rows.last?.text.isEmpty == true {
      file.rows.removeLast()
    }
    let isAllAdded = !file.rows.isEmpty && file.rows.allSatisfy { $0.kind == .added }
    guard isAllAdded, !file.hasHunks, file.change == .edited else { return file }
    file.change = .added
    for index in file.rows.indices { file.rows[index].number = index + 1 }
    return file
  }

  private struct Reader {
    let hasGutter: Bool
    var files: [CLIDiffFile] = []
    var old: Int?
    var new: Int?
    /// Past a patch's end: what follows is not part of any file.
    var isClosed = true

    mutating func read(_ line: DiffSummary.Line) {
      switch line.kind {
      case .header: header(line.text)
      case .added, .removed: row(line.kind, String(line.text.dropFirst()))
      case .context:
        guard !line.text.hasPrefix("\\") else { return }
        let hasColumn = hasGutter && line.text.hasPrefix(" ")
        row(.context, hasColumn ? String(line.text.dropFirst()) : line.text)
      }
    }

    private mutating func header(_ text: String) {
      if let path = DiffSummary.filePath(text) {
        let change: Change =
          text.hasPrefix("*** Add") ? .added : text.hasPrefix("*** Delete") ? .deleted : .edited
        files.append(CLIDiffFile(path: path, change: change))
        // A whole file's lines count from one; an edit's from its hunk headers.
        (old, new) = change == .edited ? (nil, nil) : (1, 1)
        isClosed = false
      } else if text.hasPrefix("@@") {
        if isClosed { files.append(CLIDiffFile(path: "", change: .edited)) }
        isClosed = false
        let last = files.count - 1
        if !files[last].rows.isEmpty {
          files[last].rows.append(Row(kind: nil, number: nil, text: "\u{22EE}"))
        }
        files[last].hasHunks = true
        let starts = text.firstMatch(of: /^@@ -(?<old>\d+)(?:,\d+)? \+(?<new>\d+)/)
        (old, new) = (starts.flatMap { Int($0.old) }, starts.flatMap { Int($0.new) })
      } else if text.hasPrefix("*** End Patch") {
        isClosed = true
      }
    }

    /// Adds a line to the open file and steps the counters it moves; lines outside any file
    /// are dropped.
    private mutating func row(_ kind: DiffLineKind, _ text: String) {
      guard !isClosed else { return }
      let last = files.count - 1
      files[last].rows.append(Row(kind: kind, number: kind == .removed ? old : new, text: text))
      if kind == .added { files[last].added += 1 }
      if kind == .removed { files[last].removed += 1 }
      if kind != .added { old = old.map { $0 + 1 } }
      if kind != .removed { new = new.map { $0 + 1 } }
    }
  }
}

/// A file's changed lines under an edit: numbers dim, added lines green and removed lines red
/// on a faint band, as the Codex CLI draws a patch.
enum CLIDiffRows {
  nonisolated static func sign(_ kind: DiffLineKind?) -> String {
    switch kind {
    case .added: "+"
    case .removed: "-"
    default: " "
    }
  }
}
