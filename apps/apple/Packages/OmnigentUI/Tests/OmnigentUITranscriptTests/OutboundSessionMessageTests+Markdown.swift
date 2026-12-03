#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OutboundSessionMessageTests {
    @MainActor
    @Test(
      "Expanded inter-session Markdown keeps its text selection, links and table across resizes")
    func expandedNativeMarkdown() async throws {
      let source = """
        Review [the notes](https://example.com/notes).

        | Task | Result |
        | ---- | -----: |
        | [Build](https://example.org/build) | 124 |
        """
      let input = try JSONEncoder().encode(["session_id": "target", "message": source])
      let send = entry(
        arguments: try #require(String(data: input, encoding: .utf8)), receipt: #"{"queued":false}"#
      )
      let log = HostLog()
      var actions = ConversationActions()
      actions.openURL = { log.add($0.absoluteString) }
      let screen = try await textTableScreen(
        [TranscriptFixture.user("Send this"), try #require(send.call), try #require(send.result)],
        actions: actions)
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: "tool:send"))
      let cell = try #require(controller.realizedCell(at: index) as? TranscriptSentMessageCell)
      let closed = cell.idealHeight
      cell.header.toggle.performClick(nil)
      let body = try #require(cell.subviews.compactMap { $0 as? MacSentMessageBody }.first)
      let text = try #require(body.subviews.compactMap { $0 as? MessageTextContentView }.first)
      let grid = try #require(body.subviews.compactMap { $0 as? TranscriptTableGridView }.first)
      #expect(cell.idealHeight > closed && grid.frame.minY >= text.frame.maxY)
      let table = try #require(grid.markdownTable)
      #expect(table.header.map { String($0.characters) } == ["Task", "Result"])
      #expect(table.rows.first?.map { String($0.characters) } == ["Build", "124"])
      try openBuildLink(in: grid, on: screen)
      let url = try #require(URL(string: "https://example.com/notes"))
      let range = try #require(text.document.text.string.range(of: "the notes"))
      let textRange = NSRange(range, in: text.document.text.string)
      #expect(text.document.links.contains { $0.range == textRange && $0.url == url })
      screen.settle()
      let rect = try #require(text.linkRects.first { $0.url == url }?.rect)
      try screen.click(text.textView.convert(CGPoint(x: rect.midX, y: rect.midY), to: screen.host))
      screen.settle()
      #expect(log.entries == ["https://example.org/build", url.absoluteString])
      text.textView.setSelectedRange(textRange)
      cell.show(nativeRow(send), version: 1, width: 240)
      #expect(body.subviews.contains { $0 === grid } && body.subviews.contains { $0 === text })
      #expect(text.textView.selectedRange() == textRange)
      #expect(grid.frame.maxX <= body.bounds.width)
      cell.header.toggle.performClick(nil)
      #expect(!cell.memberExpanded && cell.subviews.count == 2)
    }

    @MainActor
    private func openBuildLink(
      in grid: TranscriptTableGridView, on screen: OffscreenWindow<AnyView>
    ) throws {
      let linkedField = try #require(
        grid.grid.cells.subviews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == "Build"
        })
      screen.settle()
      try scrollToShow(linkedField, in: screen)
      let link = try #require(
        linkedField.cell?.accessibilityChildren()?.first as? any NSAccessibilityProtocol)
      let frame = screen.host.convert(
        screen.window.convertFromScreen(link.accessibilityFrame()), from: nil)
      #expect(!frame.isEmpty && !linkedField.visibleRect.isEmpty)
      try screen.click(CGPoint(x: frame.midX, y: frame.midY))
    }

    @MainActor
    @Test("A delivery error clears when the expanded native card receives confirmation")
    func confirmedAfterWarning() throws {
      let disclosures = TranscriptDisclosures()
      disclosures.choice("outbound-send").isExpanded = true
      let cell = TranscriptSentMessageCell(
        style: textCellStyle(textCellEnvironment()), disclosures: disclosures)
      cell.show(
        nativeRow(entry(receipt: #"{"error":"Unable to confirm"}"#)), version: 1, width: 240)
      let body = try #require(cell.subviews.compactMap { $0 as? MacSentMessageBody }.first)
      let warning = try #require(body.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(warning.stringValue == "Unable to confirm" && warning.frame.height > 0)
      let content = try #require(body.subviews.compactMap { $0 as? MessageTextContentView }.first)
      #expect(content.frame.minY >= warning.frame.maxY)
      cell.show(nativeRow(entry(receipt: #"{"queued":false}"#)), version: 2, width: 240)
      #expect(cell.memberExpanded && body.subviews.contains { $0 === content })
      #expect(unsafe warning.superview == nil)
    }

    @MainActor
    @Test("Inter-session cards preserve rich embeds and interactive table cells")
    func hostedMarkdownDetails() {
      let style = textCellStyle(textCellEnvironment())
      for source in [
        "Before\n\n![photo](data:image/png;base64,AAAA)",
        "| Link |\n| --- |\n| [Read](Sources/Guide.swift) |",
        #"Inline math \(x^2\)"#,
      ] {
        #expect(MacSentMessageBody.split(for: source, style: style) == nil)
      }
      let classic = textCellStyle(textCellEnvironment { $0.messageTextRenderer = .swiftUI })
      #expect(MacSentMessageBody.split(for: "Normal text", style: classic) == nil)
    }

  }
#endif
