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
    @Test(
      "Wide Unicode cells keep their text, selection, and horizontal position after a click and resize"
    )
    func selectAfterScrolling() throws {
      let long = String(repeating: "東京 café 👩🏽‍💻 ", count: 9)
      var bold = AttributedString("Résumé")
      bold.inlinePresentationIntent = .stronglyEmphasized
      let value = AttributedString("👩🏽‍💻 ") + bold + AttributedString(" Ω")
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
      let boldRange = try #require(target.stringValue.range(of: "Résumé"))
      let boldAt = NSRange(boldRange, in: target.stringValue).location
      let boldFont = unsafe richText.attribute(.font, at: boldAt, effectiveRange: nil) as? NSFont
      let font = try #require(boldFont)
      #expect(NSFontManager.shared.traits(of: font).contains(.boldFontMask))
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
