#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Selectable transcript tables", .serialized)
  @MainActor
  struct MacMarkdownTableTests {
    @Test("Header and body rows follow the conversation's line height when text size changes")
    func rowLineHeight() throws {
      let cells = MacMarkdownTable.Cells()
      let table = MarkdownTable(
        header: ["Source"], rows: [["Docs"], ["Notes"]], alignments: [.leading])
      for bodySize: CGFloat in [14, 20] {
        var values = NativeViewContext()
        values.typeRamp = TypeRamp(body: bodySize)
        cells.show(table, style: MessageTextStyle(environment: values, code: MessageCodeFont()))
        let height = ceil(values.typeRamp.bodyLineHeight) + 2 * MarkdownTableView.rowPadding
        #expect(cells.headerHeight == height)
        #expect(cells.frame.height == 3 * height + 2)
        let field = try #require(cells.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(abs(field.frame.midY - height / 2) <= 0.5)
      }
    }

    @Test("Only a sizing grid hands its selectable fields to the next presentation")
    func measuredFields() throws {
      let measurement = MacMarkdownTable.Measurement()
      let sizing = MacMarkdownTable.Scroll(measurement: measurement)
      let table = MarkdownTable(
        header: [AttributedString("Count")], rows: [[AttributedString("42")]],
        alignments: [.trailing])
      sizing.cells.show(table, style: MessageTextFixture.style)
      let field = try #require(sizing.cells.subviews.compactMap { $0 as? NSTextField }.last)
      MacMarkdownTable.releaseControl(sizing, coordinator: ())

      let screen = OffscreenWindow(
        MarkdownTableBlock(table: table, measurement: measurement).makeView(
          in: NativeViewContext()), width: 310, height: 190)
      defer { screen.close() }
      let mounted = try #require(
        screen.allViews.compactMap { $0 as? MacMarkdownTable.Scroll }.first)
      #expect(mounted.cells === sizing.cells)
      #expect(field.isSelectable && field.alignment == .right && !field.visibleRect.isEmpty)
      try screen.click(field)
      #expect(field.currentEditor() != nil)

      mounted.removeFromSuperview()
      MacMarkdownTable.releaseControl(mounted, coordinator: ())
      let next = MacMarkdownTable.Scroll(measurement: measurement)
      #expect(next.cells !== mounted.cells)
    }

    @Test(
      "Natural column widths match the fitted selectable fields for styled, wrapping and Unicode text"
    )
    func columnWidths() throws {
      var code = AttributedString("inline code")
      code.inlinePresentationIntent = .code
      let table = MarkdownTable(
        header: ["Empty", "Code", "Repository or workspace responsible for this update"].map {
          AttributedString($0)
        },
        rows: [[AttributedString(""), code, AttributedString("東京 👩🏽‍💻\nsecond line")]],
        alignments: [.leading, .center, .trailing])
      let window = OffscreenWindow(
        MacMarkdownTable(table: table).makeView(in: NativeViewContext()), width: 760, height: 160)
      defer { window.close() }
      let scroll = try #require(window.allViews.compactMap { $0 as? MacMarkdownTable.Scroll }.first)
      let fields = scroll.cells.subviews.compactMap { $0 as? NSTextField }
      #expect(fields.count == 6)
      let font = try #require(MessageTextFixture.font(at: 0, in: fields[4].attributedStringValue))
      #expect(font.pointSize == TypeRamp.defaultBody * 0.875)
      #expect(scroll.cells.frame.width >= scroll.contentView.bounds.width)
      #expect(fields[0].frame.minX == MessageTextMetrics.large)
      #expect(abs(fields[2].frame.maxX + MessageTextMetrics.large - scroll.cells.frame.width) < 1)
      #expect(fields[4].fittingSize.width > fields[0].fittingSize.width + 8)
      #expect(abs(fields[0].frame.width - fields[1].frame.width) < 1)
      #expect(fields[2].frame.width > fields[0].frame.width)
      for column in 0..<3 {
        let cells = [fields[column], fields[column + 3]]
        let fitted = cells.map { $0.fittingSize.width.rounded(.up) }.max() ?? 0
        let width = min(MessageTableColumns.maximum, max(MessageTableColumns.minimum, fitted))
        #expect(cells[0].frame.width >= width - 1)
        #expect(cells[0].frame.width == cells[1].frame.width)
      }
    }

    @Test("A narrow timetable keeps the header unwrapped and its last column reachable")
    func narrowTable() throws {
      let table = MarkdownTable(
        header: ["Route", "Departure", "Arrival", "Changes"].map { AttributedString($0) },
        rows: [["Coastal", "08:15", "10:40", "One"].map { AttributedString($0) }],
        alignments: [.leading, .leading, .leading, .leading])
      let window = OffscreenWindow(
        MacMarkdownTable(table: table).makeView(in: NativeViewContext()), width: 296, height: 120)
      defer { window.close() }
      let scroll = try #require(window.allViews.compactMap { $0 as? MacMarkdownTable.Scroll }.first)
      let last = try #require(
        scroll.cells.subviews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == "Changes"
        })
      #expect(last.usesSingleLineMode)
      #expect(abs(last.frame.maxX + MessageTextMetrics.large - scroll.cells.frame.width) < 1)
      var edge = scroll.contentView.bounds
      edge.origin.x = scroll.cells.frame.width
      scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(edge).origin)
      scroll.reflectScrolledClipView(scroll.contentView)
      window.settle()
      #expect(scroll.contentView.bounds.contains(last.frame))
    }

    @Test(
      "Wide Unicode cells keep their text, selection, and horizontal position after a click and resize"
    )
    func selectAfterScrolling() throws {
      let long = String(repeating: "東京 café 👩🏽‍💻 ", count: 9)
      var bold = AttributedString("Résumé")
      bold.inlinePresentationIntent = .stronglyEmphasized
      var code = AttributedString(" Ω")
      code.inlinePresentationIntent = .code
      let value = AttributedString("👩🏽‍💻 ") + bold + code
      let table = MarkdownTable(
        header: ["Notes", "Amount", "Result"].map { AttributedString($0) },
        rows: [[AttributedString(long), AttributedString("10"), value]],
        alignments: [.leading, .trailing, .center])
      let window = OffscreenWindow(
        MarkdownTableBlock(table: table, measurement: MacMarkdownTable.Measurement()).makeView(
          in: NativeViewContext()), width: 270,
        height: 530)
      defer { window.close() }
      let scroll = try #require(window.allViews.compactMap { $0 as? MacMarkdownTable.Scroll }.first)
      let cells = scroll.cells.subviews.compactMap { $0 as? NSTextField }
      let wrapped = try #require(cells.first { $0.stringValue == long })
      let target = try #require(cells.first { $0.stringValue == String(value.characters) })
      let amount = try #require(cells.first { $0.stringValue == "10" })
      #expect(target.isSelectable && !target.isEditable)
      #expect(target.alignment == .center && amount.alignment == .right)
      #expect(wrapped.frame.height > 2 * target.frame.height)
      let richText = target.attributedStringValue
      #expect(target.accessibilityValue() == target.stringValue)
      let documentSize = scroll.cells.frame.size
      var moved = scroll.contentView.bounds
      moved.origin.x = documentSize.width
      scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(moved).origin)
      scroll.reflectScrolledClipView(scroll.contentView)
      window.settle()
      let offset = scroll.contentView.bounds.minX
      #expect(offset > 100)
      #expect(!target.visibleRect.isEmpty)
      try window.click(target)
      let editor = try #require(target.currentEditor() as? NSTextView)
      try expectSelectedFonts(editor, matching: richText)
      editor.selectAll(nil)
      #expect(editor.string == String(value.characters))
      #expect(
        editor.selectedRange() == NSRange(location: 0, length: editor.string.utf16.count))
      #expect(abs(scroll.contentView.bounds.minX - offset) < 1)
      window.window.setContentSize(NSSize(width: 310, height: 530))
      window.settle()
      #expect(scroll.cells.frame.size == documentSize)
      #expect(scroll.size(fitting: 310).width == 310)
      #expect(scroll.size(fitting: documentSize.width + 20).height == documentSize.height)
      #expect(target.currentEditor() === editor)
      #expect(editor.string == String(value.characters))
      #expect(scroll.contentView.bounds.minX > 0)
    }

    private func expectSelectedFonts(_ editor: NSTextView, matching richText: NSAttributedString)
      throws
    {
      let boldRange = try #require(richText.string.range(of: "Résumé"))
      let boldAt = NSRange(boldRange, in: richText.string).location
      let boldFont = unsafe richText.attribute(.font, at: boldAt, effectiveRange: nil) as? NSFont
      let font = try #require(boldFont)
      #expect(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
      let storage = try #require(unsafe editor.textStorage)
      let codeAt = richText.length - 1
      for index in [boldAt, codeAt] {
        let displayedFont =
          unsafe richText.attribute(.font, at: index, effectiveRange: nil) as? NSFont
        let selectedFont =
          unsafe storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont
        #expect(displayedFont != nil && selectedFont == displayedFont)
      }
      #expect(!editor.isEditable)
    }

    @Test("A right-aligned number stays at the same pixel when its field editor opens")
    func focusedGlyphPosition() throws {
      let table = MarkdownTable(
        header: [AttributedString("Long numeric column heading")],
        rows: [[AttributedString("144")]],
        alignments: [.trailing])
      let window = OffscreenWindow(
        MacMarkdownTable(table: table).makeView(in: NativeViewContext()), width: 320, height: 200,
        appearance: .aqua)
      defer { window.close() }
      let field = try #require(
        window.allViews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "144" })
      let image = try #require(field.bitmapImageRepForCachingDisplay(in: field.bounds))
      field.cacheDisplay(in: field.bounds, to: image)
      let ink = try #require(
        (0..<image.pixelsWide).first { column in
          (0..<image.pixelsHigh).contains { row in
            guard let color = image.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) else {
              return false
            }
            return color.alphaComponent > 0.6
              && max(color.redComponent, color.greenComponent, color.blueComponent) < 0.5
          }
        })
      let atRest = field.bounds.width * CGFloat(ink) / CGFloat(image.pixelsWide)
      let origin = window.window.convertPoint(toScreen: field.convert(NSPoint.zero, to: nil))
      try window.click(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      let glyph = unsafe editor.firstRect(
        forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
      #expect(abs(glyph.minX - origin.x - atRest) < 4)
      #expect(atRest > field.bounds.width / 2)
    }

  }

  extension MacMarkdownTableTests {
    @Test("A reused grid keeps web links and changes renderer for citations, RTL and Dynamic Type")
    func blockReuse() throws {
      let environment = textCellEnvironment()
      let style = textCellStyle(environment)
      let cell = TranscriptTableTextCell(style: style)
      let plain = MarkdownBlock.table(
        MarkdownTable(header: ["Title"], rows: [["Text"]], alignments: [.leading]))
      let grid = try #require(
        cell.blockView(showing: plain, piece: 0, width: 20, reusing: nil)
          as? TranscriptTableGridView)
      #expect(cell.blockView(showing: plain, piece: 0, width: 20, reusing: grid) === grid)
      grid.grid.scrollerStyle = .overlay
      let overlayHeight = grid.idealHeight
      grid.grid.scrollerStyle = .legacy
      #expect(
        grid.idealHeight == overlayHeight
          + NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
      var link = AttributedString("docs")
      link.link = URL(string: "https://example.com/guide")
      let linked = MarkdownBlock.table(
        MarkdownTable(header: ["Title"], rows: [[link]], alignments: [.leading]))
      #expect(cell.blockView(showing: linked, piece: 0, width: 20, reusing: grid) === grid)
      var file = AttributedString("Guide.md")
      file[WorkspacePathAttribute.self] = "Guide.md"
      let cited = MarkdownBlock.table(
        MarkdownTable(header: ["Title"], rows: [[file]], alignments: [.leading]))
      let hosted = cell.blockView(showing: cited, piece: 0, width: 20, reusing: grid)
      #expect(hosted is TranscriptTableBlockView)
      #expect(unsafe grid.superview == nil)
      environment.values?.layoutDirection = .rightToLeft
      #expect(style.refresh())
      #expect(cell.blockView(showing: plain, piece: 0, width: 20, reusing: hosted) === hosted)
      environment.values?.layoutDirection = .leftToRight
      environment.values?.dynamicTypeSize = .init(scale: 28.0 / 17)
      style.refresh()
      #expect(cell.blockView(showing: plain, piece: 0, width: 20, reusing: hosted) === hosted)
    }

    @Test(
      "Web links use selectable cells while file citations and math keep their Markdown controls")
    func interactiveCells() {
      var link = AttributedString("docs")
      link.link = URL(string: "https://example.com/guide")
      var citation = AttributedString("Sources/App.swift")
      citation[WorkspacePathAttribute.self] = "Sources/App.swift"
      var math = AttributedString("x")
      math[MathSpanAttribute.self] = "x"
      for cell in [link, citation, math] {
        let table = MarkdownTable(
          header: [AttributedString("Value")], rows: [[cell]], alignments: [.leading])
        #expect(MacMarkdownTable.supports(table) == (cell == link))
      }
    }
  }

  extension TranscriptTableScrollingTests {
    enum PrefetchSource: CaseIterable {
      case scrolling, idle, revealAtRest
    }

    @Test(
      "The first display of a table measured ahead reuses its cell and shows selectable text",
      arguments: PrefetchSource.allCases)
    func retainedMarkdownGrid(source: PrefetchSource) async throws {
      let conversation = session(turns: 40)
      let text = "| Name | Value |\n| --- | --- |\n| [Cold grid](https://example.com/guide) | 120 |"
      conversation.state.rows.insert(
        TranscriptFixture.answer("grid", text, responseID: "grid-turn"), at: 20)
      let (driver, controller) = try await screen(conversation)
      defer { driver.screen.close() }
      let index = try #require(controller.model.index(of: "grid"))
      #expect(controller.realizedCell(at: index) == nil)
      let scroller = try #require(driver.scrollView)
      if source == .scrolling { driver.screen.liveScroll(scroller, began: true) }
      _ = source == .scrolling ? controller.measureAhead(index) : controller.measureAway(index)
      let cell = try #require(controller.keptCell(at: index) as? TranscriptTableTextCell)
      #expect(cell.shown?.id == "grid")
      #expect(cell.idealHeight == controller.model.height(at: index))
      let block = try #require(cell.runs.compactMap { $0.view as? TranscriptTableGridView }.first)
      let field = try #require(cellField("Cold grid", in: block))
      controller.pool.park(cell)
      if source == .idle { driver.screen.liveScroll(scroller, began: true) }
      if source == .revealAtRest {
        controller.show("grid", at: .top)
      } else {
        let origin = NSPoint(x: 0, y: controller.tableView.rect(ofRow: index).minY)
        scroller.contentView.scroll(to: origin)
        scroller.reflectScrolledClipView(scroller.contentView)
      }
      driver.screen.window.layoutIfNeeded()
      driver.screen.window.displayIfNeeded()
      let mounted = try #require(controller.realizedCell(at: index) as? TranscriptTableTextCell)
      #expect(mounted === cell)
      #expect(field.isDescendant(of: mounted) && field.isSelectable && !field.visibleRect.isEmpty)
      let size = block.grid.cells.frame.size
      if source != .revealAtRest {
        #expect(cellField("120", in: block) == nil)
        let controls = try #require(
          block.subviews.compactMap { $0 as? MessageTableControlsView }.first)
        #expect(controls.subviews.isEmpty == (controller.textStyle.rasterStyle?.tableChrome != nil))
        if source == .scrolling {
          let frame = MarkdownTableControl.copy.frame(in: controls.bounds, rightToLeft: false)
          let root = try #require(driver.screen.window.contentView)
          let point = controls.convert(CGPoint(x: frame.midX, y: frame.midY), to: root)
          _ = try driver.screen.openMenu(point)
        }
        driver.screen.liveScroll(scroller, began: false)
      }
      #expect(cellField("120", in: block)?.isSelectable == true)
      #expect(block.grid.cells.frame.size == size)
      try driver.screen.click(field)
      #expect(field.currentEditor() != nil)
      try await exerciseControls(in: block, on: driver.screen)
    }

    private func cellField(_ text: String, in block: TranscriptTableGridView) -> NSTextField? {
      block.grid.cells.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == text }
    }

    private func exerciseControls(
      in block: TranscriptTableGridView, on screen: OffscreenWindow<NSView>
    ) async throws {
      SystemSideEffects.reset()
      let root = try #require(screen.window.contentView)
      let buttons = screen.allViews.compactMap { $0 as? NSButton }.filter {
        $0.isDescendant(of: block) && $0.accessibilityIdentifier().hasPrefix("markdown.table.")
      }
      #expect(buttons.count == 3)
      let buttonFrames = buttons.map { $0.convert($0.bounds, to: block) }
      let gridFrame = block.grid.convert(block.grid.bounds, to: block)
      #expect(
        buttonFrames.allSatisfy { $0.maxY <= gridFrame.minY - MessageTextMetrics.small })
      #expect(abs((buttonFrames.map(\.maxX).max() ?? 0) - gridFrame.maxX) < 1)
      #expect(gridFrame.minX == MessageTextMetrics.small)
      #expect(block.gridContainer.layer?.borderWidth == 1 && block.layer?.borderWidth == 1)
      #expect(block.gridContainer.layer?.masksToBounds == true)
      func point(_ id: String) throws -> CGPoint {
        let button = try #require(
          buttons.first { $0.accessibilityIdentifier() == "markdown.table.\(id)" })
        if let menu = button as? NSPopUpButton {
          #expect(menu.item(at: 0)?.image != nil)
        } else {
          #expect(button.image != nil)
        }
        #expect(!button.visibleRect.isEmpty)
        let frame = button.convert(button.bounds, to: root)
        return CGPoint(x: frame.midX, y: frame.midY)
      }
      let copyMenu = try screen.openMenu(point("copy"))
      try screen.choose("Copy as TSV", in: copyMenu)
      #expect(
        SystemSideEffects.pasteboard.string(forType: .string) == "Name\tValue\nCold grid\t120\n")
      let download = try screen.openMenu(point("download"))
      let csv = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: csv) }
      SystemSideEffects.answer(panel: .OK, panelURL: csv)
      try screen.choose("Download CSV", in: download)
      #expect(await screen.waitUntil { FileManager.default.fileExists(atPath: csv.path) })
      #expect(try String(contentsOf: csv, encoding: .utf8) == "Name,Value\nCold grid,120\n")
      try screen.click(point("expand"))
      #expect(screen.activeWindow is MacExpandedMarkdownTable)
      try screen.press(keyCode: 53, characters: "\u{1b}")
      #expect(screen.activeWindow === screen.window)
    }
  }
#endif
