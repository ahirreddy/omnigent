#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptTableScrollingTests {
    @Test(
      "A growing or shrinking reply takes the scrollbar width outside the table's height update")
    func scrollbarWidthAfterRowHeight() async throws {
      let conversation = session(turns: 0)
      let (driver, controller) = try await screen(conversation)
      defer { driver.screen.close() }
      controller.scrollView.scrollerStyle = .legacy
      try await letOpeningEnd(driver.screen)
      let fullWidth = controller.model.width
      var columnWidths: [CGFloat] = []
      let observation = controller.column.observe(\.width, options: [.new]) { _, change in
        MainActor.assumeIsolated {
          guard let width = change.newValue else { return }
          columnWidths.append(width)
          // AppKit can resize its column first. The transcript must adopt that width afterward.
          if controller.model.width == width { #expect(!controller.tableView.isSettingFrameSize) }
        }
      }
      defer { observation.invalidate() }

      let answer = String(repeating: "An update to the answer. \n", count: 100)
      conversation.stream("a-last", answer)
      try await letTasksRun(driver.screen, milliseconds: 200)
      let narrowWidth = controller.model.width
      #expect(narrowWidth < fullWidth)
      #expect(controller.model.width == controller.clipView.bounds.width)
      #expect(abs(driver.offset - driver.maximumOffset) < 1)

      conversation.stream("a-last", "Done.")
      try await letTasksRun(driver.screen, milliseconds: 200)
      #expect(controller.model.width == fullWidth)
      #expect(columnWidths.contains(narrowWidth) && columnWidths.contains(fullWidth))
      #expect(abs(driver.offset - driver.maximumOffset) < 1)
    }
  }
#endif
