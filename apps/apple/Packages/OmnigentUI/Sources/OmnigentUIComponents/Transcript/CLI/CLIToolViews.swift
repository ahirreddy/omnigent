import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

nonisolated struct CLIPlanStep: Hashable, Sendable {
  enum Status: Hashable, Sendable { case pending, inProgress, completed }
  var text: String
  var status: Status
}
nonisolated enum CLIToolCall: Hashable, Sendable {
  case command(String)
  case read(String)
  case list(String)
  case search(query: String, path: String?)
  case plan(note: String?, steps: [CLIPlanStep])
  case edit(String?)
  case other(name: String, arguments: String)
  static let argumentCharacters = 160
  private static let pathKeys = [
    "file_path", "path", "filePath", "file", "filename", "notebook_path",
  ]
  private static let queryKeys = ["pattern", "query", "regex"]
  private static let scopeKeys = ["path", "glob", "directory"]
  init(tool: String, arguments: String) {
    let parsed = CLIToolArguments(arguments)
    let firstLine = parsed.bare.split(separator: "\n").first.map(String.init)
    let (server, base) = ToolTitle.split(tool)
    let name = base.isEmpty ? "tool" : base
    let steps = (parsed.items("plan") + parsed.items("todos")).compactMap { item -> CLIPlanStep? in
      guard let text = item["step"] ?? item["content"] ?? item["title"] else { return nil }
      let raw = item["status"]?.lowercased()
      let status: CLIPlanStep.Status =
        raw == "completed" || raw == "done"
        ? .completed : (raw == "in_progress" || raw == "active" ? .inProgress : .pending)
      return CLIPlanStep(text: text, status: status)
    }
    if !steps.isEmpty {
      self = .plan(note: parsed.value(["explanation"]), steps: steps)
      return
    }
    switch server == nil ? ToolRunSummary.category(of: name) : nil {
    case .shell:
      let script = parsed.value(["command", "cmd", "script"]).map(Self.script)
      self = .command(script ?? (parsed.bare.isEmpty ? name : parsed.bare))
    case .read: self = .read(parsed.value(Self.pathKeys) ?? firstLine ?? name)
    case .list: self = .list(parsed.value(["pattern"] + Self.scopeKeys) ?? firstLine ?? ".")
    case .search:
      let query = parsed.value(Self.queryKeys) ?? firstLine ?? name
      self = .search(query: query, path: parsed.value(Self.scopeKeys))
    case .edit: self = .edit(parsed.value(Self.pathKeys))
    case nil:
      let fields = parsed.fields.map { "\($0.key): \($0.value)" }.csvJoined
      let label = server.map { "\($0).\(name)" } ?? name
      self = .other(name: label, arguments: Self.oneLine(fields.isEmpty ? parsed.bare : fields))
    }
  }
  var explored: (title: String, target: String)? {
    switch self {
    case .read(let path): ("Read", DecisionPath(path).name)
    case .list(let path): ("List", path)
    case .search(let query, _): ("Search", query)
    case .command, .plan, .edit, .other: nil
    }
  }
  var reportsChanges: Bool {
    if case .edit = self { return true }
    if case .other = self { return true }
    return false
  }
  static func script(_ command: String) -> String {
    let words = command.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
    if words.count == 3, ["-lc", "-c"].contains(words[1]) { return String(words[2]) }
    return ToolTitle.unwrappedShellCommand(command)
  }
  static func oneLine(_ arguments: String) -> String {
    let line = arguments.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count > argumentCharacters ? String(line.prefix(argumentCharacters)) + "…" : line
  }
}
nonisolated struct CLIToolStep: Hashable, Sendable, Identifiable {
  let entry: ToolEntry
  let call: CLIToolCall
  let diff: DiffSummary?
  var id: String { entry.id }
  init(_ entry: ToolEntry) {
    self.entry = entry
    let act = entry.call?.activity
    let args = act.map { $0.detail("arguments") ?? $0.summary } ?? ""
    call = CLIToolCall(tool: entry.primary?.activity?.title ?? "", arguments: args)
    let out = entry.result?.activity?.detail("output")
    let edit = act.flatMap { ToolEditDiff.diff(tool: $0.title, arguments: args, output: out) }
    diff = edit ?? (call.reportsChanges ? out.flatMap(DiffSummary.find(in:)) : nil)
  }
  var output: String? {
    let text = (entry.result?.activity?.detail("output") ?? entry.result?.text ?? "")
      .trimmingCharacters(in: .newlines)
    return text.isEmpty ? nil : text
  }
  var input: String {
    let rec = entry.call?.activity?.summary ?? ""
    if case .command(let script) = call, !rec.isEmpty { return script }
    return rec
  }
  var isEdit: Bool {
    if case .edit = call { return true }
    return diff != nil
  }
  var files: [CLIDiffFile] { diff.map(CLIDiffFile.files(in:)) ?? [] }
  var glyph: String { isEdit && entry.isFailure ? CLIBullet.failed : CLIBullet.glyph }
  func marker(_ pal: CLIPalette) -> SRGB? {
    if entry.isFailure { return pal.failure }
    if entry.isRunning { return pal.marker }
    if case .plan = call { return nil }
    return isEdit ? nil : pal.added
  }
  private static func shellLines(_ txt: String) -> [String] { txt.rawLines.map(String.init) }
  @MainActor static func actions(
    for steps: [Self], isExpanded: Bool, toggle: @escaping @MainActor () -> Void
  ) -> [CLIAction] {
    let (id, out) = (steps.first?.id ?? "", steps.compactMap(\.output).nlJoined)
    let input = steps.map(\.input).filter { !$0.isEmpty }.nlJoined
    let tog = CLIAction(
      isExpanded ? "Hide output" : "Show output", isExpanded ? "chevron.up" : "chevron.down",
      "tool-toggle-\(id)", toggle)
    let cpIn =
      input.isEmpty
      ? nil
      : CLIAction("Copy input", "doc.on.doc", "tool-copy-input-\(id)") { Pasteboard.copy(input) }
    let cpOut =
      out.isEmpty
      ? nil
      : CLIAction("Copy output", "doc.on.clipboard", "tool-copy-output-\(id)") {
        Pasteboard.copy(out)
      }
    return [tog, cpIn, cpOut].compactMap(\.self)
  }
  @MainActor func line(_ files: [CLIDiffFile], palette pal: CLIPalette) -> CLILineText {
    var line = CLILineText()
    if isEdit {
      var subj = files.count > 1 ? "\(files.count) files" : files.first?.path ?? ""
      if case .edit(let path) = call, subj.isEmpty { subj = path ?? "files" }
      if entry.isFailure {
        line.append("Failed to edit \(subj)", pal.failure, bold: true)
      } else {
        let verb = entry.isRunning ? "Editing" : (files.count == 1 ? files[0].verb : "Edited")
        line.append(verb, bold: true)
        line.append(" \(subj)")
        if let diff, diff.added + diff.removed > 0 {
          line.appendCounts(diff.added, diff.removed, pal)
        }
      }
    } else if case .command(let script) = call {
      line.append(entry.isRunning ? "Running" : "Ran", bold: true)
      line.append(" ")
      line.append(shell: Self.shellLines(script).first ?? "")
    } else if case .other(let name, let args) = call {
      line.append(entry.call == nil ? "" : (entry.isRunning ? "Calling " : "Called "), bold: true)
      line.append(name, entry.call == nil ? nil : pal.marker)
      line.append(args.isEmpty ? "" : "(")
      line.append(args, pal.dim)
      line.append(args.isEmpty ? "" : ")")
    } else {
      line.append("Updated Plan", bold: true)
    }
    return line
  }
  @MainActor func workDetails(
    files: [CLIDiffFile], palette pal: CLIPalette, isOpen: Bool, includeEmptyOutput: Bool
  ) -> [CLIWorkDetail] {
    var res: [CLIWorkDetail] = []
    if case .command(let script) = call, !isEdit {
      let rest = Array(Self.shellLines(script).dropFirst())
      if !rest.isEmpty { res.append(.commandLines(rest, limit: 2, showsAll: isOpen, action: id)) }
    }
    if case .plan(let note, let steps) = call {
      res.append(.plan(note: note, steps: steps))
    } else if !files.isEmpty, !entry.isFailure {
      let lim = isOpen ? CLIDiffFiles.maxRows : CLIDiffFiles.previewRows
      res.append(.diff(files, limit: lim, action: id))
    } else if let output {
      res.append(.tree(.init(text: output, color: pal.dim, limit: 3, showsAll: isOpen, action: id)))
    } else if includeEmptyOutput {
      let empty = CLIWorkTree(
        text: "(no output)", color: pal.dim, limit: 1, showsAll: true, action: id)
      res.append(.tree(empty))
    }
    return res
  }
}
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
    var out: [Self] = []
    for step in entries.map(CLIToolStep.init) {
      if step.call.explored != nil, case .explored(let run) = out.last {
        out[out.count - 1] = .explored(run + [step])
        continue
      }
      out.append(step.call.explored != nil ? .explored([step]) : .call(step))
    }
    return out
  }
}
nonisolated struct CLIExploredLine: Hashable, Sendable, Identifiable {
  var steps: [CLIToolStep]
  var id: String { steps.first?.id ?? "" }
  private var isReads: Bool {
    steps.allSatisfy { if case .read = $0.call { !$0.entry.isFailure } else { false } }
  }
  static func lines(for steps: [CLIToolStep]) -> [Self] {
    var out: [Self] = []
    for step in steps {
      let line = Self(steps: [step])
      if line.isReads, out.last?.isReads == true {
        out[out.count - 1].steps.append(step)
        continue
      }
      out.append(line)
    }
    return out
  }
  var title: String { steps.first?.call.explored?.title ?? "" }
  var targets: [String] {
    var seen: Set<String> = []
    return steps.compactMap(\.call.explored?.target).filter { seen.insert($0).inserted }
  }
  var scope: String? { if case .search(_, let path) = steps.first?.call { path } else { nil } }
  @MainActor func outputTrees(
    palette pal: CLIPalette, isOpen: (String) -> Bool, action: (String) -> String
  ) -> [CLIWorkTree] {
    steps.map { step in
      let key = action(step.id)
      return CLIWorkTree(
        text: step.output ?? "(no output)", color: pal.dim, limit: 40, showsAll: isOpen(key),
        action: key, indent: 2)
    }
  }
  func text(_ pal: CLIPalette) -> CLILineText {
    var line = CLILineText()
    line.append(title, pal.marker)
    for (idx, target) in targets.enumerated() {
      line.append(idx == 0 ? " " : ", ", pal.dim)
      line.append(target)
    }
    if let scope {
      line.append(" in ", pal.dim)
      line.append(scope)
    }
    if steps.contains(where: \.entry.isFailure) { line.append(" (failed)", pal.failure) }
    return line
  }
}
nonisolated struct CLIToolArguments: Hashable, Sendable {
  struct Field: Hashable, Sendable { var key, value: String }
  let fields: [Field]
  let bare: String
  private let text: String
  init(_ arguments: String) {
    let obj = ToolTitle.object(arguments)
    guard obj.isEmpty else {
      fields = obj.keys.sorted().map { Field(key: $0, value: Self.display(obj[$0] ?? "")) }
      (text, bare) = (fields.map { "\($0.key): \($0.value)" }.nlJoined, "")
      return
    }
    text = arguments
    let pairs = Self.pairs(text[...])
    fields = pairs.reduce(into: []) { out, pair in
      if let last = out.last, pair.key <= last.key {
        out[out.count - 1].value += "\n\(pair.key): \(pair.value)"
        return
      }
      out.append(pair)
    }
    bare = pairs.isEmpty ? text.trimmed : ""
  }
  func value(_ keys: [String]) -> String? {
    keys.lazy.compactMap { key in fields.first { $0.key == key }?.value }.first { !$0.isEmpty }
  }
  func items(_ key: String) -> [[String: String]] {
    let mark = "\(key): "
    guard let open = text.range(of: text.hasPrefix(mark) ? mark : "\n" + mark) else { return [] }
    var items: [[Field]] = []
    for pair in Self.pairs(text[open.upperBound...]) {
      if let last = items.last?.last, pair.key > last.key {
        items[items.count - 1].append(pair)
        continue
      }
      items.append([pair])
    }
    return items.map { Dictionary($0.map { ($0.key, $0.value) }) { first, _ in first } }
  }
  private static func pairs(_ text: Substring) -> [Field] {
    let line = /(?<key>[A-Za-z_\-][A-Za-z0-9_.\-]*): (?<value>.*)/
    var pairs: [Field] = []
    for row in text.rawLines {
      if let match = row.wholeMatch(of: line) {
        pairs.append(Field(key: String(match.key), value: String(match.value)))
        continue
      }
      if !pairs.isEmpty { pairs[pairs.count - 1].value += "\n\(row)" }
    }
    return pairs
  }
  private static func display(_ value: Any) -> String {
    switch value {
    case let text as String: text
    case let list as [Any]: list.map(display).nlJoined
    case let dict as [String: Any]:
      dict.keys.sorted().map { "\($0): \(display(dict[$0] ?? ""))" }.nlJoined
    default: value is NSNull ? "" : "\(value)"
    }
  }
}
enum CLIDiffFiles {
  static let (previewRows, maxRows) = (12, 400)
  nonisolated static func rows(of files: [CLIDiffFile], limit: Int) -> [[CLIDiffFile.Row]] {
    var budget = limit
    return files.map { file in
      let rows = Array(file.rows.prefix(budget))
      budget -= rows.count
      return rows
    }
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
func cliToolLines(_ entries: [ToolEntry], in ctx: TabCtx) -> NativeView {
  let (agents, pal) = (entries.filter(CLIAgentTool.isAgent), ctx.cliPalette)
  var views = CLIToolCell.cells(for: entries.filter { !CLIAgentTool.isAgent($0) }).map {
    cell -> NativeView in
    switch cell {
    case .explored(let steps):
      let (running, disc) = (steps.contains { $0.entry.isRunning }, RowDisclosure(ctx))
      var header = CLILineText()
      header.append(running ? "Exploring" : "Explored", bold: true)
      let head = cliBullet(header, marker: running ? pal.marker : nil, live: running, in: ctx)
      let rows = CLIExploredLine.lines(for: steps).enumerated().map { idx, line -> NativeView in
        let open = disc.binding("cli-explored-\(line.id)")
        return ObservedContent {
          let trees =
            open.value
            ? line.outputTrees(
              palette: pal, isOpen: { disc.isExpanded($0) },
              action: { "cli-explored-output-\(line.id)-\($0)" }) : []
          let det = CLIWorkDetail.branch(
            line.text(pal), isFirst: idx == 0, id: line.id, trees: trees)
          let body = NativeCLIText(.detail(det), in: ctx)
          body.onMore = { disc.choose(true, for: $0) }
          let acts = CLIToolStep.actions(for: line.steps, isExpanded: open.value) {
            open.value.toggle()
          }
          return body.cliActions(acts, in: ctx)
        }.named("tool-\(line.id)")
      }
      return vCol(CLIFontSize(ctx).lineSpacing, [head] + rows)
    case .call(let step):
      let (entry, files, open) = (step.entry, step.files, ctx.disc("cli-tool-\(step.id)"))
      return ObservedContent(
        { open.value },
        { shown in
          let head = cliBullet(
            step.line(files, palette: pal), marker: step.marker(pal), live: entry.isRunning,
            glyph: step.glyph, spoken: entry.isFailure && !step.isEdit ? "Failed: " : "", in: ctx)
          let stack = vCol(CLIFontSize(ctx).lineSpacing, [head])
          if shown, ctx.transcriptAppearance.outputRendering == .rich {
            if let diff = step.diff { stack.append(DiffView(diff: diff).makeView(in: ctx)) }
            for row in [entry.call, entry.result].compactMap(\.self) {
              if let act = row.activity, !act.details.isEmpty {
                stack.append(
                  DetailSectionsView(sections: act.details, rowID: row.id).makeView(in: ctx))
              }
            }
          } else {
            let dets = step.workDetails(
              files: files, palette: pal, isOpen: shown, includeEmptyOutput: !entry.isRunning)
            for detail in dets {
              let body = NativeCLIText(.detail(detail), in: ctx)
              body.onMore = { _ in open.value = true }
              stack.append(body)
            }
          }
          if shown, !entry.attachments.isEmpty {
            stack.append(AttachmentStrip(attachments: entry.attachments).makeView(in: ctx))
          }
          let acts = CLIToolStep.actions(for: [step], isExpanded: shown) { open.value.toggle() }
          return stack.cliActions(acts, in: ctx)
        }
      ).named("tool-\(entry.id)")
    }
  }
  for (started, list) in [(true, agents), (false, agents.filter { !$0.isRunning })] {
    views += list.map { entry in
      let summary = entry.call?.activity?.summary ?? entry.primary?.activity?.summary ?? ""
      let first = summary.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
      var line = CLILineText()
      let title = started ? "Started" : (entry.isFailure ? "Failed" : "Completed")
      line.append(title, !started && entry.isFailure ? pal.failure : nil, bold: true)
      line.append(" ")
      line.append(
        "`\(first.isEmpty ? (entry.primary?.activity?.title ?? "agent") : first)`", pal.path)
      let out = entry.result?.activity?.detail("output") ?? ""
      let acts =
        out.isEmpty || started
        ? []
        : [
          CLIAction("Copy result", "doc.on.clipboard", "tool-copy-output-\(entry.id)") {
            Pasteboard.copy(out)
          }
        ]
      return cliBullet(line, marker: entry.isFailure && !started ? pal.failure : nil, in: ctx)
        .cliActions(acts, in: ctx).named("tool-\(entry.id)-\(started ? "started" : "finished")")
    }
  }
  return vCol(CLIMetrics.blockGap, views)
    .named(entries.first.map { "tool-group-\($0.id)" } ?? "tool-group")
}
nonisolated struct CLIDiffFile: Hashable, Sendable {
  enum Change: Hashable, Sendable { case added, deleted, edited }
  struct Row: Hashable, Sendable {
    var kind: DiffLineKind?
    var number: Int?
    var text: String
  }
  var path: String
  var change: Change
  var added = 0
  var removed = 0
  var hasHunks = false
  var rows: [Row] = []
  var verb: String { change == .added ? "Added" : (change == .deleted ? "Deleted" : "Edited") }
  static func files(in diff: DiffSummary) -> [Self] {
    var reader = Reader(hasGutter: diff.added + diff.removed > 0)
    for line in diff.lines { reader.read(line) }
    return reader.files.map(\.settled)
  }
  private var settled: Self {
    var (file, rows) = (self, rows)
    while rows.last?.kind == .context, rows.last?.text.isEmpty == true { rows.removeLast() }
    file.rows = rows
    guard !rows.isEmpty, rows.allSatisfy({ $0.kind == .added }), !file.hasHunks,
      file.change == .edited
    else { return file }
    file.change = .added
    for idx in rows.indices { file.rows[idx].number = idx + 1 }
    return file
  }
  private struct Reader {
    let hasGutter: Bool
    var files: [CLIDiffFile] = []
    var old, new: Int?
    var isClosed = true
    mutating func read(_ line: DiffSummary.Line) {
      switch line.kind {
      case .header: header(line.text)
      case .added, .removed: row(line.kind, String(line.text.dropFirst()))
      case .context:
        guard !line.text.hasPrefix("\\") else { return }
        let body = hasGutter && line.text.hasPrefix(" ") ? String(line.text.dropFirst()) : line.text
        row(.context, body)
      }
    }
    private mutating func header(_ text: String) {
      if let path = DiffSummary.filePath(text) {
        let chg: Change =
          text.hasPrefix("*** Add") ? .added : (text.hasPrefix("*** Delete") ? .deleted : .edited)
        files.append(CLIDiffFile(path: path, change: chg))
        (old, new, isClosed) = (chg == .edited ? nil : 1, chg == .edited ? nil : 1, false)
      } else if text.hasPrefix("@@") {
        if isClosed { files.append(CLIDiffFile(path: "", change: .edited)) }
        isClosed = false
        let last = files.count - 1
        if !files[last].rows.isEmpty { files[last].rows.append(Row(text: "⋮")) }
        files[last].hasHunks = true
        let starts = text.firstMatch(of: /^@@ -(?<old>\d+)(?:,\d+)? \+(?<new>\d+)/)
        (old, new) = (starts.flatMap { Int($0.old) }, starts.flatMap { Int($0.new) })
      }
      if text.hasPrefix("*** End Patch") { isClosed = true }
    }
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
enum CLIDiffRows {
  nonisolated static func sign(_ kind: DiffLineKind?) -> String {
    kind == .added ? "+" : (kind == .removed ? "-" : " ")
  }
}
