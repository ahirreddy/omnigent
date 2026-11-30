import Foundation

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

extension Activity {
  /// The title to show: a tool call's reads as a person would say it, anything else as reported.
  var displayTitle: String { formattedTitle.label }

  var formattedTitle: ToolTitle {
    kind == .toolCall
      ? ToolTitle.formatted(tool: title, arguments: detail("arguments") ?? summary)
      : ToolTitle(body: title)
  }
}
