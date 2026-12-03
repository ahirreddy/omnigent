#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Linked Mac table cells")
  @MainActor
  struct MacMarkdownTableLinkTests {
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
      let linked = LinkedTextScreen(
        MarkdownTableBlock(table: table, measurement: MacMarkdownTable.Measurement()), width: 280)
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
