#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// A TextKit message's table, as ``MarkdownTableBlock``'s: its cells, the scroll a wide one
  /// takes, and its Copy, Download and Expand.
  @MainActor
  @Suite("A TextKit message's tables", .serialized)
  struct MessageTextTableTests {
    @Test("A mounted table and its measured document align all cells, including inline code")
    func tableCells() throws {
      let markdown = MessageTextParityTests.table(rows: 2)
      let run = MessageTextBlocksView(
        source: nil, blocks: MarkdownParser.parse(markdown), linked: [], code: MessageCodeFont(),
        fillsWidth: true)
      let screen = OffscreenWindow(run.makeView(in: .init()), width: 700, height: 400)
      defer { screen.close() }
      let mounted = try #require(MessageTextFixture.contentViews(in: screen).first)
      let detached = MessageTextContentView(document: MessageTextFixture.document(markdown))
      _ = detached.fittingSize(for: 700, fillsWidth: true)
      let actual = try starts(in: mounted)
      let expected = try starts(in: detached)
      try #require(expected.count == 15 && actual.count == expected.count)
      for (cell, baseline) in zip(actual, expected) {
        #expect(abs(cell - baseline) < 1, "\(actual) vs \(expected)")
      }
    }

    @Test("The native table keeps each column aligned with its heading and styles inline code")
    func gridCells() throws {
      let markdown = MessageTextParityTests.table(rows: 2)
      let screen = OffscreenWindow(
        MarkdownView(markdown).makeView(in: .init()), width: 700, height: 400)
      defer { screen.close() }
      let fields = screen.allViews.compactMap { $0 as? MacMarkdownTable.Field }.sorted {
        ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX)
      }
      try #require(fields.count == 15)
      #expect(
        fields.prefix(5).map(\.stringValue) == ["Step", "Owner", "Status", "Latency (ms)", "Notes"])
      #expect(fields.prefix(5).map(\.alignment) == [.left, .center, .left, .right, .left])
      for index in 5..<fields.count {
        let field = fields[index]
        let heading = fields[index % 5]
        #expect(field.frame.minX == heading.frame.minX)
        #expect(field.frame.width == heading.frame.width)
        #expect(field.alignment == heading.alignment)
      }
      let code = fields[9].attributedStringValue
      #expect(code.string.hasPrefix("item_0"))
      let font = try #require(MessageTextFixture.value(.font, at: 0, in: code, as: NSFont.self))
      #expect(font.fontDescriptor.symbolicTraits.contains(.monoSpace))
    }

    @Test("Appending rows preserves the grid, its toolbar and the reading position")
    func appendRows() throws {
      let view = MarkdownView(MessageTextParityTests.table(rows: 2), isStreaming: true).makeView(
        in: .init())
      let screen = OffscreenWindow(view, width: 320, height: 400)
      defer { screen.close() }
      let scroll = try #require(screen.allViews.compactMap { $0 as? MacMarkdownTable.Scroll }.first)
      let toolbar = try #require(
        screen.allViews.compactMap { $0 as? MessageTableControlsView }.first)
      let label = try #require(
        scroll.cells.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "team-0" }
      )
      scroll.contentView.scroll(to: CGPoint(x: 42, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      let offset = scroll.contentView.bounds.minX
      try #require(offset > 0)
      MarkdownView(MessageTextParityTests.table(rows: 3)).update(view, in: .init())
      screen.settle()
      #expect(screen.allViews.contains(scroll))
      #expect(screen.allViews.contains(label))
      #expect(screen.allViews.contains(toolbar))
      #expect(toolbar.table?.rows.count == 3)
      #expect(scroll.contentView.bounds.minX == offset)
      #expect(try screen.shows("team-2"))
    }

    private func starts(in content: MessageTextContentView) throws -> [CGFloat] {
      let layout = try #require(content.textView.textLayoutManager)
      var starts: [CGFloat] = []
      _ = layout.enumerateTextLayoutFragments(
        from: layout.documentRange.location, options: [.ensuresLayout]
      ) { fragment in
        guard let paragraph = fragment.textElement as? NSTextParagraph,
          let mark = MessageTextFixture.value(
            .messageBlock, at: 0, in: paragraph.attributedString, as: MessageBlockMark.self),
          case .tableRow = mark.role,
          let line = fragment.textLineFragments.first
        else { return true }
        let string = paragraph.attributedString.string
        // Each cell starts the line or follows a tab.
        var index = string.startIndex
        var offsets = [0]
        while let tab = string[index...].firstIndex(of: "\t") {
          offsets.append(string.utf16.distance(from: string.startIndex, to: tab) + 1)
          index = string.index(after: tab)
        }
        if string.hasPrefix("\t") { offsets.removeFirst() }
        starts += offsets.map {
          fragment.layoutFragmentFrame.minX + line.typographicBounds.minX
            + line.locationForCharacter(at: $0).x
        }
        return true
      }
      return starts
    }

    @Test("A table wider than its column scrolls sideways; Download saves it; Expand shows it")
    func tableControls() async throws {
      SystemSideEffects.reset()
      let markdown = MessageTextParityTests.table(rows: 3)
      let screen = transcriptScreen(
        { context in MessageMarkdown(text: markdown).makeView(in: context) },
        width: 320, height: 600)
      defer { screen.close() }
      let scroll = try #require(screen.allViews.compactMap { $0 as? InnerScrollView }.first)
      let grid = try #require(scroll.documentView)
      #expect(grid.frame.width > scroll.contentView.bounds.width)
      scroll.contentView.scroll(to: CGPoint(x: 48, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      let offset = scroll.contentView.bounds.origin.x
      #expect(offset > 0)
      let cell = scroll.contentView.convert(CGPoint(x: offset + 16, y: 15), to: nil)
      try screen.click(cell)
      #expect(scroll.documentView === grid && scroll.contentView.bounds.origin.x == offset)
      let toolbar = try #require(
        screen.allViews.compactMap { $0 as? MessageTableControlsView }.first)
      let buttons = toolbar.subviews.compactMap { $0 as? NSButton }
      #expect(
        buttons.map { $0.accessibilityIdentifier() }
          == MarkdownTableControl.allCases.map(\.identifier))
      let root = try #require(screen.window.contentView)
      let downloadButton = try #require(
        buttons.first { $0.accessibilityIdentifier() == MarkdownTableControl.download.identifier })
      let expand = try #require(
        buttons.first { $0.accessibilityIdentifier() == MarkdownTableControl.expand.identifier })
      let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("message-text-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let csv = folder.appendingPathComponent("table.csv")
      SystemSideEffects.answer(panel: .OK, panelURL: csv)
      let frame = downloadButton.convert(downloadButton.bounds, to: root)
      let download = CGPoint(x: frame.midX, y: frame.midY)
      try screen.choose("Download CSV", in: try screen.openMenu(download))
      #expect(await screen.waitUntil { FileManager.default.fileExists(atPath: csv.path) })
      #expect(try String(contentsOf: csv, encoding: .utf8).hasPrefix("Step,Owner,Status"))
      await screen.settleTasks()
      try screen.click(expand)
      try #require(await screen.waitUntil { screen.activeWindow is MacExpandedMarkdownTable })
      #expect(try screen.shows("team-2"))
      let done = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "markdown.table.done"
        })
      try screen.click(done)
      #expect(await screen.waitUntil { screen.window.attachedSheet == nil })
    }
  }
#endif
