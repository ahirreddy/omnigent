import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif
private typealias Card = OmnigentUIComponents.DecisionCard
private typealias DResp = DecisionResponse
private typealias Conv = ConversationViewState
private typealias NewOpts = NewSessionOptions
private typealias NSState = NewSessionViewState
@Suite("Decision & new session cross-platform rules") @MainActor
struct DecisionAndNewSessionRulesTests {
  @Test func decisionAvailabilityDockFormMentionsAndAliases() async {
    let (plain, plan) = (
      DecisionAvailability(PData.card("a", detail: "Delete report.md?")),
      DecisionAvailability(PData.planReview)
    )
    func delivery(_ state: NativeDelivery.State, _ verd: NativeDelivery.Verdict?) -> Card {
      PData.card(
        "k", detail: "Kiro",
        permissions: .init(nativeDelivery: .init(state: state, attempt: "a1", verdict: verd)),
        acceptsFeedback: true)
    }
    for card in PData.decisions {
      for choice in PermissionChoice.choices(for: card) {
        chk(DecisionRoute(choice.response) == .confirm(choice.response))
      }
    }
    var state = PData.conversation
    state.decisions = PData.dockDecisions
    let cmd = PData.codexCommand.id
    let compact = DecisionDockModel(
      state: state, selectedID: nil, isExpanded: false, layoutWidth: .regular)
    let split = DecisionDockModel(
      state: state, selectedID: nil, isExpanded: false, layoutWidth: .regular,
      inline: .init(onScreen: [cmd], approvable: [cmd]))
    let surfaces = DecisionSurfaces()
    surfaces.report("a", isOnScreen: true, showsApprove: true)
    let beforeLayout = surfaces.visibility.onScreen.isEmpty
    surfaces.layoutEnded()
    let afterShow = (surfaces.visibility.onScreen, surfaces.visibility.approvable)
    _ = (surfaces.report("a", isOnScreen: false, showsApprove: true), surfaces.layoutEnded())
    let viewBox = box(0, 100, 400, 400)
    func place(_ minY: CGFloat, _ hgt: CGFloat) -> InlineDecisionPlacement {
      .init(card: box(0, minY, 400, hgt), viewport: viewBox)
    }
    let fields = [
      FormField(
        key: "topic", title: "Topic", kind: .text, defaultValue: .text(value: "Weekly sync")),
      .init(
        key: "editor", title: "Notes", kind: .text, exactText: true,
        defaultValue: .text(value: "Fixes\n")),
    ]
    var draft = FormDraft()
    let initOK =
      draft.localProblem(for: fields) == nil
      && draft.values(for: fields)["topic"] == .text(value: "Weekly sync")
    (draft.text["topic"], draft.text["editor"]) = ("", "")
    let instant = epoch(1_763_400_000)
    let noteField = FormField(
      key: "layout", title: "Layout", kind: .singleChoice, options: [.init(value: "Top bar")],
      acceptsNotes: true)
    var noteDraft = FormDraft()
    (noteDraft.selected["layout"], noteDraft.notes["layout"]) = (["Top bar"], "  Keep it light. ")
    let (parent, child) = (
      AnswerSession(id: "conv_111", title: "Agent"),
      AnswerSession(id: "conv_222", title: "Agent", isSubagent: true)
    )
    let tagOne = AnswerSessionTag(session: parent, existing: [])
    let tagTwo = AnswerSessionTag(session: child, existing: [tagOne])
    let mentionSrc = "Ask @Design re today"
    let caret = mentionSrc.index(mentionSrc.startIndex, offsetBy: 14)
    func listing(at path: String?) -> FolderListing {
      .init(
        path: path, parent: nil,
        folders: [
          .init(path: "/home/me/.config", name: ".config"),
          .init(path: "/home/me/src", name: "src"),
        ])
    }
    let recents = ["/home/me/src", "/home/me/.claude/worktrees/x"]
    let (now, readings) = (epoch(2_000_000), RemoteHostAliasReadings())
    let boundary = now.addingTimeInterval(-864_000)
    await readings.refresh(
      .init(
        configured: { ["host.ssh", "host_old.ssh"] },
        sshFiles: { ["host.ssh": boundary, "host_old.ssh": boundary.addingTimeInterval(-1)] }))
    let report = RemoteHostInventory.Status(state: "running", hostname: "host.ssh")
    readings.match(reports: ["selector": report], failures: [:], now: now)
    let matchedHost = (readings.byHost["selector"], readings.matching("OLD"))
    readings.match(reports: ["first": report, "second": report], failures: [:], now: now)
    chk(
      plain.approveTitle == "Approve", plain.canReject, !plain.canTellAgent,
      plan.approveTitle == "Approve plan", plan.canTellAgent,
      plan.widening.map(\.response) == [.approveAllEdits],
      DecisionAvailability(delivery(.sending, .accept)).approveTitle == nil,
      DecisionAvailability(delivery(.unconfirmed, .accept)).approveTitle
        == "Retry sending approval",
      DecisionAvailability(delivery(.unconfirmed, .decline)).rejectTitle
        == "Retry sending rejection", DecisionRoute(.approve) == .send(.approve),
      DecisionAvailability.feedbackResponse(for: PData.claudeBash, text: "  Only auth  ")
        == .declineWithFeedback(feedback: "Only auth"),
      compact.headline == "6 requests need you", !split.dockCards.contains { $0.id == cmd },
      split.shortcutTarget == .init(cardID: cmd, surface: .inline),
      CommandReturnOwner.resolve(canSend: true, approvableCardID: cmd) == .send,
      CommandReturnOwner.resolve(canSend: false, approvableCardID: cmd) == .approve, beforeLayout,
      afterShow == (["a"], ["a"]), surfaces.visibility.onScreen.isEmpty,
      !InlineDecisionVisibility.isOnScreen(place(400, 300), wasOnScreen: false),
      InlineDecisionVisibility.isOnScreen(place(400, 300), wasOnScreen: true), initOK,
      draft.problem(for: fields[0]) == .missing("Enter Topic."),
      draft.problem(for: fields[1]) == nil,
      FormDateText.date(
        from: FormDateText.string(from: instant, format: .dateTime), format: .dateTime)
        == instant,
      noteDraft.response(for: [noteField])
        == .formWithNotes(
          values: ["layout": .text(value: "Top bar")], notes: ["layout": "Keep it light."]),
      DecisionQuestionTitle.title(
        for: Card(
          id: "q", carryingSessionId: "s", title: "Response requested", detail: "?",
          kind: .form(fields: [.init(key: "x", title: "Which?", kind: .text)]),
          phase: "pre_tool_use", policyName: "claude_native_permission"))
        == "Claude has questions",
      AnswerSessionTag.expand(
        "Ask @Agent, @Agent (conv_2), and @Agentish.", tags: [tagOne, tagTwo]
      )
      .contains("\(parent.marker), \(child.marker), and @Agentish."),
      AnswerSessionField.mention(in: mentionSrc, at: caret, titles: ["Design review"]).map {
        String(mentionSrc[$0])
      } == "@Design re", listing(at: "/home/me").visibleFolders.map(\.name) == ["src"],
      listing(at: "/home/me/.config").visibleFolders.map(\.name) == [".config", "src"],
      NewOpts(recentFolders: recents).offeredFolders == ["/home/me/src"],
      NewOpts(folder: "/home/me/.claude/worktrees/x", recentFolders: recents).offeredFolders
        == recents, matchedHost.0 == RemoteHostAlias(id: "host.ssh", state: .available),
      matchedHost.1 == [RemoteHostAlias(id: "host_old.ssh", state: .archived)],
      readings.byHost.isEmpty)
  }
}
#if os(macOS)
  @Suite("Decision UI flows", .serialized) @MainActor struct DecisionFlowsTests {
    @Observable fileprivate final class CardModel {
      var phase: DecisionPhase = .pending
      var isReadOnly = false
    }
    private func sample(
      id: String = "card", title: String = "Approval requested", detail: String = "",
      kind: DecisionKind = .approval, permissions: PermissionOptions = .init(),
      acceptsFeedback: Bool = false, answered: Bool = false, message: String? = nil,
      toolInput: String? = nil, targetSessionId: String? = nil
    ) -> Card {
      .init(
        id: id, carryingSessionId: "session", targetSessionId: targetSessionId, title: title,
        detail: detail, kind: kind, permissions: permissions, acceptsFeedback: acceptsFeedback,
        answered: answered, message: message, toolInput: toolInput)
    }
    private func cardView(
      _ card: Card, model: CardModel = CardModel(), resps: Val<[DResp]>, urls: Val<[URL]> = Val([]),
      style: DecisionCardStyle = .full, layout: LayoutWidth = .regular, context parent: Ctx = Ctx()
    ) -> NSView {
      var vals = parent
      (vals.layoutWidth, vals.openURL) = (layout, { urls.value.append($0) })
      let slot = ObservedSlot {
        DecisionCardView(
          card: card, phase: model.phase, isReadOnly: model.isReadOnly, style: style,
          respond: { resps.value.append($0) })
      } apply: { inp, root in
        root.mount({ inp.makeView(in: vals) }, { inp.update($0, in: vals) })
      }
      let stack = NativeStack(insets: .init(16), views: [slot])
      return also({ stack.appendSpace() }, stack)
    }
    private func dockView(
      _ state: Val<Conv>, actions: ConversationActions, layout: LayoutWidth = .regular,
      surfaces: DecisionSurfaces? = nil, drafts: DecisionDrafts? = nil,
      owner: CommandReturnOwner? = nil
    ) -> NSView {
      var vals = Ctx()
      (vals.layoutWidth, vals.commandReturnOwner, vals.decisionSurfaces) = (layout, owner, surfaces)
      (vals.decisionDrafts, vals.conversationActions) = (drafts, actions)
      let slot = ObservedSlot {
        DecisionDock(state: state.value, actions: actions)
      } apply: { dock, root in
        root.mount({ dock.makeView(in: vals) }, { dock.update($0, in: vals) })
      }
      let stack = NativeStack(views: [slot])
      return also({ stack.appendSpace() }, stack)
    }
    @Test func approvalLifecycleChoicesPlansAndShortcuts() async throws {
      let (resps, urls, model, openedChildren) = (
        Val<[DResp]>([]), Val<[URL]>([]), CardModel(), ActionLog()
      )
      let card = sample(detail: "Do the thing", acceptsFeedback: true)
      let wideCard = sample(
        detail: "Do it",
        permissions: .init(allowAutoMode: true, execPolicyAmendment: ["git", "log"]))
      let cmdCard = sample(
        detail: "cargo test",
        permissions: .init(command: .init(command: "cargo test", cwd: "/src", reason: "Check")))
      let longInput = (1...14).map { "line \($0)" }.joined(separator: "\n")
      let diffInput =
        #"Edit({"file_path": "/a.swift", "old_string": "one", "new_string": ""#
        + (1...20).map { "added \($0)" }.joined(separator: "\\n") + #""})"#
      var childActions = ConversationActions()
      childActions.openChild = { openedChildren.add($0) }
      var childCard = sample(targetSessionId: "grandchild")
      childCard.requesterName = "Review changes"
      @MainActor func step(
        _ next: Card, style: DecisionCardStyle = .full, layout: LayoutWidth = .regular
      ) -> UIStep { .show(cardView(next, resps: resps, urls: urls, style: style, layout: layout)) }
      try await withSlot(
        cardView(
          card, model: model, resps: resps,
          context: Ctx().decisionApproveShortcut("card", isLive: true))
      ) { scr in
        try await scr.drive(
          .exp(
            try scr.pressShortcut(
              keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
              && resps.value == [.approve]), .tap(1, 2), .typ(0, "  use rg  "), .slp(0.05),
          .tapEnd(1),
          .exp(resps.value.suffix(2) == [.decline, .declineWithFeedback(feedback: "use rg")]),
          .run { model.phase = .resolving }, .tick, .has("Sending your response"),
          .run { model.phase = .failed(message: "No network") }, .tick, .has("No network"), .tap(0),
          .run { (model.phase, model.isReadOnly, resps.value) = (.pending, true, []) }, .tick,
          .allTaps, .exp(resps.value.isEmpty), step(wideCard), .alr2,
          .mnu(0, "Approve and use auto mode for this session"), .slp(0.1),
          .exp(resps.value.isEmpty), .run { Side.reset() },
          .mnu(0, "Approve and don\u{2019}t ask again for commands starting with git log"),
          .exp(settled { resps.value.last == .approveCommandPolicy(policy: ["git", "log"]) }),
          .run { resps.value = [] },
          step(
            sample(
              title: "Response requested", detail: "Focus?",
              kind: .choice(answerKey: "focus", options: ["Speed", "Memory"]))), .tap(1),
          .tapEnd(0), .exp(resps.value == [.answer(value: "Memory"), .decline]),
          step(
            sample(
              title: "Sign in",
              kind: .unsupported(reason: "Browser", externalUrl: "https://a.test/ok"))), .tap(0),
          .exp(urls.value == [URL(string: "https://a.test/ok")]),
          step(
            sample(
              title: "Sign in",
              kind: .unsupported(reason: "Blocked", externalUrl: "javascript:alert(1)"))),
          .exp(scr.buttons.isEmpty), step(cmdCard), .tap(0), .exp(copiedText() == "cargo test"),
          step(sample(detail: "Do it", message: "Do it", toolInput: longInput), layout: .compact),
          .see(["Show all \u{00B7} 8 more lines"], hidden: ["line 14"]), .tap(0),
          .exp(try settled { try scr.sheet != nil && scr.shows("line 14") }), .endSht,
          step(sample(message: "Edit", toolInput: diffInput)),
          .see(["added 1"], hidden: ["added 20"]), .hit("preview-show-all"), .has("added 20"),
          .show(
            DecisionCardView(card: childCard, phase: .answered(summary: "Approved"), respond: nil)
              .makeView(in: ctx(\.conversationActions, childActions))), .tap(0),
          openedChildren.got(["grandchild"]))
      }
    }
    @Test func formsValidatorsAndDock() async throws {
      let (resps, urls, qKey) = (Val<[DResp]>([]), Val<[URL]>([]), "Which layout?")
      func formCard(_ fields: [FormField]) -> Card {
        sample(title: "Response requested", kind: .form(fields: fields))
      }
      let slot = LiveSlot(
        formCard([
          .init(key: "name", title: "Name", kind: .text),
          .init(key: "token", title: "Token", kind: .text, isSecret: true),
          .init(key: "count", title: "Count", kind: .integer),
        ])
      ) { card, _ in self.cardView(card, resps: resps, urls: urls) }
      @MainActor func form(_ fields: [FormField]) -> UIStep {
        .act { slot.show(formCard(fields), on: $0) }
      }
      @MainActor func gotForm(_ vals: [String: ElicitationValue]) -> UIStep {
        .exp(resps.value.last == .form(values: vals))
      }
      try await withWindow(slot) { scr in
        try await scr.drive(
          .typ(0, "Ada"), .typ(1, "hunter2"), .typ(2, "1.5"), .slp(0.05),
          .see(["Count must be a whole number."], hidden: ["hunter2"]), .rep(2, "42"), .slp(0.05),
          .tapEnd(1),
          gotForm([
            "name": .text(value: "Ada"), "token": .text(value: "hunter2"),
            "count": .integer(value: 42),
          ]), form([.init(key: "ok", title: "Proceed", kind: .boolean)]), .seg(0), .tapEnd(1),
          gotForm(["ok": .bool(value: true)]),
          form([
            .init(
              key: "pick", title: "Pick", kind: .multipleChoice,
              options: [.init(value: "s", label: "Speed")], allowsCustom: true)
          ]), .tap(0), .hit("request-field-other-card-pick-input"), .type("Mine"), .wait,
          .tapEnd(1), gotForm(["pick": .textList(values: ["s", "Mine"])]),
          form([
            .init(
              key: qKey, title: qKey, detail: "Layout", kind: .singleChoice,
              options: [
                .init(value: "Sidebar", detail: "Left rail.", preview: "[nav] | [body]"),
                .init(value: "Top bar", detail: "Tabs.", preview: "[nav] / [body]"),
              ], allowsCustom: true, acceptsNotes: true)
          ]), .has("Preview: Sidebar"), .tap(1), .wait, .has("Preview: Top bar"),
          .hit("request-field-notes-card-\(qKey)"), .type("Keep tabs short."), .wait, .tapEnd(1),
          .exp(
            resps.value.last
              == .formWithNotes(
                values: [qKey: .text(value: "Top bar")], notes: [qKey: "Keep tabs short."])),
          .act {
            slot.show(
              sample(title: "Action required", kind: .externalPage(url: "https://a.test/pay")),
              on: $0)
          }, .tap(0, 1),
          .exp(urls.value.last == URL(string: "https://a.test/pay") && resps.value.last == .approve)
        )
      }
      func conv(_ cards: [Card]) -> Conv {
        .init(header: .init(id: "session", title: "Session"), decisions: cards)
      }
      func item(_ id: String, answered: Bool = false) -> Card {
        sample(id: id, detail: "Do \(id)", acceptsFeedback: true, answered: answered)
      }
      let valCard = sample(
        id: "form",
        kind: .form(fields: [.init(key: "name", title: "Name", kind: .text, required: false)]))
      let (valSt, valResps, dockLog, drafts) = (
        conv([valCard]), Val<[DResp]>([]), ActionLog(), DecisionDrafts()
      )
      var valActs = ConversationActions(respond: { _, resp in valResps.value.append(resp) })
      valActs.validateForm = { _, vals in
        vals["name"] == .text(value: "Ada") ? nil : .init(message: "Must be Ada", fieldKey: "name")
      }
      let dockActs = ConversationActions(respond: { dockLog.add("\($0.id):\($1.summary)") })
      var kept = FormDraft()
      kept.feedback = "kept"
      drafts.drafts = ["one": kept, "two": kept]
      let (dockSt, inlineSt, surfaces, phoneSt) = (
        Val(conv([item("one"), item("two")])), conv([item("one")]), DecisionSurfaces(),
        Val(conv([item("one"), item("two")]))
      )
      let vals = ctx(\.conversationActions, dockActs).setting(\.decisionSurfaces, surfaces)
      let combined = NativeStack()
      combined.append(
        NativeScrollPane(
          content: TranscriptTableFooterView(footer: .init(decisions: inlineSt)).makeView(in: vals)),
        share: 1)
      combined.append(DecisionDock(state: inlineSt, actions: dockActs).makeView(in: vals))
      try await withSlot(
        NativeScrollPane(
          content: InlineDecisions(state: valSt, actions: valActs).makeView(in: Ctx())),
        width: 800, height: 600
      ) { scr in
        try await scr.drive(
          .has("Must be Ada"), .typ(0, "Ada"), .slp(0.05), .tapEnd(1),
          .exp(valResps.value == [.form(values: ["name": .text(value: "Ada")])]),
          .show(dockView(dockSt, actions: dockActs, drafts: drafts)), .has("2 requests need you"),
          .tap(0, 2, 3), dockLog.got(["two:Approved"]), .run { dockSt.value = conv([item("one")]) },
          .tick, .exp(drafts.drafts == ["one": kept]), .showA(combined),
          .exp(surfaces.visibility.onScreen == ["one"]), .has("Answer it above"),
          .show(dockView(Val(inlineSt), actions: dockActs, owner: .send)),
          .act {
            _ = try $0.pressShortcut(
              keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
          }, dockLog.none(), .show(dockView(phoneSt, actions: dockActs, layout: .compact)),
          .see(["Do one"], hidden: ["Do two"]), .tap(0),
          .exp(try settled { try scr.shows("Do two") }),
          .run {
            phoneSt.value = conv([item("one", answered: true), item("two", answered: true)])
          }, .wait, .sht(false))
      }
    }
  }
  @Suite("New session page, menus, agents, profiles, repos, browser & hosts", .serialized)
  @MainActor struct NewSessionFlowsTests {
    private static let catalog = CreationCatalog(
      hosts: [
        CreationHost(hostId: "mac", name: "Mac", status: "online"),
        .init(hostId: "gone", name: "Old box", status: "offline"),
      ],
      agents: [
        CreationAgent(id: "c1", name: "Claude One", harness: "claude", description: "Writes code"),
        .init(id: "x1", name: "", harness: "codex"),
        .init(id: "x2", name: "Codex Two", harness: "codex"),
      ])
    @Test func optionsBarMenusCreateAgentAndProfiles() async throws {
      let (log, worktrees) = (ActionLog(), Val<[NewSessionWorktreeChoice]>([]))
      var optActs = NewSessionOptionActions(
        selectFolder: log.tap("folder"),
        browse: { path in
          also(
            { log.add("browse \(path ?? "home")") },
            .success(.init(path: path ?? "/home", parent: nil, folders: [])))
        }, selectWorktree: { worktrees.value.append($0) }, setUpHarness: log.tap("setUp"))
      (optActs.connectHost, optActs.selectProject) = (
        log.tap("connect"), { log.add("project \($0 ?? "none")") }
      )
      var needHost = NewOpts()
      needHost.needsHost = true
      let existing = NewSessionWorktreeOption(path: "/w/one", branch: "one")
      var fullOpts = NewOpts(
        folder: "/src/app", recentFolders: ["/a", "/b"], offersWorktrees: true,
        worktrees: [existing])
      fullOpts.projects = ["Alpha", "Beta"]
      let compLog = ComposerActionLog()
      var busyCfg = ComposerSamples.codexConfiguration
      (busyCfg.busyReason, busyCfg.smartRouting) = ("Wait for the turn to finish.", .enabled)
      let cardCtx = ctx(\.composerLayoutStyle, .card)
      func profile(_ name: String) -> SandboxProfileOption {
        .init(id: name, name: name, description: "", revision: "1")
      }
      let (std, chosen, selected, used) = (
        profile("x86"), Val<SandboxProfileOption?>(nil), ActionLog(),
        Val<[NewSessionWorktreeChoice]>([])
      )
      let persistent = SandboxProfileOption(
        id: "persistent", name: "Long Running", description: "Keeps running", revision: "7")
      let held = Val<
        [CheckedContinuation<Result<[SandboxProfileOption], FolderBrowseError>, Never>]
      >([])
      let listActs = SandboxProfilesActions(
        select: { selected.add($0.name) },
        search: { text in
          text == "slow"
            ? await withCheckedContinuation { held.value.append($0) } : .success([profile("Fresh")])
        })
      let (repos, loaded) = (Val<[[SandboxRepoChoice]]>([]), ActionLog())
      let app = "https://github.com/acme/app.git"
      let repoActs = SandboxRepositoriesActions(
        setRepos: { repos.value.append($0) },
        urlProblem: { url, _ in url == "bad" ? "That isn't a URL" : nil },
        branchProblem: { _, _ in nil }, repoName: { URL(string: $0)?.lastPathComponent ?? $0 },
        isSameRepo: { $0 == $1 }, loadBranches: { loaded.add($0) })
      let ghState = SandboxRepositoriesState(
        repos: [.init(url: app, branch: "dev")], maxRepos: 3,
        githubRepos: [
          .init(fullName: "acme/app", cloneURL: app, defaultBranch: "main", isPrivate: false),
          .init(
            fullName: "acme/secret", cloneURL: "https://github.com/acme/secret.git",
            defaultBranch: nil, isPrivate: true),
        ], branches: ["acme/app": ["main", "dev"]])
      let (defs, server, chosenHost) = (
        try makeDefs("remote-hosts"), try reqURL("https://example.test/service"), ActionLog()
      )
      let history = RemoteHostLaunchHistory(defaults: defs)
      let liveProvider = RemoteHostProvider(
        name: "Compute", instanceTypes: ["small"], canRestart: true,
        live: .init(
          tools: [], discover: { ["build": "node.example.test", "other": "spare.example.test"] },
          status: { _ in .init(state: "running", region: "east", type: "medium") })
      ) { act, name, url, _ in
        also(
          { chosenHost.add("\(act.detail ?? act.label) \(name) \(url.absoluteString)") },
          lbl("Host terminal"))
      }
      func bar(_ opts: NewOpts) -> NSView {
        NewSessionOptionsBar(options: opts, actions: optActs).makeView(in: Ctx())
      }
      try await withSlot(bar(needHost), width: 800, height: 600) { scr in
        var env = Ctx(view: scr.host)
        (env.appearsActive, env.remoteHostProviderSource) = (
          true, .init(history: history) { liveProvider }
        )
        try await scr.drive(
          .tap(0), log.got(["connect"]),
          .show(bar(.init(harnessNotice: "Codex isn't ready.", setUpName: "Codex"))), .tap(0),
          log.got(["setUp"]), .show(bar(fullOpts)), .mnu(0, "/b"), .mnu(1, "one"), .mnu(2, "Beta"),
          .exp(worktrees.value == [.existing(existing)] && log.last == "project Beta"),
          .show(
            ConfigurationMenu(
              configuration: ComposerSamples.codexConfiguration, actions: compLog.actions,
              showsAgent: true
            ).makeView(in: cardCtx)),
          .act { win in
            for (idx, title) in [(0, "Claude Code"), (1, "GPT-5.2"), (2, "Low")] {
              try win.choose(title, in: win.openMenu(control: idx))
            }
          }, compLog.got(["agent:agent_claude", "model:gpt-5.2", "effort:low"]),
          .show(
            ConfigurationMenu(configuration: busyCfg, actions: compLog.actions, showsAgent: true)
              .makeView(in: cardCtx)),
          .exp(
            try scr.openMenu(control: 0).items.first { $0.title == "Claude Code" }?.isEnabled
              == false), .has(ComposerConfiguration.smartRoutingTitle),
          .show(
            SandboxProfilePicker(
              state: .init(profiles: [profile("ARM"), std, persistent], selected: std),
              actions: .init(select: { chosen.value = $0 })
            ).makeView(in: Ctx())),
          .act { win in
            let ctrl = try win.first(NSSegmentedControl.self)
            ctrl.selectedSegment = 2
            ctrl.sendAction(ctrl.action, to: ctrl.target)
          },
          .show(
            SandboxProfileList(
              state: .init(profiles: [profile("One")]), actions: listActs, close: {}
            ).makeView(in: Ctx())), .typ(0, "slow"), .til(held.value.count == 1), .rep(0, "quick"),
          .sees("Fresh"),
          .run { try req(held.value.first).resume(returning: .success([profile("Late")])) }, .drain,
          .see(["Fresh"], hidden: ["Late"]), .tap(1),
          .show(
            NewWorktreeBranchForm(
              branch: .local(""), base: .local(""), isValidBranch: { $0.hasPrefix("f") },
              use: { used.value.append($0) }, cancel: {}
            ).makeView(in: Ctx())), .typ(0, "nope"), .drain,
          .exp(!(try scr.button("new-session-use-branch")).isEnabled), .rep(0, " fix "),
          .typ(1, " dev "),
          .act { win in
            let submit = try win.button("new-session-use-branch")
            _ = (
              chk(await win.waitUntil(timeout: .seconds(1)) { submit.isEnabled }),
              try win.click(submit)
            )
          },
          .show(
            ConnectHostSheet(
              serverURL: server.absoluteString, useThisMachine: { "Connected" }, close: {}
            ).makeView(in: env)), .sees("node.example.test"), .typ(0, "build"),
          .evn { try !$0.shows("spare.example.test") }, .mnu(0, "Connect Omni"),
          .sees("Host terminal"),
          .show(SandboxRepositoriesEditor(state: .init(), actions: repoActs).makeView(in: Ctx())),
          .typ(0, "bad"), .slp(0.05), .has("That isn't a URL"), .rep(0, " https://a.test/r.git "),
          .ret,
          .show(SandboxRepositoriesEditor(state: ghState, actions: repoActs).makeView(in: Ctx())),
          .mnu(0, "Default (main)"), .mnu(1, "acme/secret"),
          .exp(
            chosen.value == persistent && selected.entries == ["Fresh"]
              && used.value == [.new(branch: "fix", base: "dev")]
              && chosenHost.last?.contains("build \(server.absoluteString)") == true
              && loaded.entries == ["acme/app"]
              && repos.value.first == [.init(url: "https://a.test/r.git")]
              && repos.value.last?.count == 2))
      }
      let (saved, imports) = (Val<[AgentForm]>([]), Val(0))
      let harnesses = [
        AgentHarnessOption(id: "claude", label: "Claude Code"), .init(id: "codex", label: "Codex"),
      ]
      let slot = ViewSlot(NSView())
      try await withWindow(ComposerSheetHost { _ in slot }) { scr in
        _ = scr.waitSheet()
        slot.show(
          CreateAgentSheet(
            harnesses: harnesses, title: "Create Custom Agent", saveLabel: "Create", notice: nil,
            isSaving: false, errorMessage: nil, problem: { _ in nil },
            save: { saved.value.append($0) }, importBundle: { imports.value += 1 }, cancel: {}
          ).makeView(in: Ctx(view: slot)), on: scr)
        var base = 0
        try await scr.drive(
          .typ(0, "my-agent"), .typ(1, "Helps out"), .mnu(0, "Codex"),
          .act { base = $0.fields.count }, .endScroll,
          .hit("create-agent-import", "create-agent-add-mcp"), .wait, .endScroll,
          .act { win in
            for (off, text) in [(0, "files"), (1, "npx"), (2, "-y server")] {
              try win.type(text, intoField: base + off)
            }
          }, .wait, .tapEnd(0), .hit("create-agent-remove-mcp"), .wait,
          .exp(
            imports.value == 1 && saved.value.first?.name == "my-agent"
              && saved.value.first?.mcpServers.first?.command == "npx" && scr.fields.count == base))
      }
    }
    @Test func folderBrowserAndNewSessionSheetLifecycle() async throws {
      var (reads, folderChosen, holds): ([String?], [String], Bool) = ([], [], false)
      var heldLoads: [CheckedContinuation<Void, Never>] = []
      let listings: [String: FolderListing] = [
        "home": .init(
          path: "/home/me", parent: "/home",
          folders: [
            .init(path: "/home/me/src", name: "src"), .init(path: "/home/me/docs", name: "docs"),
          ]), "/home": .init(path: "/home", parent: "/", folders: []),
      ]
      let (events, created, changes) = (
        ActionLog(), Val<[(CreationSelection, String, String)]>([]), Val<[CreationSelection]>([])
      )
      let unavailable = Val<(@MainActor (CreationSelection) -> String?)>({ _ in nil })
      let actions = NewSessionActions(
        unavailableReason: { unavailable.value($0) },
        selectionChanged: { changes.value.append($0) },
        create: { created.value.append(($0, $1, $2)) }, reload: events.tap("reload"),
        acknowledgeUncertain: events.tap("acknowledge"), cancel: events.tap("cancel"))
      func sheetHost(_ model: Val<NSState>, initial: CreationSelection = .init()) -> NSView {
        ComposerSheetHost { env in
          ObservedSlot {
            model.value
          } apply: { state, slot in
            let sheet = NewSessionView(state: state, actions: actions, initialSelection: initial)
            slot.mount({ sheet.makeView(in: env) }, { sheet.update($0, in: env) })
          }
        }
      }
      let model = Val(NSState(catalog: .failed(message: "No route")))
      let cascade = Val(
        NSState(
          catalog: .loaded(Self.catalog),
          workspaces: .loaded([.init(path: "/src/one", name: "one")])))
      try await withSlot(
        FolderBrowserView(
          initialPath: nil,
          load: { path in
            reads.append(path)
            if holds { await withCheckedContinuation { heldLoads.append($0) } }
            return .success(listings[path ?? "home"] ?? .init(path: path, parent: nil, folders: []))
          }, choose: { folderChosen.append($0) }, cancel: {}
        ).makeView(in: Ctx()), width: 640, height: 600
      ) { scr in
        @MainActor func btn(_ title: String) throws -> NSButton {
          try req(scr.drawnViews.compactMap { $0 as? NSButton }.first { $0.title == title })
        }
        try await scr.drive(
          .slp(0.4), .drain,
          .act { win in
            let tbl = try req(win.list)
            @MainActor func rowPt(_ row: Int) -> CGPoint {
              let frm = tbl.convert(tbl.rect(ofRow: row), to: win.activeWindow.contentView)
              return pos(frm.minX + 40, frm.midY)
            }
            (_, holds) = (try (win.click(rowPt(1)), win.tapButton(fromEnd: 0)), true)
            try win.click(rowPt(0), clickCount: 2)
          }, .drain, .rep(0, "/home"), .ret, .drain,
          .act { win in for idx in [1, 0] { _ = (heldLoads[idx].resume(), await win.drainTasks()) }
          },
          .exp(
            folderChosen == ["/home/me/docs"] && reads == [nil, "/home/me/src", "/home"]
              && scr.fields.first?.stringValue == "/home"),
          .show(sheetHost(model, initial: .init(hostId: "mac", agentId: "c1"))), .slp(0.4),
          .hit("creation-catalog-retry"), events.got(["reload"]),
          .run {
            model.value = NSState(
              catalog: .loaded(Self.catalog),
              workspaces: .loaded([.init(path: "/src/one", name: "one")]),
              models: .loaded([.init(id: "fast-id", model: "fast", displayName: "Fast")]))
          }, .wait, .mnu(3, "Fast"), .wait, .typ(0, "/src/app"), .typ(1, "A title"),
          .act { try $0.view(ContentField.self, id: "creation-first-message").focus() },
          .type("Fix it"), .act { try $0.click(btn("Create")) },
          .exp(
            created.value.first?.0.workspace == "/src/app"
              && created.value.first?.0.model == "fast" && created.value.first?.2 == "Fix it"),
          .run { model.value.phase = .uncertain(message: "Lost it") }, .wait, .endScroll,
          .hit("creation-acknowledge-uncertain"), .exp(events.last == "acknowledge"),
          .run { unavailable.value = { $0.agentId == "x1" ? "Not on this host" : nil } },
          .show(
            sheetHost(
              cascade, initial: .init(hostId: "mac", agentId: "c1", workspace: "", model: "fast"))),
          .slp(0.4), .mnu(1, "Codex"), .wait,
          .exp(changes.value.last?.agentId == "x2" && changes.value.last?.model == nil),
          .mnu(3, "/src/one"), .wait, .exp(scr.fields.first?.stringValue == "/src/one"))
      }
    }
  }
#endif
