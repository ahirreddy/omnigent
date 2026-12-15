#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Transcript plans on iPhone and iPad", .serialized)
  @MainActor
  struct MobilePlanCardTests {
    private var plan: EventSection {
      EventSection(
        id: "todos", title: "Plan", summary: "",
        details: (0..<24).map {
          DetailSection(id: String($0), title: "Pending", text: "Review step \($0)")
        })
    }

    @Test("A pinned plan keeps its scroll position and accessible steps through a status update")
    func livePlan() async throws {
      let choices = TranscriptDisclosures()
      var changes = 0
      choices.changed = { changes += 1 }
      let context = NativeViewContext().setting(\.transcriptDisclosures, choices)
      let content = PlanCard(section: plan).makeView(in: context)
      let host = NativeStack(.vertical, views: [content])
      host.appendSpace()
      let screen = try InProcessWindow(view: host, width: 393, height: 650)
      defer { screen.close() }
      await screen.settle()
      let card = try #require(screen.views(MobilePlanCardView.self).first)
      let button = try #require(screen.element("plan-card-toggle") as? UIButton)
      let closed = card.bounds.height
      #expect(button.accessibilityLabel == "Plan (0/24)")
      #expect(button.accessibilityExpandedStatus == .collapsed)
      #expect(button.bounds.height >= 44)
      #expect(screen.views(PlanChecklistScroll.self).isEmpty)
      try await screen.activate("plan-card-toggle")
      let list = try #require(screen.views(PlanChecklistScroll.self).first)
      let first = try #require(list.rows.first)
      #expect(choices.madeChoice(PlanCard.disclosureKey(plan)) == true)
      #expect(button.accessibilityExpandedStatus == .expanded && changes == 1)
      #expect(list.bounds.height == 150 && list.isScrollEnabled)
      #expect(card.bounds.height >= closed + 150)
      list.contentOffset.y = 90
      var updated = plan
      updated.details[0].title = "Completed"
      PlanCard(section: updated).update(content, in: context)
      await screen.settle()
      #expect(button.accessibilityLabel == "Plan (1/24)")
      #expect(list.rows.first === first && first.accessibilityValue == "Done")
      #expect(list.contentOffset.y == 90)
      try await screen.activate("plan-card-toggle")
      #expect(!card.expanded && changes == 2)
      #expect(list.superview == nil && card.bounds.height == closed)
      try await screen.activate("plan-card-toggle")
      #expect(list.superview === card && list.contentOffset == .zero)
    }

    @Test("A CLI plan resizes the native header independently of loading older messages")
    func cliHeader() async throws {
      let conversation = collectionSession(turns: 0, hasMore: true)
      var pages = 0
      var actions = ConversationActions()
      actions.loadOlder = { pages += 1 }
      let screen = try await collectionScreen(
        conversation, actions: actions, size: CGSize(width: 1024, height: 852),
        layoutWidth: .regular)
      defer { screen.window.close() }
      screen.surroundings.appearance.style = .cli
      conversation.state.sections = [plan]
      conversation.state.revision += 1
      await screen.settle()
      let controller = screen.controller
      let header = try #require(controller.realizedHost(at: 0) as? TranscriptCollectionHistoryView)
      let card = try #require(header.subviews.compactMap { $0 as? MobilePlanCardView }.first)
      let history = try #require(screen.window.element("load-older-messages") as? UIButton)
      let initial = controller.model.height(at: 0)
      let before = pages
      #expect(card.frame.minY > history.frame.maxY)
      #expect(card.bounds.width < header.bounds.width)
      try await screen.window.activate("plan-card-toggle")
      await screen.settle()
      #expect(controller.disclosures.madeChoice(PlanCard.disclosureKey(plan)) == true)
      #expect(controller.model.height(at: 0) >= initial + 150)
      #expect(pages == before)
      history.sendActions(for: .primaryActionTriggered)
      #expect(pages == before + 1 && card.expanded)
      conversation.state.sections = []
      conversation.state.revision += 1
      await screen.settle()
      #expect(card.superview == nil)
      conversation.state.sections = [plan]
      conversation.state.revision += 1
      await screen.settle()
      let restored = try #require(screen.window.views(MobilePlanCardView.self).first)
      #expect(restored.expanded)
      #expect(controller.model.height(at: 0) >= initial + 150)
    }

    @Test("A CLI plan leaves room for the empty state and superseded session banner")
    func combinedHeader() {
      var header = TranscriptTableHeader(isCLI: true, history: .loading, plan: plan)
      #expect(header.usesNativeCollectionHeader)
      header.empty = ConversationViewState(header: TranscriptFixture.header, rows: [])
      #expect(!header.usesNativeCollectionHeader)
      header.empty = nil
      header.superseded = EventSection(
        id: "superseded", title: "Newer session", summary: "", sessionId: "next")
      #expect(!header.usesNativeCollectionHeader)
    }

    @Test("The header adapts to accessibility text, direction and enabled state")
    func appearance() throws {
      let card = MobilePlanCardView(frame: .zero)
      var values = NativeViewContext()
      values.dynamicTypeSize = .large
      var calls: [String] = []
      card.update(plan, expanded: false, environment: values) { _ in calls.append("initial") }
      let normal = card.size(at: 260)
      values.dynamicTypeSize = .init(.accessibilityExtraLarge)
      values.layoutDirection = .rightToLeft
      values.isEnabled = false
      card.update(plan, expanded: false, environment: values) { _ in calls.append("disabled") }
      card.frame = CGRect(origin: .zero, size: card.size(at: 260))
      card.layoutIfNeeded()
      let button = try #require(card.subviews.compactMap { $0 as? UIButton }.first)
      let indicator = try #require(card.subviews.compactMap { $0 as? UIImageView }.first)
      #expect(button.bounds.height > normal.height)
      #expect(button.effectiveUserInterfaceLayoutDirection == .rightToLeft)
      #expect(indicator.frame.midX < card.bounds.midX)
      button.sendActions(for: .primaryActionTriggered)
      #expect(!button.isEnabled && calls.isEmpty)
      values.isEnabled = true
      card.update(plan, expanded: false, environment: values) { _ in calls.append("old") }
      card.update(plan, expanded: false, environment: values) {
        calls.append($0 ? "open" : "close")
      }
      button.sendActions(for: .primaryActionTriggered)
      #expect(calls == ["open"])
    }
  }
#endif
