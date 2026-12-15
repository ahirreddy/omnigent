#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Pushes live feed snapshots into the same list instance.
  @MainActor
  final class InboxModel {
    var state: InboxViewState { didSet { apply?(state) } }
    private var apply: ((InboxViewState) -> Void)?

    init(_ state: InboxViewState) { self.state = state }

    func makeView(
      actions: InboxActions, store: UserDefaults, direction: InterfaceDirection = .leftToRight
    ) -> NSView {
      var context = NativeViewContext()
      context.layoutDirection = direction
      let view = InboxView(state: state, actions: actions, store: store).makeView(in: context)
      apply = { [weak view] state in
        guard let view else { return }
        InboxView(state: state, actions: actions, store: store).update(view, in: context)
      }
      return view
    }
  }

  @MainActor @Suite(.serialized) struct MacInboxTableTests {
    @Test("Reused Inbox rows expose and operate on the item currently displayed")
    func recycle() throws {
      let bed = try InboxTestBed()
      let items = (0..<200).map { bed.item("row-\($0)", age: Double(5 + $0)) }
      let screen = bed.screen(items: items)
      defer { screen.close() }
      let table = try #require(screen.list)
      table.scrollRowToVisible(table.numberOfRows - 1)
      screen.settle()
      let buttons = screen.allViews.compactMap { $0 as? MacInboxSummaryButton }
      #expect(buttons.count < 32)
      let last = try #require(buttons.first { $0.itemID == "row-199" })
      #expect(last.accessibilityLabel()?.contains("Title row-199") == true)
      let read = try #require(last.menu?.items.first { $0.title == "Mark as read" })
      #expect(NSApp.sendAction(try #require(read.action), to: read.target, from: read))
      #expect(bed.log.entries == ["read row-199"])
      try screen.click(last)
      screen.settle()
      try screen.press(keyCode: 36, characters: "\r")
      #expect(bed.log.entries.last == "open row-199")
    }

    @Test("Command-Return approves the selected direct approval and leaves ordinary updates alone")
    func approveFromList() throws {
      let bed = try InboxTestBed()
      let screen = bed.screen(items: [
        bed.item("decision", kind: .approval, age: 10, decision: bed.approval("decision")),
        bed.item("notice", age: 20),
      ])
      defer { screen.close() }
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries == ["respond decision \(DecisionResponse.approve.summary)"])
      try screen.press(keyCode: 125, characters: "\u{F701}")
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries.count == 1)
    }

    @Test("An inline approval keeps its controls through refresh and opens full review")
    func inlineApproval() throws {
      let bed = try InboxTestBed()
      let item = bed.item("request", kind: .approval, decision: bed.approval("card"))
      let model = InboxModel(InboxViewState(items: [item]))
      let screen = OffscreenWindow(
        model.makeView(actions: bed.actions, store: bed.store),
        width: 820, height: 760)
      defer { screen.close() }
      let cell = try #require(screen.allViews.compactMap { $0 as? MacInboxApprovalCell }.first)
      func button(_ key: String) throws -> NSButton {
        try #require(
          screen.allViews.compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "inbox-\(key)" })
      }
      let lead = try button("decision-open-card")
      let approve = try button("approval-approve-card")
      let reject = try button("approval-decline-card")
      #expect(lead.accessibilityLabel()?.contains("Title request") == true)
      #expect(approve.isDescendant(of: cell) && approve.bounds.height > 0)
      try screen.click(reject)
      try screen.click(approve)
      try screen.click(try button("open-request"))
      try screen.click(try button("mark-read-request"))
      #expect(
        bed.log.entries == [
          "respond card \(DecisionResponse.decline.summary)",
          "respond card \(DecisionResponse.approve.summary)", "open request", "read request",
        ])
      model.state.items[0].isReadOnly = true
      model.state.items[0].isUnread = false
      screen.settle()
      #expect(!approve.isEnabled && !reject.isEnabled && approve.keyEquivalent.isEmpty)
      #expect(cell.menu?.items.map(\.title) == ["Open session"])
      model.state.items[0].isReadOnly = false
      model.state.items[0].phase = .failed(message: "Try sending again")
      screen.settle()
      #expect(try button("approval-approve-card") === approve)
      #expect(approve.isEnabled && approve.keyEquivalent == "\r")
      #expect(lead.accessibilityLabel()?.contains("Try sending again") == true)
      try screen.click(lead)
      screen.settle()
      #expect(!screen.allViews.contains { $0 is MacInboxApprovalCell })
      try screen.clickElement("inbox-decision-collapse-card")
      #expect(bed.log.entries.count == 4)
    }

    @Test("Plans and requests already being answered stay on the full decision path")
    func approvalEligibility() throws {
      let bed = try InboxTestBed()
      var item = bed.item("decision", kind: .approval, decision: bed.approval("card", plan: "Plan"))
      let environment = NativeViewContext()
      #expect(MacInboxApprovalCell.inlineSummary(for: item, environment: environment) == nil)
      item.decision = bed.approval("card")
      #expect(MacInboxApprovalCell.inlineSummary(for: item, environment: environment) != nil)
      item.phase = .resolving
      #expect(MacInboxApprovalCell.inlineSummary(for: item, environment: environment) == nil)
    }

    @Test("A hosted decision grows for review, keeps typed answers across refresh and shrinks")
    func fittedForm() async throws {
      let bed = try InboxTestBed()
      let field = FormField(key: "name", title: "Name", kind: .text, required: false)
      let card = DecisionCard(
        id: "form", carryingSessionId: "session", title: "Who?", detail: "Details",
        kind: .form(fields: [field]))
      let item = bed.item("request", kind: .question, decision: card)
      let model = InboxModel(InboxViewState(items: [item]))
      let screen = OffscreenWindow(
        model.makeView(actions: bed.actions, store: bed.store),
        width: 720, height: 800)
      defer { screen.close() }
      let cell = try #require(screen.allViews.compactMap { $0 as? MacInboxExpandedCell }.first)
      let collapsed = cell.bounds.height
      try screen.clickElement("inbox-decision-review-form")
      await screen.settleTasks()
      #expect(cell.bounds.height > collapsed)
      let input = try #require(screen.textFields.first { $0.isDescendant(of: cell) })
      try screen.replaceText(in: input, with: "A")
      let editor = try #require(input.currentEditor())
      model.state.items[0].preview = "Updated"
      await screen.settleTasks()
      #expect(screen.window.firstResponder === editor)
      try screen.type("da")
      #expect(input.stringValue == "Ada")
      try screen.clickElement("inbox-decision-collapse-form")
      await screen.settleTasks()
      #expect(cell.bounds.height == collapsed)
      #expect(bed.log.entries.isEmpty)
    }

    @Test("A hosted automation failure refits for reason changes and column resizing")
    func fittedFailure() async throws {
      let bed = try InboxTestBed()
      var item = bed.item("run", kind: .automationFailure)
      item.automationFailure = InboxAutomationFailure(
        automationID: "a", name: "Run", reason: "Short")
      let model = InboxModel(InboxViewState(items: [item]))
      let screen = OffscreenWindow(
        model.makeView(actions: bed.actions, store: bed.store),
        width: 920, height: 800)
      defer { screen.close() }
      let cell = try #require(screen.allViews.compactMap { $0 as? MacInboxExpandedCell }.first)
      let host = try #require(cell.subviews.first)
      let initial = cell.bounds.height
      model.state.items[0].automationFailure?.reason = String(
        repeating: "A longer reason. ", count: 30)
      await screen.settleTasks()
      let expanded = cell.bounds.height
      #expect(expanded > initial)
      screen.window.setContentSize(CGSize(width: 450, height: 800))
      await screen.settleTasks()
      #expect(cell.bounds.height > expanded)
      #expect(host.frame == cell.bounds)
      #expect(host.frame.height.rounded() == host.frame.height)
      model.state.items[0] = item
      await screen.settleTasks()
      #expect(host.frame.height == initial)
      try screen.clickElement("inbox-automation-failure-run")
      #expect(bed.log.entries == ["read run"])
    }

    @Test("A live refresh preserves the active reply editor and its draft")
    func refreshedDraft() throws {
      let bed = try InboxTestBed()
      var message = bed.item("selected")
      message.canReply = true
      var state = InboxViewState(items: [message, bed.item("other", age: 90)])
      state.now = bed.now
      let model = InboxModel(state)
      let screen = OffscreenWindow(
        model.makeView(actions: bed.actions, store: bed.store),
        width: 820, height: 700)
      defer { screen.close() }
      let reply = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }
          .first { $0.accessibilityIdentifier() == "inbox-reply-selected" })
      #expect(reply.placeholderString == "Reply to Title selected")
      try screen.replaceText(in: reply, with: "Please jk/")
      let responder = try #require(reply.currentEditor())
      #expect(screen.window.firstResponder === responder)
      #expect(reply.stringValue == "Please jk/")
      model.state.items[1].preview = "Changed"
      model.state.items.insert(bed.item("earlier", age: 1), at: 0)
      screen.settle()
      #expect(screen.window.firstResponder === responder)
      try screen.type(" review")
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries == ["reply selected [Please jk/ review]"])
    }

    @Test("Independent feed actions keep their buttons as the Inbox footer changes height")
    func paging() throws {
      let bed = try InboxTestBed()
      var state = InboxViewState(items: [bed.item("one")])
      state.now = bed.now
      state.hasMoreSuggestions = true
      let model = InboxModel(state)
      var actions = bed.actions
      actions.loadMoreSuggestions = { bed.log.record("suggestions") }
      actions.loadMoreAutomations = { bed.log.record("automations") }
      let screen = OffscreenWindow(
        model.makeView(actions: actions, store: bed.store),
        width: 640, height: 820)
      defer { screen.close() }
      let footer = try #require(screen.allViews.compactMap { $0 as? InboxPagingCell }.first)
      let initialHeight = footer.bounds.height
      func button(_ id: String) -> NSButton? {
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == id }
      }
      let suggestions = try #require(button("inbox-load-more-suggestions"))
      try screen.click(suggestions)
      model.state.isLoadingMoreSuggestions = true
      model.state.hasMoreAutomations = true
      screen.settle()
      #expect(footer.bounds.height > initialHeight)
      #expect(button("inbox-load-more-suggestions") === suggestions)
      #expect(!suggestions.isEnabled)
      try screen.click(try #require(button("inbox-check-more-automations")))
      #expect(bed.log.entries == ["suggestions", "automations"])
      model.state.hasMoreSuggestions = false
      screen.settle()
      #expect(button("inbox-load-more-suggestions") == nil)
      #expect(footer.bounds.height == initialHeight)
    }

    @Test("A newer item preserves the visible summary and the reader's offset")
    func arrival() throws {
      let bed = try InboxTestBed()
      let items = (0..<180).map { bed.item("row-\($0)", age: Double(8 + $0)) }
      var state = InboxViewState(items: items)
      state.now = bed.now
      let model = InboxModel(state)
      let screen = OffscreenWindow(
        model.makeView(actions: bed.actions, store: bed.store), width: 840,
        height: 570)
      defer { screen.close() }
      let table = try #require(screen.list)
      table.scrollRowToVisible(114)
      screen.settle()
      let visible = table.rows(in: table.visibleRect)
      let index = visible.location + 1
      let button = try #require(
        table.view(atColumn: 0, row: index, makeIfNecessary: false) as? MacInboxSummaryButton)
      let id = try #require(button.itemID)
      let original = table.rect(ofRow: index).minY - table.visibleRect.minY
      model.state.items.insert(bed.item("incoming", age: 1), at: 0)
      screen.settle()
      let moved = try #require(
        screen.allViews.compactMap { $0 as? MacInboxSummaryButton }.first { $0.itemID == id })
      let newIndex = table.row(for: moved)
      #expect(abs(table.rect(ofRow: newIndex).minY - table.visibleRect.minY - original) < 1)
    }
  }
  extension MacInboxTableTests {
    @Test("The expanded read-only row offers actions and yields to a decision for the same item")
    func replyActions() throws {
      let bed = try InboxTestBed()
      let model = InboxModel(InboxViewState(items: [bed.item("notice")]))
      let screen = OffscreenWindow(
        model.makeView(actions: bed.actions, store: bed.store),
        width: 640, height: 760)
      defer { screen.close() }
      let detail = try #require(screen.allViews.compactMap { $0 as? MacInboxReplyCell }.first)
      let buttons = screen.allViews.compactMap { $0 as? NSButton }
      let open = try #require(buttons.first { $0.accessibilityIdentifier() == "inbox-open-notice" })
      let send = try #require(buttons.first { $0.accessibilityIdentifier() == "inbox-send-notice" })
      #expect(send.isHiddenOrHasHiddenAncestor)
      try screen.click(open)
      let read = try #require(detail.menu?.items.first { $0.title == "Mark as read" })
      #expect(NSApp.sendAction(try #require(read.action), to: read.target, from: read))
      #expect(bed.log.entries == ["open notice", "read notice"])
      model.state.items[0].isUnread = false
      screen.settle()
      #expect(detail.menu?.items.map(\.title) == ["Open session"])
      model.state.items[0] = bed.item("notice", kind: .approval, decision: bed.approval("gate"))
      screen.settle()
      #expect(!screen.allViews.contains { $0 is MacInboxReplyCell })
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries.last == "respond gate \(DecisionResponse.approve.summary)")
    }

    @Test("The native reply editor follows the current shortcut and preserves whitespace")
    func replyKeys() throws {
      let bed = try InboxTestBed()
      var item = bed.item("message")
      item.canReply = true
      let screen = bed.screen(items: [item])
      defer { screen.close() }
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }
          .first { $0.accessibilityIdentifier() == "inbox-reply-message" })
      let send = try #require(
        screen.allViews.compactMap { $0 as? NSButton }
          .first { $0.accessibilityIdentifier() == "inbox-send-message" })
      try screen.replaceText(in: field, with: "  ")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(!send.isEnabled && bed.log.entries.isEmpty)
      try screen.replaceText(in: field, with: " Reply ")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(bed.log.entries == ["reply message [ Reply ]"])
      bed.store.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
      screen.settle()
      let height = field.bounds.height
      try screen.press(keyCode: 36, characters: "\r")
      try screen.type("again")
      screen.settle()
      #expect(field.bounds.height > height)
      #expect(bed.log.entries.count == 1)
      try screen.press(keyCode: 36, characters: "\r", modifiers: .command)
      #expect(bed.log.entries.last == "reply message [ Reply \nagain]")
    }

    @Test(
      "An in-flight reply blocks sending and opening, retains failures and clears after success")
    func replyPhases() async throws {
      let bed = try InboxTestBed()
      var message = bed.item("one")
      message.canReply = true
      message.fullText = "Long **reply**"
      let model = InboxModel(InboxViewState(items: [message]))
      let screen = OffscreenWindow(
        model.makeView(actions: bed.actions, store: bed.store),
        width: 640, height: 760)
      defer { screen.close() }
      let detail = try #require(screen.allViews.compactMap { $0 as? MacInboxReplyCell }.first)
      let input = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }
          .first { $0.accessibilityIdentifier() == "inbox-reply-one" })
      func button(_ key: String) throws -> NSButton {
        try #require(
          screen.allViews.compactMap { $0 as? NSButton }
            .first { $0.accessibilityIdentifier() == "inbox-\(key)-one" })
      }
      let full = try button("full-reply")
      let send = try button("send")
      let open = try button("open")
      #expect(!full.isHidden && !send.isEnabled)
      try screen.replaceText(in: input, with: "draft")
      try screen.click(send)
      #expect(bed.log.entries == ["reply one [draft]"])
      model.state.items[0].reply = .sending
      await screen.settleTasks()
      #expect(!send.isEnabled && !open.isEnabled && !input.isEnabled)
      #expect(detail.menu?.items.first?.isEnabled == false)
      model.state.items[0].reply = .failed(message: "Try again")
      screen.settle()
      #expect(input.stringValue == "draft" && send.isEnabled && open.isEnabled)
      try screen.replaceText(in: input, with: "retry")
      #expect(bed.log.entries.contains("edited one"))
      model.state.items[0].reply = .sent
      await screen.settleTasks()
      #expect(full.isHidden && send.isHiddenOrHasHiddenAncestor)
      model.state.items[0].reply = .idle
      await screen.settleTasks()
      #expect(input.stringValue.isEmpty && !send.isEnabled)
    }
  }
#endif
