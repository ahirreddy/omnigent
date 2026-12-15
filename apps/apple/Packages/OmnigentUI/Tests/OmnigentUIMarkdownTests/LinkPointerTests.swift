#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Each text finds where its links were drawn", .serialized)
  @MainActor
  struct LinkPointerTests {
    private static let first = "https://a.test/first"
    private static let second = "https://b.test/second"

    private func cli(_ text: String, _ rendering: OutputRendering)
      -> @MainActor (NativeViewContext) -> NSView
    {
      { context in
        var values = context.setting(
          \.transcriptAppearance, TranscriptAppearance(style: .cli, outputRendering: rendering))
        values.applyCLIPalette()
        return CLIOutputText(text: text, isStreaming: false).makeView(in: values)
      }
    }

    @Test("A text with no link gets no pointer areas, in any rendering")
    func noLink() {
      let views: [@MainActor (NativeViewContext) -> NSView] =
        [
          {
            MarkdownView("# Plain\n\nwords and `code`\n\n| a | b |\n|---|---|\n| c | d |").makeView(
              in: $0)
          },
          { CLIUserText(text: "plain words").makeView(in: $0) },
          { InlineMarkdownText("**plain**").makeView(in: $0) },
        ] + [OutputRendering.plain, .styled, .rich].map { cli("# Plain\n\nwords", $0) }
      for view in views {
        let hosted = LinkedTextScreen(view)
        defer { hosted.screen.close() }
        #expect(hosted.areas.isEmpty)
      }
    }

    @Test("One link has one rectangle, and a click in it opens the link")
    func oneLink() throws {
      let hosted = LinkedTextScreen({
        MarkdownView("Caf\u{00E9} \u{1F600} see [the site](\(Self.first)) now").makeView(in: $0)
      })
      defer { hosted.screen.close() }
      let rects = hosted.linkRects
      try #require(rects.count == 1)
      #expect(rects[0].width > 20 && rects[0].height > 8)
      try hosted.expectEdges(of: rects[0], open: Self.first)
    }

    @Test("Two links have a rectangle each")
    func twoLinks() throws {
      let hosted = LinkedTextScreen({
        MarkdownView("[one](\(Self.first)) and then [two](\(Self.second)).").makeView(in: $0)
      })
      defer { hosted.screen.close() }
      let rects = hosted.linkRects
      try #require(rects.count == 2)
      #expect(rects[0].maxX < rects[1].minX)
      #expect(try hosted.openedByClicking(rects[0].center) == [Self.first])
      #expect(try hosted.openedByClicking(rects[1].center) == [Self.second])
    }

    @Test("A link that wraps has a rectangle on each of its lines")
    func wrappingLink() throws {
      let label = "a link with enough words in it to run on to a second line"
      let hosted = LinkedTextScreen(
        { MarkdownView("Read [\(label)](\(Self.first)) first.").makeView(in: $0) }, width: 260)
      defer { hosted.screen.close() }
      let rects = hosted.linkRects
      try #require(rects.count >= 2)
      for (above, below) in zip(rects, rects.dropFirst()) {
        #expect(below.minY >= above.maxY - 1, "each piece is on the line under the last")
      }
      #expect(rects[1].minX < rects[0].minX, "the second piece starts at its line's start")
      for rect in rects {
        #expect(try hosted.openedByClicking(rect.center) == [Self.first])
      }
    }

    @Test("A heading, a list item, a quote and a table cell each find their link")
    func richBlocks() throws {
      let source = """
        # Head [h](https://a.test/h)

        - item [i](https://a.test/i)

        > quote [q](https://a.test/q)

        | name |
        |------|
        | cell [c](https://a.test/c) |
        """
      let hosted = LinkedTextScreen({ MarkdownView(source).makeView(in: $0) })
      defer { hosted.screen.close() }
      let rects = hosted.linkRects
      try #require(rects.count == 3)
      for (rect, name) in zip(rects, ["h", "i", "q"]) {
        #expect(try hosted.openedByClicking(rect.center) == ["https://a.test/\(name)"])
      }
      let field = try #require(
        hosted.screen.allViews.compactMap { $0 as? MacMarkdownTable.Field }.first {
          $0.stringValue.contains("cell")
        })
      let link = try #require(
        field.cell?.accessibilityChildren()?.compactMap { $0 as? any NSAccessibilityProtocol }.first
      )
      let frame = hosted.screen.host.convert(
        hosted.screen.window.convertFromScreen(link.accessibilityFrame()), from: nil)
      #expect(try hosted.openedByClicking(frame.center) == ["https://a.test/c"])
    }

    @Test(
      "Each CLI rendering finds a link on a later line of its text",
      arguments: [OutputRendering.plain, .styled, .rich])
    func cliRenderings(rendering: OutputRendering) throws {
      let hosted = LinkedTextScreen(cli("# Title\n\nfirst line\nsee \(Self.first) now", rendering))
      defer { hosted.screen.close() }
      let rects = hosted.linkRects
      try #require(rects.count == 1)
      try hosted.expectEdges(of: rects[0], open: Self.first)
    }

    @Test(
      "Tool output finds a link after a carriage return, a return and a feed, or a separator",
      arguments: [
        "done\rsee https://a.test/first now", "one\r\ntwo\r\nsee https://a.test/first now",
        "one\u{2029}see https://a.test/first now", "one\u{2028}see https://a.test/first now",
      ])
    func carriageReturns(output: String) throws {
      let hosted = LinkedTextScreen({
        CLISourceText(text: output, tintsMarkdown: false).makeView(in: $0)
      })
      defer { hosted.screen.close() }
      let rects = hosted.linkRects
      try #require(rects.count == 1)
      try hosted.expectEdges(of: rects[0], open: Self.first)
    }

    @Test("Styled CLI output finds a link's text and the address after it, in prose and tables")
    func styledPieces() throws {
      let source = """
        ## Go [here](\(Self.first))

        | where |
        |-------|
        | \(Self.second) |
        """
      let hosted = LinkedTextScreen(cli(source, .styled))
      defer { hosted.screen.close() }
      let rects = hosted.linkRects
      try #require(rects.count == 3)
      #expect(try hosted.openedByClicking(rects[0].center) == [Self.first])
      #expect(try hosted.openedByClicking(rects[1].center) == [Self.first])
      #expect(try hosted.openedByClicking(rects[2].center) == [Self.second])
    }

    @Test("A CLI user message and a decision's text find their links")
    func otherTexts() throws {
      let user = LinkedTextScreen({
        CLIUserText(text: "> quoted \(Self.first)\n\nmine\nand \(Self.second)").makeView(in: $0)
      })
      defer { user.screen.close() }
      let rects = user.linkRects
      try #require(rects.count == 2)
      #expect(try user.openedByClicking(rects[0].center) == [Self.first])
      #expect(try user.openedByClicking(rects[1].center) == [Self.second])

      let decision = LinkedTextScreen({
        InlineMarkdownText("Allow **fetch** of [the page](\(Self.first))?").makeView(in: $0)
      })
      defer { decision.screen.close() }
      let asked = decision.linkRects
      try #require(asked.count == 1)
      #expect(try decision.openedByClicking(asked[0].center) == [Self.first])
    }

    @Test("A paragraph with typeset math counts the math's image as one character")
    func typesetMath() throws {
      let parsed = MarkdownParser.parse("Area \\(\\pi r^2\\) at \(Self.first) ok").first
      guard case .paragraph(let paragraph)? = parsed else {
        Issue.record("expected a paragraph")
        return
      }
      let context = try #require(
        unsafe CGContext(
          data: nil, width: 40, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      let image = try #require(context.makeImage())
      let typeset = RenderedRichBlock(
        image: image, scale: 1, size: CGSize(width: 40, height: 16), baseline: 12)
      var builder = MessageTextBuilder(palette: MessageTextPalette(MessageTextFixture.style))
      let plain = builder.document([.paragraph(paragraph)])
      #expect(plain.links.first?.range.location == "Area π r² at ".utf16.count)
      builder = MessageTextBuilder(palette: MessageTextPalette(MessageTextFixture.style))
      builder.typesetMath = ["\\pi r^2": typeset]
      let document = builder.document([.paragraph(paragraph)])
      #expect(document.links.first?.range == NSRange(location: 10, length: Self.first.utf16.count))
      let hosted = LinkedTextScreen({ values in
        let host = MessageTextHostView(frame: .zero)
        host.show(document, fillsWidth: true, openURL: values.openURL)
        return host
      })
      defer { hosted.screen.close() }
      let rects = hosted.linkRects
      try #require(rects.count == 1)
      try hosted.expectEdges(of: rects[0], open: Self.first)
    }
  }
#endif
