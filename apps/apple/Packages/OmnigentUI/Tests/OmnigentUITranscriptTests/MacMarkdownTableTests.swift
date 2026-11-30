#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Selectable transcript tables", .serialized)
  @MainActor
  struct MacMarkdownTableTests {
    @Test("A four-column timetable fits a narrow chat without hiding its last column")
    func narrowTable() throws {
      let table = MarkdownTable(
        header: ["Route", "Departure", "Arrival", "Changes"].map { AttributedString($0) },
        rows: [["Coastal", "08:15", "10:40", "One"].map { AttributedString($0) }],
        alignments: [.leading, .leading, .leading, .leading])
      let window = OffscreenWindow(MacMarkdownTable(table: table), width: 296, height: 120)
      defer { window.close() }
      let scroll = try #require(window.allViews.compactMap { $0 as? MacMarkdownTable.Scroll }.first)
      let last = try #require(
        scroll.cells.subviews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == "Changes"
        })
      #expect(last.frame.maxX == scroll.cells.frame.width)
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
        MarkdownTableBlock(table: table, usesMacTextFields: true), width: 270, height: 530)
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
        MacMarkdownTable(table: table), width: 320, height: 200, appearance: .aqua)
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

    @Test("Interactive links, workspace citations and inline math retain their Markdown controls")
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
        #expect(!MacMarkdownTable.supports(table))
      }
    }
  }
#endif
