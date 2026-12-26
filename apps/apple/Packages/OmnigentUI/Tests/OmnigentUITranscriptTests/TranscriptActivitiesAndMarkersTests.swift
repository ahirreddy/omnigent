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

  private typealias DiscCell = MacActivityDisclosureCell
  @Suite("Transcript messages, errors, receipts and activities", .serialized) @MainActor
  struct TranscriptMessagesAndErrorsTests {
    init() { Side.reset() }
    private func errRow(
      code: String? = nil, rem: String? = nil, extra: [DetailSection] = [],
      rec: FailureRecovery? = nil
    ) -> Row {
      let dets =
        extra
        + [code.map { det("code", $0) }, rem.map { det("remediation", $0) }].compactMap(\.self) + [
          det("cause", "The cause")
        ]
      return TFix.activityRow(
        .error, title: "Turn failed", summary: "The message", details: dets, isFailure: true,
        recovery: rec)
    }
    private func receipt(_ dets: [DetailSection], title: String = "Questions answered") -> Row {
      var row = TFix.activityRow(
        .answeredDecision, id: "item:answer", title: title, status: "submitted", details: dets)
      row.agent = "claude-native-ui"
      return row
    }
    @Test func messageMenusAttachmentsReceiptsAndCatchup() async throws {
      let log = HostLog()
      var acts = Acts(
        forkFrom: { log.add("fork:\($0.id)") },
        messageURL: { URL(string: "https://example.com/c?message=\($0.id)") })
      (acts.editSentMessage, acts.openAttachment) = (
        { log.add("edit:\($0.text)") }, { log.add("attach:\($0.id)") }
      )
      func rowV(_ row: Row, _ convActs: Acts = acts) -> NSView {
        MessageRowView(row: row, decoration: .init()).makeView(in: ctx(convActs))
      }
      try await withSlot(rowV(TFix.answer("a", "Body"))) { win in
        let menu = try req(win.firstContextMenu())
        let titles = ["Copy", "Fork from Here\u{2026}", "Copy Link", "Share", "Copy Message ID"]
        for item in titles.prefix(3) { try win.choose(item, in: menu) }
        let menuOK =
          menu.titles == titles && log.take() == ["fork:a"]
          && copiedText() == "https://example.com/c?message=a"
        var refused = Acts()
        refused.forkUnavailableReason = "Only the owner"
        let file = Attachment(
          id: "f", kind: .file, title: "notes.pdf", reference: "file-1", mimeType: "application/pdf"
        )
        let longTxt = rep("a", UserPrompt.collapseThreshold + 5)
        let expLbl = UserPrompt.expandTitle(longTxt)
        try await win.drive(
          .show(rowV(TFix.questionReply("u"))),
          .act { try $0.choose("Edit and Resend", in: req($0.firstContextMenu())) },
          .show(rowV(TFix.answer("a"), refused)),
          .exp(
            menuOK && log.take() == ["edit:\u{21AA} Re: Color?\nBlue\n\nLarge"]
              && (try win.firstContextMenu()?.items.first { $0.title.hasPrefix("Fork") }?.isEnabled
                == false)
          ), .show(rowV(Row(id: "a", role: .assistant, text: "", isStreaming: true))),
          .has("Preparing a reply"),
          .show(rowV(Row(id: "a", role: .assistant, text: "Cut", interrupted: true))),
          .has("Interrupted"), .resz(win.host.bounds.width, 4_000),
          .show(AttachmentStrip(attachments: [file]).makeView(in: ctx(acts))), .ctl(0),
          log.got(["attach:f"]), .show(UserPromptBody(text: longTxt).makeView(in: .init())),
          .has(expLbl), .ctl(0), .has("Collapse prompt"), .ctl(0), .has(expLbl))
      }
      let (focus, disc) = (TFocus(), TDisc())
      (focus.flashDuration, _) = (.milliseconds(30), focus.flash("one"))
      for _ in 0..<200 where focus.flashedRowID != nil {
        try await Task.sleep(for: .milliseconds(5))
      }
      var thought = TFix.activityRow(.reasoning, isStreaming: true)
      var liveSt = TranscriptReasoningState(disclosures: disc)
      let liveDur = also({ liveSt.show(thought) }, liveSt.duration)
      thought.isStreaming = false
      liveSt.show(thought)
      chk(focus.flashedRowID == nil, liveDur == nil, liveSt.duration != nil)
      let catchup = Live.of((0..<10).flatMap { [TFix.user("u\($0)"), TFix.answer("a\($0)")] })
      try await withWindow(
        TableTranscriptHost(conversation: catchup, actions: .init()).makeView(), width: 500,
        height: 232
      ) { win in
        try await letOpeningEnd(win)
        let drv = TDrv(screen: win)
        let (scroll, reading) = (try req(drv.scrollView), drv.offset)
        try await win.drive(
          .act { $0.liveScroll(scroll, began: true) },
          .run { catchup.append(TFix.answer("late", "One more line")) }, .run(200),
          .exp(drv.offset == reading), .act { $0.liveScroll(scroll, began: false) },
          .til(drv.offset > reading + 10))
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
        let card = try ctrl.cell(planRow.id, as: DiscCell.self)
        let (btn, closed) = (try win.button("answered-plan-\(planRow.id)"), card.idealHeight)
        try await win.drive(
          .clk(btn), .evn { try $0.shows("Restore session") && card.idealHeight > closed },
          .exp(btn.axPress()), .tick, .not("Restore session"),
          .act { scr in
            let (bnds, bRect) = (card.frameIn(scr.host), btn.frameIn(scr.host))
            let target = try req(
              scr.controlFrames.first { bnds.contains($0.center) && !bRect.contains($0.center) })
            try scr.click(target.center)
          }, .exp(card.idealHeight == closed && opened.entries == [sess.id]))
      }
    }
    @Test func errorRecoverySignInActivitiesAndSideQuestions() async throws {
      var (retried, forks, acts): ([Row], [Bool], Acts) = ([], [], .init())
      (acts.retryFailedTurn, acts.forkToRecover) = ({ retried.append($0) }, { forks.append($0) })
      var row = errRow(
        code: "workspace_missing", rem: "recover", extra: [det("trace", "Frame one")], rec: .resume)
      row.text = "Raw failure"
      try await withRows([row], acts: acts) { win, ctrl in
        let idx = try ctrl.idx(row.id)
        let closed = try ctrl.cell(row.id, as: DiscCell.self).idealHeight
        let diag = try win.button("error-diagnostics-row")
        try await win.drive(
          .btnID("error-retry-row"), .btnID("error-fork-row"), .btnID("error-copy-recovery-row"),
          .exp(retried == [row] && forks == [true] && copiedText() == "recover"), .clk(diag),
          .til(ctrl.rowH(idx) > closed), .has("Frame one"), .exp(diag.axPress()),
          .til(ctrl.rowH(idx) == closed))
      }
      var outcomes: [SignInOutcome] = [.opened(code: "ABCD"), .notPending]
      var signActs = Acts()
      signActs.openSignIn = { outcomes.removeFirst() }
      try await withRows(
        [errRow(code: "databricks_sign_in_pending", rec: .continue)], acts: signActs
      ) { win, _ in
        let (link, copy) = try (
          win.button("error-sign-in-row"), win.button("error-sign-in-code-row")
        )
        try await win.drive(
          .clk(link), .til(!copy.isHidden && link.isEnabled), .clk(copy),
          .exp(copiedText() == "ABCD"), .clk(link), .til(copy.isHidden && link.isEnabled))
      }
      let child = AnswerSession(id: "child-17", title: "Check tests", isSubagent: true)
      let enc = AnswerSessionTag.expand(
        "Ask @Check tests.", tags: [.init(session: child, existing: [])])
      let opened = HostLog()
      let qCard = DecisionCard(
        id: "question", carryingSessionId: "current", title: "Questions", detail: "",
        kind: .form(fields: [
          .init(key: "next", title: "Next", kind: .multipleChoice),
          .init(key: "secret", title: "Private", kind: .text, isSecret: true),
        ]), phase: "claude_question")
      let qResp = DecisionResponse.formWithNotes(
        values: ["next": .textList(values: [enc]), "secret": .text(value: "private answer")],
        notes: [:])
      try await withSlot(
        ActivityRowView(
          row: TFix.activityRow(.terminal, details: [det("input", "make"), det("stdout", "built")])
        ).makeView(in: .init())
      ) { win in
        try await win.drive(
          .see(["make"], hidden: ["built"]), .ctl(0), .has("built"), .ctl(0), .not("built"),
          .show(
            DetailSectionsView(
              sections: (0..<3).map { det("s\($0)", "Text \($0)") }, rowID: "row", maxSections: 2
            ).makeView(in: .init())),
          .see(["Text 1", "1 more sections are available in the web app."], hidden: ["Text 2"]),
          .show(
            DecisionCardView(
              card: qCard, phase: qResp.answeredPhase, isReadOnly: false, respond: nil
            ).makeView(in: ctx(Acts(openSession: { opened.add($0) })))),
          .see(["@Check tests"], hidden: ["private answer"]), .ctl(0),
          .exp(opened.entries == [child.id]))
      }
      let rConv = Live.of([
        TFix.toolCall("tool"),
        TFix.activityRow(
          .retry, id: "retry", title: "Retrying", summary: "Attempt 2", isStreaming: true),
      ])
      try await withTable(rConv, width: 420, height: 720) { drv, ctrl in
        let (_, fold) = try ctrl.workedFold()
        let host = try req(fold.itemsView as? TranscriptWorkedContent)
          .firstSubview(MacActivityRowHost.self)
        let wasOn = (try? host.firstSubview(LoopingLayerHost.self)) != nil
        try await rConv.sync(drv.win) {
          ($0.rows[1].isStreaming, $0.header.status) = (false, .running)
        }
        chk(wasOn, (try? host.firstSubview(LoopingLayerHost.self)) == nil)
      }
      let aside = TFix.activityRow(
        .sidechat, id: "aside", summary: "Unused",
        details: [
          det("question", "Which **task**?"),
          det("answer", "See [notes](https://example.com/notes)."),
        ])
      var (sideOpened, links, aActs): ([Row], HostLog, Acts) = ([], HostLog(), .init())
      (aActs.openSideChat, aActs.openURL) = (
        { sideOpened.append($0) }, { links.add($0.absoluteString) }
      )
      try await withRows([TFix.user("q"), TFix.toolCall("call"), aside, TFix.answer("a", "Done.")], acts: aActs) {
        win, ctrl in
        let card = try req(
          ctrl.cell(aside.id, as: DiscCell.self).content as? TranscriptSideQuestionCard)
        let txt = try card.firstSubview(MessageTextContentView.self)
        try await win.drive(
          .clk(try card.firstSubview(MacPressButton.self)),
          .act {
            let ctr = try req(txt.linkRects.first).rect.center
            try $0.click(txt.textView.convert(ctr, to: $0.host))
          }, .exp(sideOpened == [aside] && links.entries == ["https://example.com/notes"]))
      }
    }
  }
  @Suite("Transcript markers, worked folds, diffs and tools", .serialized) @MainActor
  struct TranscriptMarkersAndWorkedTests {
    init() { Side.reset() }
    private func thought(_ txt: String = "Read **example** source.", live: Bool = false) -> Row {
      TFix.activityRow(
        .reasoning, id: "thought", summary: "Inspecting", details: [det("summary", txt)],
        isStreaming: live)
    }
    @Test func markersIncomingNoticesAndTaskLinks() async throws {
      let (peer, log) = (Val<String?>("Peer review"), HostLog())
      var acts = Acts()
      (acts.sessionTitle, acts.openSession) = ({ _ in peer.value }, { log.add($0) })
      let origRow = Row(
        id: "m1", role: .user, text: "Review PR 12?\nSmall.", originSessionId: "sess-peer")
      try await withRows([origRow], acts: acts) { win, _ in
        let cell = try textCell("m1", in: win)
        try await win.drive(
          .exp(cell.accessoryViews.first is TranscriptTableAccessoryView),
          .btnID("message-origin-open-sess-peer"),
          .exp(log.entries == ["sess-peer"] && cell.message?.originFold == .collapsed),
          .btnID("expand-session-message"), .run(),
          .exp(cell.message?.originFold == .expanded && !cell.runs.isEmpty),
          .btnID("collapse-session-message"), .run(),
          .exp(cell.message?.originFold == .collapsed && cell.runs.isEmpty),
          .run { peer.value = nil }, .run(),
          .exp((try? win.button("message-origin-open-sess-peer")) == nil))
      }
      _ = log.take()
      var subActs = Acts()
      (subActs.openChild, subActs.openSession) = (log.tap("child"), log.tap("session"))
      func subMark(_ id: String) -> Row {
        TFix.activityRow(.subagentMarker, id: id, title: "Completed", summary: "Inspect", details: [det("session", id)])
      }
      try await withRows(
        [TFix.user("p"), TFix.toolCall("first"), subMark("nested"), TFix.answer("a"), subMark("last")], acts: subActs
      ) { win, ctrl in
        let (_, fold) = try ctrl.workedFold()
        _ = (fold.button.axPress(), try await letTasksRun(win))
        let worked = try req(fold.itemsView as? TranscriptWorkedContent)
        try win.click(worked.firstSubview(MacActivityRowHost.self).firstSubview(NSButton.self))
        subActs.openChild = nil
        ctrl.environment.values?.conversationActions = subActs
        chk(
          try ctrl.cell("last", as: DiscCell.self).firstSubview(NSButton.self).axPress(),
          log.take() == ["child nested", "session last"])
      }
      let nConv = Live.of([
        TFix.activityRow(
          .systemNotice, id: "timer", title: "Timer fired", status: "timer_fired",
          details: [det("body", "Check build")])
      ])
      try await withTable(nConv, width: 380, height: 720) { drv, ctrl in
        let (win, idx) = (drv.win, try ctrl.idx("timer"))
        let cell = try ctrl.cell("timer", as: TranscriptSystemNoticeCell.self)
        let (tog, closed) = (try cell.firstSubview(NSButton.self), ctrl.rowH(idx))
        try await win.tap(tog)
        let opened = ctrl.rowH(idx) > closed
        try await nConv.sync(win) { $0.rows[0].activity?.title = "Timer completed" }
        let upd = tog.axLbl == "System: Timer completed" && tog.axPress()
        _ = (try await letTasksRun(win), chk(opened, upd, ctrl.rowH(idx) == closed))
      }
      let list = Val(ListedTasks.shown(["test"]))
      let links = TaskMarkerLinks(listed: { list.value }, open: { log.add($0 ?? "plan") })
      let plan = TFix.activityRow(.taskMarker, id: "plan", title: "Made a plan", status: "plan")
      let task = TFix.activityRow(
        .taskMarker, id: "m1", title: "Completed", summary: "Run tests", status: "done",
        details: [det("task", "test", code: true), det("text", "All green"), det("list", "Plan")])
      try await withRows([plan, task], env: ctx(\.taskMarkerLinks, links)) { win, ctrl in
        let tBtn = try ctrl.cell("m1", as: DiscCell.self).firstSubview(NSButton.self)
        let pBtn = try ctrl.cell("plan", as: DiscCell.self).firstSubview(NSButton.self)
        let firstHit = tBtn.axPress()
        list.value = .shown([])
        try await letTasksRun(win)
        chk(firstHit, pBtn.axPress(), log.take() == ["test", "plan"])
      }
      typealias Mark = TranscriptMarker
      let taskAct = try req(task.activity)
      chk(
        Mark.noticeSymbol("timer_fired") == "bell",
        Mark.droppedNote(taskAct) == "All green \u{00B7} No longer in the plan",
        Mark.tasksAction(taskAct, rowID: "t1", links: .init(listed: { .hidden }, open: { _ in }))
          == nil)
    }
    @Test func workedFoldsLiveReasoningDiffAndTools() async throws {
      let rows = [
        TFix.user("q"), thought(), TFix.toolCall("first", title: "Read"), TFix.toolResult("out", callID: "first", output: "Actual"),
        TFix.answer("a", "Done."),
      ]
      try await withRows(rows) { win, ctrl in
        let (foldIdx, fold) = try ctrl.workedFold()
        let openFold = fold.button.axPress()
        let content = try req(fold.itemsView as? TranscriptWorkedContent)
        let grp = try content.firstSubview(TranscriptToolSummaryCell.self)
        _ = (grp.header.toggle.performClick(nil), win.settle())
        try req(
          grp.firstSubview(TranscriptToolGroupChildren.self).cards.first as? TranscriptShellCell
        ).header.toggle.performClick(nil)
        win.settle()
        chk(
          openFold, ctrl.rowRect(foldIdx).height == fold.idealHeight, fold.button.axPress(),
          fold.itemsView == nil, ctrl.disclosures.madeChoice("tool-first") == true)
      }
      let live = Live(
        TFix.conv([TFix.user("q"), thought("First.\n\nInspect **source**.", live: true)], status: .running))
      try await withTable(live, height: 720) { drv, _ in
        let (win, reason) = (drv.win, try drv.win.first(TranscriptReasoningFold.self))
        let prose = try reason.firstSubview(MessageTextContentView.self)
        prose.textView.setSelectedRange(rng(0, 5))
        try await live.sync(win) {
          $0.rows[1] = thought("First.\n\nInspect **source**.\n\nMore.", live: true)
        }
        let expOK = reason.toggle.axVal == "Expanded" && prose.textView.selectedRange() == rng(0, 5)
        try win.click(reason.toggle)
        try await live.sync(win) { $0.rows[1] = thought("Later", live: true) }
        chk(expOK, reason.toggle.axVal == "Collapsed")
      }
      let lines: [DiffSummary.Line] = [
        .init(kind: .header, text: "@@ changes @@"), .init(kind: .removed, text: "-old 🧪"),
        .init(kind: .added, text: "+new value"),
      ]
      let diff = DiffSummary(files: ["sample.swift"], added: 1, removed: 1, lines: lines)
      try await withSlot(
        DiffView(
          diff: diff, maxLines: 4, codeFont: .monospacedSystemFont(ofSize: 19, weight: .regular)
        ).makeView(in: .init()), width: 370, height: 220
      ) { win in
        let dTxt = try win.view(NSTextView.self, id: "transcript-diff-lines")
        let range = NSRange(try req(dTxt.string.range(of: "-old 🧪\n+new")), in: dTxt.string)
        _ = (win.focus(dTxt), dTxt.setSelectedRange(range))
        let wrote =
          dTxt.writeSelection(to: Side.pasteboard, types: dTxt.writablePasteboardTypes)
          && copiedText() == "-old 🧪\n+new"
        let pressed = try win.withAccessibilityTree {
          try req(win.accessibilityElement("copy-diff") as? NSButtonCell)
            .accessibilityPerformPress()
        }
        try await win.drive(
          .exp(wrote && pressed && copiedText() == lines.map(\.text).joined(separator: "\n")),
          .resz(700, 900),
          .show(
            ToolRowView(entry: toolEntry("call", args: "ls", out: "file.txt")).makeView(in: .init())
          ), .not("file.txt"), .ctl(0), .has("file.txt"), .ctl(0),
          .evn { try !$0.shows("file.txt") },
          .show(
            TranscriptView(state: PData.subagentConversation, actions: .init(respond: { _, _ in }))
              .makeView()), .slp(0.3), .has("migrate --check"))
      }
      let (style, disc, log) = (textCellStyle(), TDisc(), HostLog())
      let detV = TranscriptToolDetails(style: style, disclosures: disc)
      let shell = TranscriptShellCell(style: style, disclosures: .init())
      detV.show(
        toolEntry("read-call", "Read", args: #"{"file_path":"/work/app.swift"}"#, out: "line 1"),
        width: 340, styleSerial: 0)
      detV.picker.selectedSegment = 1
      _ = detV.picker.sendAction(detV.picker.action, to: detV.picker.target)
      detV.show(toolEntry("plain", "Shell", args: "echo hi", out: "hi"), width: 340, styleSerial: 0)
      shell.idealSizeChanged = { _ in log.add("resized") }
      shell.show(
        toolEntry("shell-1", args: "echo ok", out: "ok"),
        as: .init(id: "tool:shell-1", version: 0, width: 340))
      let closedH = shell.idealHeight
      shell.header.toggle.performClick(nil)
      let copies = [0, 1].map { idx in
        also({ shell.menu?.performActionForItem(at: idx) }, copiedText())
      }
      let worked = TranscriptWorkedContent(style: style, disclosures: TDisc())
      let tItem = TranscriptItem.activity(thought("Inspecting"))
      let grp = TranscriptItem.tools(id: "g1", entries: [toolEntry("t1", "Read")])
      let shown1 = worked.show([tItem, grp], id: "w1", version: 0, width: 340)
      let reason1 = try worked.firstSubview(TranscriptReasoningFold.self)
      chk(
        disc.madeChoice("tool-raw-read-call") == true, detV.picker.isHidden, shell.header.expanded,
        shell.idealHeight > closedH, log.entries == ["resized"], copies == ["echo ok", "ok"],
        shown1, worked.show([grp, tItem], id: "w1", version: 1, width: 340),
        (try? worked.firstSubview(TranscriptReasoningFold.self)) === reason1,
        !worked.show([tItem, .message(TFix.answer("a1", "Unsupported"))], id: "w1", version: 2, width: 340))
    }
  }
#endif
