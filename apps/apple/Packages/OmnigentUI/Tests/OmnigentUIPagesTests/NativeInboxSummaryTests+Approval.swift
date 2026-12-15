#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit
  @testable import OmnigentUIComponents

  extension NativeInboxSummaryTests {
    @Test(
      "Short approvals retain their native controls and open the existing full review",
      arguments: [393, 1024])
    func compactApprovals(width: Int) async throws {
      var state = InboxTriageSamples.state
      let index = try #require(state.items.firstIndex { $0.kind == .approval })
      state.items[index].date = .distantFuture
      let item = state.items[index]
      let id = try #require(item.decision?.id)
      var replies: [DecisionResponse] = []
      var opened: [String] = []
      let actions = InboxActions(
        open: { opened.append($0.id) }, respond: { _, reply in replies.append(reply) })
      func inbox() -> InboxView { InboxView(state: state, actions: actions) }
      let host = inbox().makeView()
      let screen = try InProcessWindow(
        view: host, width: CGFloat(width), height: 852,
        horizontalSizeClass: width == 393 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let cell = try #require(
        screen.views(MobileInboxApprovalCell.self).first {
          $0.accessibilityIdentifier == "inbox-detail-\(item.id)"
        })
      let approve = try #require(
        screen.views(UIButton.self).first {
          $0.accessibilityIdentifier == "inbox-approval-approve-\(id)"
        })
      try await screen.activate("inbox-approval-decline-\(id)")
      try await screen.activate("inbox-approval-approve-\(id)")
      try await screen.activate("inbox-open-\(item.id)")
      #expect(replies == [.decline, .approve] && opened == [item.id])
      state.items[index].isReadOnly = true
      inbox().update(host, in: .init())
      await screen.settle()
      #expect(!approve.isEnabled)
      #expect(!approve.accessibilityActivate())
      state.items[index].isReadOnly = false
      state.items[index].phase = .failed(message: "Retry the response")
      inbox().update(host, in: .init())
      await screen.settle()
      let lead = try #require(
        screen.views(UIButton.self).first {
          $0.accessibilityIdentifier == "inbox-decision-open-\(id)"
        })
      #expect(lead.accessibilityLabel?.contains("Retry the response") == true)
      #expect(approve.isEnabled && approve.isDescendant(of: cell))
      try await screen.activate("inbox-decision-open-\(id)")
      await screen.settle()
      try checkFullReview(in: screen, item: item)
      #expect(replies == [.decline, .approve])
    }

    private func checkFullReview(in screen: InProcessWindow, item: InboxItem) throws {
      let table = try #require(
        screen.views(UITableView.self).first { $0.accessibilityIdentifier == "inbox" })
      let review = try #require(
        table.visibleCells.first { $0.accessibilityIdentifier == "inbox-detail-\(item.id)" })
      #expect(!(review is MobileInboxApprovalCell))
      #expect(review.contentConfiguration != nil)
    }

    @Test("Native Inbox approvals only handle fully visible requests with direct binary actions")
    func approvalEligibility() throws {
      var item = try #require(InboxTriageSamples.state.items.first { $0.kind == .approval })
      #expect(item.inlineApproval != nil)
      item.phase = .resolving
      #expect(item.inlineApproval == nil)
      item.phase = .pending
      var card = try #require(item.decision)
      card.permissions.command = .init(
        command: String(repeating: "a", count: DecisionSummary.inlineLimit + 1))
      item.decision = card
      #expect(item.inlineApproval == nil)
      item.decision = nil
      #expect(item.inlineApproval == nil)
    }
  }
#endif
