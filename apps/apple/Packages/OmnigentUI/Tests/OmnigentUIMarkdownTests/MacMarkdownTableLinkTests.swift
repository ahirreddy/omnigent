#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Linked Mac table cells")
  @MainActor
  struct MacMarkdownTableLinkTests {
    @Test("A reused scrolling table opens the new link before other fields mount")
    func scrollingLink() throws {
      let first = try #require(URL(string: "https://example.com/first"))
      let second = try #require(URL(string: "https://example.com/second"))
      let cells = MacMarkdownTable.Cells()
      var opened: [URL] = []
      cells.openURL = { opened.append($0) }
      func show(_ url: URL) {
        var caption = AttributedString("Read guide")
        caption.link = url
        let table = MarkdownTable(header: ["Reference"], rows: [[caption]], alignments: [.leading])
        cells.show(table, style: MessageTextFixture.style, deferFields: true)
      }
      show(first)
      let field = try #require(cells.subviews.first as? NSTextField)
      func link() throws -> any NSAccessibilityProtocol {
        try #require(field.cell?.accessibilityChildren()?.first as? any NSAccessibilityProtocol)
      }
      let original = try link()
      #expect(cells.canRecycle)
      show(second)
      let window = OffscreenWindow(cells, width: cells.frame.width, height: cells.frame.height)
      defer { window.close() }
      #expect(!original.accessibilityPerformPress())
      let rect = window.host.convert(
        window.window.convertFromScreen(try link().accessibilityFrame()), from: nil)
      try window.click(CGPoint(x: rect.midX, y: rect.midY))
      #expect(opened == [second])
      #expect(cells.subviews.count == 1)
      cells.mountFields()
      #expect(!cells.canRecycle)
    }

    @Test("A number drawn during a scroll stays in place and can be selected on the first click")
    func scrollingNumber() throws {
      let table = MarkdownTable(
        header: ["Trailing numeric value"], rows: [["144"]], alignments: [.trailing])
      let cells = MacMarkdownTable.Cells()
      let style = MessageTextStyle(environment: NativeViewContext(), code: MessageCodeFont())
      cells.show(table, style: style, deferFields: true)
      let window = OffscreenWindow(
        cells, width: cells.frame.width, height: cells.frame.height, appearance: .aqua)
      defer { window.close() }
      #expect(cells.subviews.isEmpty)
      window.host.wantsLayer = true
      window.host.layer?.backgroundColor = NSColor.white.cgColor
      let scrolling = try Snapshot(window)
      let point = CGPoint(
        x: cells.bounds.maxX - MessageTextMetrics.large - 12,
        y: cells.bounds.maxY - cells.headerHeight / 2)
      try window.click(point)
      let number = try #require(cells.subviews.compactMap { $0 as? NSTextField }.last)
      #expect(number.currentEditor()?.string == "144")
      window.window.makeFirstResponder(nil)
      let frame = number.frame
      func leadingInk(_ image: Snapshot) throws -> CGFloat {
        let runs = image.inkRuns(
          from: frame.minX, to: frame.maxX, bands: [frame.minY...frame.maxY])
        return try #require(runs.first?.lowerBound)
      }
      let start = try leadingInk(scrolling)
      #expect(start > frame.midX)
      #expect(try abs(leadingInk(Snapshot(window)) - start) < 2)
    }

    @Test("Edited cells keep the geometry and link destinations of a fresh table")
    func editedLayout() throws {
      let cells = MacMarkdownTable.Cells()
      var table = MarkdownTable(
        header: ["File", "Status"], rows: [["First", "Starting"]],
        alignments: [.leading, .trailing])
      var environment = NativeViewContext()
      let code = MessageCodeFont()
      cells.show(table, style: MessageTextStyle(environment: environment, code: code))
      let first = try #require(cells.subviews.first as? NSTextField)
      for (index, path) in ["initial", "updated", "wrapped", "short"].enumerated() {
        var label = AttributedString(
          index == 2 ? String(repeating: "long status ", count: 24) : "details")
        label.link = URL(string: "https://example.org/" + path)
        #expect(label.link != nil)
        table.rows[0][1] = label
        if index == 2 {
          table.alignments[1] = .center
          table.rows.append(["Second", "Pending"])
        }
        if index == 3 {
          environment.colorScheme = .dark
          table.rows.removeLast()
        }
        let style = MessageTextStyle(environment: environment, code: code)
        let fresh = MacMarkdownTable.Cells()
        for grid in [cells, fresh] { grid.show(table, style: style) }
        for width: CGFloat in [280, 640, 310] {
          for grid in [cells, fresh] { grid.fit(minimumWidth: width) }
          #expect(cells.frame.size == fresh.frame.size && cells.headerHeight == fresh.headerHeight)
          let actual = cells.subviews.compactMap { $0 as? NSTextField }
          let expected = fresh.subviews.compactMap { $0 as? NSTextField }
          #expect(actual.count == expected.count && actual.first === first)
          for (left, right) in zip(actual, expected) {
            #expect(left.frame == right.frame && left.alignment == right.alignment)
            #expect(left.attributedStringValue == right.attributedStringValue)
          }
        }
      }
    }

    @Test("Linked cells keep distinct destinations, selection and the reading position")
    func linkedSelection() throws {
      let first = try #require(URL(string: "https://example.com/guide"))
      let second = try #require(URL(string: "http://example.org/notes"))
      var guide = AttributedString("guide")
      guide.link = first
      var notes = AttributedString("notes")
      notes.link = second
      let text = AttributedString("Read a ") + guide + AttributedString(" or the ") + notes + "."
      let table = MarkdownTable(
        header: ["Context", "Reference"],
        rows: [[AttributedString(String(repeating: "context ", count: 16)), text]],
        alignments: [.leading, .leading])
      let block = MarkdownTableBlock(table: table, measurement: MacMarkdownTable.Measurement())
      let linked = LinkedTextScreen({ block.makeView(in: $0) }, width: 280)
      let screen = linked.screen
      defer { screen.close() }
      let grid = try #require(screen.allViews.compactMap { $0 as? MacMarkdownTable.Scroll }.first)
      let field = try #require(grid.cells.subviews.compactMap { $0 as? NSTextField }.last)
      field.scrollToVisible(field.bounds)
      screen.settle()
      let offset = grid.contentView.bounds.minX
      #expect(offset > 0)
      let links = try #require(
        field.cell?.accessibilityChildren()?.compactMap {
          $0 as? any NSAccessibilityProtocol
        })
      let guideLink = try #require(links.first { $0.accessibilityURL() == first })
      let notesLink = try #require(links.first { $0.accessibilityURL() == second })
      #expect(guideLink.accessibilityRole() == .link && guideLink.accessibilityLabel() == "guide")
      let rect = screen.host.convert(
        screen.window.convertFromScreen(guideLink.accessibilityFrame()), from: nil)
      #expect(!rect.isEmpty && screen.host.bounds.contains(rect))
      try screen.dragSelection(
        from: CGPoint(x: rect.minX - 12, y: rect.midY),
        to: CGPoint(x: rect.maxX + 12, y: rect.midY))
      let editor = try #require(field.currentEditor() as? NSTextView)
      let range = try #require(Range(editor.selectedRange(), in: editor.string))
      #expect(editor.string[range].contains("guide") && linked.opened.isEmpty)
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      try screen.click(CGPoint(x: rect.midX, y: rect.midY))
      #expect(notesLink.accessibilityPerformPress())
      #expect(linked.opened == [first.absoluteString, second.absoluteString])
      #expect(abs(offset - grid.contentView.bounds.minX) < 1)

      grid.cells.show(
        MarkdownTable(
          header: table.header, rows: [["Context", "No links"]], alignments: table.alignments),
        style: MessageTextFixture.style)
      #expect(!notesLink.accessibilityPerformPress())
      #expect(linked.opened.count == 2)
    }
  }
#endif
