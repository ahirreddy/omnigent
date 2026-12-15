#if os(macOS)
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Markdown gutter layout", .serialized)
  @MainActor
  struct MarkdownGutterLayoutTests {
    private func host(_ view: NSView) -> OffscreenWindow<NSView> {
      transcriptScreen(view, width: 400, height: 300)
    }

    private func marker(_ text: String, size: CGFloat) -> NSTextField {
      contentLabel(text, font: .systemFont(ofSize: size), lines: 1)
    }

    private func renderTime(_ source: String) -> Duration {
      ContinuousClock().measure {
        let screen = transcriptScreen {
          NativeScrollPane(content: MarkdownView(source).makeView(in: $0))
        }
        screen.close()
      }
    }

    /// Steps up in depth, so exponential layout fails here instead of hanging the run. The limit
    /// grows with a shallow render's time, so a busy machine slows both sides of the comparison.
    private func expectCheapRender(_ source: (Int) -> String) {
      let shallow = min(renderTime(source(1)), renderTime(source(1)))
      let limit = max(.seconds(5), shallow * 30)
      for depth in [4, 8, 10, 12, 14, 16, 18, 20, 40] {
        let spent = renderTime(source(depth))
        guard spent < limit else {
          Issue.record("Depth \(depth) took \(spent); the limit was \(limit)")
          return
        }
      }
    }

    @Test("A deeply nested answer draws quickly instead of freezing the app")
    func deepNestingIsCheap() {
      expectCheapRender { depth in
        (0..<depth).map { String(repeating: "  ", count: $0) + "- item" }.joined(separator: "\n")
      }
      expectCheapRender { depth in
        (0..<depth).map { String(repeating: "   ", count: $0) + "1. item" }.joined(separator: "\n")
      }
      expectCheapRender { String(repeating: "> ", count: $0) + "bottom" }
      expectCheapRender { depth in
        (0..<depth).map { index in
          String(repeating: "> ", count: index) + (index.isMultiple(of: 2) ? "- item" : "text")
        }.joined(separator: "\n")
      }
    }

    @Test("Nesting past the limit keeps its words, as text")
    func nestingLimit() throws {
      let source = String(repeating: "> ", count: MarkdownParser.maxNesting + 4) + "bottom"
      var blocks = MarkdownParser.parse(source)
      var depth = 0
      while case .quote(let inner)? = blocks.first {
        blocks = inner
        depth += 1
      }
      #expect(depth == MarkdownParser.maxNesting)
      guard case .paragraph(let text)? = blocks.first else {
        Issue.record("Expected the remainder as text")
        return
      }
      #expect(String(text.characters).contains("bottom"))
      let view = transcriptScreen { MarkdownView(source).makeView(in: $0) }
      defer { view.close() }
      #expect(try view.shows("bottom"))
    }

    @Test("A quote's rule runs the content's height, and the content takes the remaining width")
    func rule() {
      let layout = MarkdownGutterLayout(
        gutter: .fullHeightRule, spacing: 10, marker: NSView(),
        content: SizedContent(NSView(), height: 80))
      let screen = host(layout)
      defer { screen.close() }
      let rule = layout.marker.frame
      let content = layout.body.frame
      #expect(rule.width == 3)
      #expect(rule.height == 80)
      #expect(content.minX == 13)
      #expect(content.width == 387)
    }

    @Test("A marker sits on the content's first baseline, whichever is taller")
    func baselines() {
      for (markerSize, contentSize) in [(CGFloat(30), CGFloat(10)), (10, 30)] {
        let label = marker("Body", size: contentSize)
        let layout = MarkdownGutterLayout(
          gutter: .baselineMarker, spacing: 8, marker: marker("1.", size: markerSize),
          content: label, baseline: label.firstBaselineOffsetFromTop)
        let screen = host(layout)
        defer { screen.close() }
        let marker = layout.marker.frame
        let content = label.frame
        #expect(
          abs(
            marker.minY + layout.marker.firstBaselineOffsetFromTop - content.minY
              - label.firstBaselineOffsetFromTop) < 1)
        if markerSize > contentSize {
          #expect(content.minY > marker.minY)
        } else {
          #expect(marker.minY > content.minY)
        }
        #expect(content.minX == marker.maxX + 8)
      }
    }

    @Test("A list opening with a list lines its marker up with the inner first line")
    func nestedBaseline() {
      let label = marker("Body", size: 30)
      let child = MarkdownGutterLayout(
        gutter: .baselineMarker, spacing: 8, marker: marker("a.", size: 30), content: label,
        baseline: label.firstBaselineOffsetFromTop)
      let layout = MarkdownGutterLayout(
        gutter: .baselineMarker, spacing: 8, marker: marker("1.", size: 10), content: child,
        baseline: label.firstBaselineOffsetFromTop)
      let screen = host(layout)
      defer { screen.close() }
      let outer = layout.marker.frame
      let inner = label.convert(label.bounds, to: layout)
      #expect(outer.minY > inner.minY)
    }

    @Test("A width too narrow for the gutter still gives the content a size")
    func narrow() {
      let layout = MarkdownGutterLayout(
        gutter: .baselineMarker, spacing: 8, marker: marker("1.", size: 20),
        content: marker("Body", size: 14))
      let screen = transcriptScreen(layout, width: 10, height: 300)
      defer { screen.close() }
      #expect(layout.body.frame.width == 0)
      #expect(layout.body.frame.height.isFinite)
    }

    @Test("An empty body occupies no vertical space")
    func emptyBody() {
      let layout = MarkdownGutterLayout(
        gutter: .fullHeightRule, spacing: 8, marker: NSView(), content: NativeSlot(frame: .zero))
      #expect(layout.contentSizeThatFits(width: 400).height == 0)
    }
  }
#endif
