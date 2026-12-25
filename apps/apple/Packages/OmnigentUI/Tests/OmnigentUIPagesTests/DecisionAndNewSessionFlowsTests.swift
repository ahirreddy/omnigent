import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias DecisionCard = OmnigentUIComponents.DecisionCard

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Decision & new session cross-platform rules")
@MainActor struct DecisionAndNewSessionRulesTests {
  @Test func decisionAvailabilityAndDockRules() {
    let plain = DecisionAvailability(PreviewData.card("a", detail: "Delete report.md?"))
    let plan = DecisionAvailability(PreviewData.planReview)
    func delivery(_ state: NativeDelivery.State, _ verdict: NativeDelivery.Verdict?) -> DecisionCard
    {
      PreviewData.card(
        "k", detail: "Kiro",
        permissions: PermissionOptions(
          nativeDelivery: NativeDelivery(state: state, attempt: "a1", verdict: verdict)),
        acceptsFeedback: true)
    }
    let sending = DecisionAvailability(delivery(.sending, .accept))
    for card in PreviewData.decisions {
      for choice in PermissionChoice.choices(for: card) {
        #expect(DecisionRoute(choice.response) == .confirm(choice.response))
      }
    }
    var state = PreviewData.conversation
    state.decisions = PreviewData.dockDecisions
    let cmd = PreviewData.codexCommand.id
    let compact = DecisionDockModel(
      state: state, selectedID: nil, isExpanded: false, layoutWidth: .regular)
    let split = DecisionDockModel(
      state: state, selectedID: nil, isExpanded: false, layoutWidth: .regular,
      inline: .init(onScreen: [cmd], approvable: [cmd]))
    let expandedPlan = DecisionDockModel(
      state: state, selectedID: PreviewData.planReview.id, isExpanded: true, layoutWidth: .regular)
    let surfaces = DecisionSurfaces()
    surfaces.report("a", isOnScreen: true, showsApprove: true)
    let beforeLayout = surfaces.visibility.onScreen.isEmpty
    surfaces.layoutEnded()
    let afterShow = (surfaces.visibility.onScreen, surfaces.visibility.approvable)
    surfaces.report("a", isOnScreen: false, showsApprove: true)
    surfaces.layoutEnded()
    let viewport = CGRect(x: 0, y: 100, width: 400, height: 400)
    func place(_ minY: CGFloat, _ height: CGFloat, _ box: CGRect = viewport)
      -> InlineDecisionPlacement
    { .init(card: CGRect(x: 0, y: minY, width: 400, height: height), viewport: box) }
    #expect(
      plain.approveTitle == "Approve" && plain.canReject && !plain.canTellAgent
        && plan.approveTitle == "Approve plan" && plan.canTellAgent
        && plan.widening.map(\.response) == [.approveAllEdits]
        && DecisionAvailability(PreviewData.approval).widening.map(\.response)
          == [.approveDirectories]
        && sending.approveTitle == nil && !sending.canReject && !sending.canTellAgent
        && DecisionAvailability(delivery(.unconfirmed, .accept)).approveTitle
          == "Retry sending approval"
        && DecisionAvailability(delivery(.unconfirmed, .decline)).rejectTitle
          == "Retry sending rejection"
        && DecisionRoute(.approve) == .send(.approve)
        && DecisionAvailability.feedbackResponse(for: PreviewData.claudeBash, text: "  Only auth  ")
          == .declineWithFeedback(feedback: "Only auth")
        && DecisionAvailability.feedbackResponse(for: PreviewData.claudeBash, text: " \n ") == nil
        && DecisionAvailability.feedbackResponse(for: PreviewData.codexCommand, text: "No") == nil
        && compact.headline == "6 requests need you" && compact.compactCards.count == 3
        && compact.shortcutTarget == .init(cardID: cmd, surface: .dock)
        && !split.dockCards.contains { $0.id == cmd } && split.aboveCount == 1
        && split.shortcutTarget == .init(cardID: cmd, surface: .inline)
        && expandedPlan.shortcutCardID == nil
        && CommandReturnOwner.resolve(canSend: true, approvableCardID: cmd) == .send
        && CommandReturnOwner.resolve(canSend: false, approvableCardID: cmd) == .approve
        && beforeLayout && afterShow.0 == ["a"] && afterShow.1 == ["a"]
        && surfaces.visibility.onScreen.isEmpty
        && !InlineDecisionVisibility.isOnScreen(place(400, 300), wasOnScreen: false)
        && InlineDecisionVisibility.isOnScreen(place(400, 300), wasOnScreen: true)
        && !InlineDecisionVisibility.isOnScreen(place(470, 300), wasOnScreen: true)
        && InlineDecisionVisibility.isOnScreen(place(280, 1_200), wasOnScreen: false)
        && !InlineDecisionVisibility.isOnScreen(
          place(90, 205, CGRect(x: 0, y: 100, width: 400, height: 60)), wasOnScreen: false)
    )
  }

  @Test func formDraftsMentionsDotFoldersAndAliases() async {
    let fields = [
      FormField(
        key: "topic", title: "Topic", kind: .text, defaultValue: .text(value: "Weekly sync")),
      FormField(key: "count", title: "Guests", kind: .integer, defaultValue: .integer(value: 3)),
      FormField(key: "invite", title: "Invite", kind: .boolean, defaultValue: .bool(value: true)),
      FormField(
        key: "editor", title: "Notes", kind: .text, exactText: true,
        defaultValue: .text(value: "Fixes\n")),
    ]
    var draft = FormDraft()
    let initOK =
      draft.localProblem(for: fields) == nil
      && draft.values(for: fields)["topic"] == .text(value: "Weekly sync")
    (draft.text["topic"], draft.text["editor"]) = ("", "")
    let instant = Date(timeIntervalSince1970: 1_763_400_000)
    let noteField = FormField(
      key: "layout", title: "Layout", kind: .singleChoice, options: [FormOption(value: "Top bar")],
      acceptsNotes: true)
    var noteDraft = FormDraft()
    (noteDraft.selected["layout"], noteDraft.notes["layout"]) = (["Top bar"], "  Keep it light. ")
    let overlap = [
      FormField(key: "title", title: "Title", kind: .text),
      FormField(key: "pr", title: "PR title", kind: .text),
    ]
    let qField = [FormField(key: "x", title: "Which?", kind: .text)]
    for (phase, policy, detail, msg, expected) in [
      ("pre_tool_use", "claude_native_permission", "?", nil, "Claude has questions"),
      ("claude_mcp_elicitation", "claude_native_mcp_elicitation", "?", nil, "Questions"),
      (
        "workflow_request_input", nil, "Waiting for you on Pick cache",
        "Waiting for you on Pick cache", "Waiting for you on Pick cache"
      ),
    ] as [(String, String?, String?, String?, String)] {
      let card = DecisionCard(
        id: "q", carryingSessionId: "s", title: "Response requested", detail: detail ?? "",
        kind: .form(fields: qField), phase: phase, policyName: policy, message: msg)
      #expect(DecisionQuestionTitle.title(for: card) == expected)
    }
    let parent = AnswerSession(id: "conv_111", title: "Agent")
    let child = AnswerSession(id: "conv_222", title: "Agent", isSubagent: true)
    let tagOne = AnswerSessionTag(session: parent, existing: [])
    let tagTwo = AnswerSessionTag(session: child, existing: [tagOne])
    let expanded = AnswerSessionTag.expand(
      "Ask @Agent, @Agent (conv_2), and @Agentish.", tags: [tagOne, tagTwo])
    let mentionSrc = "Ask @Design re today"
    let caret = mentionSrc.index(mentionSrc.startIndex, offsetBy: "Ask @Design re".count)
    let match = AnswerSessionField.mention(in: mentionSrc, at: caret, titles: ["Design review"])
    func listing(at path: String?) -> FolderListing {
      FolderListing(
        path: path, parent: nil,
        folders: [
          .init(path: "/home/me/.config", name: ".config"),
          .init(path: "/home/me/src", name: "src"),
        ])
    }
    let recents = ["/home/me/src", "/home/me/.claude/worktrees/x"]
    let now = Date(timeIntervalSince1970: 2_000_000)
    let (boundary, readings) = (now.addingTimeInterval(-864_000), RemoteHostAliasReadings())
    await readings.refresh(
      .init(
        configured: { ["host.ssh", "host_missing.ssh", "host_old.ssh"] },
        sshFiles: { ["host.ssh": boundary, "host_old.ssh": boundary.addingTimeInterval(-1)] }))
    let report = RemoteHostInventory.Status(state: "running", hostname: "host.ssh")
    readings.match(reports: ["selector": report], failures: [:], now: now)
    let matchedHost = (readings.byHost["selector"], readings.matching("OLD"))
    readings.match(reports: ["first": report, "second": report], failures: [:], now: now)
    let failed = RemoteHostReadings(known: [:])
    await failed.refresh(
      .init(
        tools: [],
        aliases: .init(
          configured: { ["host_missing.ssh"] },
          sshFiles: { throw CocoaError(.fileReadNoPermission) }),
        discover: { throw CocoaError(.fileReadNoPermission) },
        status: { _ in
          Issue.record("alias probed")
          return .init(state: "")
        }), historical: [])
    #expect(
      initOK && draft.problem(for: fields[0]) == .missing("Enter Topic.")
        && draft.problem(for: fields[3]) == nil
        && draft.values(for: fields)["editor"] == .text(value: "")
        && FormDateText.date(
          from: FormDateText.string(from: instant, format: .dateTime), format: .dateTime) == instant
        && noteDraft.response(for: [noteField])
          == .formWithNotes(
            values: ["layout": .text(value: "Top bar")], notes: ["layout": "Keep it light."])
        && DecisionFormProblem(message: "PR title is taken.", fieldKey: "title").field(in: overlap)?
          .key == "title"
        && DecisionFormProblem(message: "Enter PR title.").field(in: overlap)?.key == "pr"
        && expanded.contains("\(parent.marker), \(child.marker), and @Agentish.")
        && match.map { String(mentionSrc[$0]) } == "@Design re"
        && listing(at: "/home/me").visibleFolders.map(\.name) == ["src"]
        && listing(at: "/home/me/.config").visibleFolders.map(\.name) == [".config", "src"]
        && NewSessionOptions(recentFolders: recents).offeredFolders == ["/home/me/src"]
        && NewSessionOptions(folder: "/home/me/.claude/worktrees/x", recentFolders: recents)
          .offeredFolders == recents
        && FolderListing.isInDotFolder("/a/.b/c") && !FolderListing.isInDotFolder("/a/b.c/d")
        && matchedHost.0 == RemoteHostAlias(id: "host.ssh", state: .available)
        && matchedHost.1 == [RemoteHostAlias(id: "host_old.ssh", state: .archived)]
        && readings.byHost.isEmpty && readings.unmatched.count == 3
        && failed.aliases.sshError != nil && failed.aliases.configError == nil)
  }
}

#if os(macOS)
  @Suite("Decision UI flows", .serialized)
  @MainActor struct DecisionFlowsTests {
    @Observable fileprivate final class CardModel {
      var phase: DecisionPhase = .pending
      var isReadOnly = false
    }
    private func sample(
      id: String = "card", title: String = "Approval requested", detail: String = "",
      kind: DecisionKind = .approval, permissions: PermissionOptions = PermissionOptions(),
      acceptsFeedback: Bool = false, answered: Bool = false, message: String? = nil,
      toolInput: String? = nil, targetSessionId: String? = nil
    ) -> DecisionCard {
      DecisionCard(
        id: id, carryingSessionId: "session", targetSessionId: targetSessionId, title: title,
        detail: detail, kind: kind, permissions: permissions, acceptsFeedback: acceptsFeedback,
        answered: answered, message: message, toolInput: toolInput)
    }
    private func cardView(
      _ card: DecisionCard, model: CardModel = CardModel(),
      responses: EditedValue<[DecisionResponse]>,
      openedURLs: EditedValue<[URL]> = EditedValue([]), style: DecisionCardStyle = .full,
      layout: LayoutWidth = .regular, context parent: NativeViewContext = .init()
    ) -> NSView {
      var vals = parent
      (vals.layoutWidth, vals.openURL) = (layout, { openedURLs.value.append($0) })
      let slot = ObservedSlot {
        DecisionCardView(
          card: card, phase: model.phase, isReadOnly: model.isReadOnly, style: style,
          respond: { responses.value.append($0) })
      } apply: { inp, root in
        root.mount(make: { inp.makeView(in: vals) }, update: { inp.update($0, in: vals) })
      }
      let stack = NativeStack(insets: .init(16), views: [slot])
      stack.appendSpace()
      return stack
    }
    private func dockView(
      _ state: EditedValue<ConversationViewState>, actions: ConversationActions,
      layout: LayoutWidth = .regular, expanded: Bool = false,
      surfaces: DecisionSurfaces? = nil, drafts: DecisionDrafts? = nil,
      owner: CommandReturnOwner? = nil
    ) -> NSView {
      var vals = NativeViewContext()
      (
        vals.layoutWidth, vals.decisionDockStartsExpanded, vals.commandReturnOwner,
        vals.decisionSurfaces, vals.decisionDrafts, vals.conversationActions
      ) = (layout, expanded, owner, surfaces, drafts, actions)
      let slot = ObservedSlot {
        DecisionDock(state: state.value, actions: actions)
      } apply: { dock, root in
        root.mount(make: { dock.makeView(in: vals) }, update: { dock.update($0, in: vals) })
      }
      let stack = NativeStack(views: [slot])
      stack.appendSpace()
      return stack
    }

    @Test func approvalLifecycleChoicesAndPlans() async throws {
      let (resps, urls, model) = (
        EditedValue<[DecisionResponse]>([]), EditedValue<[URL]>([]), CardModel()
      )
      let card = sample(detail: "Do the thing", acceptsFeedback: true)
      let wideCard = sample(
        detail: "Do it",
        permissions: .init(
          allowAllEdits: true, allowAutoMode: true, execPolicyAmendment: ["git", "log"],
          suggestions: [.init(label: "Allow Read", persists: true)]))
      @MainActor func cardStep(_ next: DecisionCard) -> UIStep {
        .show(cardView(next, responses: resps, openedURLs: urls))
      }
      try await withSlot(cardView(card, model: model, responses: resps)) { screen in
        var count = 0
        try await screen.drive(
          .tap(0, 1), .exp(resps.value == [.approve, .decline]), .tap(2),
          .act { count = $0.buttons.count }, .typ(0, "  use rg  "), .slp(0.05),
          .exp(screen.buttons.count == count + 1), .tapEnd(0), .tap(2),
          .exp(screen.fields.first?.stringValue == "  use rg  "), .tapEnd(1),
          .exp(resps.value.last == .declineWithFeedback(feedback: "use rg")),
          .act { _ in model.phase = .resolving }, .tick, .exp(screen.buttons.isEmpty),
          .has("Sending your response"), .act { _ in model.phase = .failed(message: "No network") },
          .tick, .has("No network"), .tap(0), .exp(resps.value.last == .approve),
          .act { _ in
            (model.phase, model.isReadOnly) = (.pending, true)
            count = resps.value.count
          }, .tick, .allTaps, .exp(resps.value.count == count), cardStep(wideCard),
          .act { _ in count = resps.value.count }, .alr(.alertSecondButtonReturn),
          .mnu(0, "Approve and use auto mode for this session"), .slp(0.2),
          .exp(resps.value.count == count), .act { _ in SystemSideEffects.reset() },
          .mnu(0, "Approve and don\u{2019}t ask again for commands starting with git log"),
          .exp(
            MainLoop.settle(until: {
              resps.value.last == .approveCommandPolicy(policy: ["git", "log"])
            })), .act { _ in resps.value = [] },
          cardStep(
            sample(
              title: "Response requested", detail: "Focus?",
              kind: .choice(answerKey: "focus", options: ["Speed", "Memory"]))), .tap(1),
          .tapEnd(0), .exp(resps.value == [.answer(value: "Memory"), .decline]),
          cardStep(
            sample(
              title: "Review the plan",
              permissions: .init(allowAutoMode: true, plan: "# Steps\n\nFirst."),
              acceptsFeedback: true)), .tap(0, 2), .typ(0, "Fewer steps"), .slp(0.05), .tapEnd(1),
          .exp(resps.value.suffix(2) == [.approve, .declineWithFeedback(feedback: "Fewer steps")]),
          cardStep(
            sample(
              title: "Sign in",
              kind: .unsupported(reason: "Browser", externalUrl: "https://a.test/ok"))), .tap(0),
          .exp(urls.value == [URL(string: "https://a.test/ok")]),
          cardStep(
            sample(
              title: "Sign in",
              kind: .unsupported(reason: "Blocked", externalUrl: "javascript:alert(1)"))),
          .exp(screen.buttons.isEmpty))
      }
    }

    @Test func shortcutsPayloadsAndSheets() async throws {
      let (resps, openedChildren) = (EditedValue<[DecisionResponse]>([]), ActionLog())
      let card = sample(detail: "Do the thing", acceptsFeedback: true)
      let cmdCard = sample(
        detail: "cargo test",
        permissions: .init(command: .init(command: "cargo test", cwd: "/src", reason: "Check")))
      let longInput = (1...14).map { "line \($0)" }.joined(separator: "\n")
      let added = (1...20).map { "added \($0)" }.joined(separator: "\\n")
      let diffInput =
        #"Edit({"file_path": "/a.swift", "old_string": "one", "new_string": ""# + added + #""})"#
      var childActions = ConversationActions()
      childActions.openChild = { openedChildren.record($0) }
      var childCard = sample(targetSessionId: "grandchild")
      childCard.requesterName = "Review changes"
      @MainActor func cardStep(
        _ next: DecisionCard, style: DecisionCardStyle = .full, layout: LayoutWidth = .regular
      ) -> UIStep { .show(cardView(next, responses: resps, style: style, layout: layout)) }
      try await withSlot(
        cardView(
          card, responses: resps,
          context: NativeViewContext().decisionApproveShortcut("card", isLive: true))
      ) { screen in
        @MainActor func pressRet(_ mods: NSEvent.ModifierFlags = .command) throws -> Bool {
          try screen.pressShortcut(
            keyCode: ComposerKey.returnKey, characters: "\r", modifiers: mods)
        }
        let base = resps.value.count
        try await screen.drive(
          .act { _ in _ = try pressRet([]) }, .exp(resps.value.count == base),
          .exp(try pressRet() && resps.value.last == .approve), .tap(2),
          .act { _ in _ = try pressRet() }, .exp(resps.value.count == base + 1),
          .act { _ in resps.value = [] }, cardStep(cmdCard, style: .compact), .tap(1, 2),
          .exp(resps.value == [.decline, .approve]), cardStep(cmdCard), .tap(0),
          .exp(copiedText() == "cargo test"),
          cardStep(
            sample(detail: "Do it", message: "Do it", toolInput: longInput), layout: .compact),
          .see(["Show all \u{00B7} 8 more lines"], hidden: ["line 14"]), .tap(0),
          .exp(
            try MainLoop.settle(until: {
              try screen.window.attachedSheet != nil && screen.shows("line 14")
            })),
          .act { try $0.click($0.clickPoint(try #require($0.buttons.first { $0.minY > 60 }))) },
          .sht(false), .exp(resps.value.last == .approve),
          cardStep(sample(message: "Edit", toolInput: diffInput)),
          .see(["added 1"], hidden: ["added 20"]), .hit("preview-show-all"), .has("added 20"),
          .show(
            DecisionCardView(card: childCard, phase: .answered(summary: "Approved"), respond: nil)
              .makeView(in: NativeViewContext().setting(\.conversationActions, childActions))),
          .tap(0), .exp(openedChildren.entries == ["grandchild"]))
      }
    }

    @Test func formsFieldKinds() async throws {
      let (resps, urls) = (EditedValue<[DecisionResponse]>([]), EditedValue<[URL]>([]))
      func formCard(_ fields: [FormField]) -> DecisionCard {
        sample(title: "Response requested", kind: .form(fields: fields))
      }
      let qKey = "Which layout?"
      let slot = LiveSlot(
        formCard([
          .init(key: "name", title: "Name", kind: .text),
          .init(key: "token", title: "Token", kind: .text, isSecret: true),
          .init(key: "count", title: "Count", kind: .integer),
          .init(key: "opt", title: "Optional", kind: .text, required: false),
        ])
      ) { card, _ in self.cardView(card, responses: resps, openedURLs: urls) }
      @MainActor func form(_ fields: [FormField]) -> UIStep {
        .act { slot.show(formCard(fields), on: $0) }
      }
      try await withWindow(slot) { screen in
        try await screen.drive(
          .typ(0, "Ada"), .typ(1, "hunter2"), .typ(2, "1.5"), .slp(0.05),
          .see(["Count must be a whole number."], hidden: ["hunter2"]),
          .act {
            $0.fields[2].stringValue = ""
            $0.fields[2].currentEditor()?.string = ""
          }, .typ(2, "42"), .slp(0.05), .tapEnd(1),
          .exp(
            resps.value.last
              == .form(values: [
                "name": .text(value: "Ada"), "token": .text(value: "hunter2"),
                "count": .integer(value: 42),
              ])), form([.init(key: "ok", title: "Proceed", kind: .boolean)]), .seg(0), .tapEnd(1),
          .exp(resps.value.last == .form(values: ["ok": .bool(value: true)])),
          form([
            .init(
              key: "pick", title: "Pick", kind: .multipleChoice,
              options: [.init(value: "s", label: "Speed"), .init(value: "m")], allowsCustom: true)
          ]), .tap(0), .hit("request-field-other-card-pick-input"), .type("Mine"), .wait,
          .tapEnd(1),
          .exp(resps.value.last == .form(values: ["pick": .textList(values: ["s", "Mine"])])),
          form([.init(key: "day", title: "Day", kind: .text, format: .date)]), .tap(1), .slp(0.05),
          .tapEnd(1),
          .exp(
            resps.value.last
              == .form(values: [
                "day": .text(value: FormDateText.string(from: Date(), format: .date))
              ])
          ),
          form([
            .init(
              key: "token", title: "Token", kind: .singleChoice,
              options: [.init(value: "Use saved")], allowsCustom: true, isSecret: true)
          ]), .exp(!screen.secureFields.isEmpty), .tap(1), .type("hunter2"), .wait, .not("hunter2"),
          .tapEnd(1), .exp(resps.value.last == .form(values: ["token": .text(value: "hunter2")])),
          form([
            .init(
              key: qKey, title: qKey, detail: "Layout", kind: .singleChoice,
              options: [
                .init(value: "Sidebar", detail: "Left rail.", preview: "[nav] | [body]"),
                .init(value: "Top bar", detail: "Tabs.", preview: "[nav] / [body]"),
              ], allowsCustom: true, acceptsNotes: true)
          ]), .has("Preview: Sidebar", "[nav] | [body]"), .tap(1), .wait,
          .has("Preview: Top bar", "[nav] / [body]"), .hit("request-field-notes-card-\(qKey)"),
          .type("Keep tabs short."), .wait, .tapEnd(1),
          .exp(
            resps.value.last
              == .formWithNotes(
                values: [qKey: .text(value: "Top bar")], notes: [qKey: "Keep tabs short."])),
          .act {
            slot.show(
              sample(title: "Action required", kind: .externalPage(url: "https://a.test/pay")),
              on: $0)
          }, .tap(0, 1),
          .exp(
            urls.value.last == URL(string: "https://a.test/pay") && resps.value.last == .approve))
      }
    }

    @Test func validatorsAndDock() async throws {
      func conv(_ cards: [DecisionCard]) -> ConversationViewState {
        ConversationViewState(
          header: SessionHeader(id: "session", title: "Session"), decisions: cards)
      }
      func req(_ id: String, answered: Bool = false) -> DecisionCard {
        sample(id: id, detail: "Do \(id)", acceptsFeedback: true, answered: answered)
      }
      let valCard = sample(
        id: "form",
        kind: .form(fields: [.init(key: "name", title: "Name", kind: .text, required: false)]))
      let (valState, valResps) = (conv([valCard]), EditedValue<[DecisionResponse]>([]))
      var valActions = ConversationActions(respond: { _, resp in valResps.value.append(resp) })
      valActions.validateForm = { _, vals in
        vals["name"] == .text(value: "Ada")
          ? nil : DecisionFormProblem(message: "Must be Ada", fieldKey: "name")
      }
      let (dockLog, drafts) = (ActionLog(), DecisionDrafts())
      let dockActions = ConversationActions(respond: { dockLog.record("\($0.id):\($1.summary)") })
      var kept = FormDraft()
      kept.feedback = "kept"
      drafts.drafts = ["one": kept, "two": kept]
      let (dockState, inlineState, surfaces, phoneState) = (
        EditedValue(conv([req("one"), req("two")])), conv([req("one")]),
        DecisionSurfaces(), EditedValue(conv([req("one"), req("two")]))
      )
      let vals = NativeViewContext().setting(\.conversationActions, dockActions).setting(
        \.decisionSurfaces, surfaces)
      let combined = NativeStack()
      combined.append(
        NativeScrollPane(
          content: TranscriptTableFooterView(footer: .init(decisions: inlineState)).makeView(
            in: vals)), share: 1)
      combined.append(DecisionDock(state: inlineState, actions: dockActions).makeView(in: vals))
      try await withSlot(width: 800, height: 600) { screen in
        for isDock in [false, true] {
          var blocked = 0
          valResps.value = []
          try await screen.drive(
            .show(
              isDock
                ? dockView(EditedValue(valState), actions: valActions, expanded: true)
                : NativeScrollPane(
                  content: InlineDecisions(state: valState, actions: valActions).makeView(
                    in: .init()))), .has("Must be Ada"), .act { blocked = $0.buttons.count },
            .typ(0, "Ada"), .slp(0.05), .tapEnd(1),
            .exp(
              screen.buttons.count == blocked + 1
                && valResps.value == [.form(values: ["name": .text(value: "Ada")])]))
        }
        try await screen.drive(
          .show(dockView(dockState, actions: dockActions, drafts: drafts)),
          .has("2 requests need you"), .tap(0, 2, 3), .exp(dockLog.take() == ["two:Approved"]),
          .act { _ in dockState.value = conv([req("one")]) }, .tick,
          .exp(drafts.drafts == ["one": kept]), .act { await $0.showAsync(combined) },
          .exp(surfaces.visibility.onScreen == ["one"]), .has("Answer it above"),
          .show(dockView(EditedValue(inlineState), actions: dockActions, owner: .send)),
          .act {
            _ = try $0.pressShortcut(
              keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
          }, .exp(dockLog.entries.isEmpty),
          .show(dockView(phoneState, actions: dockActions, layout: .compact)),
          .see(["Do one"], hidden: ["Do two"]), .tap(0),
          .exp(try MainLoop.settle(until: { try screen.shows("Do two") })),
          .act { _ in
            phoneState.value = conv([req("one", answered: true), req("two", answered: true)])
          }, .wait, .sht(false))
      }
    }
  }

  @Suite("New session page, menus, agents, profiles, repos, browser & hosts", .serialized)
  @MainActor struct NewSessionFlowsTests {
    private static let catalog = CreationCatalog(
      hosts: [
        CreationHost(hostId: "mac", name: "Mac", status: "online"),
        CreationHost(hostId: "gone", name: "Old box", status: "offline"),
      ],
      agents: [
        CreationAgent(id: "c1", name: "Claude One", harness: "claude", description: "Writes code"),
        CreationAgent(id: "x1", name: "", harness: "codex"),
        CreationAgent(id: "x2", name: "Codex Two", harness: "codex"),
      ])

    @Test func optionsBarAndMenus() async throws {
      let (log, typed, worktrees) = (
        ActionLog(), ActionLog(), EditedValue<[NewSessionWorktreeChoice]>([])
      )
      var optActs = NewSessionOptionActions(
        selectFolder: log.tap("folder"),
        browse: {
          log.record("browse \($0 ?? "home")")
          return .success(FolderListing(path: $0 ?? "/home", parent: nil, folders: []))
        }, selectWorktree: { worktrees.value.append($0) }, setUpHarness: log.tap("setUp"))
      (optActs.connectHost, optActs.selectProject, optActs.setName) = (
        log.tap("connect"), { log.record("project \($0 ?? "none")") }, { typed.record($0) }
      )
      var (needHost, nameOpts) = (NewSessionOptions(), NewSessionOptions())
      (needHost.needsHost, nameOpts.name) = (true, "Night")
      let existing = NewSessionWorktreeOption(path: "/w/one", branch: "one")
      var fullOpts = NewSessionOptions(
        folder: "/src/app", recentFolders: ["/a", "/b"], offersWorktrees: true,
        worktrees: [existing])
      fullOpts.projects = ["Alpha", "Beta"]
      let compLog = ComposerActionLog()
      var busyCfg = ComposerSamples.codexConfiguration
      (busyCfg.busyReason, busyCfg.smartRouting) = ("Wait for the turn to finish.", .enabled)
      let cardCtx = NativeViewContext().setting(\.composerLayoutStyle, .card)
      let answers = EditedValue<[String?]>(["Connected", nil])
      func bar(_ opts: NewSessionOptions) -> NSView {
        NewSessionOptionsBar(options: opts, actions: optActs).makeView(in: .init())
      }
      try await withSlot(bar(needHost), width: 800, height: 600) { screen in
        try await screen.drive(
          .tap(0), .exp(log.take() == ["connect"]),
          .show(bar(.init(harnessNotice: "Codex isn't ready.", setUpName: "Codex"))), .tap(0),
          .exp(log.take() == ["setUp"]), .show(bar(fullOpts)), .mnu(0, "/b"),
          .exp(log.entries.last == "folder /b"), .mnu(0, "Browse Folders\u{2026}"),
          .act { #expect(await $0.waitUntil { log.entries.last == "browse /src/app" }) }, .wait,
          .tapEnd(0), .sht(false), .exp(log.entries.last == "folder /src/app"), .mnu(1, "one"),
          .mnu(2, "Beta"),
          .exp(worktrees.value == [.existing(existing)] && log.entries.last == "project Beta"),
          .show(bar(nameOpts)), .act { try $0.typeIntoField("!") },
          .exp(typed.entries.last?.contains("!") == true),
          .show(
            ConfigurationMenu(
              configuration: ComposerSamples.codexConfiguration, actions: compLog.actions,
              showsAgent: true
            ).makeView(in: cardCtx)),
          .act { scr in
            for (idx, title) in [(0, "Claude Code"), (1, "GPT-5.2"), (2, "Low")] {
              try scr.choose(title, in: try scr.openMenu(control: idx))
            }
          }, .exp(compLog.take() == ["agent:agent_claude", "model:gpt-5.2", "effort:low"]),
          .show(
            ConfigurationMenu(configuration: busyCfg, actions: compLog.actions, showsAgent: true)
              .makeView(in: cardCtx)),
          .exp(
            try screen.openMenu(control: 0).items.first { $0.title == "Claude Code" }?.isEnabled
              == false), .has(ComposerConfiguration.smartRoutingTitle),
          .show(
            ConnectHostSheet(
              serverURL: "https://a.test", useThisMachine: { answers.value.removeFirst() },
              close: {}
            ).makeView(in: NativeViewContext(view: screen.host))),
          .exp(
            try MainLoop.settle(until: { try screen.shows("omni host --server https://a.test") })),
          .act { try $0.click(try $0.view(NSView.self, id: "connect-host-this-machine")) }, .drain,
          .has("Connected"))
      }
    }

    @Test func createAgentSheet() async throws {
      let (saved, cancels, imports) = (EditedValue<[AgentForm]>([]), EditedValue(0), EditedValue(0))
      let harnesses = [
        AgentHarnessOption(id: "claude", label: "Claude Code"),
        .init(id: "codex", label: "Codex"),
      ]
      let slot = ViewSlot(NSView())
      try await withWindow(ComposerSheetHost { _ in slot }) { screen in
        _ = screen.waitSheet()
        @MainActor func sheet(
          isSaving: Bool = false, error: String? = nil, problem: String? = nil,
          canImport: Bool = true
        ) -> UIStep {
          .act {
            slot.show(
              CreateAgentSheet(
                harnesses: harnesses, title: "Create Custom Agent", saveLabel: "Create",
                notice: nil, isSaving: isSaving, errorMessage: error, problem: { _ in problem },
                save: { saved.value.append($0) },
                importBundle: canImport ? { @MainActor in imports.value += 1 } : nil,
                cancel: { cancels.value += 1 }
              ).makeView(in: NativeViewContext(view: slot)), on: $0)
          }
        }
        var (base, count) = (0, 0)
        try await screen.drive(
          sheet(), .typ(0, "my-agent"), .typ(1, "Helps out"), .typ(2, "fast"),
          .act { scr in
            let editor = try #require(scr.views(NSTextView.self).first { !$0.isFieldEditor })
            _ = scr.activeWindow.makeFirstResponder(editor)
          }, .type("Be brief"), .mnu(0, "Codex"), .act { base = $0.fields.count }, .endScroll,
          .hit("create-agent-import", "create-agent-add-mcp"), .wait, .endScroll,
          .act { scr in
            for (off, text) in [(0, "files"), (1, "npx"), (2, "-y server")] {
              try scr.type(text, intoField: base + off)
            }
          }, .wait, .tapEnd(0),
          .exp(
            imports.value == 1 && saved.value.first?.name == "my-agent"
              && saved.value.first?.harness == "codex"
              && saved.value.first?.instructions == "Be brief"
              && saved.value.first?.mcpServers.first?.transport == .stdio
              && saved.value.first?.mcpServers.first?.command == "npx"), .mnu(1, "HTTP"), .wait,
          .endScroll, .act { try $0.type("https://a.test/mcp", intoField: base + 1) }, .wait,
          .tapEnd(0),
          .exp(
            saved.value.last?.mcpServers.first?.transport == .http
              && saved.value.last?.mcpServers.first?.url == "https://a.test/mcp"),
          .hit("create-agent-remove-mcp"), .wait, .exp(screen.fields.count == base),
          sheet(problem: "Names need letters"), .not("Names need letters"), .typ(0, "!"), .wait,
          .has("Names need letters"), .act { _ in count = saved.value.count }, .tapEnd(0),
          .exp(saved.value.count == count && cancels.value == 1),
          sheet(error: "Name taken", problem: "Rule"), .see(["Name taken"], hidden: ["Rule"]),
          sheet(isSaving: true, canImport: false), .act { _ in count = saved.value.count },
          .allTaps, .exp(saved.value.count == count && cancels.value == 2))
      }
    }

    @Test func sandboxProfilesBranchRemoteHostsAndNotice() async throws {
      func profile(_ name: String) -> SandboxProfileOption {
        .init(id: name, name: name, description: "", revision: "1")
      }
      let (std, chosen, selected, used, persistent) = (
        profile("x86"), EditedValue<SandboxProfileOption?>(nil), ActionLog(),
        EditedValue<[NewSessionWorktreeChoice]>([]),
        SandboxProfileOption(
          id: "persistent", name: "Long Running", description: "Keeps running", revision: "7")
      )
      let held = EditedValue<
        [CheckedContinuation<Result<[SandboxProfileOption], FolderBrowseError>, Never>]
      >([])
      let listActs = SandboxProfilesActions(
        select: { selected.record($0.name) },
        search: { text in
          text == "slow"
            ? await withCheckedContinuation { held.value.append($0) } : .success([profile("Fresh")])
        })
      let defs = try makeScratchDefaults("remote-hosts")
      let (history, server, chosenHost, send, noticeLog) = (
        RemoteHostLaunchHistory(defaults: defs), try reqURL("https://example.test/service"),
        ActionLog(), EditedValue<(@MainActor (RemoteHostEvent) -> Void)?>(nil), ActionLog()
      )
      let term = try history.start(
        .launch("large"), name: "build", server: server,
        provider: .init(name: "Test", instanceTypes: []) { _, _, _, emit in
          send.value = emit
          return NSTextField(labelWithString: "Setup")
        })
      send.value?(.hostname("build.example.test"))
      send.value?(.exited(7))
      await Task.yield()
      let record = try #require(RemoteHostLaunchHistory(defaults: defs).records(for: server).first)
      let liveProvider = RemoteHostProvider(
        name: "Compute", instanceTypes: ["small"], canRestart: true,
        live: .init(
          tools: [], discover: { ["build": "node.example.test", "other": "spare.example.test"] },
          status: { _ in .init(state: "running", region: "east", type: "medium") })
      ) { op, name, url, _ in
        chosenHost.record("\(op.detail ?? op.label) \(name) \(url.absoluteString)")
        return NSTextField(labelWithString: "Host terminal")
      }
      try await withSlot(
        SandboxProfilePicker(
          state: .init(profiles: [profile("ARM"), std, persistent], selected: std),
          actions: .init(select: { chosen.value = $0 })
        ).makeView(in: .init()), width: 640, height: 600
      ) { screen in
        var ctx = NativeViewContext(view: screen.host)
        (ctx.appearsActive, ctx.remoteHostProviderSource) = (
          true, .init(history: history) { liveProvider }
        )
        try await screen.drive(
          .act { scr in
            let ctrl = try scr.first(NSSegmentedControl.self)
            ctrl.selectedSegment = 2
            ctrl.sendAction(ctrl.action, to: ctrl.target)
          },
          .show(
            SandboxProfileList(
              state: .init(profiles: [profile("One")]), actions: listActs, close: {}
            )
            .makeView(in: .init())), .typ(0, "slow"), .evn { _ in held.value.count == 1 },
          .rep(0, "quick"), .evn { try $0.shows("Fresh") },
          .act { _ in try #require(held.value.first).resume(returning: .success([profile("Late")]))
          },
          .drain, .slp(0.05), .see(["Fresh"], hidden: ["Late"]), .tap(1),
          .show(
            NewWorktreeBranchForm(
              branch: .local(""), base: .local(""), isValidBranch: { $0.hasPrefix("f") },
              use: { used.value.append($0) }, cancel: {}
            ).makeView(in: .init())), .typ(0, "nope"), .drain,
          .exp(!(try screen.button("new-session-use-branch")).isEnabled), .rep(0, " fix "),
          .typ(1, " dev "),
          .act { scr in
            let submit = try scr.button("new-session-use-branch")
            #expect(await scr.waitUntil(timeout: .seconds(1)) { submit.isEnabled })
            try scr.click(submit)
          }, .show(ConnectHostSheet(serverURL: "https://example.test") {}.makeView(in: ctx)),
          .evn { try $0.shows("node.example.test") }, .typ(0, "build"),
          .evn { try !$0.shows("spare.example.test") }, .mnu(0, "Connect Omni"),
          .evn { try $0.shows("Host terminal") },
          .show(
            NewSessionNotice(
              title: "Add nested agent", message: "Unavailable.",
              action: (title: "Continue", run: noticeLog.tap("continue"))
            ).makeView(in: .init())), .ctl(0),
          .exp(
            record.id == term.id && record.status(active: false) == "Failed (exit 7)"
              && chosen.value == persistent && selected.entries == ["Fresh"]
              && used.value == [.new(branch: "fix", base: "dev")]
              && chosenHost.entries.last?.contains("build https://example.test") == true
              && noticeLog.entries == ["continue"]))
      }
      let readings = RemoteHostReadings(known: ["removed": "removed.test"])
      for fails in [false, true] {
        await readings.refresh(
          .init(
            tools: [], discover: { ["new": "new.test"] },
            status: { _ in
              if fails { throw URLError(.timedOut) }
              return .init(state: "running")
            }), historical: [])
      }
      #expect(readings.failures["new"] != nil && readings.reports["new"]?.state == "running")
    }

    @Test func sandboxReposAndFolderBrowser() async throws {
      let (repos, loaded, app) = (
        EditedValue<[[SandboxRepoChoice]]>([]), ActionLog(), "https://github.com/acme/app.git"
      )
      let repoActs = SandboxRepositoriesActions(
        setRepos: { repos.value.append($0) },
        urlProblem: { url, _ in url == "bad" ? "That isn't a URL" : nil },
        branchProblem: { _, _ in nil }, repoName: { URL(string: $0)?.lastPathComponent ?? $0 },
        isSameRepo: { $0 == $1 }, loadBranches: { loaded.record($0) })
      let ghState = SandboxRepositoriesState(
        repos: [.init(url: app, branch: "dev")], maxRepos: 3,
        githubRepos: [
          .init(fullName: "acme/app", cloneURL: app, defaultBranch: "main", isPrivate: false),
          .init(
            fullName: "acme/secret", cloneURL: "https://github.com/acme/secret.git",
            defaultBranch: nil, isPrivate: true),
        ], branches: ["acme/app": ["main", "dev"]])
      var (reads, folderChosen, heldLoads, holds):
        ([String?], [String], [CheckedContinuation<Void, Never>], Bool) = ([], [], [], false)
      let listings: [String: FolderListing] = [
        "home": .init(
          path: "/home/me", parent: "/home",
          folders: [
            .init(path: "/home/me/src", name: "src"), .init(path: "/home/me/docs", name: "docs"),
          ]),
        "/home": .init(path: "/home", parent: "/", folders: []),
        "/home/me/src": .init(path: "/home/me/src", parent: "/home/me", folders: []),
      ]
      try await withSlot(
        SandboxRepositoriesEditor(state: .init(), actions: repoActs).makeView(in: .init()),
        width: 500, height: 500
      ) { screen in
        try await screen.drive(
          .typ(0, "bad"), .slp(0.05), .has("That isn't a URL"), .rep(0, "  https://a.test/r.git "),
          .ret, .exp(repos.value == [[.init(url: "https://a.test/r.git")]]),
          .show(SandboxRepositoriesEditor(state: ghState, actions: repoActs).makeView(in: .init())),
          .exp(loaded.entries == ["acme/app"]), .mnu(0, "Default (main)"),
          .exp(repos.value.last == [.init(url: app)]), .mnu(1, "acme/secret"),
          .exp(repos.value.last?.count == 2),
          .show(
            FolderBrowserView(
              initialPath: nil,
              load: { path in
                reads.append(path)
                if holds { await withCheckedContinuation { heldLoads.append($0) } }
                return .success(
                  listings[path ?? "home"] ?? .init(path: path, parent: nil, folders: []))
              }, choose: { folderChosen.append($0) }, cancel: {}
            ).makeView(in: .init())), .slp(0.5), .drain,
          .act { scr in
            let table = try #require(scr.list)
            @MainActor func rowPt(_ row: Int) -> CGPoint {
              let frame = table.convert(table.rect(ofRow: row), to: scr.activeWindow.contentView)
              return CGPoint(x: frame.minX + 40, y: frame.midY)
            }
            try scr.click(rowPt(1))
            try scr.tapButton(fromEnd: 0)
            holds = true
            try scr.click(rowPt(0), clickCount: 2)
          }, .drain, .rep(0, "/home"), .ret, .drain,
          .act { scr in
            for idx in [1, 0] {
              heldLoads[idx].resume()
              await scr.drainTasks()
            }
          },
          .exp(
            folderChosen == ["/home/me/docs"] && reads == [nil, "/home/me/src", "/home"]
              && screen.fields.first?.stringValue == "/home"))
      }
    }

    @Test func newSessionSheetLifecycle() async throws {
      let (events, created, changes) = (
        ActionLog(), EditedValue<[(CreationSelection, String, String)]>([]),
        EditedValue<[CreationSelection]>([])
      )
      let unavailable = EditedValue<(@MainActor (CreationSelection) -> String?)>({ _ in nil })
      let actions = NewSessionActions(
        unavailableReason: { unavailable.value($0) },
        selectionChanged: { changes.value.append($0) },
        create: { created.value.append(($0, $1, $2)) }, reload: events.tap("reload"),
        acknowledgeUncertain: events.tap("acknowledge"), cancel: events.tap("cancel"))
      func sheetHost(
        _ model: EditedValue<NewSessionViewState>, initial: CreationSelection = .init()
      ) -> NSView {
        ComposerSheetHost { ctx in
          ObservedSlot {
            model.value
          } apply: { state, slot in
            let sheet = NewSessionView(state: state, actions: actions, initialSelection: initial)
            slot.mount(make: { sheet.makeView(in: ctx) }, update: { sheet.update($0, in: ctx) })
          }
        }
      }
      let model = EditedValue(NewSessionViewState(catalog: .failed(message: "No route")))
      let cascade = EditedValue(
        NewSessionViewState(
          catalog: .loaded(Self.catalog),
          workspaces: .loaded([.init(path: "/src/one", name: "one")])))
      try await withSlot(sheetHost(model, initial: .init(hostId: "mac", agentId: "c1"))) { screen in
        @MainActor func btn(_ title: String) throws -> NSButton {
          try #require(screen.drawnViews.compactMap { $0 as? NSButton }.first { $0.title == title })
        }
        var prior = 0
        try await screen.drive(
          .slp(0.5), .hit("creation-catalog-retry"), .exp(events.entries == ["reload"]),
          .act { _ in
            model.value = NewSessionViewState(
              catalog: .loaded(Self.catalog),
              workspaces: .loaded([.init(path: "/src/one", name: "one")]),
              models: .loaded([
                .init(id: "fast-id", model: "fast", displayName: "Fast"),
                .init(id: "secret", displayName: "Secret", hidden: true),
              ]))
          }, .wait, .mnu(3, "Fast"), .wait, .typ(0, "/src/app"), .typ(1, "A title"),
          .act { try $0.view(ContentField.self, id: "creation-first-message").focus() },
          .type("Fix it"), .act { try $0.click(try btn("Create")) },
          .exp(
            created.value.first?.0.hostId == "mac" && created.value.first?.0.workspace == "/src/app"
              && created.value.first?.0.model == "fast" && created.value.first?.1 == "A title"
              && created.value.first?.2 == "Fix it"), .typ(1, ""),
          .act { try $0.press(keyCode: 0, characters: String(repeating: "t", count: 121)) }, .wait,
          .has("Titles can be up to 120 characters."), .exp(!(try btn("Create")).isEnabled),
          .rep(1, "Short"), .wait, .act { _ in model.value.phase = .creating }, .wait,
          .has("Creating the session"), .exp(!(try btn("Cancel")).isEnabled),
          .act { _ in model.value.phase = .uncertain(message: "Lost it") }, .wait, .endScroll,
          .exp(!(try btn("Create")).isEnabled), .hit("creation-acknowledge-uncertain"),
          .exp(events.entries.last == "acknowledge"), .act { _ in model.value.phase = .editing },
          .wait, .exp((try btn("Create")).isEnabled),
          .act { _ in
            model.value.phase = .failed(message: "Refused")
            prior = created.value.count
          }, .wait, .has("Refused"), .act { try $0.click(try btn("Create")) },
          .exp(created.value.count == prior + 1),
          .act { _ in unavailable.value = { $0.agentId == "x1" ? "Not on this host" : nil } },
          .show(
            sheetHost(
              cascade, initial: .init(hostId: "mac", agentId: "c1", workspace: "", model: "fast"))),
          .slp(0.5), .mnu(1, "Codex"), .wait,
          .exp(changes.value.last?.agentId == "x2" && changes.value.last?.model == nil),
          .mnu(3, "/src/one"), .wait, .exp(screen.fields.first?.stringValue == "/src/one"))
      }
    }
  }
#endif
