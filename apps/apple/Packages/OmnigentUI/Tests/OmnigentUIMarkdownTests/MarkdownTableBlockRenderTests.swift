#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Markdown table block")
  struct MarkdownTableBlockRenderTests {
    static let reply = """
      Summary:

      | Column | Value |
      | --- | --- |
      | Rows | 2 |
      | Mock | yes |

      Done.
      """

    @Test(
      "a table paints a full-width card, inset grid and shaded header",
      arguments: [InterfaceScheme.light, .dark])
    func cardAndGrid(scheme: InterfaceScheme) throws {
      let rendered = try RenderSupport.render(
        width: 720, scheme: scheme, layout: .regular
      ) { context in
        NativeStack(insets: .init(16), views: [MarkdownView(Self.reply).makeView(in: context)])
      }
      try RenderSupport.write(
        rendered, name: "markdown-table-\(scheme == .dark ? "dark" : "light")")
      let image = rendered.image
      let background = try #require(image.colorAt(x: 1, y: 1))
      // Sample beside all glyphs, once inside the panel padding and once inside the grid.
      let edge = image.pixelsWide / 36
      let column = image.pixelsWide * 7 / 10
      var panelRows = 0
      var insetRows = 0
      var tones: [NSColor] = []
      for row in 0..<image.pixelsHigh {
        let margin = try #require(image.colorAt(x: edge, y: row))
        let interior = try #require(image.colorAt(x: column, y: row))
        if Self.distance(margin, background) > 0.005 { panelRows += 1 }
        if Self.distance(margin, interior) > 0.009 { insetRows += 1 }
        if !tones.contains(where: { Self.distance($0, interior) < 0.009 }) {
          tones.append(interior)
        }
      }
      #expect(panelRows > 40)
      #expect(insetRows > 15)
      #expect(tones.count >= 4)
    }

    @Test("The expanded table keeps its actions available above the two-axis scroll area")
    func expandedScroll() throws {
      let wide = AttributedString(String(repeating: "Column ", count: 12))
      let table = MarkdownTable(
        header: [wide, wide, wide],
        rows: (0..<30).map { [AttributedString("Entry \($0)"), "Middle", "Last"] },
        alignments: [.leading, .center, .trailing])
      let window = OffscreenWindow(
        MarkdownTableBlock(table: table).makeView(in: .init()), width: 420, height: 260)
      defer { window.close() }
      let expand = try #require(
        window.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "markdown.table.expand"
        })
      try window.click(expand)
      try #require(window.activeWindow is MacExpandedMarkdownTable)
      let scroll = try #require(
        window.allViews.compactMap { $0 as? NSScrollView }.first {
          guard let document = $0.documentView else { return false }
          return document.frame.width > $0.contentView.bounds.width + 100
            && document.frame.height > $0.contentView.bounds.height + 100
        })
      let copy = try #require(
        window.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "markdown.table.copy"
        })
      let toolbarFrame = copy.convert(copy.bounds, to: nil)
      scroll.contentView.scroll(to: CGPoint(x: 110, y: 260))
      scroll.reflectScrolledClipView(scroll.contentView)
      window.settle()
      #expect(scroll.contentView.bounds.minX > 70 && scroll.contentView.bounds.minY > 100)
      #expect(copy.convert(copy.bounds, to: nil) == toolbarFrame)
      let done = try #require(
        window.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "markdown.table.done"
        })
      try window.click(done)
      #expect(window.window === window.activeWindow)
    }

    @Test(
      "The transcript reserves every wrapped line in a cited table after scrolling and resizing")
    func wrappedRows() throws {
      let rows = (1...5).map { index in
        "| \(index) | [Review `/recheck` and repeat the sample build](https://example.com/report) | "
          + "Impact \(index). A successful return can still hide a failed check. "
          + "**Verify the result**, then publish the corrected status and repeat the checks with sample data. |"
      }
      let source =
        (["| Priority | Report | Recommended next step |", "| --- | --- | --- |"] + rows)
        .joined(separator: "\n")
      guard case .table(var table)? = MarkdownParser.parse(source).first else {
        Issue.record("Expected a Markdown table")
        return
      }
      #expect(MacMarkdownTable.supports(table))
      // A separate file citation requires the row to resolve workspace links.
      guard case .paragraph(let citation)? = MarkdownParser.parse("`Sources/Report.swift`").first
      else {
        Issue.record("Expected a file citation")
        return
      }
      table.rows[0][1] += " " + citation
      #expect(!MacMarkdownTable.supports(table))
      let root = TranscriptTableBlockRoot(
        block: .table(table), width: 735, environment: TranscriptTableEnvironment(),
        gridMeasurement: MacMarkdownTable.Measurement())
      let screen = OffscreenWindow(root.makeView(reusing: nil), width: 735, height: 750)
      defer { screen.close() }
      for width: CGFloat in [735, 510, 890] {
        screen.window.setContentSize(CGSize(width: width, height: 750))
        screen.settle()
        if width == 510 {
          let scroll = try #require(
            screen.allViews.compactMap { $0 as? NSScrollView }.first {
              ($0.documentView?.frame.width ?? 0) > $0.contentView.bounds.width + 10
            })
          scroll.contentView.scroll(to: CGPoint(x: 70, y: 0))
          scroll.reflectScrolledClipView(scroll.contentView)
          #expect(scroll.contentView.bounds.minX > 0)
        }
        let frames = try screen.withAccessibilityTree {
          Self.lastColumnFrames(in: screen.host)
        }
        #expect(frames.count == rows.count + 1)
        for frame in frames.dropFirst() { #expect(frame.height > 30) }
        for (above, below) in zip(frames, frames.dropFirst()) {
          #expect(above.minY > below.maxY, "Adjacent cells must leave room for their divider")
        }
      }
    }

    private static func lastColumnFrames(in root: NSView) -> [CGRect] {
      var frames: [CGRect] = []
      var visited = Set<ObjectIdentifier>()
      var pending: [any NSAccessibilityProtocol] = [root]
      while let element = pending.popLast() {
        guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
        if element.accessibilityRole() == .staticText,
          let text = element.accessibilityValue() as? String,
          text == "Recommended next step" || text.hasPrefix("Impact ")
        {
          frames.append(element.accessibilityFrame())
        }
        pending += (element.accessibilityChildren() ?? []).compactMap {
          $0 as? any NSAccessibilityProtocol
        }
      }
      return frames.sorted { $0.midY > $1.midY }
    }

    private static func distance(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
      guard let lhs = lhs.usingColorSpace(.deviceRGB), let rhs = rhs.usingColorSpace(.deviceRGB)
      else { return 1 }
      return max(
        abs(lhs.redComponent - rhs.redComponent), abs(lhs.greenComponent - rhs.greenComponent),
        abs(lhs.blueComponent - rhs.blueComponent))
    }
  }
#endif
