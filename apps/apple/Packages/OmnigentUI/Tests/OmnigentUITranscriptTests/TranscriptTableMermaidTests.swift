#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Mermaid history cells", .serialized)
  struct TranscriptTableMermaidTests {
    private func markdown(_ source: String) -> String {
      "Before\n\n```mermaid\n\(source)\n```\n\nAfter"
    }

    @Test("An uncached diagram becomes native, and Show Code survives a cell rebuild")
    func cachedAndCold() async throws {
      let source = "graph TD; One-->Two; Two-->Three;"
      let row = TranscriptFixture.answer("diagram", markdown(source))
      let screen = try await textTableScreen([TranscriptFixture.user("question"), row]) {
        $0.colorScheme = .light
      }
      defer { screen.close() }
      let cell = try textCell("diagram", in: screen)
      let controller = try tableController(of: screen)
      #expect(try await waitUntil(screen) { cell.subviews.contains { $0 is MacMermaidCard.Card } })
      let native = try #require(cell.subviews.compactMap { $0 as? MacMermaidCard.Card }.first)
      #expect(!cell.subviews.contains { $0 is TranscriptTableBlockView })
      let message = try #require(cell.message)
      let shown = try #require(cell.shown)
      let measured = TranscriptTableTextCell.measuredHeight(
        of: message, style: cell.style, width: shown.width,
        blockHeight: { _, _, _ in
          Issue.record("A cached diagram requested a block view for measurement")
          return 0
        })
      #expect(measured == cell.idealHeight)
      let code = try #require(
        native.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityLabel() == "Show Code"
        })
      try screen.click(code)
      #expect(try await waitUntil(screen) { try screen.shows("Show Diagram") })
      let expanded = cell.idealHeight
      #expect(!cell.subviews.contains { $0 is MacMermaidCard.Card })
      let index = try #require(controller.model.index(of: shown.id))
      cell.releaseContent()
      cell.show(controller.model.rows[index], version: shown.version, width: shown.width)
      #expect(try screen.shows("Show Diagram"))
      #expect(expanded == cell.idealHeight)
      let sourceHost = try #require(
        cell.subviews.compactMap { $0 as? TranscriptTableBlockView }.first)
      let bounds = sourceHost.convert(sourceHost.bounds, to: screen.host)
      let toggle = try #require(
        screen.controlFrames.last { bounds.contains(CGPoint(x: $0.midX, y: $0.midY)) })
      try screen.click(CGPoint(x: toggle.midX, y: toggle.midY))
      #expect(try await waitUntil(screen) { cell.subviews.contains { $0 is MacMermaidCard.Card } })
      #expect(cell.idealHeight == measured)
    }
  }
#endif
