#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptTableScrollingTests {
    @Test(
      "Finishing a history read at the top keeps the visible message still",
      arguments: [true, false], [true, false])
    func parkedHistoryCompletion(hasMore: Bool, receivesPage: Bool) async throws {
      try await checkParkedHistory(
        hasMore: hasMore, receivesPage: receivesPage, readsHistory: false)
    }

    @Test("Historical accessibility rows preserve the mounted message during a full page insertion")
    func parkedAccessibleHistory() async throws {
      try await checkParkedHistory(hasMore: true, receivesPage: true, readsHistory: true)
    }

    private func checkParkedHistory(hasMore: Bool, receivesPage: Bool, readsHistory: Bool)
      async throws
    {
      let conversation = LiveConversation.rowless(hasMore: true)
      conversation.state.isLoadingHistory = true
      let source = LiveRowsSource(TranscriptFixture.turns(readsHistory ? 125 : 24, startingAt: 100))
      let (driver, controller) = try await screen(
        conversation, rows: source, actions: pagingActions, surface: .textKit)
      let window = driver.screen
      defer { window.close() }
      let table = controller.tableView
      if readsHistory {
        let elements = table.accessibilityChildren() ?? []
        try #require(elements.contains { $0 is TranscriptRowElement })
      }
      try scroll(window, driver, to: controller.minimumOffset)
      let clip = controller.clipView
      let cell = try #require(controller.realizedCell(at: 0) as? TranscriptTableHistoryCell)
      try #require(cell.subviews.contains { $0 is NSProgressIndicator && !$0.isHidden })
      let row = table.row(at: NSPoint(x: 1, y: clip.bounds.midY))
      try #require(row > 0 && row < controller.model.rows.count - 1)
      let id = controller.model.rows[row].id
      let original = try mountedPosition(of: id, in: controller)

      conversation.state.hasMoreHistory = hasMore
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      try #require(await window.waitUntil { controller.state?.isLoadingHistory == false })
      #expect(!cell.subviews.contains { $0 is NSProgressIndicator && !$0.isHidden })
      let button = cell.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden }
      if hasMore {
        let action = try #require(button)
        #expect(action.accessibilityIdentifier() == TranscriptTableHeader.History.loadIdentifier)
        let requests = log.entries.count
        action.performClick(nil)
        #expect(log.entries.count == requests + 1)
      } else {
        #expect(button == nil)
      }
      let beforePage = try mountedPosition(of: id, in: controller) - original
      #expect(abs(beforePage) < 1)
      if receivesPage {
        source.prepend(TranscriptFixture.turns(readsHistory ? 100 : 4))
        try #require(await window.waitUntil { controller.model.index(of: "u0") != nil })
        let afterPage = try mountedPosition(of: id, in: controller) - original
        #expect(abs(afterPage) < 1)
      } else {
        try scroll(window, driver, to: driver.maximumOffset / 2)
      }
      try scroll(window, driver, to: controller.minimumOffset)
      let header = try #require(controller.realizedCell(at: 0) as? TranscriptTableHistoryCell)
      #expect(table.rect(ofRow: 0).height == header.idealHeight)
    }

    private func mountedPosition(of id: String, in controller: TranscriptTableController) throws
      -> CGFloat
    {
      let current = try #require(controller.model.index(of: id))
      let view = try #require(controller.tableView.rowView(atRow: current, makeIfNecessary: false))
      let clip = controller.clipView
      return view.convert(view.bounds, to: clip).minY - clip.bounds.midY
    }
  }
#endif
