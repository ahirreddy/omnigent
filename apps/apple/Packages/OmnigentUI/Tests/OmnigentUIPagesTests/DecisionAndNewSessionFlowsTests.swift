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
      var values = parent
      (values.layoutWidth, values.openURL) = (layout, { openedURLs.value.append($0) })
      let slot = ObservedSlot {
        DecisionCardView(
          card: card, phase: model.phase, isReadOnly: model.isReadOnly, style: style,
          respond: { responses.value.append($0) })
      } apply: { input, root in
        root.mount(make: { input.makeView(in: values) }, update: { input.update($0, in: values) })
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
      var values = NativeViewContext()
      (
        values.layoutWidth, values.decisionDockStartsExpanded, values.commandReturnOwner,
        values.decisionSurfaces, values.decisionDrafts, values.conversationActions
      ) = (layout, expanded, owner, surfaces, drafts, actions)
      let slot = ObservedSlot {
        DecisionDock(state: state.value, actions: actions)
      } apply: { dock, root in
        root.mount(make: { dock.makeView(in: values) }, update: { dock.update($0, in: values) })
      }
      let stack = NativeStack(views: [slot])
      stack.appendSpace()
      return stack
    }

    @Test func approvalLifecycleChoicesAndPlans() throws {
      let (responses, urls, model) = (
        EditedValue<[DecisionResponse]>([]), EditedValue<[URL]>([]), CardModel()
      )
      let card = sample(detail: "Do the thing", acceptsFeedback: true)
      let wideCard = sample(
        detail: "Do it",
        permissions: PermissionOptions(
          allowAllEdits: true, allowAutoMode: true, execPolicyAmendment: ["git", "log"],
          suggestions: [PermissionSuggestion(label: "Allow Read", persists: true)]))
      try withSlot(cardView(card, model: model, responses: responses)) { screen in
        for idx in [0, 1] { try screen.tapButton(idx) }
        #expect(responses.value == [.approve, .decline])
        try screen.tapButton(2)
        let disabledCount = screen.buttons.count
        try screen.type("  use rg  ", intoField: 0)
        screen.settle(0.05)
        #expect(screen.buttons.count == disabledCount + 1)
        try screen.tapButton(fromEnd: 0)
        try screen.tapButton(2)
        #expect(screen.fields.first?.stringValue == "  use rg  ")
        try screen.tapButton(fromEnd: 1)
        #expect(responses.value.last == .declineWithFeedback(feedback: "use rg"))
        model.phase = .resolving
        screen.settle()
        #expect(screen.buttons.isEmpty)
        try screen.expectShows("Sending your response")
        model.phase = .failed(message: "No network")
        screen.settle()
        try screen.expectShows("No network")
        try screen.tapButton(0)
        #expect(responses.value.last == .approve)
        (model.phase, model.isReadOnly) = (.pending, true)
        screen.settle()
        let beforeRO = responses.value.count
        try screen.clickEveryButton()
        #expect(responses.value.count == beforeRO)
        @MainActor func showCard(_ next: DecisionCard) {
          screen.show(cardView(next, responses: responses, openedURLs: urls))
        }
        showCard(wideCard)
        let before = responses.value.count
        SystemSideEffects.answer(alert: .alertSecondButtonReturn)
        try screen.choose("Approve and use auto mode for this session", in: try screen.menu(at: 0))
        screen.settle(0.2)
        #expect(responses.value.count == before)
        SystemSideEffects.reset()
        try screen.choose(
          "Approve and don\u{2019}t ask again for commands starting with git log",
          in: try screen.menu(at: 0))
        #expect(
          MainLoop.settle(until: {
            responses.value.last == .approveCommandPolicy(policy: ["git", "log"])
          }))
        responses.value = []
        showCard(
          sample(
            title: "Response requested", detail: "Focus?",
            kind: .choice(answerKey: "focus", options: ["Speed", "Memory"])))
        try screen.tapButton(1)
        try screen.tapButton(fromEnd: 0)
        #expect(responses.value == [.answer(value: "Memory"), .decline])
        showCard(
          sample(
            title: "Review the plan",
            permissions: PermissionOptions(allowAutoMode: true, plan: "# Steps\n\nFirst."),
            acceptsFeedback: true))
        try screen.tapButton(0)
        try screen.tapButton(2)
        try screen.type("Fewer steps", intoField: 0)
        screen.settle(0.05)
        try screen.tapButton(fromEnd: 1)
        #expect(
          responses.value.suffix(2) == [.approve, .declineWithFeedback(feedback: "Fewer steps")])
        showCard(
          sample(
            title: "Sign in",
            kind: .unsupported(reason: "Browser", externalUrl: "https://a.test/ok")))
        try screen.tapButton(0)
        #expect(urls.value == [URL(string: "https://a.test/ok")])
        showCard(
          sample(
            title: "Sign in",
            kind: .unsupported(reason: "Blocked", externalUrl: "javascript:alert(1)")))
        #expect(screen.buttons.isEmpty)
      }
    }

    @Test func shortcutsPayloadsAndSheets() throws {
      let (responses, openedChildren) = (EditedValue<[DecisionResponse]>([]), ActionLog())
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
      try withSlot(
        cardView(
          card, responses: responses,
          context: NativeViewContext().decisionApproveShortcut("card", isLive: true))
      ) { screen in
        @MainActor func show(
          _ next: DecisionCard, style: DecisionCardStyle = .full, layout: LayoutWidth = .regular
        ) { screen.show(cardView(next, responses: responses, style: style, layout: layout)) }
        @MainActor func pressRet(_ mods: NSEvent.ModifierFlags = .command) throws -> Bool {
          try screen.pressShortcut(
            keyCode: ComposerKey.returnKey, characters: "\r", modifiers: mods)
        }
        let beforeKey = responses.value.count
        _ = try pressRet([])
        #expect(responses.value.count == beforeKey)
        let approved = try pressRet()
        #expect(approved && responses.value.last == .approve)
        try screen.tapButton(2)
        _ = try pressRet()
        #expect(responses.value.count == beforeKey + 1)
        responses.value = []
        show(cmdCard, style: .compact)
        for idx in [1, 2] { try screen.tapButton(idx) }
        #expect(responses.value == [.decline, .approve])
        show(cmdCard)
        try screen.tapButton(0)
        #expect(copiedText() == "cargo test")
        show(sample(detail: "Do it", message: "Do it", toolInput: longInput), layout: .compact)
        try screen.expectShows("Show all \u{00B7} 8 more lines", hidden: ["line 14"])
        try screen.tapButton(0)
        let openedSheet = try MainLoop.settle(until: {
          try screen.window.attachedSheet != nil && screen.shows("line 14")
        })
        #expect(openedSheet)
        try screen.click(screen.clickPoint(try #require(screen.buttons.first { $0.minY > 60 })))
        #expect(screen.waitSheet(false) && responses.value.last == .approve)
        show(sample(message: "Edit", toolInput: diffInput))
        try screen.expectShows("added 1", hidden: ["added 20"])
        try screen.clickElement("preview-show-all")
        try screen.expectShows("added 20")
        screen.show(
          DecisionCardView(card: childCard, phase: .answered(summary: "Approved"), respond: nil)
            .makeView(in: NativeViewContext().setting(\.conversationActions, childActions)))
        try screen.tapButton(0)
        #expect(openedChildren.entries == ["grandchild"])
      }
    }

    @Test func formsFieldKinds() async throws {
      let (responses, urls) = (EditedValue<[DecisionResponse]>([]), EditedValue<[URL]>([]))
      func formCard(_ fields: [FormField]) -> DecisionCard {
        sample(title: "Response requested", kind: .form(fields: fields))
      }
      let slot = LiveSlot(
        formCard([
          .init(key: "name", title: "Name", kind: .text),
          .init(key: "token", title: "Token", kind: .text, isSecret: true),
          .init(key: "count", title: "Count", kind: .integer),
          .init(key: "opt", title: "Optional", kind: .text, required: false),
        ])
      ) { card, _ in self.cardView(card, responses: responses, openedURLs: urls) }
      try await withWindow(slot) { screen in
        @MainActor func showFields(_ fields: [FormField]) {
          slot.show(formCard(fields), on: screen)
        }
        @MainActor func submit() throws { try screen.tapButton(fromEnd: 1) }
        for (idx, val) in [(0, "Ada"), (1, "hunter2"), (2, "1.5")] {
          try screen.type(val, intoField: idx)
        }
        screen.settle(0.05)
        try screen.expectShows("Count must be a whole number.", hidden: ["hunter2"])
        screen.fields[2].stringValue = ""
        screen.fields[2].currentEditor()?.string = ""
        try screen.type("42", intoField: 2)
        screen.settle(0.05)
        try submit()
        #expect(
          responses.value.last
            == .form(values: [
              "name": .text(value: "Ada"), "token": .text(value: "hunter2"),
              "count": .integer(value: 42),
            ]))
        showFields([.init(key: "ok", title: "Proceed", kind: .boolean)])
        try screen.click(segment: 0, of: try screen.first(NSSegmentedControl.self))
        try submit()
        #expect(responses.value.last == .form(values: ["ok": .bool(value: true)]))
        showFields([
          .init(
            key: "pick", title: "Pick", kind: .multipleChoice,
            options: [.init(value: "s", label: "Speed"), .init(value: "m")], allowsCustom: true)
        ])
        try screen.tapButton(0)
        try screen.clickElement("request-field-other-card-pick-input")
        try screen.type("Mine")
        await screen.settleTasks()
        try submit()
        #expect(responses.value.last == .form(values: ["pick": .textList(values: ["s", "Mine"])]))
        showFields([.init(key: "day", title: "Day", kind: .text, format: .date)])
        try screen.tapButton(1)
        screen.settle(0.05)
        try submit()
        let today = FormDateText.string(from: Date(), format: .date)
        #expect(responses.value.last == .form(values: ["day": .text(value: today)]))
        showFields([
          .init(
            key: "token", title: "Token", kind: .singleChoice, options: [.init(value: "Use saved")],
            allowsCustom: true, isSecret: true)
        ])
        #expect(!screen.secureFields.isEmpty)
        try screen.tapButton(1)
        try screen.type("hunter2")
        await screen.settleTasks()
        try screen.expectShows(hidden: ["hunter2"])
        try submit()
        #expect(responses.value.last == .form(values: ["token": .text(value: "hunter2")]))
        let qKey = "Which layout?"
        showFields([
          .init(
            key: qKey, title: qKey, detail: "Layout", kind: .singleChoice,
            options: [
              .init(value: "Sidebar", detail: "Left rail.", preview: "[nav] | [body]"),
              .init(value: "Top bar", detail: "Tabs.", preview: "[nav] / [body]"),
            ], allowsCustom: true, acceptsNotes: true)
        ])
        try screen.expectShows("Preview: Sidebar", "[nav] | [body]")
        try screen.tapButton(1)
        await screen.settleTasks()
        try screen.expectShows("Preview: Top bar", "[nav] / [body]")
        try screen.clickElement("request-field-notes-card-\(qKey)")
        try screen.type("Keep tabs short.")
        await screen.settleTasks()
        try submit()
        #expect(
          responses.value.last
            == .formWithNotes(
              values: [qKey: .text(value: "Top bar")], notes: [qKey: "Keep tabs short."]))
        slot.show(
          sample(title: "Action required", kind: .externalPage(url: "https://a.test/pay")),
          on: screen)
        for idx in [0, 1] { try screen.tapButton(idx) }
        #expect(
          urls.value.last == URL(string: "https://a.test/pay") && responses.value.last == .approve)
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
      let (valState, valResponses) = (conv([valCard]), EditedValue<[DecisionResponse]>([]))
      var valActions = ConversationActions(respond: { _, resp in valResponses.value.append(resp) })
      valActions.validateForm = { _, vals in
        vals["name"] == .text(value: "Ada")
          ? nil : DecisionFormProblem(message: "Must be Ada", fieldKey: "name")
      }
      let (dockLog, drafts) = (ActionLog(), DecisionDrafts())
      let dockActions = ConversationActions(respond: { dockLog.record("\($0.id):\($1.summary)") })
      var kept = FormDraft()
      kept.feedback = "kept"
      drafts.drafts = ["one": kept, "two": kept]
      let (dockState, inlineState) = (
        EditedValue(conv([req("one"), req("two")])), conv([req("one")])
      )
      let (surfaces, phoneState, slot) = (
        DecisionSurfaces(), EditedValue(conv([req("one"), req("two")])), ViewSlot(NSView())
      )
      try await withWindow(slot, width: 800, height: 600) { screen in
        for isDock in [false, true] {
          valResponses.value = []
          slot.show(
            isDock
              ? dockView(EditedValue(valState), actions: valActions, expanded: true)
              : NativeScrollPane(
                content: InlineDecisions(state: valState, actions: valActions).makeView(
                  in: .init())), on: screen)
          try screen.expectShows("Must be Ada")
          let blocked = screen.buttons.count
          try screen.type("Ada", intoField: 0)
          screen.settle(0.05)
          #expect(screen.buttons.count == blocked + 1)
          try screen.tapButton(fromEnd: 1)
          #expect(valResponses.value == [.form(values: ["name": .text(value: "Ada")])])
        }
        slot.show(dockView(dockState, actions: dockActions, drafts: drafts), on: screen)
        try screen.expectShows("2 requests need you")
        for idx in [0, 2, 3] { try screen.tapButton(idx) }
        #expect(dockLog.take() == ["two:Approved"])
        dockState.value = conv([req("one")])
        screen.settle()
        #expect(drafts.drafts == ["one": kept])
        let values = NativeViewContext().setting(\.conversationActions, dockActions)
          .setting(\.decisionSurfaces, surfaces)
        let root = NativeStack()
        root.append(
          NativeScrollPane(
            content: TranscriptTableFooterView(footer: .init(decisions: inlineState)).makeView(
              in: values)), share: 1)
        root.append(DecisionDock(state: inlineState, actions: dockActions).makeView(in: values))
        await slot.showAsync(root, on: screen)
        #expect(surfaces.visibility.onScreen == ["one"])
        try screen.expectShows("Answer it above")
        slot.show(
          dockView(EditedValue(inlineState), actions: dockActions, owner: .send), on: screen)
        _ = try screen.pressShortcut(
          keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
        #expect(dockLog.entries.isEmpty)
        slot.show(dockView(phoneState, actions: dockActions, layout: .compact), on: screen)
        try screen.expectShows("Do one", hidden: ["Do two"])
        try screen.tapButton(0)
        #expect(try MainLoop.settle(until: { try screen.shows("Do two") }))
        phoneState.value = conv([req("one", answered: true), req("two", answered: true)])
        await screen.settleTasks()
        #expect(screen.waitSheet(false))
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
      var optActions = NewSessionOptionActions(
        selectFolder: log.tap("folder"),
        browse: {
          log.record("browse \($0 ?? "home")")
          return .success(FolderListing(path: $0 ?? "/home", parent: nil, folders: []))
        }, selectWorktree: { worktrees.value.append($0) }, setUpHarness: log.tap("setUp"))
      (optActions.connectHost, optActions.selectProject, optActions.setName) = (
        log.tap("connect"), { log.record("project \($0 ?? "none")") }, { typed.record($0) }
      )
      var (needHost, nameOpts) = (NewSessionOptions(), NewSessionOptions())
      (needHost.needsHost, nameOpts.name) = (true, "Night")
      let existing = NewSessionWorktreeOption(path: "/w/one", branch: "one")
      var fullOpts = NewSessionOptions(
        folder: "/src/app", recentFolders: ["/a", "/b"], offersWorktrees: true,
        worktrees: [existing])
      fullOpts.projects = ["Alpha", "Beta"]
      let composerLog = ComposerActionLog()
      var busyCfg = ComposerSamples.codexConfiguration
      (busyCfg.busyReason, busyCfg.smartRouting) = ("Wait for the turn to finish.", .enabled)
      let slot = ViewSlot(
        NewSessionOptionsBar(options: needHost, actions: optActions).makeView(in: .init()))
      try await withWindow(slot, width: 800, height: 600) { screen in
        try screen.tapButton(0)
        #expect(log.take() == ["connect"])
        slot.show(
          NewSessionOptionsBar(
            options: NewSessionOptions(harnessNotice: "Codex isn't ready.", setUpName: "Codex"),
            actions: optActions
          ).makeView(in: .init()), on: screen)
        try screen.tapButton(0)
        #expect(log.take() == ["setUp"])
        slot.show(
          NewSessionOptionsBar(options: fullOpts, actions: optActions).makeView(in: .init()),
          on: screen)
        try screen.choose("/b", in: try screen.menu(at: 0))
        #expect(log.entries.last == "folder /b")
        try screen.choose("Browse Folders\u{2026}", in: try screen.menu(at: 0))
        #expect(await screen.waitUntil { log.entries.last == "browse /src/app" })
        await screen.settleTasks()
        try screen.tapButton(fromEnd: 0)
        #expect(screen.waitSheet(false) && log.entries.last == "folder /src/app")
        try screen.choose("one", in: try screen.menu(at: 1))
        try screen.choose("Beta", in: try screen.menu(at: 2))
        #expect(worktrees.value == [.existing(existing)] && log.entries.last == "project Beta")
        slot.show(
          NewSessionOptionsBar(options: nameOpts, actions: optActions).makeView(in: .init()),
          on: screen)
        try screen.typeIntoField("!")
        #expect(typed.entries.last?.contains("!") == true)
        let cardCtx = NativeViewContext().setting(\.composerLayoutStyle, .card)
        slot.show(
          ConfigurationMenu(
            configuration: ComposerSamples.codexConfiguration, actions: composerLog.actions,
            showsAgent: true
          ).makeView(in: cardCtx), on: screen)
        for (idx, title) in [(0, "Claude Code"), (1, "GPT-5.2"), (2, "Low")] {
          try screen.choose(title, in: try screen.openMenu(control: idx))
        }
        #expect(composerLog.take() == ["agent:agent_claude", "model:gpt-5.2", "effort:low"])
        slot.show(
          ConfigurationMenu(configuration: busyCfg, actions: composerLog.actions, showsAgent: true)
            .makeView(in: cardCtx), on: screen)
        let item = try screen.openMenu(control: 0).items.first { $0.title == "Claude Code" }
        #expect(item?.isEnabled == false)
        try screen.expectShows(ComposerConfiguration.smartRoutingTitle)
        let answers = EditedValue<[String?]>(["Connected", nil])
        slot.show(
          ConnectHostSheet(
            serverURL: "https://a.test", useThisMachine: { answers.value.removeFirst() }, close: {}
          ).makeView(in: NativeViewContext(view: slot)), on: screen)
        #expect(
          try MainLoop.settle(until: { try screen.shows("omni host --server https://a.test") }))
        try screen.click(try screen.view(NSView.self, id: "connect-host-this-machine"))
        await screen.drainTasks()
        try screen.expectShows("Connected")
      }
    }

    @Test func createAgentSheet() async throws {
      let (saved, cancels, imports) = (EditedValue<[AgentForm]>([]), EditedValue(0), EditedValue(0))
      let harnesses = [
        AgentHarnessOption(id: "claude", label: "Claude Code"),
        AgentHarnessOption(id: "codex", label: "Codex"),
      ]
      let slot = ViewSlot(NSView())
      try await withWindow(ComposerSheetHost { _ in slot }) { screen in
        _ = screen.waitSheet()
        @MainActor func showSheet(
          isSaving: Bool = false, error: String? = nil, problem: String? = nil,
          canImport: Bool = true
        ) {
          let importBundle: (@MainActor () -> Void)? =
            canImport ? { @MainActor in imports.value += 1 } : nil
          slot.show(
            CreateAgentSheet(
              harnesses: harnesses, title: "Create Custom Agent", saveLabel: "Create", notice: nil,
              isSaving: isSaving, errorMessage: error, problem: { _ in problem },
              save: { saved.value.append($0) }, importBundle: importBundle,
              cancel: { cancels.value += 1 }
            ).makeView(in: NativeViewContext(view: slot)), on: screen)
        }
        showSheet()
        for (idx, text) in [(0, "my-agent"), (1, "Helps out"), (2, "fast")] {
          try screen.type(text, intoField: idx)
        }
        let editor = try #require(screen.views(NSTextView.self).first { !$0.isFieldEditor })
        _ = screen.activeWindow.makeFirstResponder(editor)
        try screen.type("Be brief")
        try screen.choose("Codex", in: try screen.menu(at: 0))
        let base = screen.fields.count
        screen.scrollToEnd()
        try screen.clickElement("create-agent-import")
        try screen.clickElement("create-agent-add-mcp")
        await screen.settleTasks()
        screen.scrollToEnd()
        for (offset, text) in [(0, "files"), (1, "npx"), (2, "-y server")] {
          try screen.type(text, intoField: base + offset)
        }
        await screen.settleTasks()
        try screen.tapButton(fromEnd: 0)
        let form = try #require(saved.value.first)
        #expect(
          imports.value == 1 && form.name == "my-agent" && form.harness == "codex"
            && form.instructions == "Be brief" && form.mcpServers.first?.transport == .stdio
            && form.mcpServers.first?.command == "npx")
        try screen.choose("HTTP", in: try screen.menu(at: 1))
        await screen.settleTasks()
        screen.scrollToEnd()
        try screen.type("https://a.test/mcp", intoField: base + 1)
        await screen.settleTasks()
        try screen.tapButton(fromEnd: 0)
        #expect(
          saved.value.last?.mcpServers.first?.transport == .http
            && saved.value.last?.mcpServers.first?.url == "https://a.test/mcp")
        try screen.clickElement("create-agent-remove-mcp")
        await screen.settleTasks()
        #expect(screen.fields.count == base)
        showSheet(problem: "Names need letters")
        try screen.expectShows(hidden: ["Names need letters"])
        try screen.type("!", intoField: 0)
        await screen.settleTasks()
        try screen.expectShows("Names need letters")
        let prior = saved.value.count
        try screen.tapButton(fromEnd: 0)
        #expect(saved.value.count == prior && cancels.value == 1)
        showSheet(error: "Name taken", problem: "Rule")
        try screen.expectShows("Name taken", hidden: ["Rule"])
        showSheet(isSaving: true, canImport: false)
        let beforeSave = saved.value.count
        try screen.clickEveryButton()
        #expect(saved.value.count == beforeSave && cancels.value == 2)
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
      let listActions = SandboxProfilesActions(
        select: { selected.record($0.name) },
        search: { text in
          text == "slow"
            ? await withCheckedContinuation { held.value.append($0) }
            : .success([profile("Fresh")])
        })
      let defaults = try makeScratchDefaults("remote-hosts")
      let (history, server, chosenHost, send) = (
        RemoteHostLaunchHistory(defaults: defaults), try reqURL("https://example.test/service"),
        ActionLog(), EditedValue<(@MainActor (RemoteHostEvent) -> Void)?>(nil)
      )
      let term = try history.start(
        .launch("large"), name: "build", server: server,
        provider: RemoteHostProvider(name: "Test", instanceTypes: []) { _, _, _, emit in
          send.value = emit
          return NSTextField(labelWithString: "Setup")
        })
      send.value?(.hostname("build.example.test"))
      send.value?(.exited(7))
      await Task.yield()
      let record = try #require(
        RemoteHostLaunchHistory(defaults: defaults).records(for: server).first)
      let liveProvider = RemoteHostProvider(
        name: "Compute", instanceTypes: ["small"], canRestart: true,
        live: RemoteHostInventory(
          tools: [], discover: { ["build": "node.example.test", "other": "spare.example.test"] },
          status: { _ in .init(state: "running", region: "east", type: "medium") })
      ) { op, name, url, _ in
        chosenHost.record("\(op.detail ?? op.label) \(name) \(url.absoluteString)")
        return NSTextField(labelWithString: "Host terminal")
      }
      try await withSlot(
        SandboxProfilePicker(
          state: SandboxProfilesState(profiles: [profile("ARM"), std, persistent], selected: std),
          actions: SandboxProfilesActions(select: { chosen.value = $0 })
        ).makeView(in: .init()), width: 640, height: 600
      ) { screen in
        let ctrl = try screen.first(NSSegmentedControl.self)
        ctrl.selectedSegment = 2
        ctrl.sendAction(ctrl.action, to: ctrl.target)
        screen.show(
          SandboxProfileList(
            state: SandboxProfilesState(profiles: [profile("One")]), actions: listActions, close: {}
          ).makeView(in: .init()))
        try screen.type("slow", intoField: 0)
        let heldOne = try await screen.eventually { held.value.count == 1 }
        try screen.replaceText(in: screen.fields[0], with: "quick")
        let freshShown = try await screen.eventually { try screen.shows("Fresh") }
        try #require(held.value.first).resume(returning: .success([profile("Late")]))
        await screen.drainTasks()
        screen.settle(0.05)
        try screen.expectShows("Fresh", hidden: ["Late"])
        try screen.tapButton(1)
        screen.show(
          NewWorktreeBranchForm(
            branch: .local(""), base: .local(""), isValidBranch: { $0.hasPrefix("f") },
            use: { used.value.append($0) }, cancel: {}
          ).makeView(in: .init()))
        try screen.type("nope", intoField: 0)
        await screen.drainTasks()
        let submit = try screen.button("new-session-use-branch")
        let disabledInvalid = !submit.isEnabled
        try screen.replaceText(in: screen.fields[0], with: " fix ")
        try screen.type(" dev ", intoField: 1)
        let enabledValid = await screen.waitUntil(timeout: .seconds(1)) { submit.isEnabled }
        try screen.click(submit)
        var ctx = NativeViewContext(view: screen.host)
        (ctx.appearsActive, ctx.remoteHostProviderSource) = (
          true, RemoteHostProviderSource(history: history) { liveProvider }
        )
        screen.show(ConnectHostSheet(serverURL: "https://example.test") {}.makeView(in: ctx))
        let showedNode = try await screen.waitUntil { try screen.shows("node.example.test") }
        try screen.type("build", intoField: 0)
        let filteredSpare = try await screen.waitUntil { try !screen.shows("spare.example.test") }
        try screen.choose("Connect Omni", in: try screen.menu(at: 0))
        let showedTerm = try await screen.waitUntil { try screen.shows("Host terminal") }
        let noticeLog = ActionLog()
        screen.show(
          NewSessionNotice(
            title: "Add nested agent", message: "Unavailable.",
            action: (title: "Continue", run: noticeLog.tap("continue"))
          ).makeView(in: .init()))
        try screen.clickControl(at: 0)
        #expect(
          record.id == term.id && record.status(active: false) == "Failed (exit 7)"
            && chosen.value == persistent && heldOne && freshShown && selected.entries == ["Fresh"]
            && disabledInvalid && enabledValid && used.value == [.new(branch: "fix", base: "dev")]
            && showedNode && filteredSpare && showedTerm
            && chosenHost.entries.last?.contains("build https://example.test") == true
            && noticeLog.entries == ["continue"])
      }
      let readings = RemoteHostReadings(known: ["removed": "removed.test"])
      for fails in [false, true] {
        await readings.refresh(
          RemoteHostInventory(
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
      let repoActions = SandboxRepositoriesActions(
        setRepos: { repos.value.append($0) },
        urlProblem: { url, _ in url == "bad" ? "That isn't a URL" : nil },
        branchProblem: { _, _ in nil }, repoName: { URL(string: $0)?.lastPathComponent ?? $0 },
        isSameRepo: { $0 == $1 }, loadBranches: { loaded.record($0) })
      let ghState = SandboxRepositoriesState(
        repos: [SandboxRepoChoice(url: app, branch: "dev")], maxRepos: 3,
        githubRepos: [
          .init(fullName: "acme/app", cloneURL: app, defaultBranch: "main", isPrivate: false),
          .init(
            fullName: "acme/secret", cloneURL: "https://github.com/acme/secret.git",
            defaultBranch: nil, isPrivate: true),
        ], branches: ["acme/app": ["main", "dev"]])
      var (reads, folderChosen, heldLoads, holds):
        ([String?], [String], [CheckedContinuation<Void, Never>], Bool) = ([], [], [], false)
      let listings: [String: FolderListing] = [
        "home": FolderListing(
          path: "/home/me", parent: "/home",
          folders: [
            .init(path: "/home/me/src", name: "src"), .init(path: "/home/me/docs", name: "docs"),
          ]), "/home": FolderListing(path: "/home", parent: "/", folders: []),
        "/home/me/src": FolderListing(path: "/home/me/src", parent: "/home/me", folders: []),
      ]
      try await withSlot(
        SandboxRepositoriesEditor(state: SandboxRepositoriesState(), actions: repoActions)
          .makeView(in: .init()), width: 500, height: 500
      ) { screen in
        try screen.type("bad", intoField: 0)
        screen.settle(0.05)
        try screen.expectShows("That isn't a URL")
        try screen.replaceText(in: screen.fields[0], with: "  https://a.test/r.git ")
        try screen.pressReturn()
        #expect(repos.value == [[SandboxRepoChoice(url: "https://a.test/r.git")]])
        screen.show(
          SandboxRepositoriesEditor(state: ghState, actions: repoActions).makeView(in: .init()))
        #expect(loaded.entries == ["acme/app"])
        try screen.choose("Default (main)", in: try screen.menu(at: 0))
        #expect(repos.value.last == [SandboxRepoChoice(url: app)])
        try screen.choose("acme/secret", in: try screen.menu(at: 1))
        #expect(repos.value.last?.count == 2)
        screen.show(
          FolderBrowserView(
            initialPath: nil,
            load: { path in
              reads.append(path)
              if holds { await withCheckedContinuation { heldLoads.append($0) } }
              return .success(
                listings[path ?? "home"] ?? FolderListing(path: path, parent: nil, folders: []))
            }, choose: { folderChosen.append($0) }, cancel: {}
          ).makeView(in: .init()))
        screen.settle(0.5)
        await screen.drainTasks()
        let table = try #require(screen.list)
        @MainActor func rowPt(_ row: Int) -> CGPoint {
          let frame = table.convert(table.rect(ofRow: row), to: screen.activeWindow.contentView)
          return CGPoint(x: frame.minX + 40, y: frame.midY)
        }
        try screen.click(rowPt(1))
        try screen.tapButton(fromEnd: 0)
        #expect(folderChosen == ["/home/me/docs"])
        holds = true
        try screen.click(rowPt(0), clickCount: 2)
        await screen.drainTasks()
        let field = try #require(screen.fields.first)
        try screen.replaceText(in: field, with: "/home")
        try screen.pressReturn()
        await screen.drainTasks()
        #expect(reads == [nil, "/home/me/src", "/home"])
        for idx in [1, 0] {
          heldLoads[idx].resume()
          await screen.drainTasks()
        }
        #expect(field.stringValue == "/home")
      }
    }

    @Test func newSessionSheetLifecycle() async throws {
      let events = ActionLog()
      let created = EditedValue<[(CreationSelection, String, String)]>([])
      let changes = EditedValue<[CreationSelection]>([])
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
      try await withSlot(sheetHost(model, initial: CreationSelection(hostId: "mac", agentId: "c1")))
      { screen in
        @MainActor func btn(_ title: String) -> NSButton? {
          screen.drawnViews.compactMap { $0 as? NSButton }.first { $0.title == title }
        }
        screen.settle(0.5)
        try screen.clickElement("creation-catalog-retry")
        #expect(events.entries == ["reload"])
        model.value = NewSessionViewState(
          catalog: .loaded(Self.catalog),
          workspaces: .loaded([CreationWorkspace(path: "/src/one", name: "one")]),
          models: .loaded([
            ModelOption(id: "fast-id", model: "fast", displayName: "Fast"),
            ModelOption(id: "secret", displayName: "Secret", hidden: true),
          ]))
        await screen.settleTasks()
        try screen.choose("Fast", in: try screen.menu(at: 3))
        await screen.settleTasks()
        try screen.type("/src/app", intoField: 0)
        try screen.type("A title", intoField: 1)
        try screen.view(ContentField.self, id: "creation-first-message").focus()
        try screen.type("Fix it")
        let createBtn = try #require(btn("Create"))
        try screen.click(createBtn)
        let sub = try #require(created.value.first)
        #expect(
          sub.0.hostId == "mac" && sub.0.workspace == "/src/app" && sub.0.model == "fast"
            && sub.1 == "A title" && sub.2 == "Fix it")
        try screen.type("", intoField: 1)
        try screen.press(keyCode: 0, characters: String(repeating: "t", count: 121))
        await screen.settleTasks()
        try screen.expectShows("Titles can be up to 120 characters.")
        #expect(!createBtn.isEnabled)
        try screen.replaceText(in: screen.fields[1], with: "Short")
        await screen.settleTasks()
        model.value.phase = .creating
        await screen.settleTasks()
        try screen.expectShows("Creating the session")
        let cancelDisabled = !(try #require(btn("Cancel")).isEnabled)
        #expect(cancelDisabled)
        model.value.phase = .uncertain(message: "Lost it")
        await screen.settleTasks()
        screen.scrollToEnd()
        #expect(!createBtn.isEnabled)
        try screen.clickElement("creation-acknowledge-uncertain")
        #expect(events.entries.last == "acknowledge")
        model.value.phase = .editing
        await screen.settleTasks()
        #expect(createBtn.isEnabled)
        model.value.phase = .failed(message: "Refused")
        await screen.settleTasks()
        try screen.expectShows("Refused")
        let prior = created.value.count
        try screen.click(createBtn)
        #expect(created.value.count == prior + 1)
        unavailable.value = { $0.agentId == "x1" ? "Not on this host" : nil }
        let cascade = EditedValue(
          NewSessionViewState(
            catalog: .loaded(Self.catalog),
            workspaces: .loaded([CreationWorkspace(path: "/src/one", name: "one")])))
        let initSel = CreationSelection(hostId: "mac", agentId: "c1", workspace: "", model: "fast")
        screen.show(sheetHost(cascade, initial: initSel))
        screen.settle(0.5)
        try screen.choose("Codex", in: try screen.menu(at: 1))
        await screen.settleTasks()
        #expect(changes.value.last?.agentId == "x2" && changes.value.last?.model == nil)
        try screen.choose("/src/one", in: try screen.menu(at: 3))
        await screen.settleTasks()
        #expect(screen.fields.first?.stringValue == "/src/one")
      }
    }
  }
#endif
