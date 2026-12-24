import enum OmnigentCoreFFI.DecisionKind
import enum OmnigentCoreFFI.DecisionResponse
import enum OmnigentCoreFFI.ElicitationValue
import enum OmnigentCoreFFI.FieldKind
import struct OmnigentCoreFFI.FormField
import Foundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Inbox cross-platform triage rules")
struct InboxTriageLogicTests {
  private let now = PreviewData.now

  private func item(
    _ id: String, kind: InboxItem.Kind = .unread, preview: String = "Preview",
    secondsAgo: TimeInterval = 60, decision: DecisionCard? = nil
  ) -> InboxItem {
    InboxItem(
      id: id, kind: kind, sessionId: "session-\(id)", sessionTitle: "Title \(id)",
      preview: preview, date: now.addingTimeInterval(-secondsAgo), decision: decision)
  }

  private func approval(_ id: String, plan: String? = nil) -> DecisionCard {
    var card = DecisionCard(
      id: id, carryingSessionId: "session-\(id)", title: "Allow?", detail: "Details",
      kind: .approval)
    card.permissions.plan = plan
    return card
  }

  @Test("Bulk read protects pending decisions, read items and in-flight replies; plans never auto-approve")
  func bulkReadAndDirectApproval() {
    var sending = item("sending")
    sending.reply = .sending
    var read = item("seen", kind: .suggestion)
    read.isUnread = false
    let rows = [
      item("session"), item("comment", kind: .comment), item("request", kind: .approval),
      item("question", kind: .question), item("failure", kind: .automationFailure), sending, read,
    ]
    #expect(rows.filter(\.canMarkInBulk).map(\.id) == ["session", "comment", "failure"])

    let plain = item("a", kind: .approval, decision: approval("a"))
    let plan = item("p", kind: .approval, decision: approval("p", plan: "# The plan"))
    #expect(plain.canApprove && plain.approvesDirectly)
    #expect(plan.canApprove && !plan.approvesDirectly)

    var waiting = item("q", kind: .question)
    #expect(waiting.isUnresolved)
    waiting.phase = .answered(summary: "Done")
    #expect(!waiting.isUnresolved)
  }

  @Test("Filters, Omni Advisor tab gating, search across fields, and selection advancement")
  func filtersSearchAndSelection() {
    var advisor = item("advisor", kind: .suggestion)
    advisor.suggestion = InboxSuggestion(
      kindLabel: "Omni Advisor \u{00B7} Reminder", title: "Renew", body: "", isAdvisor: true)
    var comment = item("comment", kind: .comment, preview: "")
    comment.comment = InboxComment(author: "Rosalind", path: "src/app.rs", body: "Why the retry?")
    var failure = item("f", kind: .automationFailure, preview: "")
    failure.automationFailure = InboxAutomationFailure(
      automationID: "t1", name: "Nightly sync", reason: "Host offline")
    let all = [advisor, comment, failure, item("req", kind: .approval, decision: approval("req"))]

    #expect(InboxTriage.items(all, filter: .advisor, search: "", now: now).map(\.id) == ["advisor"])
    #expect(InboxTriage.items(all, filter: .awaiting, search: "", now: now).map(\.id) == ["req"])
    #expect(InboxTriage.items(all, filter: .all, search: "app.rs", now: now).map(\.id) == ["comment"])
    #expect(InboxTriage.items(all, filter: .all, search: "nightly", now: now).map(\.id) == ["f"])

    let base: [InboxFilter] = [.all, .unread, .awaiting]
    #expect(InboxFilter.offered(advisorTab: .shown, chosen: .all) == base + [.advisor])
    #expect(InboxFilter.offered(advisorTab: .hidden, chosen: .advisor) == base)
    #expect(InboxFilter.effective(.advisor, advisorTab: .hidden) == .all)

    let before = InboxTriage.items(InboxTriageSamples.state.items, filter: .all, search: "")
    var after = before
    if let index = after.firstIndex(where: { $0.id == "in2" }) {
      after[index].phase = .failed(message: "Offline")
      #expect(InboxTriage.selection("in2", previous: before, current: after) == "in2")
      after[index].phase = .answered(summary: "Answered")
    }
    #expect(InboxTriage.selection("in2", previous: before, current: after) == "in5")
  }
}

#if os(macOS)
  @MainActor
  private struct InboxBed {
    let log = ActionLog()
    let store: UserDefaults
    let now = PreviewData.now

    init() throws {
      store = try #require(UserDefaults(suiteName: "inbox-\(UUID())"))
    }

    var actions: InboxActions {
      let log = log
      var actions = InboxActions(
        open: { log.record("open \($0.id)") }, markRead: { log.record("read \($0.id)") },
        reply: { log.record("reply \($0.id) [\($1)]") },
        respond: { log.record("respond \($0.id) \($1.summary)") })
      actions.editReply = { log.record("edited \($0.id)") }
      actions.retry = { log.record("retry") }
      actions.loadMoreSessions = { log.record("more") }
      actions.retrySuggestions = { log.record("retry suggestions") }
      actions.loadMoreSuggestions = { log.record("more suggestions") }
      actions.retryAutomations = { log.record("retry automations") }
      actions.loadMoreAutomations = { log.record("more automations") }
      actions.takeSuggestionAction = { log.record("action \($0.id) \($1)") }
      actions.dismissSuggestion = { log.record("dismiss \($0.id) \($1.id)") }
      actions.openAutomation = { log.record("automation \($0.id)") }
      return actions
    }

    func item(
      _ id: String, kind: InboxItem.Kind = .unread, age: TimeInterval = 60, unread: Bool = true,
      decision: DecisionCard? = nil
    ) -> InboxItem {
      InboxItem(
        id: id, kind: kind, sessionId: "session-\(id)", sessionTitle: "Title \(id)",
        preview: "Preview \(id)", date: now.addingTimeInterval(-age), isUnread: unread,
        decision: decision)
    }

    func approval(_ id: String, plan: String? = nil) -> DecisionCard {
      var card = DecisionCard(
        id: id, carryingSessionId: "session-\(id)", title: "Allow \(id)?", detail: "Details",
        kind: .approval)
      card.permissions.plan = plan
      return card
    }

    func screen(
      _ state: InboxViewState, actions: InboxActions? = nil
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      var copy = state
      copy.now = now
      return OffscreenWindow(
        InboxView(state: copy, actions: actions ?? self.actions, store: store).makeView(),
        width: 900, height: 900)
    }
  }

  @MainActor @Observable
  private final class InboxLiveModel {
    var state: InboxViewState
    init(_ state: InboxViewState) { self.state = state }
  }

  private final class InboxLiveSlot: NativeSlot {
    private let updates = NativeObservation()
    init(model: InboxLiveModel, actions: InboxActions, store: UserDefaults) {
      super.init(frame: .zero)
      updates.start({ model.state }) { [weak self] state in
        guard let self else { return }
        let view = InboxView(state: state, actions: actions, store: store)
        if let content { view.update(content, in: .init()) } else {
          content = view.makeView(in: .init())
        }
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }

  @Suite("Inbox rows, replies, decisions, keyboard triage and feeds", .serialized)
  @MainActor
  struct InboxFlowsTests {
    private let bed: InboxBed

    init() throws {
      bed = try InboxBed()
    }

    private func row(
      _ item: InboxItem, expanded: Bool = true, draft: EditedValue<String> = EditedValue(""),
      actions: InboxActions? = nil
    ) -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      let isExpanded = EditedValue(expanded)
      let log = bed.log
      var context = NativeViewContext()
      context.settingsDefaults = bed.store
      return OffscreenWindow(
        InboxRow(
          item: item, now: PreviewData.now, actions: actions ?? bed.actions, isSelected: true,
          select: { log.record("selected") }, isExpanded: isExpanded.binding, reply: draft.binding
        ).makeView(in: context), width: 800, height: 500)
    }

    private func repliable(_ id: String = "a", reply: InboxReplyPhase = .idle) -> InboxItem {
      var item = bed.item(id)
      item.canReply = true
      item.reply = reply
      return item
    }

    @Test("Row toggles detail, sends replies under Return and Command-Return, handles sending/failed/sent phases, and runs actions")
    func rowReplyAndActions() throws {
      let toggleScreen = row(repliable(), expanded: false)
      defer { toggleScreen.close() }
      try toggleScreen.clickControl(at: 0)
      #expect(MainLoop.settle(until: { toggleScreen.textFields.count == 1 }))
      let summary = try #require(toggleScreen.restingControlFrames().first)
      try toggleScreen.click(summary.center)
      #expect(MainLoop.settle(until: { toggleScreen.textFields.isEmpty }))

      let draft = EditedValue("")
      let sendScreen = row(repliable(), draft: draft)
      defer { sendScreen.close() }
      let field = try #require(sendScreen.textFields.first)
      try sendScreen.replaceText(in: field, with: "   ")
      try sendScreen.press(keyCode: 36, characters: "\r")
      #expect(!bed.log.entries.contains { $0.hasPrefix("reply") })
      try sendScreen.replaceText(in: field, with: "Ship it")
      try sendScreen.press(keyCode: 36, characters: "\r")
      #expect(bed.log.entries.last == "reply a [Ship it]")

      bed.store.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
      let cmdDraft = EditedValue("")
      let cmdScreen = row(repliable(), draft: cmdDraft)
      defer { cmdScreen.close() }
      try cmdScreen.replaceText(in: try #require(cmdScreen.textFields.first), with: "One")
      try cmdScreen.press(keyCode: 36, characters: "\r")
      #expect(cmdDraft.value.contains("\n"))
      try cmdScreen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries.last == "reply a [One\n]")

      let sending = row(repliable(reply: .sending), draft: EditedValue("Wait"))
      defer { sending.close() }
      #expect(try #require(sending.textFields.first).isEnabled == false)

      let failedDraft = EditedValue("Retry me")
      let failed = row(repliable(reply: .failed(message: "Host offline")), draft: failedDraft)
      defer { failed.close() }
      #expect(try failed.shows("Host offline"))
      try failed.click(try #require(failed.textFields.first))
      try failed.type("!")
      #expect(bed.log.entries.contains("edited a"))

      let sentDraft = EditedValue("Done")
      let sent = row(repliable(reply: .sent), draft: sentDraft)
      defer { sent.close() }
      #expect(sentDraft.value.isEmpty && sent.textFields.isEmpty)

      let actionsScreen = row(bed.item("b"))
      defer { actionsScreen.close() }
      try actionsScreen.clickControl(at: 1)  // Open session
      try actionsScreen.clickControl(at: 2)  // Mark as read
      #expect(bed.log.entries.suffix(2) == ["open b", "read b"])
    }

    @Test("Comment rows show file anchor, inline approvals answer, and form decisions enforce host validation")
    func commentsAndInlineDecisions() throws {
      var comment = bed.item("c", kind: .comment)
      comment.comment = InboxComment(
        author: "Rosalind", path: "src/app.rs", anchor: "  let retry = 3;\n", body: "Why three?")
      let commentScreen = row(comment)
      defer { commentScreen.close() }
      #expect(try commentScreen.shows("Rosalind commented on src/app.rs") && commentScreen.shows("Open file"))

      let approvalScreen = row(bed.item("a", kind: .approval, decision: bed.approval("a")))
      defer { approvalScreen.close() }
      for frame in approvalScreen.buttonFrames
      where !bed.log.entries.contains(where: { $0.hasPrefix("respond") }) {
        try approvalScreen.click(frame.center)
      }
      #expect(bed.log.entries.contains { $0.hasPrefix("respond a") })

      var validated = bed.actions
      validated.validateForm = { card, values in
        values["name"] == .text(value: "Ada")
          ? nil : DecisionFormProblem(message: "\(card.id) wants Ada", fieldKey: "name")
      }
      let field = FormField(key: "name", title: "Name", kind: .text, required: false)
      let form = DecisionCard(
        id: "f", carryingSessionId: "session-f", title: "Who?", detail: "Details",
        kind: .form(fields: [field]))
      let formScreen = row(bed.item("f", kind: .question, decision: form), actions: validated)
      defer { formScreen.close() }
      try formScreen.clickElement("inbox-decision-review-f")
      #expect(try formScreen.shows("f wants Ada"))
      try formScreen.clickElement("inbox-decision-form-submit-f")
      #expect(!bed.log.entries.contains { $0.hasPrefix("respond f") })
      try formScreen.replaceText(in: try #require(formScreen.textFields.first), with: "Ada")
      try formScreen.clickElement("inbox-decision-form-submit-f")
      #expect(bed.log.entries.contains { $0.hasPrefix("respond f") })
    }

    @Test("Keyboard triage navigates J/K/arrows, approves with E (skipping plans), searches via /, filters, and paginates")
    func keyboardFiltersAndPaging() throws {
      let screen = bed.screen(
        InboxViewState(items: [
          bed.item("a", kind: .approval, age: 10, decision: bed.approval("a")),
          bed.item("p", kind: .approval, age: 20, decision: bed.approval("p", plan: "# Plan")),
          bed.item("u", age: 30, unread: true),
        ]))
      defer { screen.close() }

      try screen.press(keyCode: 0, characters: "e")
      #expect(bed.log.entries == ["respond a \(DecisionResponse.approve.summary)"])
      try screen.press(keyCode: 0, characters: "j")
      try screen.press(keyCode: 0, characters: "e")
      #expect(bed.log.entries.count == 1, "unread plan cannot be direct-approved")
      try screen.press(keyCode: 0, characters: "j")
      try screen.press(keyCode: 0, characters: "e")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(bed.log.entries.suffix(2) == ["read u", "open u"])

      try screen.press(keyCode: 0, characters: "/")
      try screen.type("Title p")
      try screen.press(keyCode: 36, characters: "\r")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(bed.log.entries.last == "open p")

      let filterScreen = bed.screen(
        InboxViewState(items: [
          bed.item("r", kind: .approval, age: 10, unread: false, decision: bed.approval("r")),
          bed.item("u", age: 20), bed.item("x", age: 30, unread: false),
        ]))
      defer { filterScreen.close() }
      let segments = try #require(filterScreen.segmentedControls.first)
      try filterScreen.click(segment: 1, of: segments)
      #expect(try filterScreen.shows("Preview u") && !filterScreen.shows("Preview x"))
      #expect(bed.store.string(forKey: "omnigent.inbox.filter") == "unread")
      try filterScreen.click(segment: 2, of: segments)
      #expect(try filterScreen.shows("Preview r") && !filterScreen.shows("Preview u"))

      bed.store.set("all", forKey: "omnigent.inbox.filter")
      var pagedState = InboxViewState(items: [bed.item("a")])
      pagedState.failedSessionCount = 2
      pagedState.hasMoreSessions = true
      let paged = bed.screen(pagedState)
      defer { paged.close() }
      try paged.clickControl(at: 2)  // Retry failed sessions
      let loadMore = try #require(
        paged.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "inbox-load-more"
        })
      try paged.click(loadMore)
      #expect(bed.log.entries.suffix(2) == ["retry", "more"])
    }

    @Test("Inbox feeds render suggestions and automation failures, mark unread suggestions read on open, and show feed banners")
    func feedsSuggestionsAndFailures() throws {
      var suggestion = bed.item("s1", kind: .suggestion, unread: true)
      suggestion.preview = "It expires on Friday."
      suggestion.suggestion = InboxSuggestion(
        kindLabel: "Reminder", title: "Renew the certificate", body: "It expires on **Friday**.",
        links: [InboxLink(title: "Open session", sessionID: "abc")],
        actions: ["Renew it", "Later"], sourceTitle: "Cert rotation",
        dismissChoices: [InboxDismissChoice(reason: .notNow, label: "Not now")])

      var failure = bed.item("f1", kind: .automationFailure)
      failure.automationFailure = InboxAutomationFailure(
        automationID: "t1", name: "Nightly sync", reason: "Host \u{00B7} The host was offline.")

      var state = InboxViewState(items: [suggestion, failure])
      state.suggestionsFailed = true
      state.automationsFailed = true
      state.hasMoreSuggestions = true
      state.hasMoreAutomations = true
      let screen = bed.screen(state)
      defer { screen.close() }
      screen.settle(0.3)
      let shown = try screen.shownText().joined(separator: "\n")
      for expected in [
        "Renew the certificate", "Cert rotation", "Dismiss", "Renew it",
        "Nightly sync", "The host was offline.", "Open automation",
        "Retry suggestions", "Retry automations",
      ] {
        #expect(shown.contains(expected), "\(expected)")
      }

      let toggle = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "inbox-toggle-s1"
        })
      let before = bed.log.entries.filter { $0 == "read s1" }.count
      try screen.click(toggle)
      screen.settle(0.2)
      try screen.click(toggle)
      screen.settle(0.2)
      #expect(bed.log.entries.filter { $0 == "read s1" }.count == before + 1)
    }

    @Test("Live inbox refresh preserves active reply drafts, hosted decision form focus, and independent feed paging")
    func liveRefreshDraftsAndFeedPaging() async throws {
      var replyItem = bed.item("selected")
      replyItem.canReply = true
      var replyState = InboxViewState(items: [replyItem, bed.item("other", age: 90)])
      replyState.now = bed.now
      let replyModel = InboxLiveModel(replyState)
      let replyScreen = OffscreenWindow(
        InboxLiveSlot(model: replyModel, actions: bed.actions, store: bed.store),
        width: 820, height: 700)
      defer { replyScreen.close() }
      let field = try #require(
        replyScreen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityIdentifier() == "inbox-reply-selected"
        })
      try replyScreen.replaceText(in: field, with: "Please")
      let responder = try #require(field.currentEditor())
      replyModel.state.items.insert(bed.item("incoming", age: 1), at: 0)
      replyScreen.settle()
      #expect(replyScreen.window.firstResponder === responder)
      try replyScreen.type(" check")
      try replyScreen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries.last == "reply selected [Please check]")

      let formField = FormField(key: "name", title: "Name", kind: .text, required: false)
      let formCard = DecisionCard(
        id: "form", carryingSessionId: "session", title: "Who?", detail: "Details",
        kind: .form(fields: [formField]))
      let formModel = InboxLiveModel(
        InboxViewState(items: [bed.item("req", kind: .question, decision: formCard)]))
      let formScreen = OffscreenWindow(
        InboxLiveSlot(model: formModel, actions: bed.actions, store: bed.store),
        width: 720, height: 800)
      defer { formScreen.close() }
      let cell = try #require(formScreen.allViews.compactMap { $0 as? MacInboxExpandedCell }.first)
      try formScreen.clickElement("inbox-decision-review-form")
      await formScreen.settleTasks()
      let input = try #require(formScreen.textFields.first { $0.isDescendant(of: cell) })
      try formScreen.replaceText(in: input, with: "A")
      let editor = try #require(input.currentEditor())
      formModel.state.items[0].preview = "Updated"
      await formScreen.settleTasks()
      #expect(formScreen.window.firstResponder === editor)
      try formScreen.type("da")
      #expect(input.stringValue == "Ada")
      try formScreen.clickElement("inbox-decision-collapse-form")

      var pagingState = InboxViewState(items: [bed.item("one")])
      pagingState.now = bed.now
      pagingState.hasMoreSuggestions = true
      let pagingModel = InboxLiveModel(pagingState)
      let pagingScreen = OffscreenWindow(
        InboxLiveSlot(model: pagingModel, actions: bed.actions, store: bed.store),
        width: 640, height: 820)
      defer { pagingScreen.close() }
      func button(_ id: String) -> NSButton? {
        pagingScreen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == id
        }
      }
      let moreSug = try #require(button("inbox-load-more-suggestions"))
      try pagingScreen.click(moreSug)
      pagingModel.state.isLoadingMoreSuggestions = true
      pagingModel.state.hasMoreAutomations = true
      pagingScreen.settle()
      #expect(!moreSug.isEnabled)
      try pagingScreen.click(try #require(button("inbox-check-more-automations")))
      #expect(bed.log.entries.suffix(2) == ["more suggestions", "more automations"])

      var planItem = bed.item("plan", kind: .approval, decision: bed.approval("c", plan: "Plan"))
      #expect(MacInboxApprovalCell.inlineSummary(for: planItem, environment: .init()) == nil)
      planItem.decision = bed.approval("c")
      #expect(MacInboxApprovalCell.inlineSummary(for: planItem, environment: .init()) != nil)
      planItem.phase = .resolving
      #expect(MacInboxApprovalCell.inlineSummary(for: planItem, environment: .init()) == nil)
    }
  }
#endif
