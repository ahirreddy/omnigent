#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Markdown in the transcript", .serialized)
  @MainActor
  struct MarkdownViewInteractionTests {
    private func screen(_ text: String, isStreaming: Bool = false) -> OffscreenWindow<NSView> {
      transcriptScreen { MarkdownView(text, isStreaming: isStreaming).makeView(in: $0) }
    }

    private func copiedLines() -> [String] {
      let copied = SystemSideEffects.pasteboard.string(forType: .string) ?? ""
      return copied.split(whereSeparator: \.isNewline).map(String.init)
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

    @Test("Each block kind draws its text")
    func blocks() throws {
      let source = """
        # Heading `code`

        Body with **bold**, *emphasis*, ~~gone~~ and [a link](https://example.com).

        1. First
        2. Second

        - [x] Done item
        - [ ] Open item
        - Plain item

        > Quoted

        ---

        <div>raw html</div>
        """
      let view = screen(source)
      defer { view.close() }
      for text in [
        "Heading code", "Body with bold", "1.", "2.", "First", "Done item", "Open item",
        "Plain item", "Quoted", "<div>raw html</div>",
      ] {
        #expect(try view.shows(text), "\(text)")
      }
    }

    @Test("An ordered list counts from where it starts")
    func listStart() throws {
      let view = screen("7. Seventh\n8. Eighth")
      defer { view.close() }
      #expect(try view.shows("7."))
      #expect(try view.shows("8."))
    }

    @Test("A long block scrolls inside its bound rather than growing without limit")
    func boundedCode() throws {
      let code = (0..<200).map { "line \($0)" }.joined(separator: "\n")
      let codeView = CodeBlockView(code: code, language: nil, maxLines: 5).makeView(in: .init())
      let view = transcriptScreen(NativeStack(views: [codeView]))
      defer { view.close() }
      let block = codeView.frame
      #expect(block.height > 40)
      #expect(block.height < 400)
    }

    @Test("A table draws its cells, copies in each format and offers both downloads")
    func table() throws {
      SystemSideEffects.reset()
      let view = screen("| Name | Size |\n| --- | ---: |\n| a | 1 |\n| b | 2 |")
      defer { view.close() }
      for text in ["Name", "Size", "a", "2"] { #expect(try view.shows(text), "\(text)") }

      let frames = tableControls(in: view)
      try #require(frames.count == 3)
      let copyMenu = try view.openMenu(center(frames[0]))
      #expect(titles(of: copyMenu) == ["Copy as Markdown", "Copy as CSV", "Copy as TSV"])
      try view.choose("Copy as CSV", in: copyMenu)
      #expect(copiedLines() == ["Name,Size", "a,1", "b,2"])
      try view.choose("Copy as TSV", in: copyMenu)
      #expect(copiedLines() == ["Name\tSize", "a\t1", "b\t2"])
      try view.choose("Copy as Markdown", in: copyMenu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string)?.contains("| Name") == true)

      let downloadMenu = try view.openMenu(center(frames[1]))
      #expect(titles(of: downloadMenu) == ["Download CSV", "Download Markdown"])
    }

    @Test("Expand shows the table on its own, and Close returns to the message")
    func expandedTable() throws {
      let view = screen("| Name | Size |\n| --- | ---: |\n| a | 1 |")
      defer { view.close() }
      let expand = try #require(tableControls(in: view).last)
      try view.click(center(expand))
      #expect(view.activeWindow !== view.window)
      #expect(try view.shows("Name"))
      #expect(try view.shows("Size"))
      let done = try #require(
        view.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "markdown.table.done"
        })
      try view.click(done)
      #expect(view.activeWindow === view.window)
    }

    @Test("A table with uneven rows pads them, and more columns than alignments still draws")
    func unevenTable() throws {
      let table = MarkdownTable(
        header: [AttributedString("A")],
        rows: [[AttributedString("1"), AttributedString("2"), AttributedString("3")], []],
        alignments: [.center])
      let view = transcriptScreen { MarkdownTableBlock(table: table).makeView(in: $0) }
      defer { view.close() }
      for text in ["A", "1", "3"] { #expect(try view.shows(text), "\(text)") }
    }

    @Test("Every table alignment draws")
    func alignments() throws {
      let view = screen("| L | C | R |\n| :-- | :-: | --: |\n| a | b | c |")
      defer { view.close() }
      for text in ["L", "C", "R", "a", "b", "c"] { #expect(try view.shows(text), "\(text)") }
    }

    @Test("Only web and mail links stay links")
    func linkSafety() {
      for allowed in ["https://example.com", "HTTP://example.com/x", "mailto:a@example.com"] {
        #expect(MarkdownParser.safeURL(allowed) != nil, "\(allowed)")
      }
      for refused in [
        "javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "http:///no-host",
        "vbscript:x", "", "not a url", "omnigent-file:open?path=x",
      ] {
        #expect(MarkdownParser.safeURL(refused) == nil, "\(refused)")
      }
      #expect(MarkdownParser.safeURL(nil) == nil)
    }

    @Test("A script link's text shows without a link, and remote images are never fetched")
    func unsafeInline() throws {
      let blocks = MarkdownParser.parse(
        "[click](javascript:alert(1)) ![pic](https://example.com/p.png) ![](https://example.com/q)")
      guard case .paragraph(let text)? = blocks.first else {
        Issue.record("Expected a paragraph")
        return
      }
      let plain = String(text.characters)
      #expect(plain.contains("click"))
      #expect(plain.contains("[Image: pic]"))
      #expect(plain.contains("[Image]"))
      let links = text.runs.compactMap(\.link)
      #expect(links.map(\.absoluteString).allSatisfy { $0.hasPrefix("https://example.com") })
      #expect(links.count == 2)
    }

    @Test("Hostile sources parse and draw without trapping or hanging")
    func hostile() throws {
      let deepQuote = String(repeating: "> ", count: 200) + "bottom"
      let deepList = (0..<60).map { String(repeating: "  ", count: $0) + "- item" }
        .joined(separator: "\n")
      let sources =
        HostileData.samples + [
          deepQuote, deepList,
          String(repeating: "*", count: 5_000),
          String(repeating: "[", count: 5_000),
          String(repeating: "`", count: 5_000),
          "```\nnever closed",
          "| a |\n| --- |\n" + String(repeating: "| x | y | z |\n", count: 200),
          "\\(" + String(repeating: "\\frac{", count: 500),
          "$$" + String(repeating: "x", count: 5_000),
          "![](data:image/png;base64,@@@@)",
          "![](data:image/svg+xml;base64,PHN2Zz4=)",
          "[](http://[bad)",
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

    @Test("Plain and Styled output draw the source, not the rendered blocks")
    func renderings() throws {
      for rendering in [OutputRendering.plain, .styled] {
        let view = transcriptScreen(
          {
            MarkdownView("# Title\n\nBody").makeView(
              in: $0.setting(\.markdownOutputRendering, rendering))
          })
        defer { view.close() }
        #expect(try view.shows("Body"), "\(rendering)")
      }
    }

    @Test("Raster data images decode, others are refused, and each failure says why")
    func imageSources() async throws {
      #expect(MarkdownImageSource("data:image/png;base64,AAAA") != nil)
      #expect(MarkdownImageSource("DATA:IMAGE/JPEG;BASE64,AAAA") != nil)
      #expect(MarkdownImageSource("data:image/svg+xml;base64,AAAA") == nil)
      #expect(MarkdownImageSource("data:image/png,AAAA") == nil)
      #expect(MarkdownImageSource("data:") == nil)
      #expect(MarkdownImageSource("https://example.com/p.png") == nil)
      #expect(MarkdownImageSource("images/p.png") == .workspace("images/p.png"))

      let oversize = Substring(String(repeating: "A", count: MarkdownImageSource.maxDataBytes * 2))
      await #expect(throws: MarkdownImageError.tooLarge) {
        try await MarkdownImageSource.decode(oversize)
      }
      let bytes = Data(repeating: 0xA5, count: MarkdownImageSource.maxDataBytes)
      let encoded = bytes.base64EncodedString()
      #expect(try await MarkdownImageSource.decode(encoded[...]) == bytes)
      let overLimit = (bytes + Data([1])).base64EncodedString()
      await #expect(throws: MarkdownImageError.tooLarge) {
        try await MarkdownImageSource.decode(overLimit[...])
      }
      for error in [MarkdownImageError.tooLarge, .undecodable, .unavailable] {
        #expect(error.errorDescription?.isEmpty == false)
      }
    }

    @Test("An image that can't be shown is a labelled chip")
    func imageFailure() async throws {
      let view = transcriptScreen {
        MarkdownImageView(source: "images/p.png", alt: "A chart").makeView(in: $0)
      }
      defer { view.close() }
      try await letTasksRun(view)
      #expect(try view.shows("A chart"))

      let unnamed = transcriptScreen {
        MarkdownImageView(source: "data:image/png;base64,AAAA", alt: "").makeView(in: $0)
      }
      defer { unnamed.close() }
      try await letTasksRun(unnamed)
      #expect(try unnamed.shows("Image"))
    }

  }

  extension MarkdownViewInteractionTests {
    @Test(
      "Streaming code preserves the selected source when the fence grows and gains highlighting")
    func streaming() throws {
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

    @Test("A code block names its language, or says Code, and wraps at the click of a toggle")
    func codeBlock() throws {
      let code =
        "let answer = 42 // " + String(repeating: "a comment wider than the block, ", count: 8)
        + "end"
      let named = transcriptScreen {
        NativeStack(views: [CodeBlockView(code: code, language: "swift").makeView(in: $0)])
      }
      defer { named.close() }
      #expect(try named.shows("Swift"))
      #expect(try named.shows("let answer = 42"))
      let panel = try #require(named.allViews.compactMap { $0 as? MacCodeBlock.Panel }.first)
      let header = try #require(panel.subviews.compactMap { $0 as? MessageCodeHeaderView }.first)
      #expect(named.controlFrames { $0 is NSButton }.count == 3)
      SystemSideEffects.reset()
      try named.click(header.copyButton)
      #expect(copiedLines() == [code])
      let text = panel.textView
      let clip = panel.scroll.contentView
      let selection = NSRange(location: 4, length: 6)
      text.setSelectedRange(selection)
      let wrappedHeight = panel.frame.height
      #expect(header.wrapsLines && text.frame.width == clip.bounds.width)
      #expect(!panel.scroll.hasVerticalScroller && text.frame.height == clip.bounds.height)
      try named.click(header.wrapButton)
      #expect(!header.wrapsLines && text.frame.width > clip.bounds.width)
      #expect(panel.frame.height < wrappedHeight && text.frame.height == clip.bounds.height)
      clip.scroll(to: CGPoint(x: 100, y: 0))
      #expect(clip.bounds.minX > 0)
      try named.click(header.wrapButton)
      #expect(header.wrapsLines && clip.bounds.minX == 0 && panel.frame.height == wrappedHeight)
      #expect(text.selectedRange() == selection && text.string == code)

      for language in [nil, ""] {
        let bare = transcriptScreen {
          NativeStack(views: [CodeBlockView(code: "x", language: language).makeView(in: $0)])
        }
        defer { bare.close() }
        #expect(try bare.shows("Code"))
      }
    }

    fileprivate func tableControls(in view: OffscreenWindow<NSView>) -> [CGRect] {
      MarkdownTableControl.allCases.compactMap { control in
        let button = view.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == control.identifier
        }
        return button.map { $0.convert($0.bounds, to: view.host) }
      }
    }

    fileprivate func center(_ frame: CGRect) -> CGPoint {
      CGPoint(x: frame.midX, y: frame.midY)
    }
  }
#endif
