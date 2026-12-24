import enum OmnigentCoreFFI.RowRole
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import WebKit

  @testable import OmnigentUITestSupport
#elseif os(iOS)
  import UIKit
#endif

/// A streamed reply is parsed in proportion to what changed: closed blocks are kept and only the
/// open last block is parsed again. The result must equal a parse of the whole text at every
/// step.
@Suite("Streaming markdown parses only the open block")
@MainActor
struct StreamingMarkdownTests {
  static let reply = """
    # Plan

    The refresh path **coalesces** concurrent callers, with `OnceCell` and a [link](https://example.com).
    A second line of the same paragraph.

    Setext heading
    --------------

    1. First step
    2. Second step with *emphasis*

    3. A loose item after a blank line
       continued under the item

    - [x] done
    - [ ] not done
      - nested item

    > A quote
    lazily continued

    > A second quote

    ```swift
    func refresh() async throws {

        let token = try await fetch()
    }
    ```

        indented code
        stays code

    | Column | Value |
    | :----- | ----: |
    | a      | 1     |
    | b      | 2     |

    <div>
    raw html
    </div>

    ***

    Final paragraph with ~~strikethrough~~ and an image ![alt](https://example.com/i.png).
    Title
    =====
    """

  static func chunks(_ text: String, size: Int) -> [String] {
    var prefixes: [String] = []
    var end = text.startIndex
    while end < text.endIndex {
      end = text.index(end, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
      prefixes.append(String(text[..<end]))
    }
    return prefixes
  }

  @Test("blocks equal a whole parse at every step", arguments: [1, 7, 50])
  func blocksMatchWholeParse(chunk: Int) {
    var stream = MarkdownStream(convert: MarkdownParser.blocks)
    for prefix in Self.chunks(Self.reply, size: chunk) {
      #expect(stream.elements(for: prefix) == MarkdownParser.parse(prefix), "\(prefix)")
    }
    #expect(stream.closedCount > 10)
  }

  @Test("Plain tint spans equal a whole parse at every step", arguments: [1, 7, 50])
  func spansMatchWholeParse(chunk: Int) {
    var stream = MarkdownStream(convert: SourceTinting.spans)
    for prefix in Self.chunks(Self.reply, size: chunk) {
      #expect(stream.elements(for: prefix) == SourceTinting.spans(in: prefix), "\(prefix)")
    }
    #expect(stream.closedLength > 0)
  }

  @Test("a link reference definition resolves earlier links, so the text is parsed whole")
  func referenceDefinitionsParseWhole() {
    let text = "See [the docs][docs].\n\nMore text.\n\n[docs]: https://example.com/docs\n"
    var stream = MarkdownStream(convert: MarkdownParser.blocks)
    for prefix in Self.chunks(text, size: 5) {
      #expect(stream.elements(for: prefix) == MarkdownParser.parse(prefix))
    }
    var spans = MarkdownStream(convert: SourceTinting.spans)
    for prefix in Self.chunks(text, size: 5) {
      #expect(spans.elements(for: prefix) == SourceTinting.spans(in: prefix))
    }
  }

  @Test("text that no longer extends the previous text starts over")
  func replacedTextStartsOver() {
    var stream = MarkdownStream(convert: MarkdownParser.blocks)
    _ = stream.elements(for: "First paragraph.\n\nSecond paragraph.\n\nThird\n")
    #expect(stream.closedCount == 2)
    let replaced = "Another reply.\n\n- item\n"
    #expect(stream.elements(for: replaced) == MarkdownParser.parse(replaced))
    #expect(stream.closedCount == 1)
  }

  @Test("text that shrinks or changes before any block closes parses like a whole parse")
  func shrinkingTextBeforeAnyClosedBlock() {
    let steps = ["```math\nx\n```", "`x` is", "`x", "[a]: https://example.com", "[a] b"]
    var stream = MarkdownStream(convert: MarkdownParser.blocks)
    for text in steps {
      #expect(stream.elements(for: text) == MarkdownParser.parse(text), "\(text)")
    }
  }

  @Test("an unfinished line keeps the block before it open: \"3\" becomes the item \"3.\"")
  func unfinishedLineKeepsListOpen() {
    var stream = MarkdownStream(convert: MarkdownParser.blocks)
    _ = stream.elements(for: "1. one\n2. two\n\n3")
    #expect(stream.closedCount == 0)
    let item = "1. one\n2. two\n\n3. three"
    #expect(stream.elements(for: item) == MarkdownParser.parse(item))
    #expect(MarkdownParser.parse(item).count == 1)
  }

  @Test("a view's memo returns the same blocks for the same text and settles from the stream")
  func memoReusesBlocks() {
    let memo = MarkdownRenderMemo()
    let streamed = memo.blocks(for: Self.reply, isStreaming: true)
    #expect(streamed == MarkdownParser.parse(Self.reply))
    #expect(memo.blocks(for: Self.reply, isStreaming: false) == streamed)
  }

  @Test("the bounded cache forgets its oldest entries")
  func boundedCacheEvictsOldest() {
    var cache = BoundedCache<Int, String>(limit: 3)
    var made: [Int] = []
    for key in 0..<10 {
      _ = cache.value(for: key) {
        made.append(key)
        return "\(key)"
      }
    }
    #expect(cache.count == 3)
    _ = cache.value(for: 9) { "again" }
    _ = cache.value(for: 0) {
      made.append(0)
      return "0"
    }
    #expect(made == Array(0..<10) + [0])
  }
}

@Suite("Markdown caches and warm-up")
@MainActor
struct MarkdownWarmupTests {
  /// A reply unique to the test run, so the shared caches start without it.
  private static func reply(_ name: String) -> String {
    "# \(name) \(UUID().uuidString)\n\nSome *prose*.\n\n```swift\nlet value = \"\(name)\"\n```\n"
  }

  @Test("the markdown cache parses once and answers from any thread")
  func cacheIsShared() async {
    let cache = MarkdownCache(limit: 8)
    let text = Self.reply("shared")
    #expect(!cache.contains(text))
    let parsed = await Task.detached { cache.blocks(for: text) }.value
    #expect(parsed == MarkdownParser.parse(text))
    #expect(cache.contains(text))
    #expect(cache.blocks(for: text) == parsed)
  }

  @Test("the markdown cache forgets its oldest text past its limit")
  func cacheIsBounded() {
    let cache = MarkdownCache(limit: 2)
    let texts = (0..<3).map { "Paragraph \($0)." }
    for text in texts { _ = cache.blocks(for: text) }
    #expect(!cache.contains(texts[0]))
    #expect(cache.contains(texts[2]))
  }

  @Test("code spans are cached by code and fence name")
  func codeSpans() {
    let cache = CodeSpanCache(limit: 4)
    let code = "let x = \"y\" // z"
    let spans = cache.spans(code, language: "swift")
    #expect(spans == CodeHighlighting.spans(code, language: "swift"))
    #expect(cache.spans(code, language: "Swift extra") == spans)
    #expect(cache.spans(code, language: "text").isEmpty)
  }

  @Test("coloring spans colors exactly their text and keeps the rest plain")
  func coloringIsExact() {
    let code = "é let x = 1\n// 🙂 note\n"
    let spans = CodeHighlighting.spans(code, language: "swift")
    #expect(!spans.isEmpty)
    let colored = CodeHighlighting.attributed(code, spans: spans) { _ in .red }
    #expect(String(colored.characters) == code)
    let red = colored.runs.filter { $0.foregroundColor == .red }
      .map { String(colored[$0.range].characters) }
    let utf16 = Array(code.utf16)
    let expected = spans.map { String(decoding: utf16[$0.range], as: UTF16.self) }
    #expect(red == expected)
  }

  @Test("overlapping or out-of-range spans are skipped, not misplaced")
  func coloringSkipsBadSpans() {
    let code = "abcdef"
    let spans = [
      CodeSpan(token: .inserted, range: 0..<2), CodeSpan(token: .deleted, range: 1..<3),
      CodeSpan(token: .header, range: 4..<6), CodeSpan(token: .header, range: 5..<40),
    ]
    let colored = CodeHighlighting.attributed(code, spans: spans) { token in
      token == .inserted ? .green : .blue
    }
    #expect(String(colored.characters) == code)
    let colors = colored.runs.map { (String(colored[$0.range].characters), $0.foregroundColor) }
    #expect(colors.map(\.0) == ["ab", "cd", "ef"])
    #expect(colors.map(\.1) == [.green, nil, .blue])
  }

  @Test("warm-up prepares settled answers newest first and hands each text over once")
  func warmupPreparesSettledAnswers() async {
    let older = Self.reply("older")
    let newer = Self.reply("newer")
    let streaming = Self.reply("streaming")
    let warmup = MarkdownWarmup()
    var rows = [
      Row(id: "u1", role: .user, text: "Question"),
      Row(id: "a1", role: .assistant, text: older),
      Row(id: "a2", role: .assistant, text: newer),
      Row(id: "a3", role: .assistant, text: streaming, isStreaming: true),
    ]
    #expect(warmup.warm(rows) != nil)
    #expect(warmup.handedCount == 2)
    await warmup.settle()
    #expect(MarkdownCache.shared.contains(older))
    #expect(MarkdownCache.shared.contains(newer))
    #expect(!MarkdownCache.shared.contains(streaming))
    #expect(CodeSpanCache.shared.contains("let value = \"newer\"", language: "swift"))

    #expect(warmup.warm(rows) == nil, "nothing new to hand over")
    #expect(warmup.handedCount == 2)
    rows[3].isStreaming = false
    warmup.warm(rows)
    #expect(warmup.handedCount == 3)
    await warmup.settle()
    #expect(MarkdownCache.shared.contains(streaming))
  }

  @Test("an older page landing above is scanned whole")
  func warmupScansPrependedPages() {
    let warmup = MarkdownWarmup()
    let latest = [Row(id: "a9", role: .assistant, text: Self.reply("latest"))]
    warmup.warm(latest)
    let page = (0..<6).map { Row(id: "a\($0)", role: .assistant, text: Self.reply("page \($0)")) }
    warmup.warm(page + latest)
    #expect(warmup.handedCount == 7)
  }
}

#if os(macOS)
  @MainActor
  @Suite("Code blocks, safety and interactions", .serialized)
  struct CodeBlockAndSafetyTests {
    init() {
      SystemSideEffects.reset()
    }

    private func exportURL(_ name: String) throws -> URL {
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("markdown-export-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder.appendingPathComponent(name)
    }

    private func savedText(at url: URL) -> String? {
      guard let data = FileManager.default.contents(atPath: url.path) else { return nil }
      return String(bytes: data, encoding: .utf8)
    }

    @Test("A bounded code block keeps selection, scrolls both axes and copies the newest result")
    func boundedToolOutput() throws {
      let domain = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: domain))
      defer { defaults.removePersistentDomain(forName: domain) }
      defaults.set(true, forKey: codeBlockWordWrapKey)
      let context = NativeViewContext().setting(\.settingsDefaults, defaults)
      func result(_ text: String) -> CodeBlockView {
        CodeBlockView(code: text, language: nil, maxLines: 30)
      }
      let first = "🐈\t" + String(repeating: "long line ", count: 45)
      let output = ([first] + (1...72).map { "line \($0)" }).joined(separator: "\n")
      let view = result(output).makeView(in: context)
      let screen = OffscreenWindow(NativeStack(views: [view]), width: 280, height: 700)
      defer { screen.close() }
      let panel = try #require(
        screen.allViews.compactMap { $0 as? MacCodeBlock.Panel }.first)
      let header = try #require(panel.subviews.compactMap { $0 as? MessageCodeHeaderView }.first)
      let text = panel.textView
      let visible = panel.scroll.contentView
      #expect(text.string == output && text.isSelectable && !text.isEditable)
      #expect(panel.frame.height < text.frame.height)
      #expect(abs(text.frame.width - visible.bounds.width) < 1)
      try screen.click(header.wrapButton)
      #expect(!defaults.bool(forKey: codeBlockWordWrapKey))
      #expect(text.frame.width > 2 * visible.bounds.width)
      visible.scroll(to: CGPoint(x: 120, y: 90))
      #expect(visible.bounds.minX > 0 && visible.bounds.minY > 0)
      try screen.click(header.wrapButton)
      #expect(visible.bounds.minX == 0 && header.wrapsLines)
      let selection = NSRange(location: 0, length: 2)
      text.setSelectedRange(selection)
      let updated = output + "\u{301}\ncomplete"
      result(updated).update(view, in: context)
      screen.settle()
      #expect(screen.allViews.contains(panel) && text.string == updated)
      #expect(text.selectedRange() == selection)
      text.copy(nil)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "🐈")
      try screen.click(header.copyButton)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == updated)
      #expect(header.copyButton.accessibilityLabel() == "Copied")
      result("different\nresult").update(view, in: context)
      screen.settle()
      #expect(text.selectedRange().length == 0 && text.string == "different\nresult")
    }

    @Test(
      "Streaming code preserves the selected source when the fence grows and gains highlighting")
    func streamingCode() throws {
      let first = "let a = \"🛠\""
      let context = NativeViewContext().setting(\.markdownBlockIsOpen, true)
      func source(_ code: String) -> MarkdownBlockView {
        MarkdownBlockView(block: .code(language: "swift", code: code))
      }
      let card = source(first).makeView(in: context)
      let window = OffscreenWindow(card, width: 480, height: 220)
      defer { window.close() }
      let panel = try #require(window.allViews.compactMap { $0 as? MacCodeBlock.Panel }.first)
      let text = panel.textView
      let storage = try #require(unsafe text.textStorage)
      let emoji = NSRange(try #require(first.range(of: "🛠")), in: first)
      text.setSelectedRange(emoji)
      let plainColor =
        unsafe storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
      let full = first + "\nlet b = 2"
      #expect(source(full).makeView(in: context, reusing: card) === card)
      window.settle()
      #expect(text.string == full && text.selectedRange() == emoji)
      #expect(source(full).makeView(in: .init(), reusing: card) === card)
      window.settle()
      #expect(
        window.allViews.contains(panel) && text.string == full && text.selectedRange() == emoji)
      let keywordColor =
        unsafe storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
      #expect(keywordColor != nil && keywordColor != plainColor)
      #expect(try window.shows("Swift"))
    }

    @Test("Download on a code block saves the code where the save panel says")
    func codeDownloadSaves() async throws {
      let url = try exportURL("snippet.swift")
      SystemSideEffects.answer(panel: .OK, panelURL: url)
      let screen = transcriptScreen {
        CodeBlockView(code: "let a = 1", language: "swift").makeView(in: $0)
      }
      defer { screen.close() }
      let download = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "markdown.code.download"
        })
      try screen.click(download)
      let saved = await screen.waitUntil { savedText(at: url) != nil }
      #expect(saved, "panels shown: \(SystemSideEffects.record.panelCount)")
      #expect(savedText(at: url) == "let a = 1")
      #expect(SystemSideEffects.record.panelCount == 1)
      #expect(SystemSideEffects.record.alertMessages.isEmpty)
    }

    @Test("A table downloads as CSV and as Markdown, each to the file the panel names")
    func tableDownloads() async throws {
      let screen = transcriptScreen {
        MarkdownView("| Name | Size |\n| --- | ---: |\n| a | 1 |\n| b | 2 |").makeView(in: $0)
      }
      defer { screen.close() }
      let frames = screen.controlFrames
      try #require(frames.count == 3, "Copy, Download and Expand")
      let download = CGPoint(x: frames[1].midX, y: frames[1].midY)

      let csv = try exportURL("table.csv")
      SystemSideEffects.answer(panel: .OK, panelURL: csv)
      try screen.choose("Download CSV", in: try screen.openMenu(download))
      let rows = { savedText(at: csv)?.split(whereSeparator: \.isNewline).map(String.init) }
      #expect(await screen.waitUntil { rows() == ["Name,Size", "a,1", "b,2"] }, "\(rows() ?? [])")
      await screen.settleTasks()

      let markdown = try exportURL("table.md")
      SystemSideEffects.answer(panel: .OK, panelURL: markdown)
      try screen.choose("Download Markdown", in: try screen.openMenu(download))
      #expect(await screen.waitUntil { savedText(at: markdown) != nil })
      #expect(savedText(at: markdown)?.hasPrefix("| Name") == true)
      #expect(SystemSideEffects.record.panelCount == 2)
    }

    @Test("Workspace Find marks a rendered phrase across styling and keeps its link destination")
    func workspaceFindMarks() throws {
      let block = try #require(
        MarkdownParser.parse("> 🐚 See **guide** [now](https://example.org). ").first)
      guard case .quote(let children) = block.highlighting("GUIDE NOW"),
        case .paragraph(let text) = children.first
      else {
        Issue.record("Expected a quoted paragraph")
        return
      }
      let marked = text.runs.filter { $0.backgroundColor != nil }
      #expect(marked.map { String(text[$0.range].characters) }.joined() == "guide now")
      #expect(marked.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
      #expect(marked.last?.link?.absoluteString == "https://example.org")
    }

    @Test("Only web and mail links stay links, and script links and remote images stay safe")
    func linkSafetyAndUnsafeInline() throws {
      for allowed in ["https://example.com", "HTTP://example.com/x", "mailto:a@example.com"] {
        #expect(MarkdownParser.safeURL(allowed) != nil, "\(allowed)")
      }
      for refused in [
        "javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "http:///no-host",
        "vbscript:x", "", "not a url", "omnigent-file:open?path=x",
      ] {
        #expect(MarkdownParser.safeURL(refused) == nil, "\(refused)")
      }
      let blocks = MarkdownParser.parse(
        "[click](javascript:alert(1)) ![pic](https://example.com/p.png) ![](https://example.com/q)")
      guard case .paragraph(let text)? = blocks.first else {
        Issue.record("Expected a paragraph")
        return
      }
      let plain = String(text.characters)
      #expect(plain.contains("click") && plain.contains("[Image: pic]") && plain.contains("[Image]"))
      let links = text.runs.compactMap(\.link)
      #expect(links.count == 2)
      #expect(links.map(\.absoluteString).allSatisfy { $0.hasPrefix("https://example.com") })
    }

    @Test("Hostile sources and deep nesting parse and draw without trapping or hanging")
    func hostileAndNestingLimit() throws {
      let deepQuote = String(repeating: "> ", count: MarkdownParser.maxNesting + 4) + "bottom"
      var blocks = MarkdownParser.parse(deepQuote)
      var depth = 0
      while case .quote(let inner)? = blocks.first {
        blocks = inner
        depth += 1
      }
      #expect(depth == MarkdownParser.maxNesting)
      let sources =
        HostileData.samples + [
          deepQuote,
          String(repeating: "*", count: 5_000),
          String(repeating: "`", count: 5_000),
          "```\nnever closed",
          "\\(" + String(repeating: "\\frac{", count: 500),
          "![](data:image/svg+xml;base64,PHN2Zz4=)",
          "<script>alert(1)</script>",
          "\u{0}\u{1}\u{2}",
        ]
      for source in sources {
        #expect(!source.isEmpty || MarkdownParser.parse(source).isEmpty)
        let rendering = transcriptScreen {
          NativeScrollPane(content: MarkdownView(source).makeView(in: $0))
        }
        defer { rendering.close() }
        rendering.settle(0.02)
      }
    }
  }

  /// Typeset math and Mermaid diagrams through the bundled KaTeX and Mermaid in WebKit.
  @Suite("Math and diagram rendering", .serialized)
  @MainActor
  struct RichBlockRenderTests {
    private let renderer = RichBlockRenderer.shared

    private static let flowchart =
      "graph TD\n  A[Start] --> B{Ready?}\n  B -->|Yes| C[Ship]\n  B -->|No| D[Fix]"

    private func clickDiagramControl(at index: Int, on screen: OffscreenWindow<NSView>) throws {
      let frames = screen.controlFrames(including: { $0 is NSButton })
      try #require(frames.indices.contains(index))
      let rect = frames[index]
      try screen.click(CGPoint(x: rect.midX, y: rect.midY))
    }

    @Test("display and inline math typeset with baseline, and bad TeX fails")
    func mathRenderAndFailure() async throws {
      let display = RichBlockRequest(
        kind: .math(display: true, size: 15), source: "x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}")
      let typeset = try await renderer.render(display)
      #expect(typeset.size.width > 100 && typeset.size.height > 30)
      #expect(typeset.image.width >= Int(typeset.size.width))
      #expect(renderer.cached(display) != nil)

      let inline = try await renderer.render(
        RichBlockRequest(kind: .math(display: false, size: 15), source: "x_i^2"))
      #expect(inline.baseline > 0 && inline.baseline < inline.size.height)

      await #expect(throws: RichBlockError.self) {
        try await renderer.render(
          RichBlockRequest(kind: .math(display: true, size: 15), source: "\\frac{1}{"))
      }
    }

    @Test("a Mermaid flowchart draws at its natural size; a broken one says why")
    func mermaid() async throws {
      let diagram = try await renderer.render(
        RichBlockRequest(kind: .mermaid(dark: false), source: Self.flowchart))
      #expect(diagram.size.width > 100 && diagram.size.height > 100)
      do {
        _ = try await renderer.render(
          RichBlockRequest(kind: .mermaid(dark: true), source: "graph TD\nA -->"))
        Issue.record("a broken diagram rendered")
      } catch let RichBlockError.invalidSource(message) {
        #expect(!message.isEmpty)
      }
    }

    @Test("Diagrams render again after the web content process ends")
    func renderAfterCrash() async throws {
      let request = RichBlockRequest(kind: .math(display: true, size: 15), source: "x")
      _ = try await renderer.render(request)
      renderer.webViewWebContentProcessDidTerminate(WKWebView())
      let again = try await renderer.render(request)
      #expect(again.size.width > 0)
    }

    @Test("Missing renderer bundle or Mermaid script fails cleanly without caching")
    func missingResourcesAndUnpack() async throws {
      func packed(_ bytes: [UInt8]) throws -> Data {
        // swiftlint:disable:next legacy_objc_type
        try (Data(bytes) as NSData).compressed(using: .lzma) as Data
      }
      #expect(try RichBlockRenderer.unpackMermaid(try packed(Array("graph".utf8))) == "graph")
      #expect(throws: (any Error).self) {
        try RichBlockRenderer.unpackMermaid(Data([1, 2, 3]))
      }
      #expect(throws: RichBlockError.unavailable("diagram")) {
        try RichBlockRenderer.unpackMermaid(try packed([0xFF, 0xFE]))
      }

      let empty = FileManager.default.temporaryDirectory.appending(path: "rich-\(UUID())")
      try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: empty) }
      let missing = RichBlockRenderer(resources: try #require(Bundle(url: empty)))
      let request = RichBlockRequest(kind: .math(display: true, size: 15), source: "x")
      await #expect(throws: RichBlockError.unavailable("math and diagram")) {
        try await missing.render(request)
      }
      #expect(missing.cached(request) == nil)
    }

    @Test("Math KaTeX rejects and streaming equations keep their Unicode form")
    func mathFallback() async throws {
      let open = transcriptScreen {
        MathBlockView(tex: "x^2").makeView(in: $0.setting(\.markdownBlockIsOpen, true))
      }
      defer { open.close() }
      #expect(try open.shows("x\u{00B2}"))

      let tex = "\\frac{1}{"
      let screen = OffscreenWindow(
        MathBlockView(tex: tex).makeView(in: .init()), width: 400, height: 120)
      defer { screen.close() }
      let request = RichBlockRequest(
        kind: .math(display: true, size: TypeRamp.defaultBody), source: tex)
      await #expect(throws: RichBlockError.self) {
        try await RichBlockRenderer.shared.render(request)
      }
      try await screen.letTasksRun(passes: 20)
      #expect(try screen.shows(MathText.unicode(tex)))
    }

    @Test("A diagram offers its code and copies it, and Show Diagram comes back")
    func mermaidDiagram() async throws {
      SystemSideEffects.reset()
      let screen = transcriptScreen { MermaidBlockView(source: "graph TD; A-->B").makeView(in: $0) }
      defer { screen.close() }
      let drawn = try await screen.waitUntil { try screen.shows("Diagram") }
      #expect(drawn)
      #expect(screen.controlFrames(including: { $0 is NSButton }).count == 4)
      try clickDiagramControl(at: 2, on: screen)
      #expect(copiedText() == "graph TD; A-->B")
      try clickDiagramControl(at: 0, on: screen)
      #expect(try screen.shows("graph TD; A-->B"))
      #expect(try screen.shows("Show Diagram"))
      let count = screen.controlFrames(including: { $0 is NSButton }).count
      try clickDiagramControl(at: count - 1, on: screen)
      #expect(try !screen.shows("Show Diagram"))
      try clickDiagramControl(at: 1, on: screen)
      #expect(screen.window.attachedSheet != nil)
    }

    @Test("A diagram Mermaid rejects says so, above its code; an open block stays code")
    func mermaidFailureAndStreaming() async throws {
      let source = "graph TD; A--"
      let screen = transcriptScreen { MermaidBlockView(source: source).makeView(in: $0) }
      defer { screen.close() }
      let failed = try await screen.waitUntil {
        try screen.shows("Mermaid couldn\u{2019}t render this diagram")
      }
      #expect(failed)
      #expect(try screen.shows(source))

      let cached = "graph LR; A-->|Done|B"
      _ = try await renderer.render(.init(kind: .mermaid(dark: false), source: cached))
      let open = transcriptScreen {
        MermaidBlockView(source: cached).makeView(
          in: $0.setting(\.colorScheme, .light).setting(\.markdownBlockIsOpen, true))
      }
      defer { open.close() }
      try await letTasksRun(open)
      #expect(try open.shows(cached))
      #expect(try !open.shows("Diagram"))
    }
  }
#endif
