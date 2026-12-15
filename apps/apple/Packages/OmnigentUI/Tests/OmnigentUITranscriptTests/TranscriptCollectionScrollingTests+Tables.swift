#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCollectionScrollingTests {
    @Test("Scrolling back recovers a recycled table and lays it out on separate light passes")
    func recycledTable() async throws {
      let conversation = collectionSession(turns: 20)
      let markdown = TranscriptBenchmarks.answer(6, content: .nativeScroll)
      conversation.state.rows.insert(TranscriptFixture.answer("grid", markdown), at: 0)
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: "grid"))
      _ = controller.measureKeeping(index)
      controller.rebuildOffsets()
      let frame = controller.frame(ofRow: index)
      screen.list.contentOffset.y = frame.maxY + 10
      let recycled = controller.pool.take(id: "grid", kind: .text(.answer))
      try #require(recycled != nil)
      let measurements = controller.measurements
      controller.prepareNextTable(above: false, until: .infinity)
      controller.prepareNextTable(above: true, until: 0)
      #expect(controller.pool.parkedCell(for: "grid") == nil)
      controller.prepareNextTable(above: true, until: .infinity)
      let parked = try #require(
        controller.pool.parkedCell(for: "grid") as? TranscriptCollectionTextView)
      #expect(parked !== recycled)
      let figures = try #require(parked.figures)
      #expect(figures.layer.needsLayout())
      controller.prepareNextTable(above: true, until: .infinity)
      #expect(!figures.layer.needsLayout())
      #expect(figures.height > 0 && figures.subviews.first?.frame == figures.bounds)
      let cell = TranscriptCollectionCell(frame: .zero)
      controller.configure(cell, at: index)
      #expect(cell.host === parked)
      #expect(controller.measurements == measurements)
      #expect(controller.frame(ofRow: index) == frame)
    }
  }
#endif
