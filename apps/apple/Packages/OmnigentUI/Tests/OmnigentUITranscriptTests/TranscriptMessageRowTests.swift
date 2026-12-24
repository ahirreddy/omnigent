import enum OmnigentCoreFFI.ActivityKind
import enum OmnigentCoreFFI.AttachmentKind
import enum OmnigentCoreFFI.FailureRecovery
import enum OmnigentCoreFFI.RowRole
import enum OmnigentCoreFFI.TurnStatus
import struct OmnigentCoreFFI.Activity
import struct OmnigentCoreFFI.Attachment
import struct OmnigentCoreFFI.DetailSection
import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport
#endif

@Suite("Message actions, find and design requests")
@MainActor
struct MessageActionRowTests {
  private let forking = ConversationActions(
    forkFrom: { _ in },
    messageURL: { URL(string: "https://omnigent.example.com/c/s?message=\($0.id)") })

  private func kinds(_ row: Row, _ actions: ConversationActions) -> [MessageActionItem.Kind] {
    MessageActionItem.items(for: row, actions: actions).map(\.kind)
  }

  @Test("Settled answers offer Copy, Fork and Copy link; fork obeys settlement and availability")
  func answerAndForkRules() {
    let answer = Row(id: "a1", role: .assistant, text: "Done.", responseId: "resp_1")
    let items = MessageActionItem.items(for: answer, actions: forking)
    #expect(items.map(\.kind) == [.copy, .fork, .link])
    #expect(!kinds(answer, ConversationActions()).contains(.fork))
    var streaming = answer
    streaming.isStreaming = true
    var preview = answer
    preview.isEphemeral = true
    var unanchored = answer
    unanchored.responseId = nil
    let user = Row(id: "u1", role: .user, text: "Hi", responseId: "turn_1")
    for row in [streaming, preview, unanchored, user] {
      #expect(!kinds(row, forking).contains(.fork), "\(row.id)")
    }

    var refused = ConversationActions()
    refused.forkUnavailableReason = "Only the owner can fork this session"
    let fork = MessageActionItem.items(for: answer, actions: refused).first { $0.kind == .fork }
    #expect(fork?.unavailableReason == "Only the owner can fork this session")
    #expect(ConversationActions().menuSignature != refused.menuSignature)
  }

  @Test("Edit and resend applies only to viewer's own settled non-empty prompt")
  func editAndResend() {
    var edited: [String] = []
    var actions = ConversationActions()
    actions.editSentMessage = { edited.append($0.text) }
    actions.viewerID = "ada"
    let mine = Row(id: "u1", role: .user, text: "Fix it", author: "ada")
    let items = MessageActionItem.items(for: mine, actions: actions)
    #expect(items.map(\.kind) == [.copy, .edit])
    items[1].perform()
    #expect(edited == ["Fix it"])
    #expect(kinds(Row(id: "u2", role: .user, text: "Hi"), actions).contains(.edit))

    var pending = mine
    pending.isEphemeral = true
    for row in [
      pending, Row(id: "u3", role: .user, text: "Hi", author: "grace"),
      Row(id: "u4", role: .user, text: "  "),
      Row(id: "a1", role: .assistant, text: "Done.", responseId: "resp_1"),
    ] {
      #expect(!kinds(row, actions).contains(.edit), "\(row.id)")
    }
    let forwarded = actions.forwarding(to: { actions })
    #expect(kinds(mine, forwarded) == [.copy, .edit])
  }

  @Test("Reply and Ask in side chat quote settled non-empty messages when host offers them")
  func quoteItems() {
    var replied: [String] = []
    var asked: [String] = []
    var actions = ConversationActions()
    actions.replyWithSelection = { replied.append($0) }
    actions.askInSideChat = { asked.append($0) }
    let row = Row(id: "a1", role: .assistant, text: "  Done.\n", responseId: "resp_1")
    let items = MessageActionItem.quoteItems(for: row, actions: actions)
    #expect(items.map(\.kind) == [.reply, .askSideChat])
    for item in items { item.perform() }
    #expect(replied == ["Done."] && asked == ["Done."])
    var streaming = row
    streaming.isStreaming = true
    #expect(MessageActionItem.quoteItems(for: streaming, actions: actions).isEmpty)
    #expect(MessageActionItem.quoteItems(for: row, actions: ConversationActions()).isEmpty)
  }

  @Test("Message links resolve by item or response ID across history prepends in chat and CLI")
  func linkedMessagesAndPrepend() {
    let memo = TranscriptLayoutMemo()
    var state = TranscriptMemoTests.conversation(rows: TranscriptMemoTests.rows)
    state.turnDurations = ["r1": 1]
    for isCLI in [false, true] {
      var model = TranscriptTableModel()
      _ = model.replaceRows(memo.tableRows(for: state, isCLI: isCLI, offersOlder: true))
      var older = state
      older.rows.insert(Row(id: "earlier", role: .user, text: "Earlier"), at: 0)
      older.revision += 1
      let extended = memo.tableRows(for: older, isCLI: isCLI, offersOlder: true)
      let entries = memo.entries(for: older)
      for (message, target) in [
        ("u1", "u1"), ("earlier", "earlier"), ("r1", "a1"), ("r2", "a2"), ("absent", nil),
      ] {
        let found = model.directMessageID(message, in: extended)
        #expect((found ?? TranscriptFocus.entryID(forMessage: message, in: entries)) == target)
      }
      _ = model.replaceRows(extended)
      #expect(model.directMessageID("earlier", in: extended) == "earlier")
    }
  }

  @Test("Find matches text, attachments and tool details while preserving selection across prepends")
  func findInTranscript() {
    let rows = [
      Row(id: "a", role: .user, text: "CAFÉ"),
      Row(
        id: "b", role: .assistant, attachments: [.init(id: "file", kind: .file, title: "cafe.txt")]),
      Row(
        id: "c", role: .tool,
        activity: .init(
          kind: .toolCall, title: "Read",
          details: [.init(id: "result", title: "Output", text: "café")])),
      Row(id: "d", role: .tool, text: "Cafe", isActivityOnly: true),
    ]
    let found = TranscriptFind.matchingRows(rows, query: "cafe")
    #expect(found == ["a", "b", "c"])
    let find = TranscriptFind()
    find.show()
    find.query = "cafe"
    find.accept(found, for: find.query)
    #expect(find.selected == "a")
    find.step(forward: false)
    #expect(find.selected == "c")
    find.accept(["older"] + found, for: find.query)
    #expect(find.selected == "c")
    find.step(forward: true)
    #expect(find.selected == "older")
    find.accept([], for: "stale")
    #expect(find.matches.count == 4)
    find.close()
    #expect(find.matches.isEmpty && find.selected == nil)
  }

  @Test("Design request parser reads only the last generated block and formats subjects")
  func designRequestParsing() throws {
    func element(_ fields: [String], asking request: String) -> String {
      let block = ["[Design Mode \u{2014} modify this element in the browser preview]"] + fields
      return "\(request)\n\n---\n\(block.joined(separator: "\n"))\n---"
    }
    let quoted = element(["Element: <h1>", "CSS selector: h1", "Text: \"Old\""], asking: "Earlier")
    let nested = element(
      ["Element: <CheckoutButton>", "CSS selector: button.primary"], asking: "\(quoted)\n\nNow")
    let parsed = try #require(DesignRequest.parse(nested))
    #expect(parsed.element == "button.primary" && parsed.component == "CheckoutButton")
    #expect(parsed.subject == "<CheckoutButton> button.primary")
    #expect(DesignRequest.parse("Please fix the build") == nil)
  }
}

#if os(macOS)
  @Suite("Transcript messages, attachments and failure recovery", .serialized)
  @MainActor
  struct TranscriptMessageRowTests {
    private typealias Fixture = TranscriptFixture

    init() {
      SystemSideEffects.reset()
    }

    private var copied: String? { SystemSideEffects.pasteboard.string(forType: .string) }

    private func message(
      _ row: Row, decoration: MessageDecoration = MessageDecoration(),
      actions: ConversationActions = ConversationActions()
    ) -> OffscreenWindow<NSView> {
      transcriptScreen(
        { context in MessageRowView(row: row, decoration: decoration).makeView(in: context) },
        actions: actions)
    }

    @Test("Message context menu runs Copy, Fork, Copy Link and Edit and Resend")
    func contextMenuAndPinnedActions() throws {
      var forked: [String] = []
      var actions = ConversationActions()
      actions.forkFrom = { forked.append($0.id) }
      actions.messageURL = { URL(string: "https://example.com/c?message=\($0.id)") }
      let view = message(Fixture.answer("a", "Body"), actions: actions)
      defer { view.close() }
      let menu = try #require(try view.firstContextMenu())
      #expect(
        menu.items.map(\.title).filter { !$0.isEmpty } == [
          "Copy", "Fork from Here\u{2026}", "Copy Link", "Share", "Copy Message ID",
        ])
      try view.choose("Copy", in: menu)
      #expect(copied == "Body")
      try view.choose("Fork from Here\u{2026}", in: menu)
      #expect(forked == ["a"])
      try view.choose("Copy Link", in: menu)
      #expect(copied == "https://example.com/c?message=a")

      var edited: [String] = []
      var editActions = ConversationActions()
      editActions.editSentMessage = { edited.append($0.text) }
      let reply = message(Fixture.questionReply("u"), actions: editActions)
      defer { reply.close() }
      let replyMenu = try #require(try reply.firstContextMenu())
      try reply.choose("Edit and Resend", in: replyMenu)
      #expect(edited == ["\u{21AA} Re: Color?\nBlue\n\nLarge"])

      var refused = ConversationActions()
      refused.forkUnavailableReason = "Only the owner can fork"
      let refusedView = message(Fixture.answer("a"), actions: refused)
      defer { refusedView.close() }
      let refusedMenu = try #require(try refusedView.firstContextMenu())
      let forkItem = try #require(refusedMenu.items.first { $0.title.hasPrefix("Fork from Here") })
      #expect(!forkItem.isEnabled)
    }

    @Test("Streaming, preparing, interrupted and unsupported messages reflect their state")
    func messageRowStatesAndUnsupported() async throws {
      let preparing = message(Row(id: "a", role: .assistant, isStreaming: true))
      defer { preparing.close() }
      #expect(try preparing.shows("Preparing a reply"))
      let streaming = message(Row(id: "a", role: .assistant, text: "Part", isStreaming: true))
      defer { streaming.close() }
      #expect(try streaming.shows("Part") && streaming.shows("Responding"))
      let interrupted = message(Row(id: "m", role: .assistant, text: "Cut off", interrupted: true))
      defer { interrupted.close() }
      #expect(try interrupted.shows("Interrupted"))

      let details = [DetailSection(id: "d", title: "Raw", text: "Inner text")]
      let unsupported = message(
        Row(
          id: "u", role: .assistant, text: "Hi",
          activity: Activity(kind: .unknown, title: "Audio", details: details)))
      defer { unsupported.close() }
      #expect(try unsupported.shows("Audio \u{00B7} not shown in this app") && !unsupported.shows("Inner text"))
      restKeyboard(unsupported)
      let frame = try #require(unsupported.controlFrames.last)
      try unsupported.click(CGPoint(x: frame.midX, y: frame.midY))
      try await letTasksRun(unsupported)
      #expect(try unsupported.shows("Inner text"))
    }

    @Test("Attachment chips open through the host and long prompts toggle collapsed state")
    func attachmentsAndLongPrompt() throws {
      var opened: [String] = []
      var actions = ConversationActions()
      actions.openAttachment = { opened.append($0.id) }
      let attachment = Attachment(
        id: "f", kind: .file, title: "notes.pdf", reference: "file-1", mimeType: "application/pdf")
      let view = transcriptScreen(
        { context in AttachmentStrip(attachments: [attachment]).makeView(in: context) },
        actions: actions)
      defer { view.close() }
      try view.clickControl(at: 0)
      #expect(opened == ["f"])

      let text = String(repeating: "a", count: UserPrompt.collapseThreshold + 5)
      let prompt = transcriptScreen(
        { context in UserPromptBody(text: text).makeView(in: context) }, height: 4_000)
      defer { prompt.close() }
      let expand = UserPrompt.expandTitle(text)
      #expect(try prompt.shows(expand))
      try prompt.clickControl(at: 0)
      #expect(try prompt.shows("Collapse prompt"))
      try prompt.clickControl(at: 0)
      #expect(try prompt.shows(expand))
    }

    private func errorRow(
      code: String? = nil, remediation: String? = nil, extra: [DetailSection] = [],
      recovery: FailureRecovery? = nil, status: String? = nil
    ) -> Row {
      var details = extra
      if let code { details.append(DetailSection(id: "code", title: "Code", text: code)) }
      if let remediation {
        details.append(DetailSection(id: "remediation", title: "Fix", text: remediation))
      }
      details.append(DetailSection(id: "cause", title: "Cause", text: "The cause"))
      let activity = Activity(
        kind: .error, title: "Turn failed", summary: "The message", status: status,
        details: details, isFailure: true, recovery: recovery)
      return Row(id: "row", role: .tool, activity: activity)
    }

    private func errorButton(_ id: String, in card: MacErrorActivity) throws -> NSButton {
      try #require(
        card.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "error-\(id)-row"
        })
    }

    @Test("Native error cards run retry, fork, recovery command copy and folded diagnostics")
    func nativeErrorRecovery() async throws {
      var retried: [Row] = []
      var forks: [Bool] = []
      var actions = ConversationActions()
      actions.retryFailedTurn = { retried.append($0) }
      actions.forkToRecover = { forks.append($0) }
      var row = errorRow(
        code: "workspace_missing", remediation: "recover",
        extra: [.init(id: "trace", title: "Trace", text: "Frame one")], recovery: .resume)
      row.text = "Raw failure"
      let screen = try await textTableScreen([row], actions: actions)
      defer { screen.close() }
      let controller = try tableController(of: screen)
      let index = try #require(controller.model.index(of: row.id))
      let cell = try #require(controller.realizedCell(at: index) as? MacActivityDisclosureCell)
      let card = try #require(cell.content as? MacErrorActivity)
      try screen.click(errorButton("retry", in: card))
      try screen.click(errorButton("fork", in: card))
      #expect(retried == [row] && forks == [true])
      try screen.click(errorButton("copy-recovery", in: card))
      #expect(copiedText() == "recover")
      let diagnostics = try errorButton("diagnostics", in: card)
      let closed = cell.idealHeight
      try screen.click(diagnostics)
      #expect(await screen.waitUntil { controller.model.height(at: index) > closed })
      #expect(try screen.shows("Frame one"))
      #expect(diagnostics.accessibilityPerformPress())
      #expect(await screen.waitUntil { controller.model.height(at: index) == closed })
    }

    @Test("Native sign-in fetches code, expires cleanly, and ignores in-flight results after reuse")
    func nativeSignInAndReuse() async throws {
      var outcomes: [SignInOutcome] = [.opened(code: "ABCD"), .notPending]
      var actions = ConversationActions()
      actions.openSignIn = { outcomes.removeFirst() }
      let row = errorRow(code: "databricks_sign_in_pending")
      let screen = try await textTableScreen([row], actions: actions)
      defer { screen.close() }
      let card = try #require(screen.allViews.compactMap { $0 as? MacErrorActivity }.first)
      let link = try errorButton("sign-in", in: card)
      let copy = try errorButton("sign-in-code", in: card)
      try screen.click(link)
      #expect(await screen.waitUntil { !copy.isHidden && link.isEnabled })
      try screen.click(copy)
      #expect(copiedText() == "ABCD")
      try screen.click(link)
      #expect(await screen.waitUntil { copy.isHidden && link.isEnabled })

      var pending: CheckedContinuation<SignInOutcome, Never>?
      defer { pending?.resume(returning: .notPending) }
      var finished = false
      var staleActions = ConversationActions()
      staleActions.openSignIn = {
        defer { finished = true }
        return await withCheckedContinuation { pending = $0 }
      }
      let reuseScreen = try await textTableScreen(
        [errorRow(code: "databricks_sign_in_pending", recovery: .continue)], actions: staleActions)
      defer { reuseScreen.close() }
      let reuseCard = try #require(reuseScreen.allViews.compactMap { $0 as? MacErrorActivity }.first)
      let reuseLink = try errorButton("sign-in", in: reuseCard)
      let reuseCopy = try errorButton("sign-in-code", in: reuseCard)
      #expect(reuseLink.accessibilityPerformPress())
      try #require(await reuseScreen.waitUntil { pending != nil })
      let continuation = try #require(pending)
      pending = nil
      reuseCard.show(
        Row(
          id: "other", role: .tool,
          activity: errorRow(code: "databricks_sign_in_pending", status: "info").activity),
        width: 380)
      continuation.resume(returning: .opened(code: "OLD"))
      #expect(await reuseScreen.waitUntil { finished })
      #expect(reuseLink.isEnabled && reuseCopy.isHidden)
    }

    @Test("Answered decision receipts transition from streaming to native, mount plans lazily, and open session tags")
    func answeredDecisionReceipts() async throws {
      func receipt(_ details: [DetailSection], title: String = "Questions answered") -> Row {
        var row = Fixture.activityRow(
          .answeredDecision, id: "item:answer", title: title, status: "submitted", details: details)
        row.agent = "claude-native-ui"
        return row
      }

      var streaming = receipt([.init(id: "question-0", title: "When?", text: "After review")])
      streaming.isStreaming = true
      let conversation = LiveConversation(.init(header: Fixture.header, rows: [streaming]))
      let settleScreen = transcriptScreen(
        { context in
          TableTranscriptHost(conversation: conversation, actions: ConversationActions()).makeView(
            in: context)
        }, width: textCellWidth)
      defer { settleScreen.close() }
      try await letTasksRun(settleScreen)
      let settleController = try tableController(of: settleScreen)
      let settleIndex = try #require(settleController.model.index(of: streaming.id))
      #expect(settleController.realizedCell(at: settleIndex)?.kind == .hosted(.activity))
      conversation.state.rows[0].isStreaming = false
      conversation.state.revision += 1
      #expect(
        await settleScreen.waitUntil {
          settleController.realizedCell(at: settleIndex) is MacAnsweredDecisionCell
        })

      let planRow = receipt(
        [.init(id: "plan", title: "Plan", text: "## Restore session\n\nCheck the **account**.")],
        title: "Plan approved")
      let planScreen = try await textTableScreen([planRow])
      defer { planScreen.close() }
      let planController = try tableController(of: planScreen)
      let planIndex = try #require(planController.model.index(of: planRow.id))
      let card = try #require(planController.realizedCell(at: planIndex) as? MacAnsweredDecisionCell)
      let control = try #require(
        planScreen.drawnViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "answered-plan-\(planRow.id)"
        })
      let closed = card.idealHeight
      try planScreen.click(control)
      #expect(
        try await planScreen.waitUntil {
          try planScreen.shows("Restore session") && card.idealHeight > closed
        })
      #expect(control.accessibilityPerformPress())
      planScreen.settle()
      #expect(card.idealHeight == closed)
      #expect(try !planScreen.shows("Restore session"))

      let session = AnswerSession(id: "child", title: "Review", isSubagent: true)
      let tag = AnswerSessionTag(session: session, existing: [])
      let value = AnswerSessionTag.expand("Ask @Review first.", tags: [tag])
      var opened: [String] = []
      let tagScreen = try await textTableScreen(
        [receipt([.init(id: "question-0", title: "Who?", text: value)])],
        actions: .init(openSession: { opened.append($0) }))
      defer { tagScreen.close() }
      let tagController = try tableController(of: tagScreen)
      let answerIndex = try #require(tagController.model.index(of: "item:answer"))
      let tagCard = try #require(
        tagController.realizedCell(at: answerIndex) as? MacAnsweredDecisionCell)
      let bounds = tagCard.convert(tagCard.bounds, to: tagScreen.host)
      let frame = try #require(
        tagScreen.controlFrames.first { bounds.contains(CGPoint(x: $0.midX, y: $0.midY)) })
      try tagScreen.click(CGPoint(x: frame.midX, y: frame.midY))
      #expect(opened == [session.id])
    }

    @Test("Flash timers replace cleanly, reasoning duration persists, and output catches up after scroll")
    func timersReasoningAndScrollCatchup() async throws {
      let focus = TranscriptFocus()
      focus.flashDuration = .milliseconds(30)
      focus.flash("one")
      #expect(focus.flashedRowID == "one")
      for _ in 0..<200 where focus.flashedRowID != nil {
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(focus.flashedRowID == nil)
      focus.flash("two")
      focus.flashDuration = .seconds(60)
      focus.flash("three")
      try await Task.sleep(for: .milliseconds(60))
      #expect(focus.flashedRowID == "three")

      let disclosures = TranscriptDisclosures()
      var thought = Fixture.activityRow(.reasoning, isStreaming: true)
      var live = TranscriptReasoningState(disclosures: disclosures)
      live.show(thought)
      #expect(live.duration == nil)
      thought.isStreaming = false
      var settled = TranscriptReasoningState(disclosures: disclosures)
      settled.show(thought)
      let elapsed = try #require(settled.duration)
      live.show(thought)
      #expect(live.duration == elapsed)
      disclosures.reset()
      live.show(thought)
      #expect(live.duration == nil)

      let rows = (0..<10).flatMap { index in
        [Fixture.user("u\(index)"), Fixture.answer("a\(index)")]
      }
      let conversation = LiveConversation(
        ConversationViewState(header: Fixture.header, rows: rows))
      let host = DockedTranscriptHost(
        conversation: conversation, pane: TranscriptPane(width: 500, dock: 68), list: .table)
      let screen = transcriptScreen({ host.makeView(in: $0) }, width: 500, height: 300)
      defer { screen.close() }
      try await letOpeningEnd(screen)
      let driver = TranscriptScrollDriver(screen: screen)
      let scroll = try #require(driver.scrollView)
      let reading = driver.offset
      screen.liveScroll(scroll, began: true)
      conversation.append(Fixture.answer("late", "One more line"))
      try await letTasksRun(screen, milliseconds: 200)
      #expect(driver.offset == reading)
      screen.liveScroll(scroll, began: false)
      #expect(await screen.waitUntil { driver.offset > reading + 10 })
    }
  }
#endif
