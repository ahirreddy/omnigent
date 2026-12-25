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

  @Suite("Transcript messages, errors, receipts and activities", .serialized)
  @MainActor struct TranscriptMessagesAndErrorsTests {
    init() { SystemSideEffects.reset() }
    private func errRow(
      code: String? = nil, rem: String? = nil, extra: [DetailSection] = [],
      rec: FailureRecovery? = nil, status: String? = nil
    ) -> Row {
      let dets =
        extra
        + [code.map { det("code", $0) }, rem.map { det("remediation", $0) }].compactMap(\.self)
        + [det("cause", "The cause")]
      return Fix.activityRow(
        .error, title: "Turn failed", summary: "The message", status: status, details: dets,
        isFailure: true, recovery: rec)
    }
    private func receipt(_ dets: [DetailSection], title: String = "Questions answered") -> Row {
      var row = Fix.activityRow(
        .answeredDecision, id: "item:answer", title: title, status: "submitted", details: dets)
      row.agent = "claude-native-ui"
      return row
    }
    @Test func messageMenusAttachmentsAndTimers() async throws {
      let log = HostLog()
      var acts = Acts(
        forkFrom: { log.add("fork:\($0.id)") },
        messageURL: { URL(string: "https://example.com/c?message=\($0.id)") })
      acts.editSentMessage = { log.add("edit:\($0.text)") }
      acts.openAttachment = { log.add("attach:\($0.id)") }
      func rowV(_ row: Row, _ convActs: Acts = acts) -> NSView {
        MessageRowView(row: row, decoration: .init()).makeView(in: ctx(convActs))
      }
      try await withSlot(rowV(ans("a", "Body"))) { win in
        let menu = try req(try win.firstContextMenu())
        let titles = ["Copy", "Fork from Here\u{2026}", "Copy Link", "Share", "Copy Message ID"]
        let titlesOK = menu.titles == titles
        for item in titles.prefix(3) { try win.choose(item, in: menu) }
        let menuOK =
          titlesOK && log.take() == ["fork:a"] && copiedText() == "https://example.com/c?message=a"
        var refused = Acts()
        refused.forkUnavailableReason = "Only the owner"
        try await win.drive(
          .show(rowV(Fix.questionReply("u"))),
          .act { try $0.choose("Edit and Resend", in: try req(try $0.firstContextMenu())) },
          .show(rowV(ans("a"), refused)),
          .exp(
            menuOK && log.take() == ["edit:\u{21AA} Re: Color?\nBlue\n\nLarge"]
              && (try win.firstContextMenu()?.items.first { $0.title.hasPrefix("Fork") }?.isEnabled
                == false)
          ))
        for (txt, live, cut, exp) in [
          ("", true, false, ["Preparing a reply"]), ("Part", true, false, ["Part", "Responding"]),
          ("Cut off", false, true, ["Interrupted"]),
        ] {
          win.show(
            rowV(Row(id: "a", role: .assistant, text: txt, isStreaming: live, interrupted: cut)))
          try win.expectShows(all: exp)
        }
        let unk = Row(
          id: "u", role: .assistant, text: "Hi",
          activity: .init(kind: .unknown, title: "Audio", details: [det("d", "Inner text")]))
        let file = Attachment(
          id: "f", kind: .file, title: "notes.pdf", reference: "file-1", mimeType: "application/pdf"
        )
        let longTxt = rep("a", UserPrompt.collapseThreshold + 5)
        let expLbl = UserPrompt.expandTitle(longTxt)
        try await win.drive(
          .show(rowV(unk)), .see(["Audio \u{00B7} not shown in this app"], hidden: ["Inner text"]),
          .act { _ = $0.focus(nil) }, .tick, .lastCtl, .run(), .has("Inner text"),
          .resz(win.host.bounds.width, 4_000),
          .show(AttachmentStrip(attachments: [file]).makeView(in: ctx(acts))),
          .ctl(0), .exp(log.take() == ["attach:f"]),
          .show(UserPromptBody(text: longTxt).makeView(in: .init())),
          .has(expLbl), .ctl(0), .has("Collapse prompt"), .ctl(0), .has(expLbl))
      }
    }
    @Test func flashReasoningScrollCatchupAndReceipts() async throws {
      let (focus, disc) = (TFocus(), TDisc())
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
      var thought = Fix.activityRow(.reasoning, isStreaming: true)
      typealias RState = TranscriptReasoningState
      var (liveSt, setSt) = (RState(disclosures: disc), RState(disclosures: disc))
      let liveDur = also({ liveSt.show(thought) }, liveSt.duration)
      thought.isStreaming = false
      let reusedDur = also({ _ = (setSt.show(thought), liveSt.show(thought)) }, liveSt.duration)
      _ = (disc.reset(), liveSt.show(thought))
      #expect(
        cleared && focus.flashedRowID == "three" && liveDur == nil && setSt.duration != nil
          && reusedDur == setSt.duration && liveSt.duration == nil)
      let catchup = Live.of((0..<10).flatMap { [usr("u\($0)"), ans("a\($0)")] })
      try await withWindow(
        TableTranscriptHost(conversation: catchup, actions: .init()).makeView(), width: 500,
        height: 232
      ) { win in
        try await letOpeningEnd(win)
        let drv = TDrv(screen: win)
        let (scroll, reading) = (try req(drv.scrollView), drv.offset)
        try await win.drive(
          .act { $0.liveScroll(scroll, began: true) },
          .act { _ in catchup.append(ans("late", "One more line")) },
          .run(200), .exp(drv.offset == reading),
          .act { $0.liveScroll(scroll, began: false) }, .evn { _ in drv.offset > reading + 10 })
      }
      var streamRec = receipt([det("question-0", "After review")])
      streamRec.isStreaming = true
      let setConv = Live.of([streamRec])
      try await withSizedTable(setConv, textCellWidth, 720) { drv, ctrl in
        let idx = try ctrl.idx(streamRec.id)
        let hosted = ctrl.realizedCell(at: idx)?.kind == .hosted(.activity)
        (setConv.state.rows[0].isStreaming, setConv.state.revision) = (
          false, setConv.state.revision + 1
        )
        let becameCell = await drv.win.waitUntil { ctrl.realizedCell(at: idx) is MacAnsweredDecisionCell }
        #expect(hosted && becameCell)
      }
      let sess = AnswerSession(id: "child", title: "Review", isSubagent: true)
      let planRow = receipt(
        [
          det("plan", "## Restore session\n\nCheck **account**."),
          det(
            "question-0",
            AnswerSessionTag.expand(
              "Ask @Review first.", tags: [.init(session: sess, existing: [])])),
        ], title: "Plan approved")
      let opened = HostLog()
      try await withRows([planRow], acts: .init(openSession: { opened.add($0) })) { win, ctrl in
        let card = try ctrl.cell(planRow.id, as: MacAnsweredDecisionCell.self)
        let (btn, closed) = (try win.button("answered-plan-\(planRow.id)"), card.idealHeight)
        try await win.drive(
          .clk(btn), .evn { try $0.shows("Restore session") && card.idealHeight > closed },
          .exp(btn.axPress()), .tick, .not("Restore session"),
          .act { scr in
            let (bnds, bRect) = (card.frameIn(scr.host), btn.frameIn(scr.host))
            try scr.click(
              try req(
                scr.controlFrames.first { bnds.contains($0.center) && !bRect.contains($0.center) }
              ).center)
          }, .exp(card.idealHeight == closed && opened.entries == [sess.id]))
      }
    }
    @Test func errorRecoveryAndSignIn() async throws {
      var (retried, forks, acts): ([Row], [Bool], Acts) = ([], [], .init())
      (acts.retryFailedTurn, acts.forkToRecover) = ({ retried.append($0) }, { forks.append($0) })
      var row = errRow(
        code: "workspace_missing", rem: "recover", extra: [det("trace", "Frame one")], rec: .resume)
      row.text = "Raw failure"
      try await withRows([row], acts: acts) { win, ctrl in
        let idx = try ctrl.idx(row.id)
        let closed = try ctrl.cell(row.id, as: MacActivityDisclosureCell.self).idealHeight
        let diag = try win.button("error-diagnostics-row")
        try await win.drive(
          .btnID("error-retry-row"), .btnID("error-fork-row"), .btnID("error-copy-recovery-row"),
          .exp(retried == [row] && forks == [true] && copiedText() == "recover"),
          .clk(diag), .evn { _ in ctrl.rowH(idx) > closed }, .has("Frame one"),
          .exp(diag.axPress()), .evn { _ in ctrl.rowH(idx) == closed })
      }
      var outcomes: [SignInOutcome] = [.opened(code: "ABCD"), .notPending]
      var pending: CheckedContinuation<SignInOutcome, Never>?
      defer { pending?.resume(returning: .notPending) }
      var (done, signActs) = (false, Acts())
      signActs.openSignIn = {
        if !outcomes.isEmpty { return outcomes.removeFirst() }
        defer { done = true }
        return await withCheckedContinuation { pending = $0 }
      }
      try await withRows(
        [errRow(code: "databricks_sign_in_pending", rec: .continue)], acts: signActs
      ) { win, _ in
        let card = try win.first(MacErrorActivity.self)
        let (link, copy) = (
          try win.button("error-sign-in-row"), try win.button("error-sign-in-code-row")
        )
        try await win.drive(
          .clk(link), .evn { _ in !copy.isHidden && link.isEnabled },
          .clk(copy), .exp(copiedText() == "ABCD"),
          .clk(link), .evn { _ in copy.isHidden && link.isEnabled },
          .exp(link.axPress()), .evn { _ in pending != nil },
          .act { _ in
            let cont = try req(pending)
            pending = nil
            card.show(
              Row(
                id: "other", role: .tool,
                activity: errRow(code: "databricks_sign_in_pending", status: "info").activity),
              width: 380)
            cont.resume(returning: .opened(code: "OLD"))
          }, .evn { _ in done }, .exp(link.isEnabled && copy.isHidden))
      }
    }
    @Test func activitiesDetailsAndSubmittedTags() async throws {
      var ansRow = actRow(
        .answeredDecision, title: "Questions answered",
        dets: [.init(id: "question-0", title: "Which region?", text: "West")])
      ansRow.agent = "claude-native-ui"
      let errDets = [
        det("code", "workspace_missing"), det("cause", "ENOENT"), det("remediation", "mkdir"),
        det("trace", "frame"),
      ]
      let eRow = Fix.activityRow(
        .error, id: "err", title: "Workspace missing", summary: "Deleted", details: errDets,
        isFailure: true)
      let eAct = try req(eRow.activity)
      let child = AnswerSession(id: "child-17", title: "Check tests", isSubagent: true)
      let enc = AnswerSessionTag.expand(
        "Ask @Check tests, then keep [Attached file: notes.txt].",
        tags: [.init(session: child, existing: [])])
      let opened = HostLog()
      let qCard = DecisionCard(
        id: "question", carryingSessionId: "current", title: "Questions", detail: "",
        kind: .form(fields: [
          .init(key: "next", title: "Next", kind: .multipleChoice),
          .init(key: "secret", title: "Private", kind: .text, isSecret: true),
        ]),
        phase: "claude_question")
      let qResp = DecisionResponse.formWithNotes(
        values: [
          "next": .textList(values: ["Test", enc]), "secret": .text(value: "private answer"),
        ], notes: [:])
      #expect(
        TranscriptLayout.items(for: [ansRow]).first?.isTurnBoundary == true
          && ErrorRowView.isWorkspaceMissing(eAct) && !ErrorRowView.isNeutral(eAct)
          && ErrorRowView.diagnostics(for: eAct).map(\.id) == ["code", "trace"]
          && ErrorRowView.isNeutral(Activity(kind: .error, title: "Budget", status: "info"))
          && AnswerSessionTag.splitSubmitted(child.marker) == [.text(child.marker)])
      try await withSlot(ActivityRowView(row: ansRow).makeView(in: .init())) { win in
        try win.expectShows("Questions answered", "Which region?", "West", "Claude Code")
        let noCtrls = win.controlFrames.isEmpty
        let cases: [(Row, String, String, [String])] = [
          (
            actRow(
              .terminal, dets: [det("input", "make"), det("stdout", "built"), det("stderr", "w")]),
            "make", "built", ["built", "w"]
          ),
          (
            actRow(.compaction, title: "Compacted", dets: [det("summary", "Kept plan")]),
            "Compacted", "Kept plan", ["Kept plan"]
          ),
          (
            actRow(
              .unknown, "unk", title: "Custom", dets: [det("payload", "raw-json", code: true)]),
            "This item type is not supported in the app yet.", "raw-json", ["raw-json"]
          ),
          (
            actRow(
              .browser, "br", title: "Browser", sum: "Opened",
              dets: [det("url", "https://example.com", code: true)]), "Opened",
            "https://example.com",
            ["Recorded activity only. Nothing runs on this device.", "https://example.com"]
          ),
        ]
        for (row, shown, hid, rev) in cases {
          try await win.drive(
            .show(ActivityRowView(row: row).makeView(in: .init())),
            .see([shown], hidden: [hid]), .ctl(0), .see(rev, hidden: []), .ctl(0), .not(hid))
        }
        try await win.drive(
          .show(
            DetailSectionsView(
              sections: (0..<3).map { det("s\($0)", "Text \($0)") }, rowID: "row", maxSections: 2
            ).makeView(in: .init())),
          .see(["Text 1", "1 more sections are available in the web app."], hidden: ["Text 2"]),
          .show(ErrorRowView(row: eRow, activity: eAct).makeView(in: .init())),
          .has("Workspace missing", "Deleted", "ENOENT", "mkdir"),
          .show(
            DecisionCardView(
              card: qCard, phase: qResp.answeredPhase, isReadOnly: false, respond: nil
            ).makeView(in: ctx(Acts(openSession: { opened.add($0) })))),
          .see(["@Check tests"], hidden: ["private answer"]), .ctl(0),
          .exp(noCtrls && opened.entries == [child.id]))
      }
    }
    @Test func retriesAndSideQuestions() async throws {
      let cell = MacRetryCell(style: textCellStyle())
      func showR(_ id: String, _ title: String, _ sum: String, _ live: Bool, _ ver: Int = 0) {
        let row = Fix.activityRow(.retry, id: id, title: title, summary: sum, isStreaming: live)
        cell.show(segRow(.item(.activity(row))), version: ver, width: 340)
      }
      showR("r1", "Retrying", "Attempt 1", true)
      let spin = try cell.firstSubview(NSProgressIndicator.self)
      let st1 = (!spin.isHidden, cell.axLbl)
      let st2 = also({ showR("r1", "Retried", "Attempt 1", false, 1) }, (spin.isHidden, cell.axLbl))
      showR("r2", "Retrying", "", true)
      #expect(
        st1 == (true, "Retrying, Attempt 1") && st2 == (true, "Retried, Attempt 1")
          && !spin.isHidden && cell.axLbl == "Retrying")
      let rConv = Live.of([
        tCall("tool"),
        Fix.activityRow(
          .retry, id: "retry", title: "Retrying", summary: "Attempt 2", isStreaming: true),
      ])
      try await withSizedTable(rConv, 420, 720) { drv, ctrl in
        let (_, fold) = try ctrl.workedFold()
        let inline = try req(fold.itemsView as? TranscriptWorkedContent).firstSubview(
          MacRetryCell.self)
        let iSpin = try inline.firstSubview(NSProgressIndicator.self)
        let wasOn = !iSpin.isHidden
        try await rConv.sync(drv.win) {
          ($0.rows[1].isStreaming, $0.header.status) = (false, .running)
        }
        #expect(wasOn && inline.isDescendant(of: fold) && iSpin.isHidden)
      }
      let aDets = [
        det("question", "Which **task**?"),
        det(
          "answer",
          "See [notes](https://example.com/notes).\n\n| Task | State |\n|---|---|\n| Test | Done |"),
      ]
      let aside = actRow(.sidechat, "aside", sum: "Unused", dets: aDets)
      var (opened, links, aActs): ([Row], HostLog, Acts) = ([], HostLog(), .init())
      (aActs.openSideChat, aActs.openURL) = (
        { opened.append($0) }, { links.add($0.absoluteString) }
      )
      try await withRows([usr("q"), tCall("call"), aside, ans("a", "Done.")], acts: aActs) {
        win, ctrl in
        let card = try req(
          try ctrl.cell(aside.id, as: MacActivityDisclosureCell.self).content
            as? MacSideQuestionActivity)
        let txt = try card.firstSubview(MacSentMessageBody.self).firstSubview(
          MessageTextContentView.self)
        try await win.drive(
          .clk(try card.firstSubview(MacPressButton.self)),
          .act {
            try $0.click(
              txt.textView.convert(try req(txt.linkRects.first).rect.center, to: $0.host))
          },
          .exp(opened == [aside] && links.entries == ["https://example.com/notes"]))
      }
      let pConv = Live.of([actRow(.sidechat, "pending", sum: "Working")])
      try await withSizedTable(pConv, 700, 500) { drv, ctrl in
        let (idx, initH) = (
          try ctrl.idx("pending"),
          try ctrl.cell("pending", as: MacActivityDisclosureCell.self).idealHeight
        )
        pConv.state.rows[0].activity?.details = [
          det("question", "Why?"), det("answer", "First **reason**.\n\nAnother."),
        ]
        pConv.state.revision += 1
        #expect(await drv.win.waitUntil { ctrl.rowH(idx) > initH })
      }
    }
  }

  @Suite("Transcript markers, worked folds, diffs and tools", .serialized)
  @MainActor struct TranscriptMarkersAndWorkedTests {
    init() { SystemSideEffects.reset() }
    private func thought(_ txt: String = "Read **example** source.", live: Bool = false) -> Row {
      Fix.activityRow(
        .reasoning, id: "thought", summary: "Inspecting", details: [det("summary", txt)],
        isStreaming: live)
    }
    @Test func markersIncomingAndNotices() async throws {
      let (peer, log) = (EditedValue<String?>("Peer review"), HostLog())
      var acts = Acts()
      (acts.sessionTitle, acts.openSession) = ({ _ in peer.value }, { log.add($0) })
      let origRow = Row(
        id: "m1", role: .user, text: "Review PR 12?\nSmall.", originSessionId: "sess-peer")
      try await withRows([origRow], acts: acts) { win, _ in
        let cell = try textCell("m1", in: win)
        let hdr = try req(cell.accessoryViews.first as? TranscriptTableSessionOrigin)
        try await win.drive(
          .clk(hdr.sender),
          .exp(
            log.entries == ["sess-peer"] && cell.message?.originFold == .collapsed
              && win.focus(hdr.disclosure)),
          .act { try $0.press(keyCode: 49, characters: " ") }, .run(),
          .exp(
            cell.message?.originFold == .expanded && !cell.runs.isEmpty && hdr.disclosure.axPress()),
          .run(), .exp(cell.message?.originFold == .collapsed && cell.runs.isEmpty),
          .act { _ in peer.value = nil }, .run(),
          .exp(!hdr.sender.axPress() && log.take() == ["sess-peer"]))
      }
      var subActs = Acts()
      (subActs.openChild, subActs.openSession) = (log.tap("child"), log.tap("session"))
      func subMark(_ id: String) -> Row {
        actRow(.subagentMarker, id, title: "Completed", sum: "Inspect", dets: [det("session", id)])
      }
      try await withRows(
        [usr("p"), tCall("first"), subMark("nested"), ans("a"), subMark("last")], acts: subActs
      ) { win, ctrl in
        let (_, fold) = try ctrl.workedFold()
        let opened = fold.button.axPress()
        try await letTasksRun(win)
        let worked = try req(fold.itemsView as? TranscriptWorkedContent)
        try win.click(
          try worked.firstSubview(MacActivityMarkerCell.self).firstSubview(NSButton.self))
        let lastBtn = try ctrl.cell("last", as: MacActivityMarkerCell.self).firstSubview(
          NSButton.self)
        subActs.openChild = nil
        ctrl.environment.values?.conversationActions = subActs
        #expect(opened && lastBtn.axPress() && log.take() == ["child nested", "session last"])
      }
      let nRow = Fix.activityRow(
        .systemNotice, id: "timer", title: "Timer fired", status: "timer_fired",
        details: [det("body", "Check build")])
      let nConv = Live.of([nRow])
      try await withSizedTable(nConv, 380, 720) { drv, ctrl in
        let (win, idx) = (drv.win, try ctrl.idx("timer"))
        let cell = try ctrl.cell("timer", as: MacSystemNoticeCell.self)
        let (tog, closed) = (try cell.firstSubview(NSButton.self), ctrl.rowH(idx))
        try await win.tap(tog)
        let detail = try req(cell.subviewsOf(NSTextField.self).first { $0.isSelectable })
        let opened = ctrl.rowH(idx) > closed && detail.stringValue == "Check build"
        try await nConv.sync(win) { $0.rows[0].activity?.title = "Timer completed" }
        let upd =
          tog.axLbl == "System: Timer completed" && (unsafe detail.superview === cell)
          && tog.axPress()
        try await letTasksRun(win)
        let ok = opened && upd && ctrl.rowH(idx) == closed
        #expect(ok)
      }
      let reused = MacSystemNoticeCell(style: textCellStyle(), folds: TranscriptTableFolds())
      func showN(_ id: String, _ txt: String) {
        reused.show(
          segRow(
            .item(.activity(actRow(.systemNotice, id, title: "Notice", dets: [det("body", txt)])))),
          version: 0, width: 300)
      }
      showN("first", "Details")
      let rTog = try reused.firstSubview(NSButton.self)
      _ = (rTog.performClick(nil), showN("other", "  \n "))
      let hidOther = rTog.isHidden && !rTog.isEnabled
      showN("first", "Details")
      #expect(hidOther && rTog.axVal == "Expanded")
    }
    @Test func taskMarkerLinksAndHelpers() async throws {
      let (log, list) = (HostLog(), EditedValue(ListedTasks.shown(["test"])))
      let links = TaskMarkerLinks(listed: { list.value }, open: { log.add($0 ?? "plan") })
      let plan = Fix.activityRow(.taskMarker, id: "plan", title: "Made a plan", status: "plan")
      let task = Fix.activityRow(
        .taskMarker, id: "m1", title: "Completed", summary: "Run tests", status: "done",
        details: [
          det("task", "test", code: true), det("text", "All green"), det("list", "The plan"),
        ])
      try await withRows([plan, task], env: Ctx().setting(\.taskMarkerLinks, links)) { win, ctrl in
        let tCell = try ctrl.cell("m1", as: MacActivityMarkerCell.self)
        let tBtn = try tCell.firstSubview(NSButton.self)
        let pBtn = try ctrl.cell("plan", as: MacActivityMarkerCell.self).firstSubview(NSButton.self)
        try await win.drive(
          .clk(tBtn), .act { _ in list.value = .shown([]) }, .run(),
          .exp(tBtn.isHidden && !tBtn.isEnabled && pBtn.axPress()),
          .act { _ in list.value = .hidden }, .run(),
          .exp(pBtn.isHidden && !pBtn.axPress()),
          .act { _ in list.value = .shown(["test"]) }, .run(),
          .exp(
            (try ctrl.cell("m1", as: MacActivityMarkerCell.self)) === tCell
              && tBtn.axPress() && log.take() == ["test", "plan", "test"]))
      }
      let syms: [(String?, String)] = [
        ("task_completed", "checkmark.circle"), ("task_failed", "exclamationmark.circle"),
        ("task_cancelled", "nosign"), ("interrupted", "nosign"), ("timer_fired", "bell"),
        ("terminal_idle", "apple.terminal"), (nil, "info.circle"),
      ]
      let waiting = Activity(kind: .taskMarker, title: "Waiting", status: "needs_input")
      let planAct = Activity(kind: .taskMarker, title: "Plan", status: "plan")
      let taskAct = Activity(
        kind: .taskMarker, title: "Done", summary: "Lint", status: "done",
        details: [det("task", "lint"), det("text", "Clean"), det("list", "Tasks")])
      let planTask = Activity(
        kind: .taskMarker, title: "Done", summary: "Ship", status: "done",
        details: [det("task", "ship"), det("list", "Plan")])
      let listed = TaskMarkerLinks(listed: { .shown(["lint"]) }, open: { log.add($0 ?? "plan") })
      for (act, id) in [(taskAct, "t1"), (planAct, "p1")] {
        try req(TranscriptMarker.tasksAction(act, rowID: id, links: listed)).perform()
      }
      func note(_ body: String) -> Activity {
        .init(kind: .systemNotice, title: "N", details: [det("body", body)])
      }
      typealias Mark = TranscriptMarker
      #expect(
        syms.allSatisfy { Mark.noticeSymbol($0.0) == $0.1 } && Mark.noticeBody(note(" \n ")) == nil
          && Mark.noticeBody(note("Done")) == "Done" && Mark.waitsForReader(waiting)
          && !Mark.waitsForReader(planAct) && Mark.isPlanLine(planAct)
          && Mark.task(taskAct) == "lint"
          && Mark.droppedNote(taskAct) == "Clean \u{00B7} No longer in the task list"
          && Mark.droppedNote(planTask) == "No longer in the plan"
          && Mark.tasksAction(
            taskAct, rowID: "t1", links: .init(listed: { .hidden }, open: { _ in })) == nil
          && Mark.tasksAction(planTask, rowID: "t2", links: listed) == nil
          && log.take() == ["lint", "plan"])
    }
    @Test func workedFoldsAndLiveReasoning() async throws {
      let rows = [
        usr("q"), thought(), tCall("first", "Read"), tRes("out", "first", out: "Actual"),
        tCall("second", "Find"), ans("a", "Done."),
      ]
      try await withRows(rows) { win, ctrl in
        let (foldIdx, fold) = try ctrl.workedFold()
        let openFold = fold.button.axPress()
        let content = try req(fold.itemsView as? TranscriptWorkedContent)
        let reason = try content.firstSubview(MacWorkedReasoning.self)
        let grp = try content.firstSubview(TranscriptToolSummaryCell.self)
        _ = (try win.click(reason.toggle), win.settle())
        let fld = try req(
          win.views(NSTextField.self).first {
            $0.isDescendant(of: reason) && $0.stringValue.contains("example") && $0.isSelectable
          })
        try win.click(fld)
        let editor = try req(fld.currentEditor() as? NSTextView)
        let sel = also({ editor.selectAll(nil) }, editor.selectedRange())
        _ = (grp.header.toggle.performClick(nil), win.settle())
        try req(
          try grp.firstSubview(TranscriptToolGroupChildren.self).cards.first
            as? TranscriptToolChildCard
        ).header.toggle.performClick(nil)
        win.settle()
        #expect(
          openFold && editor.selectedRange() == sel
            && ctrl.rowRect(foldIdx).height == fold.idealHeight
            && fold.button.axPress() && fold.itemsView == nil && fold.button.axPress()
            && ctrl.disclosures.madeChoice("tool-first") == true)
      }
      let live = Live(
        conv([usr("q"), thought("First.\n\nInspect **source**.", live: true)], status: .running))
      try await withSizedTable(live, textCellWidth, 720) { drv, _ in
        let (win, reason) = (drv.win, try drv.win.first(MacWorkedReasoning.self))
        let prose = try reason.firstSubview(MessageTextContentView.self)
        prose.textView.setSelectedRange(rng(0, 5))
        try await live.sync(win) {
          $0.rows[1] = thought(
            "First.\n\nInspect **source**.\n\nRead [guide](https://example.org).", live: true)
        }
        let expOK =
          reason.toggle.axVal == "Expanded" && prose.isDescendant(of: reason)
          && prose.textView.selectedRange() == rng(0, 5)
        try win.click(reason.toggle)
        let closedNow = !prose.isDescendant(of: reason)
        try await live.sync(win) { $0.rows[1] = thought("Later", live: true) }
        let ok = expOK && closedNow && reason.toggle.axVal == "Collapsed"
        #expect(ok)
      }
      let (turnLive, item) = (
        EditedValue(true), TranscriptItem.activity(actRow(.error, title: "A step"))
      )
      try await withTranscript { base in
        let vals = base.setting(\.transcriptDisclosures, TDisc())
        return ObservedContent(
          reading: { turnLive.value },
          render: {
            WorkedFold(items: [item], isLive: $0, duration: nil, decorations: [:]).makeView(
              in: vals)
          })
      } run: { win in
        try await win.drive(
          .has("A step"), .act { _ in turnLive.value = false }, .evn { try !$0.shows("A step") },
          .ctl(0), .evn { try $0.shows("A step") },
          .act { _ in turnLive.value = true }, .wait,
          .act { _ in turnLive.value = false }, .run(400), .has("A step"))
      }
    }
    @Test func diffViewToolRowAndSubagent() async throws {
      let lines: [DiffSummary.Line] = [
        .init(kind: .header, text: "@@ changes @@"), .init(kind: .removed, text: "-old 🧪"),
        .init(kind: .added, text: "+new value"), .init(kind: .context, text: ""),
        .init(kind: .context, text: " omitted"),
      ]
      let diff = DiffSummary(files: ["sample.swift"], added: 1, removed: 1, lines: lines)
      let panel = DiffView(
        diff: diff, maxLines: 4, codeFont: .monospacedSystemFont(ofSize: 19, weight: .regular)
      ).makeView(in: .init())
      try await withSlot(panel, width: 370, height: 220) { win in
        let dTxt = try win.view(NSTextView.self, id: "transcript-diff-lines")
        let range = NSRange(try req(dTxt.string.range(of: "-old 🧪\n+new")), in: dTxt.string)
        let foc = win.focus(dTxt)
        dTxt.setSelectedRange(range)
        let wrote =
          dTxt.writeSelection(to: SystemSideEffects.pasteboard, types: dTxt.writablePasteboardTypes)
          && copiedText() == "-old 🧪\n+new"
        _ = (
          panel.apply(
            DiffView(diff: diff, maxLines: 4, codeFont: .systemFont(ofSize: 21), wrapsLines: true),
            in: .init()), win.settle()
        )
        let pressed = try win.withAccessibilityTree {
          try req(try win.accessibilityElement("copy-diff") as? NSButtonCell)
            .accessibilityPerformPress()
        }
        try await win.drive(
          .exp(
            foc && wrote && dTxt.selectedRange() == range && pressed
              && copiedText() == lines.map(\.text).joined(separator: "\n")),
          .resz(700, 900),
          .show(
            ToolRowView(entry: toolEntry("call", args: "ls", out: "file.txt")).makeView(in: .init())
          ),
          .not("file.txt"), .ctl(0), .has("file.txt"),
          .exp(win.views(MacCodeBlock.Panel.self).map(\.textView.string).contains("ls")),
          .ctl(0), .evn { try !$0.shows("file.txt") },
          .show(
            TranscriptView(
              state: PreviewData.subagentConversation, actions: .init(respond: { _, _ in })
            ).makeView()),
          .slp(0.3), .has("migrate --check"))
      }
    }
    @Test func toolDetailsShellAndWorkedReuse() throws {
      let (style, disc, log) = (textCellStyle(), TDisc(), HostLog())
      let (detV, shell) = (
        MacToolDetails(style: style, disclosures: disc),
        TranscriptTableShellCell(style: style, folds: .init())
      )
      func showDet(_ ent: ToolEntry) { detV.show(ent, width: 340, styleSerial: 0) }
      func showSh(_ ent: ToolEntry, _ id: String = "shell-1", _ ver: Int = 1) {
        shell.show(ent, as: .init(id: "tool:\(id)", version: ver, width: 340))
      }
      let structured = toolEntry(
        "read-call", "Read", args: #"{"file_path":"/work/app.swift","offset":10}"#, out: "line 1")
      showDet(structured)
      let initPick = !detV.picker.isHidden && detV.picker.selectedSegment == 0
      detV.picker.selectedSegment = 1
      _ = detV.picker.sendAction(detV.picker.action, to: detV.picker.target)
      let hidPlain = also(
        { showDet(toolEntry("plain", "Shell", args: "echo hi", out: "hi")) }, detV.picker.isHidden)
      showDet(structured)
      shell.idealSizeChanged = { _ in log.add("resized") }
      var live = tCall("shell-1", dets: [det("arguments", "echo ok", code: true)])
      live.isStreaming = true
      live.activity?.status = "in_progress"
      showSh(ToolEntry(call: live, result: nil), "shell-1", 0)
      let closedH = shell.idealHeight
      let liveMenu =
        (shell.menu?.items.first?.isEnabled, shell.menu?.items.last?.isEnabled) == (true, false)
      shell.header.toggle.performClick(nil)
      let expOK = shell.header.expanded && shell.idealHeight > closedH && log.entries == ["resized"]
      let done = toolEntry("shell-1", args: "echo ok", out: "ok")
      showSh(done)
      let copies = [0, 1].map { idx in
        also({ shell.menu?.performActionForItem(at: idx) }, copiedText())
      }
      let colTwo = also(
        { showSh(toolEntry("shell-2", out: "two"), "shell-2", 0) }, !shell.header.expanded)
      showSh(done)
      let worked = TranscriptWorkedContent(style: style, disclosures: TDisc())
      let tItem = TranscriptItem.activity(thought("Inspecting"))
      let grp = TranscriptItem.tools(
        id: "g1", entries: [toolEntry("t1", "Read"), toolEntry("t2", "Grep")])
      let shown1 = worked.show([tItem, grp], id: "w1", version: 0, width: 340)
      let reason1 = try worked.firstSubview(MacWorkedReasoning.self)
      let sum1 = try worked.firstSubview(TranscriptToolSummaryCell.self)
      #expect(
        initPick && disc.madeChoice("tool-raw-read-call") == true && hidPlain
          && !detV.picker.isHidden
          && detV.picker.selectedSegment == 1 && liveMenu && expOK && copies == ["echo ok", "ok"]
          && colTwo && shell.header.expanded && shown1
          && worked.show([grp, tItem], id: "w1", version: 1, width: 340)
          && (try? worked.firstSubview(MacWorkedReasoning.self)) === reason1
          && (try? worked.firstSubview(TranscriptToolSummaryCell.self)) === sum1
          && !worked.show(
            [tItem, .message(ans("a1", "Unsupported"))], id: "w1", version: 2, width: 340)
      )
    }
  }
#endif
