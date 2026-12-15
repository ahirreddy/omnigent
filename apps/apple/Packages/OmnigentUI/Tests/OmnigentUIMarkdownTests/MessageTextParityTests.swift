#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The visible Markdown view and the TextKit document measured for the transcript agree.
  @MainActor
  @Suite("Native message measurements", .serialized)
  struct MessageTextParityTests {
    nonisolated static let samples: [(name: String, markdown: String)] = [
      ("line", "Hello there, a single line."),
      (
        "wrapped",
        String(repeating: "A paragraph long enough to wrap over several lines here. ", count: 5)
      ),
      ("heading", "# A heading\n\nA paragraph under it."),
      ("headings", "## Second level\n\nText.\n\n### Third level\n\nMore text."),
      ("list", "- one\n- two\n  - nested with *emphasis*\n- three"),
      ("ordered", "1. first\n2. second\n3. third"),
      ("tasks", "- [x] reproduce\n- [x] fix\n- [ ] ship the release"),
      ("quote", "> Note: this is quoted.\n>\n> A second quoted paragraph."),
      ("code", "Before.\n\n```swift\n\(Self.code(lines: 10))\n```\n\nAfter."),
      ("rule", "Above.\n\n---\n\nBelow."),
      ("table", Self.table(rows: 4)),
      ("inline", "Calls `process(batch:)` once per item; see [the note](https://example.com/n)."),
      ("answer", Self.answer),
      ("question reply", Self.questionReply),
    ]

    /// A reply to two agent questions, the second unnamed: its quoted questions are small lines.
    nonisolated static let questionReply =
      QuestionReplyMarkdown.text([
        QuestionReply(question: "Did you click Run after signing in?", answer: "Yes, I did"),
        QuestionReply(answer: "Ship it on **Friday**."),
      ]) ?? ""

    nonisolated static func code(lines: Int) -> String {
      (1...lines).map { "let value\($0) = \($0)" }.joined(separator: "\n")
    }

    nonisolated static func table(rows: Int) -> String {
      let head = [
        "| Step | Owner | Status | Latency (ms) | Notes |", "| --- | :---: | --- | ---: | --- |",
      ]
      let body = (0..<rows).map { row in
        "| \(row + 1) | team-\(row % 4) | done | \(row * 37 % 900) | `item_\(row)` with **bold** |"
      }
      return (head + body).joined(separator: "\n")
    }

    /// One of the long transcript's answers (seed-large-fixtures.py, turn 12).
    nonisolated static let answer = """
      ## Step 12: caching

      I looked at the caching path again. The handler calls `process(batch:)` once per item, \
      which is quadratic for large batches; batching the writes fixes it. See \
      [the design note](https://example.com/design) for the background.

      - Moved the parsing out of the hot loop
      - Kept the public API unchanged
        - nested detail with *emphasis*
      - Added a regression test

      ```swift
      struct Model12: Codable, Hashable {
      \(Self.code(lines: 48))
      }
      ```

      \(Self.table(rows: 8))

      - [x] reproduce
      - [ ] ship the release

      > Note: this is seeded profiling data, not a real answer.
      """

    private let width: CGFloat = 600

    @Test("A mounted message fits its premeasured height", arguments: samples.map(\.name))
    func heights(name: String) throws {
      let markdown = try #require(Self.samples.first { $0.name == name }?.markdown)
      let split = MessageTextSplit(MarkdownParser.parse(markdown), ramp: MessageTextFixture.ramp)
      var height: CGFloat = 0
      var expectedRuns = 0
      for piece in split.pieces {
        height += piece.gapAbove
        switch piece.content {
        case .text(let blocks):
          var builder = MessageTextBuilder(palette: MessageTextPalette(MessageTextFixture.style))
          let content = MessageTextContentView(document: builder.document(blocks))
          height += content.fittingSize(for: width, fillsWidth: true).height.rounded(.up)
          expectedRuns += 1
        case .block(let block):
          let view = MarkdownBlockView(block: block).makeView(in: NativeViewContext())
          height += view.contentSizeThatFits(width: width).height
        }
      }
      let message = MessageMarkdown(text: markdown).makeView(in: NativeViewContext())
      let measured = message.contentSizeThatFits(width: width).height
      #expect(height > 0)
      #expect(abs(measured - height) < 1, "\(name): message \(measured), text \(height)")
      let screen = OffscreenWindow(message, width: width, height: measured)
      defer { screen.close() }
      let runs = screen.allViews.compactMap { $0 as? MessageTextContentView }
      #expect(runs.count == expectedRuns)
      for run in runs {
        #expect(run.measurement(for: run.bounds.width).height <= run.bounds.height + 0.5)
      }
    }

    @Test("Body, heading, list and code lines land on their premeasured baselines")
    func baselines() throws {
      let markdown = """
        Hello there

        # H1 line

        ## H2 line

        ### H3 line

        - item

        ```swift
        let code = 1
        ```

        After `code` text
        """
      let detached = MessageTextContentView(document: MessageTextFixture.document(markdown))
      let size = detached.fittingSize(for: width, fillsWidth: true)
      detached.frame = CGRect(origin: .zero, size: size)
      detached.layoutSubtreeIfNeeded()
      let expected = try MessageBaselines.capture([detached], relativeTo: detached)
      let message = MessageMarkdown(text: markdown).makeView(in: NativeViewContext())
      let screen = OffscreenWindow(message, width: width, height: size.height)
      defer { screen.close() }
      let runs = screen.allViews.compactMap { $0 as? MessageTextContentView }
      let mounted = try MessageBaselines.capture(runs, relativeTo: message)
      #expect(expected.count == 7)
      #expect(mounted.count == expected.count)
      for (actual, baseline) in zip(mounted, expected) {
        #expect(abs(actual - baseline) < 0.01, "\(actual) vs \(baseline)")
      }
    }

    @Test("Renders the message and standalone Markdown samples into OMNIGENT_UI_RENDER_DIR")
    func renders() throws {
      guard RenderSupport.outputDirectory != nil else { return }
      for sample in Self.samples {
        for standalone in [true, false] {
          for scheme in [InterfaceScheme.light, .dark] {
            let rendered = try RenderSupport.render(
              width: 700, scheme: scheme, layout: .regular,
              content: { context in
                let view =
                  standalone
                  ? MarkdownView(sample.markdown).makeView(in: context)
                  : MessageMarkdown(text: sample.markdown).makeView(in: context)
                return NativeStack(insets: .init(20), views: [view])
              })
            let look = scheme == .dark ? "dark" : "light"
            let kind = standalone ? "markdown" : "message"
            try RenderSupport.write(rendered, name: "\(sample.name)-\(kind)-\(look)")
          }
        }
      }
    }
  }

  @MainActor
  enum MessageBaselines {
    /// Mounted TextKit runs relative to the top of the block, excluding the code header control.
    static func capture(_ runs: [MessageTextContentView], relativeTo root: NSView) throws
      -> [CGFloat]
    {
      var baselines: [CGFloat] = []
      for content in runs {
        let text = content.textView
        let top = text.convert(CGPoint.zero, to: root).y
        let layout = try #require(text.textLayoutManager)
        _ = layout.enumerateTextLayoutFragments(
          from: layout.documentRange.location, options: [.ensuresLayout]
        ) { fragment in
          guard let paragraph = fragment.textElement as? NSTextParagraph,
            paragraph.attributedString.length > 0
          else { return true }
          let string = paragraph.attributedString
          // Nothing reads the effective range back.
          let mark =
            unsafe string.attribute(.messageBlock, at: 0, effectiveRange: nil) as? MessageBlockMark
          if case .codeHeader? = mark?.role { return true }
          baselines += fragment.textLineFragments.map { line in
            top + fragment.layoutFragmentFrame.minY + line.typographicBounds.minY
              + line.glyphOrigin.y
          }
          return true
        }
      }
      return baselines
    }
  }

#endif
