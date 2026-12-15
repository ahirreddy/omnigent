#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptTableFoldCellTests {
    @Test(
      "The initial conversation read hands its progress cell to populated history",
      arguments: [InterfaceTextSize.large, .init(scale: 40.0 / 17)], [CGFloat(120), 360])
    func initialHistoryRead(size: InterfaceTextSize, width: CGFloat) async throws {
      let conversation = LiveConversation.rowless(hasMore: false)
      conversation.state.isHydrating = true
      let window = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context.setting(\.dynamicTypeSize, size))
        }, width: width)
      defer { window.close() }
      try await letTasksRun(window)
      let controller = try #require(TranscriptScrollDriver(screen: window).tableController)
      let cell = try #require(controller.realizedCell(at: 0) as? TranscriptTableHistoryCell)
      let spinner = try #require(cell.subviews.compactMap { $0 as? NSProgressIndicator }.first)
      let caption = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(
        !spinner.isHidden
          && spinner.accessibilityIdentifier() == EmptyTranscriptView.loadingIdentifier)
      #expect(spinner.accessibilityLabel() == EmptyTranscriptView.loadingTitle)
      #expect(
        caption.stringValue == EmptyTranscriptView.loadingTitle && !caption.isAccessibilityElement()
      )
      let context = try #require(controller.environment.values)
      #expect(caption.font?.pointSize == context.font(.body).pointSize)
      #expect(caption.frame.maxY < cell.idealHeight && caption.frame.minY > spinner.frame.maxY)
      #expect(caption.frame.width <= width)
      let reference = hostedRowHeight(
        controller.model.rows[0], controller.environment, width: controller.model.width)
      #expect(
        abs(cell.idealHeight - reference) <= 1,
        "native progress height \(cell.idealHeight), standalone \(reference)")

      conversation.state.isHydrating = false
      conversation.append(TranscriptFixture.user("first", "Hello"))
      try await letTasksRun(window)
      let next = try #require(controller.realizedCell(at: 0) as? TranscriptTableHistoryCell)
      #expect(next.idealHeight == TranscriptTableHeaderView.topPadding(isCLI: false))
      #expect(!next.subviews.contains { $0 is NSProgressIndicator && !$0.isHidden })
      #expect(controller.model.index(of: "first") != nil)
    }
  }
#endif
