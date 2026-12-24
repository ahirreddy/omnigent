#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private typealias DecisionCard = OmnigentUIComponents.DecisionCard
  private typealias Attachment = OmnigentCoreFFI.Attachment

  @Suite("Transcript messages, errors, receipts and activities", .serialized)
  @MainActor struct TranscriptMessagesAndErrorsTests {
    private typealias Fix = TranscriptFixture
    init() { SystemSideEffects.reset() }
    private func errorRow(
      code: String? = nil, remediation: String? = nil, extra: [DetailSection] = [],
      recovery: FailureRecovery? = nil, status: String? = nil
    ) -> Row {
      var details = extra
      if let code { details.append(detailSection("code", code)) }
      if let remediation { details.append(detailSection("remediation", remediation)) }
      details.append(detailSection("cause", "The cause"))
      return Fix.activityRow(
        .error, title: "Turn failed", summary: "The message", status: status, details: details,
        isFailure: true, recovery: recovery)
    }
    private func errorButton(_ id: String, in card: MacErrorActivity) throws -> NSButton {
      try #require(
        card.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "error-\(id)-row"
        })
    }
    private func receipt(_ details: [DetailSection], title: String = "Questions answered") -> Row {
      var row = Fix.activityRow(
        .answeredDecision, id: "item:answer", title: title, status: "submitted", details: details)
      row.agent = "claude-native-ui"
      return row
    }

    @Test func messageMenusAttachmentsAndTimers() async throws {
      let log = HostLog()
      var actions = ConversationActions()
      (actions.forkFrom, actions.editSentMessage, actions.openAttachment) = (
        { log.add("fork:\($0.id)") }, { log.add("edit:\($0.text)") }, { log.add("attach:\($0.id)") }
      )
      actions.messageURL = { URL(string: "https://example.com/c?message=\($0.id)") }
      try await withSlot(
        MessageRowView(row: Fix.answer("a", "Body"), decoration: MessageDecoration())
          .makeView(in: NativeViewContext().setting(\.conversationActions, actions))
      ) { win in
        @MainActor func showRow(_ row: Row, actions: ConversationActions = actions) {
          win.show(
            MessageRowView(row: row, decoration: MessageDecoration())
              .makeView(in: NativeViewContext().setting(\.conversationActions, actions)))
        }
        let menu = try #require(try win.firstContextMenu())
        #expect(
          menu.titles == [
            "Copy", "Fork from Here\u{2026}", "Copy Link", "Share", "Copy Message ID",
          ])
        for title in ["Copy", "Fork from Here\u{2026}", "Copy Link"] {
          try win.choose(title, in: menu)
        }
        #expect(log.take() == ["fork:a"] && copiedText() == "https://example.com/c?message=a")
        showRow(Fix.questionReply("u"))
        try win.choose("Edit and Resend", in: try #require(try win.firstContextMenu()))
        #expect(log.take() == ["edit:\u{21AA} Re: Color?\nBlue\n\nLarge"])
        var refused = ConversationActions()
        refused.forkUnavailableReason = "Only the owner"
        showRow(Fix.answer("a"), actions: refused)
        let refusedMenu = try #require(try win.firstContextMenu())
        let forkItem = try #require(refusedMenu.items.first { $0.title.hasPrefix("Fork") })
        #expect(!forkItem.isEnabled)
        for (row, expected) in [
          (Row(id: "a", role: .assistant, isStreaming: true), ["Preparing a reply"]),
          (
            Row(id: "a", role: .assistant, text: "Part", isStreaming: true), ["Part", "Responding"]
          ), (Row(id: "m", role: .assistant, text: "Cut off", interrupted: true), ["Interrupted"]),
        ] {
          showRow(row)
          for text in expected { try win.expectShows(text) }
        }
        let unk = Row(
          id: "u", role: .assistant, text: "Hi",
          activity: Activity(
            kind: .unknown, title: "Audio", details: [detailSection("d", "Inner text")]))
        showRow(unk)
        try win.expectShows("Audio \u{00B7} not shown in this app", hidden: ["Inner text"])
        win.window.makeFirstResponder(nil)
        win.settle()
        try win.clickLastControl()
        try await letTasksRun(win)
        try win.expectShows("Inner text")
        let file = Attachment(
          id: "f", kind: .file, title: "notes.pdf", reference: "file-1", mimeType: "application/pdf"
        )
        win.window.setContentSize(NSSize(width: win.host.bounds.width, height: 4_000))
        win.show(
          AttachmentStrip(attachments: [file]).makeView(
            in: NativeViewContext().setting(\.conversationActions, actions)))
        try win.clickControl(at: 0)
        #expect(log.take() == ["attach:f"])
        let longText = String(repeating: "a", count: UserPrompt.collapseThreshold + 5)
        win.show(UserPromptBody(text: longText).makeView(in: .init()))
        let expand = UserPrompt.expandTitle(longText)
        try win.expectShows(expand)
        try win.clickControl(at: 0)
        try win.expectShows("Collapse prompt")
        try win.clickControl(at: 0)
        try win.expectShows(expand)
      }
    }

    @Test func flashReasoningScrollCatchupAndReceipts() async throws {
      let focus = TranscriptFocus()
      focus.flashDuration = .milliseconds(30)
      focus.flash("one")
      for _ in 0..<200 where focus.flashedRowID != nil {
        try await Task.sleep(for: .milliseconds(5))
      }
      let cleared = focus.flashedRowID == nil
      focus.flash("two")
      focus.flashDuration = .seconds(60)
      focus.flash("three")
      try await Task.sleep(for: .milliseconds(60))
      let disclosures = TranscriptDisclosures()
      var liveThought = Fix.activityRow(.reasoning, isStreaming: true)
      var liveState = TranscriptReasoningState(disclosures: disclosures)
      liveState.show(liveThought)
      let liveDur = liveState.duration
      liveThought.isStreaming = false
      var settledState = TranscriptReasoningState(disclosures: disclosures)
      settledState.show(liveThought)
      let elapsed = try #require(settledState.duration)
      liveState.show(liveThought)
      let reusedDur = liveState.duration
      disclosures.reset()
      liveState.show(liveThought)
      #expect(
        cleared && focus.flashedRowID == "three" && liveDur == nil && reusedDur == elapsed
          && liveState.duration == nil)
      let catchupConv = LiveConversation.of(
        (0..<10).flatMap { [Fix.user("u\($0)"), Fix.answer("a\($0)")] })
      try await withWindow(
        TableTranscriptHost(conversation: catchupConv, actions: .init()).makeView(), width: 500,
        height: 232
      ) { win in
        try await letOpeningEnd(win)
        let driver = TranscriptScrollDriver(screen: win)
        let (scroll, reading) = (try #require(driver.scrollView), driver.offset)
        win.liveScroll(scroll, began: true)
        catchupConv.append(Fix.answer("late", "One more line"))
        try await letTasksRun(win, milliseconds: 200)
        #expect(driver.offset == reading)
        win.liveScroll(scroll, began: false)
        #expect(await win.waitUntil { driver.offset > reading + 10 })
      }
      var streaming = receipt([detailSection("question-0", "After review")])
      streaming.isStreaming = true
      let settleConv = LiveConversation.of([streaming])
      try await withLiveTable(settleConv) { settleWin, settleCtrl in
        let settleIdx = try #require(settleCtrl.model.index(of: streaming.id))
        #expect(settleCtrl.realizedCell(at: settleIdx)?.kind == .hosted(.activity))
        settleConv.state.rows[0].isStreaming = false
        settleConv.state.revision += 1
        #expect(
          await settleWin.waitUntil {
            settleCtrl.realizedCell(at: settleIdx) is MacAnsweredDecisionCell
          })
      }
      let session = AnswerSession(id: "child", title: "Review", isSubagent: true)
      let expanded = AnswerSessionTag.expand(
        "Ask @Review first.", tags: [.init(session: session, existing: [])])
      let planRow = receipt(
        [
          detailSection("plan", "## Restore session\n\nCheck **account**."),
          detailSection("question-0", expanded),
        ], title: "Plan approved")
      var openedSessions: [String] = []
      try await withTextTable([planRow], actions: .init(openSession: { openedSessions.append($0) }))
      { planWin, planCtrl in
        let planCard = try planCtrl.cell(planRow.id, as: MacAnsweredDecisionCell.self)
        let planBtn = try planWin.button("answered-plan-\(planRow.id)")
        let planClosed = planCard.idealHeight
        try planWin.click(planBtn)
        let planOpened = try await planWin.waitUntil {
          try planWin.shows("Restore session") && planCard.idealHeight > planClosed
        }
        #expect(planOpened && planBtn.accessibilityPerformPress() == true)
        planWin.settle()
        try planWin.expectShows(hidden: ["Restore session"])
        let (bounds, btnRect) = (
          planCard.convert(planCard.bounds, to: planWin.host),
          planBtn.convert(planBtn.bounds, to: planWin.host)
        )
        let tagFrame = try #require(
          planWin.controlFrames.first { bounds.contains($0.center) && !btnRect.contains($0.center) }
        )
        try planWin.click(tagFrame.center)
        #expect(planCard.idealHeight == planClosed && openedSessions == [session.id])
      }
    }

    @Test func errorRecoveryAndSignIn() async throws {
      var (retried, forks, actions): ([Row], [Bool], ConversationActions) = ([], [], .init())
      (actions.retryFailedTurn, actions.forkToRecover) = (
        { retried.append($0) }, { forks.append($0) }
      )
      var row = errorRow(
        code: "workspace_missing", remediation: "recover",
        extra: [detailSection("trace", "Frame one")], recovery: .resume)
      row.text = "Raw failure"
      try await withTextTable([row], actions: actions) { errWin, errCtrl in
        let errIdx = try #require(errCtrl.model.index(of: row.id))
        let errCell = try errCtrl.cell(row.id, as: MacActivityDisclosureCell.self)
        let card = try #require(errCell.content as? MacErrorActivity)
        for id in ["retry", "fork", "copy-recovery"] {
          try errWin.click(try errorButton(id, in: card))
        }
        #expect(retried == [row] && forks == [true] && copiedText() == "recover")
        let (diag, closed) = (try errorButton("diagnostics", in: card), errCell.idealHeight)
        try errWin.click(diag)
        #expect(await errWin.waitUntil { errCtrl.model.height(at: errIdx) > closed })
        try errWin.expectShows("Frame one")
        let pressed = diag.accessibilityPerformPress()
        let collapsed = await errWin.waitUntil { errCtrl.model.height(at: errIdx) == closed }
        #expect(pressed && collapsed)
      }
      var outcomes: [SignInOutcome] = [.opened(code: "ABCD"), .notPending]
      var pending: CheckedContinuation<SignInOutcome, Never>?
      defer { pending?.resume(returning: .notPending) }
      var (finished, signActions) = (false, ConversationActions())
      signActions.openSignIn = {
        if !outcomes.isEmpty { return outcomes.removeFirst() }
        defer { finished = true }
        return await withCheckedContinuation { pending = $0 }
      }
      try await withTextTable(
        [errorRow(code: "databricks_sign_in_pending", recovery: .continue)], actions: signActions
      ) { signWin, _ in
        let signCard = try signWin.first(MacErrorActivity.self)
        let (signLink, signCopy) = (
          try errorButton("sign-in", in: signCard), try errorButton("sign-in-code", in: signCard)
        )
        try signWin.click(signLink)
        #expect(await signWin.waitUntil { !signCopy.isHidden && signLink.isEnabled })
        try signWin.click(signCopy)
        #expect(copiedText() == "ABCD")
        try signWin.click(signLink)
        let hidCopy = await signWin.waitUntil { signCopy.isHidden && signLink.isEnabled }
        #expect(hidCopy && signLink.accessibilityPerformPress() == true)
        try #require(await signWin.waitUntil { pending != nil })
        let cont = try #require(pending)
        pending = nil
        signCard.show(
          Row(
            id: "other", role: .tool,
            activity: errorRow(code: "databricks_sign_in_pending", status: "info").activity),
          width: 380)
        cont.resume(returning: .opened(code: "OLD"))
        let done = await signWin.waitUntil { finished }
        #expect(done && signLink.isEnabled && signCopy.isHidden)
      }
    }

    @Test func activitiesDetailsAndSubmittedTags() throws {
      var ansRow = Fix.activityRow(
        .answeredDecision, title: "Questions answered",
        details: [DetailSection(id: "question-0", title: "Which region?", text: "West")])
      ansRow.agent = "claude-native-ui"
      let errRow = Fix.activityRow(
        .error, id: "err", title: "Workspace missing", summary: "Deleted",
        details: [
          detailSection("code", "workspace_missing"), detailSection("cause", "ENOENT"),
          detailSection("remediation", "mkdir"), detailSection("trace", "frame"),
        ], isFailure: true)
      let errAct = try #require(errRow.activity)
      let child = AnswerSession(id: "child-17", title: "Check tests", isSubagent: true)
      let encoded = AnswerSessionTag.expand(
        "Ask @Check tests, then keep [Attached file: notes.txt].",
        tags: [.init(session: child, existing: [])])
      var opened: [String] = []
      let qCard = DecisionCard(
        id: "question", carryingSessionId: "current", title: "Questions", detail: "",
        kind: .form(fields: [
          .init(key: "next", title: "Next", kind: .multipleChoice),
          .init(key: "secret", title: "Private", kind: .text, isSecret: true),
        ]), phase: "claude_question")
      let qResp = DecisionResponse.formWithNotes(
        values: [
          "next": .textList(values: ["Test", encoded]), "secret": .text(value: "private answer"),
        ], notes: [:])
      #expect(
        TranscriptLayout.items(for: [ansRow]).first?.isTurnBoundary == true
          && ErrorRowView.isWorkspaceMissing(errAct) && !ErrorRowView.isNeutral(errAct)
          && ErrorRowView.diagnostics(for: errAct).map(\.id) == ["code", "trace"]
          && ErrorRowView.isNeutral(Activity(kind: .error, title: "Budget", status: "info"))
          && AnswerSessionTag.splitSubmitted(child.marker) == [.text(child.marker)])
      try withSlot(ActivityRowView(row: ansRow).makeView(in: .init())) { win in
        try win.expectShows("Questions answered", "Which region?", "West", "Claude Code")
        #expect(win.controlFrames.isEmpty)
        let rows: [(Row, String, String, [String])] = [
          (
            Fix.activityRow(
              .terminal,
              details: [
                detailSection("input", "make"), detailSection("stdout", "built"),
                detailSection("stderr", "w"),
              ]), "make", "built", ["built", "w"]
          ),
          (
            Fix.activityRow(
              .compaction, title: "Compacted", details: [detailSection("summary", "Kept plan")]),
            "Compacted", "Kept plan", ["Kept plan"]
          ),
          (
            Fix.activityRow(
              .unknown, id: "unk", title: "Custom",
              details: [detailSection("payload", "raw-json", isCode: true)]),
            "This item type is not supported in the app yet.", "raw-json", ["raw-json"]
          ),
          (
            Fix.activityRow(
              .browser, id: "br", title: "Browser", summary: "Opened",
              details: [detailSection("url", "https://example.com", isCode: true)]), "Opened",
            "https://example.com",
            ["Recorded activity only. Nothing runs on this device.", "https://example.com"]
          ),
        ]
        for (row, initial, hidden, revealed) in rows {
          win.show(ActivityRowView(row: row).makeView(in: .init()))
          try win.expectShows(initial, hidden: [hidden])
          try win.clickControl(at: 0)
          for text in revealed { try win.expectShows(text) }
          try win.clickControl(at: 0)
          try win.expectShows(hidden: [hidden])
        }
        win.show(
          DetailSectionsView(
            sections: (0..<3).map { detailSection("s\($0)", "Text \($0)") }, rowID: "row",
            maxSections: 2
          ).makeView(in: .init()))
        try win.expectShows(
          "Text 1", "1 more sections are available in the web app.", hidden: ["Text 2"])
        win.show(ErrorRowView(row: errRow, activity: errAct).makeView(in: .init()))
        try win.expectShows("Workspace missing", "Deleted", "ENOENT", "mkdir")
        win.show(
          DecisionCardView(
            card: qCard, phase: qResp.answeredPhase, isReadOnly: false, respond: nil
          ).makeView(
            in: NativeViewContext().setting(
              \.conversationActions, ConversationActions(openSession: { opened.append($0) }))))
        try win.expectShows("@Check tests", hidden: ["private answer"])
        try win.clickControl(at: 0)
        #expect(opened == [child.id])
      }
    }

    @Test func retriesAndSideQuestions() async throws {
      let retryCell = MacRetryCell(style: textCellStyle())
      func showRetry(
        _ id: String, _ title: String, _ summary: String, _ streaming: Bool, _ ver: Int = 0
      ) {
        let row = Fix.activityRow(
          .retry, id: id, title: title, summary: summary, isStreaming: streaming)
        retryCell.show(
          .init(.segment(.init(segment: .item(.activity(row)), decorations: [:], duration: nil))),
          version: ver, width: 340)
      }
      showRetry("r1", "Retrying", "Attempt 1", true)
      let spin = try retryCell.firstSubview(NSProgressIndicator.self)
      let firstState = (!spin.isHidden, retryCell.accessibilityLabel())
      showRetry("r1", "Retried", "Attempt 1", false, 1)
      let secondState = (spin.isHidden, retryCell.accessibilityLabel())
      showRetry("r2", "Retrying", "", true)
      #expect(
        firstState == (true, "Retrying, Attempt 1") && secondState == (true, "Retried, Attempt 1")
          && !spin.isHidden && retryCell.accessibilityLabel() == "Retrying")
      let retryConv = LiveConversation.of([
        Fix.toolCall("tool"),
        Fix.activityRow(
          .retry, id: "retry", title: "Retrying", summary: "Attempt 2", isStreaming: true),
      ])
      try await withLiveTable(retryConv, width: 420) { retryTable, retryCtrl in
        let foldIdx = try #require(retryCtrl.model.rows.firstIndex { $0.kind == .worked })
        let retryFold = try #require(
          retryCtrl.realizedCell(at: foldIdx) as? TranscriptTableFoldCell)
        let inlineRetry = try #require(retryFold.itemsView as? TranscriptWorkedContent)
          .firstSubview(MacRetryCell.self)
        let inlineSpin = try inlineRetry.firstSubview(NSProgressIndicator.self)
        #expect(!inlineSpin.isHidden)
        (retryConv.state.rows[1].isStreaming, retryConv.state.header.status) = (false, .running)
        retryConv.state.revision += 1
        try await letTasksRun(retryTable)
        #expect(inlineRetry.isDescendant(of: retryFold) && inlineSpin.isHidden)
      }
      let asideRow = Fix.activityRow(
        .sidechat, id: "aside", summary: "Unused",
        details: [
          detailSection("question", "Which **task**?"),
          detailSection(
            "answer",
            "See [notes](https://example.com/notes).\n\n| Task | State |\n|---|---|\n| Test | Done |"
          ),
        ])
      var (openedAside, links, asideActions): ([Row], HostLog, ConversationActions) = (
        [], HostLog(), .init()
      )
      (asideActions.openSideChat, asideActions.openURL) = (
        { openedAside.append($0) }, { links.add($0.absoluteString) }
      )
      try await withTextTable(
        [Fix.user("q"), Fix.toolCall("call"), asideRow, Fix.answer("a", "Done.")],
        actions: asideActions
      ) { asideWin, asideCtrl in
        let asideCell = try asideCtrl.cell(asideRow.id, as: MacActivityDisclosureCell.self)
        let asideCard = try #require(asideCell.content as? MacSideQuestionActivity)
        try asideWin.click(try asideCard.firstSubview(MacPressButton.self))
        let asideText = try asideCard.firstSubview(MacSentMessageBody.self).firstSubview(
          MessageTextContentView.self)
        let link = try #require(asideText.linkRects.first)
        try asideWin.click(asideText.textView.convert(link.rect.center, to: asideWin.host))
        #expect(openedAside == [asideRow] && links.entries == ["https://example.com/notes"])
      }
      let pendConv = LiveConversation.of([
        Fix.activityRow(.sidechat, id: "pending", summary: "Working")
      ])
      try await withLiveTable(pendConv, width: 700, height: 500) { pendWin, pendCtrl in
        let pendIdx = try #require(pendCtrl.model.index(of: "pending"))
        let initH = try pendCtrl.cell("pending", as: MacActivityDisclosureCell.self).idealHeight
        pendConv.state.rows[0].activity?.details = [
          detailSection("question", "Why?"),
          detailSection("answer", "First **reason**.\n\nAnother."),
        ]
        pendConv.state.revision += 1
        #expect(await pendWin.waitUntil { pendCtrl.model.height(at: pendIdx) > initH })
      }
    }
  }

  @Suite("Transcript markers, worked folds, diffs and tools", .serialized)
  @MainActor struct TranscriptMarkersAndWorkedTests {
    private typealias Fix = TranscriptFixture
    init() { SystemSideEffects.reset() }
    private func thought(_ text: String = "Read **example** source.", streaming: Bool = false)
      -> Row
    {
      Fix.activityRow(
        .reasoning, id: "thought", summary: "Inspecting",
        details: [detailSection("summary", text)], isStreaming: streaming)
    }

    @Test func markersIncomingAndNotices() async throws {
      let (peer, log) = (EditedValue<String?>("Peer review"), HostLog())
      var actions = ConversationActions()
      (actions.sessionTitle, actions.openSession) = ({ _ in peer.value }, { log.add($0) })
      try await withTextTable(
        [Row(id: "m1", role: .user, text: "Review PR 12?\nSmall.", originSessionId: "sess-peer")],
        actions: actions
      ) { inWin, _ in
        let inCell = try textCell("m1", in: inWin)
        let header = try #require(inCell.accessoryViews.first as? TranscriptTableSessionOrigin)
        try inWin.click(header.sender)
        #expect(
          log.entries == ["sess-peer"] && inCell.message?.originFold == .collapsed
            && inWin.window.makeFirstResponder(header.disclosure) == true)
        try inWin.press(keyCode: 49, characters: " ")
        try await letTasksRun(inWin)
        #expect(
          inCell.message?.originFold == .expanded && !inCell.runs.isEmpty
            && header.disclosure.accessibilityPerformPress() == true)
        try await letTasksRun(inWin)
        #expect(inCell.message?.originFold == .collapsed && inCell.runs.isEmpty)
        peer.value = nil
        try await letTasksRun(inWin)
        #expect(header.sender.accessibilityPerformPress() == false && log.take() == ["sess-peer"])
      }
      var subActions = ConversationActions()
      (subActions.openChild, subActions.openSession) = (log.tap("child"), log.tap("session"))
      func subMarker(_ id: String) -> Row {
        Fix.activityRow(
          .subagentMarker, id: id, title: "Completed", summary: "Inspect",
          details: [detailSection("session", id)])
      }
      try await withTextTable(
        [
          Fix.user("p"), Fix.toolCall("first"), subMarker("nested"), Fix.answer("a"),
          subMarker("last"),
        ], actions: subActions
      ) { subWin, subCtrl in
        let workedIdx = try #require(subCtrl.model.rows.firstIndex { $0.kind == .worked })
        let fold = try #require(subCtrl.realizedCell(at: workedIdx) as? TranscriptTableFoldCell)
        #expect(fold.button.accessibilityPerformPress() == true)
        try await letTasksRun(subWin)
        let worked = try #require(fold.itemsView as? TranscriptWorkedContent)
        try subWin.click(
          try worked.firstSubview(MacActivityMarkerCell.self).firstSubview(NSButton.self))
        let lastCell = try subCtrl.cell("last", as: MacActivityMarkerCell.self)
        subActions.openChild = nil
        subCtrl.environment.values?.conversationActions = subActions
        let lastBtn = try lastCell.firstSubview(NSButton.self)
        #expect(
          lastBtn.accessibilityPerformPress() == true
            && log.take() == ["child nested", "session last"])
      }
      let noticeConv = LiveConversation.of([
        Fix.activityRow(
          .systemNotice, id: "timer", title: "Timer fired", status: "timer_fired",
          details: [detailSection("body", "Check build")])
      ])
      try await withLiveTable(noticeConv, width: 380) { noticeWin, noticeCtrl in
        let noticeIdx = try #require(noticeCtrl.model.index(of: "timer"))
        let noticeCell = try noticeCtrl.cell("timer", as: MacSystemNoticeCell.self)
        let noticeToggle = try noticeCell.firstSubview(NSButton.self)
        let noticeClosed = noticeCtrl.model.height(at: noticeIdx)
        try noticeWin.click(noticeToggle)
        try await letTasksRun(noticeWin)
        let noticeDetail = try #require(
          noticeCell.subviews.compactMap { $0 as? NSTextField }.first { $0.isSelectable })
        #expect(
          noticeCtrl.model.height(at: noticeIdx) > noticeClosed
            && noticeDetail.stringValue == "Check build")
        noticeConv.state.rows[0].activity?.title = "Timer completed"
        noticeConv.state.revision += 1
        try await letTasksRun(noticeWin)
        #expect(
          noticeToggle.accessibilityLabel() == "System: Timer completed"
            && (unsafe noticeDetail.superview === noticeCell)
            && noticeToggle.accessibilityPerformPress() == true)
        try await letTasksRun(noticeWin)
        #expect(noticeCtrl.model.height(at: noticeIdx) == noticeClosed)
      }
      let reused = MacSystemNoticeCell(style: textCellStyle(), folds: TranscriptTableFolds())
      func showNotice(_ id: String, _ text: String) {
        let row = Fix.activityRow(
          .systemNotice, id: id, title: "Notice", details: [detailSection("body", text)])
        reused.show(
          .init(.segment(.init(segment: .item(.activity(row)), decorations: [:], duration: nil))),
          version: 0, width: 300)
      }
      showNotice("first", "Details")
      let reusedToggle = try reused.firstSubview(NSButton.self)
      reusedToggle.performClick(nil)
      showNotice("other", "  \n ")
      let hiddenOther = reusedToggle.isHidden && !reusedToggle.isEnabled
      showNotice("first", "Details")
      #expect(hiddenOther && reusedToggle.accessibilityValue() as? String == "Expanded")
    }

    @Test func taskMarkerLinksAndHelpers() async throws {
      let (log, listing) = (HostLog(), EditedValue(ListedTasks.shown(["test"])))
      let taskLinks = TaskMarkerLinks(listed: { listing.value }, open: { log.add($0 ?? "plan") })
      let plan = Fix.activityRow(.taskMarker, id: "plan", title: "Made a plan", status: "plan")
      let task = Fix.activityRow(
        .taskMarker, id: "m1", title: "Completed", summary: "Run tests", status: "done",
        details: [
          detailSection("task", "test", isCode: true), detailSection("text", "All green"),
          detailSection("list", "The plan"),
        ])
      let setLinks: @MainActor (inout NativeViewContext) -> Void = {
        $0.taskMarkerLinks = taskLinks
      }
      try await withTextTable([plan, task], environment: setLinks) { taskWin, taskCtrl in
        let taskCell = try taskCtrl.cell("m1", as: MacActivityMarkerCell.self)
        let (taskBtn, planBtn) = (
          try taskCell.firstSubview(NSButton.self),
          try taskCtrl.cell("plan", as: MacActivityMarkerCell.self).firstSubview(NSButton.self)
        )
        try taskWin.click(taskBtn)
        listing.value = .shown([])
        try await letTasksRun(taskWin)
        #expect(
          taskBtn.isHidden && !taskBtn.isEnabled && planBtn.accessibilityPerformPress() == true)
        listing.value = .hidden
        try await letTasksRun(taskWin)
        #expect(planBtn.isHidden && planBtn.accessibilityPerformPress() == false)
        listing.value = .shown(["test"])
        try await letTasksRun(taskWin)
        let refreshed = try taskCtrl.cell("m1", as: MacActivityMarkerCell.self)
        #expect(
          refreshed === taskCell && taskBtn.accessibilityPerformPress() == true
            && log.take() == ["test", "plan", "test"])
      }
      for (status, sym): (String?, String) in [
        ("task_completed", "checkmark.circle"), ("task_failed", "exclamationmark.circle"),
        ("task_cancelled", "nosign"), ("interrupted", "nosign"), ("timer_fired", "bell"),
        ("terminal_idle", "apple.terminal"), (nil, "info.circle"),
      ] { #expect(TranscriptMarker.noticeSymbol(status) == sym) }
      let (waiting, planAct) = (
        Activity(kind: .taskMarker, title: "Waiting", status: "needs_input"),
        Activity(kind: .taskMarker, title: "Plan", status: "plan")
      )
      let taskAct = Activity(
        kind: .taskMarker, title: "Done", summary: "Lint", status: "done",
        details: [
          detailSection("task", "lint"), detailSection("text", "Clean"),
          detailSection("list", "Tasks"),
        ])
      let planTask = Activity(
        kind: .taskMarker, title: "Done", summary: "Ship", status: "done",
        details: [detailSection("task", "ship"), detailSection("list", "Plan")])
      let listed = TaskMarkerLinks(listed: { .shown(["lint"]) }, open: { log.add($0 ?? "plan") })
      for (act, id) in [(taskAct, "t1"), (planAct, "p1")] {
        try #require(TranscriptMarker.tasksAction(act, rowID: id, links: listed)).perform()
      }
      func notice(_ body: String) -> Activity {
        Activity(kind: .systemNotice, title: "N", details: [detailSection("body", body)])
      }
      #expect(
        TranscriptMarker.noticeBody(notice(" \n ")) == nil
          && TranscriptMarker.noticeBody(notice("Done")) == "Done"
          && TranscriptMarker.waitsForReader(waiting) && !TranscriptMarker.waitsForReader(planAct)
          && TranscriptMarker.isPlanLine(planAct) && TranscriptMarker.task(taskAct) == "lint"
          && TranscriptMarker.droppedNote(taskAct) == "Clean \u{00B7} No longer in the task list"
          && TranscriptMarker.droppedNote(planTask) == "No longer in the plan"
          && TranscriptMarker.tasksAction(
            taskAct, rowID: "t1", links: .init(listed: { .hidden }, open: { _ in })) == nil
          && TranscriptMarker.tasksAction(planTask, rowID: "t2", links: listed) == nil
          && log.take() == ["lint", "plan"])
    }

    @Test func workedFoldsAndLiveReasoning() async throws {
      try await withTextTable([
        Fix.user("q"), thought(), Fix.toolCall("first", title: "Read"),
        Fix.toolResult("out", callID: "first", output: "Actual"),
        Fix.toolCall("second", title: "Find"), Fix.answer("a", "Done."),
      ]) { foldWin, foldCtrl in
        let foldIdx = try #require(foldCtrl.model.rows.firstIndex { $0.kind == .worked })
        let fold = try #require(foldCtrl.realizedCell(at: foldIdx) as? TranscriptTableFoldCell)
        #expect(fold.button.accessibilityPerformPress() == true)
        let content = try #require(fold.itemsView as? TranscriptWorkedContent)
        let reasoning = try content.firstSubview(MacWorkedReasoning.self)
        let group = try content.firstSubview(TranscriptToolSummaryCell.self)
        try foldWin.click(reasoning.toggle)
        foldWin.settle()
        let field = try #require(
          foldWin.views(NSTextField.self).first {
            $0.isDescendant(of: reasoning) && $0.stringValue.contains("example") && $0.isSelectable
          })
        try foldWin.click(field)
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        let sel = editor.selectedRange()
        group.header.toggle.performClick(nil)
        foldWin.settle()
        let groupChildren = try group.firstSubview(TranscriptToolGroupChildren.self)
        try #require(groupChildren.cards.first as? TranscriptToolChildCard).header.toggle
          .performClick(nil)
        foldWin.settle()
        #expect(
          editor.selectedRange() == sel
            && foldCtrl.tableView.rect(ofRow: foldIdx).height == fold.idealHeight
            && fold.button.accessibilityPerformPress() == true && fold.itemsView == nil
            && fold.button.accessibilityPerformPress() == true
            && foldCtrl.disclosures.madeChoice("tool-first") == true)
      }
      let liveConv = LiveConversation(
        Fix.conv(
          [Fix.user("q"), thought("First.\n\nInspect **source**.", streaming: true)],
          status: .running))
      try await withLiveTable(liveConv) { liveWin, _ in
        let liveReason = try liveWin.first(MacWorkedReasoning.self)
        let prose = try liveReason.firstSubview(MessageTextContentView.self)
        prose.textView.setSelectedRange(NSRange(location: 0, length: 5))
        liveConv.state.rows[1] = thought(
          "First.\n\nInspect **source**.\n\nRead [guide](https://example.org).", streaming: true)
        liveConv.state.revision += 1
        try await letTasksRun(liveWin)
        #expect(
          liveReason.toggle.accessibilityValue() as? String == "Expanded"
            && prose.isDescendant(of: liveReason)
            && prose.textView.selectedRange() == NSRange(location: 0, length: 5))
        try liveWin.click(liveReason.toggle)
        #expect(!prose.isDescendant(of: liveReason))
        liveConv.state.rows[1] = thought("Later", streaming: true)
        liveConv.state.revision += 1
        try await letTasksRun(liveWin)
        #expect(liveReason.toggle.accessibilityValue() as? String == "Collapsed")
      }
      let turnLive = EditedValue(true)
      let foldItem = TranscriptItem.activity(Fix.activityRow(.error, title: "A step"))
      try await withTranscript { ctx in
        let vals = ctx.setting(\.transcriptDisclosures, TranscriptDisclosures())
        return ObservedContent(
          reading: { turnLive.value },
          render: {
            WorkedFold(items: [foldItem], isLive: $0, duration: nil, decorations: [:]).makeView(
              in: vals)
          })
      } run: { autoFoldWin in
        try autoFoldWin.expectShows("A step")
        turnLive.value = false
        #expect(try await autoFoldWin.waitUntil { try !autoFoldWin.shows("A step") })
        try autoFoldWin.clickControl(at: 0)
        #expect(try await autoFoldWin.waitUntil { try autoFoldWin.shows("A step") })
        turnLive.value = true
        await autoFoldWin.settleTasks()
        turnLive.value = false
        try await letTasksRun(autoFoldWin, milliseconds: 400)
        try autoFoldWin.expectShows("A step")
      }
    }

    @Test func diffViewToolRowAndSubagent() async throws {
      let lines: [DiffSummary.Line] = [
        .init(kind: .header, text: "@@ changes @@"), .init(kind: .removed, text: "-old 🧪"),
        .init(kind: .added, text: "+new value"), .init(kind: .context, text: ""),
        .init(kind: .context, text: " omitted"),
      ]
      let diff = DiffSummary(files: ["sample.swift"], added: 1, removed: 1, lines: lines)
      let diffPanel = DiffView(
        diff: diff, maxLines: 4, codeFont: .monospacedSystemFont(ofSize: 19, weight: .regular)
      ).makeView(in: .init())
      let stepEntry = ToolEntry(
        call: Fix.toolCall("call", details: [detailSection("arguments", "ls", isCode: true)]),
        result: Fix.toolResult("res", callID: "call", output: "file.txt"))
      try await withSlot(diffPanel, width: 370, height: 220) { win in
        let diffText = try win.view(NSTextView.self, id: "transcript-diff-lines")
        let range = NSRange(
          try #require(diffText.string.range(of: "-old 🧪\n+new")), in: diffText.string)
        #expect(win.window.makeFirstResponder(diffText) == true)
        diffText.setSelectedRange(range)
        #expect(
          diffText.writeSelection(
            to: SystemSideEffects.pasteboard, types: diffText.writablePasteboardTypes) == true
            && copiedText() == "-old 🧪\n+new")
        diffPanel.apply(
          DiffView(diff: diff, maxLines: 4, codeFont: .systemFont(ofSize: 21), wrapsLines: true),
          in: .init())
        win.settle()
        #expect(diffText.selectedRange() == range)
        try win.withAccessibilityTree {
          let btn = try #require(try win.accessibilityElement("copy-diff") as? NSButtonCell)
          #expect(btn.accessibilityPerformPress() == true)
        }
        #expect(copiedText() == lines.map(\.text).joined(separator: "\n"))
        win.window.setContentSize(NSSize(width: 700, height: 900))
        win.show(ToolRowView(entry: stepEntry).makeView(in: .init()))
        try win.expectShows(hidden: ["file.txt"])
        try win.clickControl(at: 0)
        try win.expectShows("file.txt")
        #expect(win.views(MacCodeBlock.Panel.self).map(\.textView.string).contains("ls"))
        try win.clickControl(at: 0)
        #expect(try await win.waitUntil { try !win.shows("file.txt") })
        win.show(
          TranscriptView(
            state: PreviewData.subagentConversation, actions: .init(respond: { _, _ in })
          ).makeView())
        win.settle(0.3)
        try win.expectShows("migrate --check")
      }
    }

    @Test func toolDetailsShellAndWorkedReuse() throws {
      let detDisclosures = TranscriptDisclosures()
      let details = MacToolDetails(style: textCellStyle(), disclosures: detDisclosures)
      let structured = ToolEntry(
        call: Fix.toolCall(
          "read-call", title: "Read",
          details: [
            detailSection(
              "arguments", #"{"file_path":"/work/app.swift","offset":10}"#, isCode: true)
          ]), result: Fix.toolResult("read-res", callID: "read-call", output: "line 1"))
      details.show(structured, width: 340, styleSerial: 0)
      let initPicker = !details.picker.isHidden && details.picker.selectedSegment == 0
      details.picker.selectedSegment = 1
      _ = details.picker.sendAction(details.picker.action, to: details.picker.target)
      details.show(
        ToolEntry(
          call: Fix.toolCall(
            "plain", title: "Shell",
            details: [detailSection("arguments", "echo hi", isCode: true)]),
          result: Fix.toolResult("p-r", callID: "plain", output: "hi")), width: 340, styleSerial: 0)
      let hiddenPlain = details.picker.isHidden
      details.show(structured, width: 340, styleSerial: 0)
      let (shellCell, shellLog) = (
        TranscriptTableShellCell(style: textCellStyle(), folds: TranscriptTableFolds()), HostLog()
      )
      shellCell.idealSizeChanged = { _ in shellLog.add("resized") }
      var liveShell = Fix.toolCall(
        "shell-1", title: "Bash", details: [detailSection("arguments", "echo ok", isCode: true)])
      liveShell.isStreaming = true
      liveShell.activity?.status = "in_progress"
      shellCell.show(
        ToolEntry(call: liveShell, result: nil),
        as: .init(id: "tool:shell-1", version: 0, width: 340))
      let shellClosed = shellCell.idealHeight
      let liveMenuOK =
        shellCell.menu?.items.first?.isEnabled == true
        && shellCell.menu?.items.last?.isEnabled == false
      shellCell.header.toggle.performClick(nil)
      let expandedOK =
        shellCell.header.expanded && shellCell.idealHeight > shellClosed
        && shellLog.entries == ["resized"]
      liveShell.isStreaming = false
      liveShell.activity?.status = "completed"
      let doneShell = ToolEntry(
        call: liveShell, result: Fix.toolResult("shell-1-out", callID: "shell-1", output: "ok"))
      shellCell.show(doneShell, as: .init(id: "tool:shell-1", version: 1, width: 340))
      for (idx, want) in [(0, "echo ok"), (1, "ok")] {
        shellCell.menu?.performActionForItem(at: idx)
        #expect(copiedText() == want)
      }
      shellCell.show(
        ToolEntry(
          call: Fix.toolCall("shell-2", title: "Bash"),
          result: Fix.toolResult("s2", callID: "shell-2", output: "two")),
        as: .init(id: "tool:shell-2", version: 0, width: 340))
      let collapsedTwo = !shellCell.header.expanded
      shellCell.show(doneShell, as: .init(id: "tool:shell-1", version: 1, width: 340))
      let worked = TranscriptWorkedContent(
        style: textCellStyle(), disclosures: TranscriptDisclosures())
      let thoughtItem = TranscriptItem.activity(thought("Inspecting"))
      let groupItem = TranscriptItem.tools(
        id: "g1",
        entries: [
          ToolEntry(
            call: Fix.toolCall("t1", title: "Read"), result: Fix.toolResult("t1-r", callID: "t1")),
          ToolEntry(
            call: Fix.toolCall("t2", title: "Grep"), result: Fix.toolResult("t2-r", callID: "t2")),
        ])
      #expect(
        initPicker && detDisclosures.madeChoice("tool-raw-read-call") == true && hiddenPlain
          && !details.picker.isHidden && details.picker.selectedSegment == 1 && liveMenuOK
          && expandedOK && collapsedTwo && shellCell.header.expanded
          && worked.show([thoughtItem, groupItem], id: "w1", version: 0, width: 340) == true)
      let firstReason = try worked.firstSubview(MacWorkedReasoning.self)
      let firstSummary = try worked.firstSubview(TranscriptToolSummaryCell.self)
      let shownReordered = worked.show([groupItem, thoughtItem], id: "w1", version: 1, width: 340)
      let reusedReason = (try? worked.firstSubview(MacWorkedReasoning.self)) === firstReason
      let reusedSummary =
        (try? worked.firstSubview(TranscriptToolSummaryCell.self)) === firstSummary
      #expect(
        shownReordered && reusedReason && reusedSummary
          && worked.show(
            [thoughtItem, .message(Fix.answer("a1", "Unsupported"))], id: "w1", version: 2,
            width: 340) == false
      )
    }
  }
#endif
