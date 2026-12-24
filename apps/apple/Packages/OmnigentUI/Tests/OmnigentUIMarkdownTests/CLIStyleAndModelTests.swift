import enum OmnigentCoreFFI.ActivityKind
import enum OmnigentCoreFFI.RowRole
import struct OmnigentCoreFFI.Activity
import struct OmnigentCoreFFI.DetailSection
import struct OmnigentCoreFFI.SlashCommand
import CoreGraphics
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("CLI style: an edit's files and numbered lines")
struct CLIDiffFileTests {
  private func rows(_ file: CLIDiffFile) -> [String] {
    file.rows.map { row in
      "\(row.number.map(String.init) ?? "_")\(CLIDiffRows.sign(row.kind))\(row.text)"
    }
  }

  @Test("a unified diff's lines are numbered from its hunks, with a gap between two")
  func unifiedDiff() throws {
    let text = """
      diff --git a/a.txt b/a.txt
      --- a/a.txt
      +++ b/a.txt
      @@ -3,3 +3,3 @@
       keep
      -old
      +new
      \\ No newline at end of file
      @@ -20 +20,2 @@
       far
      +added
      """
    let diff = try #require(DiffSummary.parse(text))
    let file = try #require(CLIDiffFile.files(in: diff).first)
    #expect(file.path == "a.txt" && file.verb == "Edited" && file.added == 2 && file.removed == 1)
    #expect(rows(file) == ["3 keep", "4-old", "4+new", "_ \u{22EE}", "20 far", "21+added"])
  }

  @Test("a patch names added and deleted files, and what follows its end is not a file's")
  func patch() throws {
    let text = """
      apply_patch <<'EOF'
      *** Begin Patch
      *** Add File: new.txt
      +one
      +two
      *** Delete File: old.txt
      *** Update File: kept.txt
      @@
       same
      +more

      *** End Patch
      EOF
      """
    let files = CLIDiffFile.files(in: try #require(DiffSummary.parse(text)))
    #expect(files.map(\.path) == ["new.txt", "old.txt", "kept.txt"])
    #expect(files.map(\.verb) == ["Added", "Deleted", "Edited"])
    #expect(rows(files[0]) == ["1+one", "2+two"])
    #expect(files[1].rows.isEmpty)
    #expect(rows(files[2]) == ["_ same", "_+more"])
  }

  @Test("an edit's shown lines share one budget across its files")
  func diffBudget() {
    let row = CLIDiffFile.Row(kind: .added, number: nil, text: "x")
    let files = [
      CLIDiffFile(path: "a", change: .edited, rows: [row, row, row]),
      CLIDiffFile(path: "b", change: .edited, rows: [row, row]),
    ]
    #expect(CLIDiffFiles.rows(of: files, limit: 4).map(\.count) == [3, 1])
  }
}

@Suite("CLI style: preferences, formatting and source tinting")
struct CLIStyleTests {
  private func scratchDefaults() throws -> UserDefaults {
    let name = "cli-style-tests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test("style, per-style width and rendering, and font size persist, reload and handle errors")
  func preferencePersistenceAndErrors() throws {
    let defaults = try scratchDefaults()
    let preferences = TranscriptPreferences(defaults: defaults)
    #expect(preferences.style == .chat && preferences.outputRendering(for: .cli) == .styled)
    preferences.style = .cli
    preferences.outputRendering = .styled
    preferences.contentWidth = .wide
    preferences.setContentWidth(.reading, for: .chat)
    preferences.setOutputRendering(.plain, for: .chat)
    preferences.fontSize = 15

    let reloaded = TranscriptPreferences(defaults: defaults)
    #expect(reloaded.style == .cli && reloaded.contentWidth == .wide && reloaded.fontSize == 15)
    #expect(reloaded.outputRendering(for: .chat) == .plain)
    #expect(reloaded.contentWidth(for: .chat) == .reading)

    let bad = try scratchDefaults()
    bad.set("terminal", forKey: TranscriptPreferences.styleKey)
    bad.set(99.0, forKey: TranscriptPreferences.fontSizeKey)
    let fallback = TranscriptPreferences(defaults: bad)
    #expect(fallback.style == .chat && fallback.fontSize == TranscriptAppearance.defaultFontSize)
    #expect(fallback.readErrors.count == 2)
  }

  @Test("a footer follows each settled turn, never the live one")
  func footers() {
    let rows = [
      Row(id: "u1", role: .user, text: "hi"),
      Row(id: "a1", role: .assistant, text: "Got it.", responseId: "r1"),
      Row(id: "u2", role: .user, text: "again"),
      Row(id: "a2", role: .assistant, text: "Working", isStreaming: true, responseId: "r2"),
    ]
    let segments = TurnLayout.segments(TranscriptLayout.items(for: rows), isRunning: true)
    let finished = Date(timeIntervalSince1970: 1_000)
    let blocks = CLILayout.blocks(
      segments, durations: ["r1": 12, "r2": 3], timestamps: ["a1": finished], isRunning: true,
      now: finished)
    let footers = blocks.compactMap { block -> String? in
      if case .footer(_, let text) = block { return text }
      return nil
    }
    #expect(
      footers == ["Worked for 12s \u{2022} \(MessageTimestamp.format(finished, now: finished))"])
    #expect(blocks.last.map { if case .segment = $0 { true } else { false } } == true)
  }

  @Test("Plain tints markdown syntax without losing characters, and styled links keep URLs")
  func sourceTintingAndStyledLinks() throws {
    let source = "## Caf\u{00E9} \u{1F600}\n\nSome **bold**, *it*, `code` and [a link](https://example.com).\n"
    let spans = SourceTinting.spans(in: source)
    let palette = CLIPalette(theme: .nord, dark: true, increasedContrast: false)
    let attributed = SourceTinting.attributed(source, spans: spans, palette: palette, cursor: false)
    #expect(String(attributed.characters) == source)
    let streaming = SourceTinting.attributed(source, spans: spans, palette: palette, cursor: true)
    #expect(String(streaming.characters) == source + CLICursor.glyph)

    let blocks = MarkdownParser.parse("[A link](https://example.com) and https://example.org")
    guard case .paragraph(let text) = try #require(blocks.first) else {
      Issue.record("expected a paragraph")
      return
    }
    let styled = CLIInline.styled(text, palette: palette)
    #expect(String(styled.characters) == "A link (https://example.com) and https://example.org")
  }

  @Test("a paragraph's source line breaks come back as line breaks, styles kept")
  func softBreaks() throws {
    guard
      case .paragraph(let text) = try #require(
        MarkdownParser.parse("one **two\nthree** four").first)
    else {
      Issue.record("expected a paragraph")
      return
    }
    let kept = text.keepingSoftBreaks
    #expect(String(kept.characters) == "one two\nthree four")
    #expect(kept.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
  }

  @Test("window controls stay equal across updates and write the window's style")
  @MainActor
  func windowControlsAreStable() throws {
    let preferences = TranscriptPreferences(defaults: try scratchDefaults())
    let store = TranscriptWindowStyleStore()
    var stored = "unset"
    store.storage = NativeValue(get: { stored }, set: { stored = $0 })
    let first = TranscriptWindowControls(style: .chat, preferences: preferences, window: store)
    let second = TranscriptWindowControls(style: .chat, preferences: preferences, window: store)
    #expect(first == second)
    #expect(first != TranscriptWindowControls(style: .cli, preferences: preferences, window: store))
    first.setStyle(.cli)
    #expect(stored == "cli")
    first.setStyle(.chat)
    #expect(stored.isEmpty)
  }

  @Test("contrast adjustment keeps hue and meets WCAG target")
  func ensuringContrast() {
    let canvas = SRGB(hex: 0xFFFFFF)
    let pale = SRGB(hex: 0xFFE680)
    let adjusted = pale.ensuringContrast(4.5, against: [canvas])
    #expect(SRGB.contrast(adjusted, canvas) >= 4.5)
    #expect(adjusted.red >= adjusted.green && adjusted.green >= adjusted.blue)
  }

  @Test("transcript preferences default width and rendering per style and adapt to hinged devices")
  func cliPreferencesDefaultsAndHingeWidth() throws {
    let preferences = TranscriptPreferences(defaults: try scratchDefaults())
    #expect(TranscriptStyle.chat.toggled == .cli && TranscriptStyle.cli.toggled == .chat)
    #expect(preferences.contentWidth(for: .chat) == .reading)
    #expect(preferences.contentWidth(for: .chat, hasHinge: true) == .edgeToEdge)
    #expect(preferences.contentWidth(for: .cli) == .edgeToEdge)
    #expect(preferences.outputRendering(for: .chat) == .rich)
    #expect(preferences.outputRendering(for: .cli) == .styled)

    let chatLook = preferences.appearance(style: .chat, hasHinge: false)
    let cliLook = preferences.appearance(style: .cli, hasHinge: false)
    #expect(chatLook.contentWidth == .reading && chatLook.outputRendering == .rich)
    #expect(cliLook.contentWidth == .edgeToEdge && cliLook.outputRendering == .styled)
  }

  @Test("CLI text specs round-trip cache keys and CLITextDocuments evicts stale style entries")
  @MainActor
  func cliTextSpecKeysAndDocumentCache() throws {
    for spec in [
      CLITextSpec.styled("Hello **world**"),
      CLITextSpec.plain("raw text"),
      CLITextSpec.prompt("ask"),
      CLITextSpec.footer("Worked for 2s"),
    ] {
      #expect(CLITextSpec(key: spec.key) == spec)
    }
    #expect(CLITextSpec(key: "r\u{1}123") == nil && CLITextSpec(key: "invalid") == nil)

    let cache = CLITextDocuments(limit: 8)
    let dark = CLITextStyle(
      points: 13, scale: 2, palette: CLIPalette(theme: .nord, dark: true, increasedContrast: false))
    let light = CLITextStyle(
      points: 13, scale: 2, palette: CLIPalette(theme: .nord, dark: false, increasedContrast: false))
    let palette = MessageTextPalette(
      MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont()))
    let keyA = CLITextKey(spec: .styled("Alpha"), style: dark, width: 320)
    let docA = cache.document(for: keyA, palette: palette)
    #expect(cache.document(for: keyA, palette: palette) === docA && cache.count == 1)

    let keyB = CLITextKey(spec: .styled("Alpha"), style: light, width: 320)
    let docB = cache.document(for: keyB, palette: palette)
    #expect(docB !== docA && cache.cached(keyA) == nil && cache.count == 1)
  }

  @Test("CLI text layout builds list items, quote marker decorations, and wide-table overflows")
  func cliTextLayoutListsQuotesAndWideTables() throws {
    let style = CLITextStyle(
      points: 13, scale: 2, palette: CLIPalette(theme: .nord, dark: true, increasedContrast: false))
    let source = """
      - First item
      - Second item

      > Quoted line one
      > Quoted line two

      | Column Alpha | Column Beta | Column Gamma | Column Delta |
      | ------------ | ----------- | ------------ | ------------ |
      | Value 111111 | Value 22222 | Value 333333 | Value 444444 |
      """
    let build = CLITextBuilder.build(.styled(source), style: style)
    let narrow = CLITextLayout.layOut(build, width: 180, metrics: style.metrics)
    let wide = CLITextLayout.layOut(build, width: 900, metrics: style.metrics)
    #expect(narrow.height > 0 && wide.height > 0)
    #expect(narrow.tops.count == build.units.count && narrow.lines.count == build.units.count)
    #expect(
      narrow.decorations.contains {
        if case .markers(">", _, _) = $0 { return true }
        return false
      })
    #expect(!narrow.overflows.isEmpty && wide.overflows.isEmpty)
  }
}

@Suite("CLI tool calls: arguments, what a call did, and explored lines")
struct CLIToolCallTests {
  private func entry(
    _ id: String = "c", tool: String, arguments: String, output: String? = nil,
    isFailure: Bool = false
  ) -> ToolEntry {
    let call = Row(
      id: id, role: .tool,
      activity: Activity(kind: .toolCall, title: tool, summary: arguments, status: "completed"),
      callId: id)
    let result = output.map {
      Row(
        id: "\(id)-result", role: .tool,
        activity: Activity(
          kind: .toolResult, title: "Result",
          details: [DetailSection(id: "output", title: "Output", text: $0)], isFailure: isFailure),
        callId: id)
    }
    return ToolEntry(call: call, result: result)
  }

  @Test("display text and JSON arguments parse into fields and listed objects")
  func argumentsParsing() {
    let arguments = CLIToolArguments("command: echo a\ndescription: Says a\ntwice\nworkdir: /repo")
    #expect(arguments.value(["cmd", "command"]) == "echo a")
    #expect(arguments.value(["description"]) == "Says a\ntwice")
    let json = CLIToolArguments(#"{"b": ["x", "y"], "a": {"n": 2, "none": null}, "c": "text"}"#)
    #expect(json.value(["a"]) == "n: 2\nnone: " && json.value(["b"]) == "x\ny")
    let listed = CLIToolArguments("note: plan: later\nplan: a: 1\nb: 2\na: 3\nmore\nb: 4")
    #expect(listed.items("plan") == [["a": "1", "b": "2"], ["a": "3\nmore", "b": "4"]])
  }

  @Test("a call is classified by its tool and arguments, including plan steps and diffs")
  func callsPlansAndDiffs() {
    #expect(CLIToolCall(tool: "shell", arguments: "command: /bin/bash -lc 'git status'") == .command("git status"))
    #expect(CLIToolCall(tool: "Read", arguments: "file_path: a/b.swift\nlimit: 3") == .read("a/b.swift"))
    #expect(CLIToolCall(tool: "Glob", arguments: "path: src\npattern: *.swift") == .list("*.swift"))
    #expect(CLIToolCall(tool: "Grep", arguments: "pattern: x") == .search(query: "x", path: nil))
    #expect(CLIToolCall(tool: "Edit", arguments: "file_path: a.swift") == .edit("a.swift"))
    #expect(CLIToolCall(tool: "github__search", arguments: "q: x") == .other(name: "github.search", arguments: "q: x"))

    let plan = CLIToolCall(
      tool: "update_plan",
      arguments: "plan: status: done\nstep: A\nstatus: active\nstep: B\nstatus: odd\ntitle: C\nid: 9")
    #expect(
      plan
        == .plan(
          note: nil,
          steps: [
            CLIPlanStep(text: "A", status: .completed), CLIPlanStep(text: "B", status: .inProgress),
            CLIPlanStep(text: "C", status: .pending),
          ]))

    let diff = "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b"
    #expect(CLIToolStep(entry(tool: "Edit", arguments: diff)).diff?.added == 1)
    #expect(CLIToolStep(entry(tool: "turn_diff", arguments: "", output: diff)).diff?.removed == 1)
    #expect(CLIToolStep(entry(tool: "shell", arguments: "command: git diff", output: diff)).diff == nil)
  }

  @Test("explored lines join reads that worked; a search keeps its scope")
  func exploredLines() {
    let steps = [
      entry("a", tool: "Read", arguments: "path: x/a"),
      entry("b", tool: "Read", arguments: "path: x/b"),
      entry("c", tool: "Grep", arguments: "path: src\npattern: q"),
      entry("d", tool: "Read", arguments: "path: x/d", output: "no", isFailure: true),
      entry("e", tool: "Read", arguments: "path: x/e"),
    ].map(CLIToolStep.init)
    let lines = CLIExploredLine.lines(for: steps)
    #expect(lines.map(\.id) == ["a", "c", "d", "e"])
    #expect(lines.map(\.targets) == [["a", "b"], ["q"], ["d"], ["e"]])
    #expect(lines.map(\.scope) == [nil, "src", nil, nil])
  }
}

#if os(macOS)
  @MainActor
  @Suite("Transcript: a sent prompt's leading command")
  struct PromptCommandTests {
    private let commands = [
      SlashCommand(name: "review"), SlashCommand(name: "lint", prefix: "$", isSkill: true),
    ]

    @Test("only a leading command the session knows is marked, parsed and tinted")
    func markingAndParsing() throws {
      #expect(
        PromptCommand.marked("/review the store", commands: commands)
          == "[/review](omnigent-command:) the store")
      #expect(
        PromptCommand.marked("$lint src", commands: commands) == "[$lint](omnigent-command:) src")
      for plain in ["/unknown thing", "please /review", "/reviewer"] {
        #expect(PromptCommand.marked(plain, commands: commands) == plain)
      }
      let blocks = MarkdownParser.parse(PromptCommand.marked("/review it", commands: commands))
      guard case .paragraph(let text) = try #require(blocks.first) else {
        Issue.record("not a paragraph: \(blocks)")
        return
      }
      #expect(String(text.characters) == "/review it" && text.runs.allSatisfy { $0.link == nil })
      let marked = text.runs[PromptCommandAttribute.self].filter { $0.0 == true }
      #expect(marked.map { String(text[$0.1].characters) } == ["/review"])
    }

    @Test("TextKit and CLI text draw the marked command with its tint")
    func textKitAndCLI() throws {
      let document = MessageTextFixture.document(
        PromptCommand.marked("/review the store", commands: commands))
      let palette = MessageTextPalette(MessageTextFixture.style)
      #expect(
        MessageTextFixture.value(.foregroundColor, at: 1, in: document.text, as: NSColor.self)
          == palette.accent)
      #expect(MessageTextFixture.value(.link, at: 1, in: document.text, as: URL.self) == nil)

      let cliPalette = CLIPalette(theme: .nord, dark: true, increasedContrast: false)
      let tint = SRGB(red: 1, green: 0.5, blue: 0)
      let style = CLITextStyle(
        points: CGFloat(TranscriptAppearance.defaultFontSize), scale: 2, palette: cliPalette,
        promptCommands: commands, commandTint: tint)
      let build = CLITextBuilder.build(.prompt("/review the store"), style: style)
      let command = unsafe build.text.attribute(.foregroundColor, at: 1, effectiveRange: nil)
      #expect((command as? NSColor) == tint.platformColor)
    }
  }

  @Suite("CLI markdown blocks", .serialized)
  @MainActor
  struct TranscriptCLIMarkdownTests {
    @Test("Settled and streaming CLI blocks draw headings, lists, quotes, code, images and math")
    func settledAndStreamingBlocks() throws {
      let source = """
        # Title

        first line
        second line

        - [x] done
        - [ ] open

        > quoted
        > more

        ```swift
        let answer = 42
        ```

        ![a chart](./chart.png)

        $$x^2$$
        """
      let screen = transcriptScreen(
        CLIStyledMarkdown(text: source).makeView(in:), width: 420, height: 700)
      defer { screen.close() }
      let shown = try screen.shownText()
      for text in [
        "# Title", "first line", "second line", "\u{2611}", "\u{2610}", "quoted", "more",
        "let answer", "[Image: a chart]", "x\u{00B2}",
      ] {
        #expect(shown.contains(text), "\(text) in \(shown)")
      }
      let streaming = transcriptScreen(
        CLIStyledMarkdown(text: "```swift\nlet answer = 42\n```", isStreaming: true).makeView(in:))
      defer { streaming.close() }
      #expect(try streaming.shows("let answer"))
    }
  }
#endif
