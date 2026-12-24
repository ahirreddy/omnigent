import OmnigentCoreFFI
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

@Suite("Composer task indicators")
struct ComposerIndicatorTests {
  private func child(_ id: String, _ status: AgentTreeActivity) -> SubagentChild {
    SubagentChild(id: id, sectionID: "child-\(id)", title: id, status: status)
  }

  @Test("Sub-agent summary counts statuses, failure tints before needs-you, and goal formats budget")
  func summariesAndTints() {
    let indicators = ComposerTaskIndicators(
      subagents: [
        child("a", .working), child("b", .needsYou), child("c", .launching),
        child("d", .disconnected), child("e", .failed),
      ])
    #expect(
      indicators.subagentSummary
        == "5 sub-agents: 2 active, 1 awaiting input, 1 disconnected, 1 needs attention")
    #expect(indicators.subagentAlert == .failed)
    #expect(ComposerTaskIndicators(subagents: [child("a", .needsYou)]).subagentAlert == .needsYou)
    #expect(ComposerTaskIndicators(subagents: [child("a", .working)]).subagentAlert == nil)
    #expect(ComposerTaskIndicators().isEmpty)
    #expect(
      ComposerGoal.usage(tokensUsed: 1_200, tokenBudget: 40_000, seconds: 125)
        == "1,200 / 40,000 tokens \u{00B7} 2 min")
  }
}

@Suite("Switch Host and Resume on a Machine")
struct HostMoveTests {
  private let hosts = [
    HostMoveTarget(id: "old", name: "Old Mac", isOnline: false),
    HostMoveTarget(id: "here", name: "This Mac", isOnline: true),
    HostMoveTarget(id: "lab", name: "Lab", isOnline: true),
  ]

  @Test("Switch Host and Resume filter online targets, order sandboxes first and resolve ~ paths")
  func targetsAndWorkspaceResolution() {
    let online = hosts.map { HostMoveTarget(id: $0.id, name: $0.name, isOnline: true) }
    let switchKind = HostMoveKind.switchHost(currentHostID: "old")
    #expect(
      HostMoveRules.targets(online, kind: switchKind, stranded: false).map(\.id) == ["here", "lab"])
    #expect(
      HostMoveRules.targets(online, kind: switchKind, stranded: true).map(\.id)
        == ["old", "here", "lab"])
    #expect(
      HostMoveRules.defaultHost(
        HostMoveRules.targets(hosts, kind: switchKind, stranded: false), kind: switchKind) == "here")

    let withSandbox = online + [HostMoveTarget.sandbox("modal", name: "Modal Sandbox")]
    let sandboxTargets = HostMoveRules.targets(withSandbox, kind: switchKind, stranded: false)
    #expect(sandboxTargets.map(\.id) == ["__sandbox__:modal", "here", "lab"])
    #expect(HostMoveRules.defaultHost(sandboxTargets, kind: switchKind) == "here")
    let resumeTargets = HostMoveRules.targets(
      withSandbox, kind: .resume(preferredHostID: "lab", workspace: nil), stranded: false)
    #expect(resumeTargets.map(\.id) == ["old", "here", "lab"])
    #expect(
      HostMoveRules.defaultHost(
        resumeTargets, kind: .resume(preferredHostID: "lab", workspace: nil)) == "lab")

    #expect(HostMoveRules.resolvedWorkspace(" /work/app/ ", home: nil) == "/work/app")
    #expect(HostMoveRules.resolvedWorkspace("~/src", home: "/Users/me/") == "/Users/me/src")
    #expect(HostMoveRules.resolvedWorkspace("~/src", home: nil) == nil)
    #expect(HostMoveRules.resolvedWorkspace("src", home: "/Users/me") == nil)
  }

  @Test("Sign-in display and fork labels follow error codes")
  func errorRecoveryDisplay() {
    let opened = ErrorSignInActions.display(.opened(code: "ABCD-1234"), previousCode: nil)
    #expect(opened.0 == "ABCD-1234" && opened.1 == nil)
    let gone = ErrorSignInActions.display(.notPending, previousCode: "ABCD-1234")
    #expect(gone.0 == nil && gone.1?.hasPrefix("No sign-in is pending") == true)
    #expect(
      ErrorRowView.forkLabel(code: "workspace_missing") == "Continue in Another Directory\u{2026}")
    #expect(ErrorRowView.forkLabel(code: "session_agent_missing") == "Fork Session\u{2026}")
    #expect(ErrorRowView.forkLabel(code: "rate_limit_exceeded") == nil)
  }
}

#if os(macOS)
  extension OffscreenWindow {
    fileprivate func popoverButtonFrames() -> [CGRect] {
      popoverViews.compactMap { ($0 as? MacSubagentRow)?.button }
        .filter(\.isEnabled)
        .map { $0.convert($0.bounds, to: nil) }
        .sorted { $0.midY > $1.midY }
    }
  }

  @Suite("Composer: sub-agent, PR, context and picker flows", .serialized)
  @MainActor
  struct ComposerIndicatorsAndPickersTests {
    private let log = ComposerActionLog()

    private func child(_ id: String, _ status: AgentTreeActivity, agent: String? = nil)
      -> SubagentChild
    {
      SubagentChild(id: id, title: "Agent \(id)", agent: agent, status: status)
    }

    private var subagentTray: ComposerTray {
      var tray = ComposerTray()
      tray.indicators = ComposerTaskIndicators(subagents: [
        child("a", .working, agent: "Survey the docs"), child("b", .needsYou, agent: "Agent b"),
      ])
      return tray
    }

    private func openList(_ screen: OffscreenWindow<NSView>) throws -> NSView {
      let count = try #require(screen.chips.first)
      try screen.click(screen.clickPoint(count))
      _ = MainLoop.settle(until: { screen.popoverWindow?.contentView != nil })
      return try #require(screen.popoverWindow?.contentView)
    }

    private func choose(_ command: String, in screen: OffscreenWindow<NSView>) async throws {
      try #require(await screen.eventually { screen.window.attachedSheet != nil })
      let button = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == command
        })
      #expect(button.isEnabled)
      try screen.click(button)
      try #require(await screen.eventually { screen.window.attachedSheet == nil })
    }

    @Test("Sub-agent popover opens child, closes on click or when emptied, and disables without handler")
    func subagentPopover() async throws {
      let model = ComposerScreenModel(state: ComposerViewState(tray: subagentTray))
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      let list = try openList(screen)
      let shown = try screen.shownText(under: list)
      #expect(shown.contains("Agent a") && shown.contains("Survey the docs"))
      let rows = screen.popoverButtonFrames()
      try #require(rows.count == 2)
      try screen.clickInPopover(at: CGPoint(x: rows[1].midX, y: rows[1].midY))
      #expect(log.events == ["subagent:b"])
      #expect(MainLoop.settle(until: { screen.popoverWindow == nil }))

      _ = try openList(screen)
      model.state.tray?.indicators.subagents = []
      #expect(await screen.waitUntil { screen.popoverWindow == nil })
      #expect(screen.chips.isEmpty)

      var readOnly = log.actions
      readOnly.extras.indicators.openSubagent = nil
      let noOpen = openComposer(
        ComposerScreenModel(state: ComposerViewState(tray: subagentTray)), readOnly)
      defer { noOpen.close() }
      _ = try openList(noOpen)
      #expect(noOpen.popoverButtonFrames().isEmpty)
    }

    @Test("Goal pill, background tasks, PR chip/preview and execution context open their flows")
    func indicatorsAndPR() async throws {
      var goalTray = ComposerTray()
      goalTray.indicators = ComposerTaskIndicators(
        goal: ComposerGoal(objective: "Ship it", status: "active"))
      let goalScreen = openComposer(
        ComposerScreenModel(state: ComposerViewState(tray: goalTray)), log.actions)
      defer { goalScreen.close() }
      try goalScreen.click(goalScreen.clickPoint(try #require(goalScreen.chips.first)))
      #expect(log.events == ["openGoal"])

      var bgTray = ComposerTray()
      bgTray.indicators = ComposerTaskIndicators(
        backgroundTasks: 1,
        backgroundTaskList: [ComposerBackgroundTask(id: "1", title: "Server", command: "npm run dev")])
      let bgModel = ComposerScreenModel(state: ComposerViewState(tray: bgTray))
      let bgScreen = openComposer(bgModel, log.actions)
      defer { bgScreen.close() }
      try bgScreen.click(bgScreen.clickPoint(try #require(bgScreen.chips.first)))
      #expect(MainLoop.settle(until: { bgScreen.popoverWindow != nil }))
      bgModel.state.tray?.indicators.backgroundTasks = 0
      #expect(try await bgScreen.eventually { bgScreen.popoverWindow == nil })

      log.events = []
      var prTray = ComposerTray(pullRequest: "#2041")
      prTray.pullRequestStatus = .open
      let prScreen = openComposer(
        ComposerScreenModel(state: ComposerViewState(tray: prTray)), log.actions)
      defer { prScreen.close() }
      try prScreen.click(prScreen.clickPoint(try #require(prScreen.chips.first)))
      #expect(log.events == ["pullRequests"])

      let preview = OffscreenWindow(
        ComposerPullRequestPreview(pullRequests: [
          PullRequestSummary(
            id: "1", number: 12, title: "Fix the thing", repo: "omnigent", url: "https://x",
            status: .open, detail: "")
        ]).makeView())
      defer { preview.close() }
      #expect(try preview.shows("omnigent #12") && preview.shows("Fix the thing"))

      let details = OffscreenWindow(
        ExecutionContextDetails(context: ComposerSamples.context).makeView(in: .init()))
      defer { details.close() }
      #expect(try details.shows("Mac Studio \u{00B7} online") && details.shows("auth-refresh"))
    }

    @Test("/permissions and Choose Model pickers switch mode or model and ignore empty requests")
    func commandPickers() async throws {
      let model = ComposerScreenModel(
        state: ComposerViewState(
          configuration: ComposerSamples.codexConfiguration,
          approvalModes: ComposerSamples.codexModes()))
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      model.state.approvalPickerRequest += 1
      try await choose("composer-approval-picker-approve-for-me", in: screen)
      model.state.modelPickerRequest += 1
      try await choose("composer-model-picker-default", in: screen)
      model.state.modelPickerRequest += 1
      try await choose("composer-model-picker-gpt-5.2-codex", in: screen)
      #expect(log.events == ["mode:approve-for-me", "model:default", "model:gpt-5.2-codex"])

      let emptyModel = ComposerScreenModel(state: ComposerViewState())
      let empty = openComposer(emptyModel, log.actions)
      defer { empty.close() }
      emptyModel.state.approvalPickerRequest += 1
      emptyModel.state.modelPickerRequest += 1
      await empty.settleTasks()
      #expect(empty.window.attachedSheet == nil)
    }
  }

  @Suite("Composer: liveness, reconnect and host move sheets", .serialized)
  @MainActor
  struct ComposerHostMoveAndReconnectTests {
    private final class Log {
      var events: [String] = []
      var choices: [HostMoveChoice] = []
      var closes = 0
      var browsed: [String] = []
      var homes: [String] = []
    }

    private let log = Log()
    private static let hosts = [
      HostMoveTarget(id: "old", name: "Old Mac", isOnline: true),
      HostMoveTarget(id: "new", name: "New Mac", isOnline: true),
      HostMoveTarget(id: "gone", name: "Gone", isOnline: false),
    ]

    private func moveActions(
      hosts: Result<[HostMoveTarget], FolderBrowseError> = .success(hosts),
      home: String? = "/Users/me", outcome: HostMoveOutcome = .moved,
      sandboxProblem: @escaping @MainActor (String, String) -> HostMoveRepoProblem? = { _, _ in nil }
    ) -> HostMoveActions {
      let log = log
      return HostMoveActions(
        loadHosts: { hosts },
        home: {
          log.homes.append($0)
          return home
        },
        browse: { host, _ in
          log.browsed.append(host)
          return .failure(FolderBrowseError(message: "No"))
        },
        submit: {
          log.choices.append($0)
          return outcome
        },
        sandboxProblem: sandboxProblem)
    }

    private func sheet(
      _ kind: HostMoveKind, _ actions: HostMoveActions
    ) -> OffscreenWindow<NSView> {
      let log = log
      let screen = OffscreenWindow(
        ComposerSheetHost { context in
          HostMoveSheet(kind: kind, actions: actions) { log.closes += 1 }.makeView(in: context)
        })
      _ = MainLoop.settle(until: { screen.window.attachedSheet != nil })
      return screen
    }

    @Test("Offline and stranded liveness rows open reconnect sheet and transition to Resume")
    func reconnectAndResumeFlow() async throws {
      let notice = SessionLivenessNotice(
        liveness: .stranded, sessionID: "conv_1", serverURL: "http://127.0.0.1:6767",
        wrapper: nil, harness: "codex-native")
      let sheets = SessionLivenessSheets()
      let log = log
      var actions = SessionLivenessActions(
        checkAgain: { log.events.append("check") }, fork: { log.events.append("fork") })
      actions.resume = HostMoveRoute(
        kind: .resume(preferredHostID: nil, workspace: nil),
        actions: moveActions(hosts: .success([]), home: nil))
      actions.sheets = sheets
      let screen = OffscreenWindow(
        SessionLivenessRow(notice: notice, actions: actions).makeView(in: .init()))
      defer { screen.close() }
      try screen.tapButton(0)
      #expect(try MainLoop.settle(until: { try screen.shows("Resume on a Machine\u{2026}") }))
      #expect(sheets.shown == .reconnect)
      try screen.tapButton(fromEnd: 3)
      #expect(sheets.shown == .resume)
      #expect(try await screen.eventually { try screen.shows("Start Session") })
      #expect(log.events.isEmpty)

      let ownerNotice = SessionLivenessNotice(
        liveness: .hostOffline(isOwner: true), sessionID: "conv_1",
        serverURL: "http://127.0.0.1:6767", wrapper: nil, harness: "codex-native")
      var shown: [SessionLivenessSheet?] = []
      var ownerActions = SessionLivenessActions(
        checkAgain: { log.events.append("check") }, fork: { log.events.append("fork") })
      ownerActions.switchHost = HostMoveRoute(
        kind: .switchHost(currentHostID: nil), actions: moveActions(hosts: .success([]), home: nil))
      let ownerSheet = OffscreenWindow(
        ComposerSheetHost { context in
          ReconnectSessionSheet(notice: ownerNotice, actions: ownerActions) { shown.append($0) }
            .makeView(in: context)
        })
      defer { ownerSheet.close() }
      #expect(MainLoop.settle(until: { ownerSheet.window.attachedSheet != nil }))
      SystemSideEffects.reset()
      try ownerSheet.tapButton(1)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == ownerNotice.command)
      try ownerSheet.tapButton(fromEnd: 3)
      try ownerSheet.tapButton(fromEnd: 2)
      try ownerSheet.tapButton(fromEnd: 1)
      try ownerSheet.tapButton(fromEnd: 0)
      #expect(shown == [.switchHost, nil, nil, nil] && log.events == ["check", "fork"])
    }

    @Test("Switch Host loads home, moves to online host, switches host picker, and opens Browse")
    func switchHostAndBrowse() async throws {
      let screen = sheet(.switchHost(currentHostID: "old"), moveActions())
      defer { screen.close() }
      #expect(await screen.waitUntil { log.homes == ["new"] })
      try screen.tapButton(fromEnd: 2)
      #expect(await screen.waitUntil { log.browsed == ["new"] })
      try screen.tapButton(fromEnd: 0)
      #expect(await screen.waitUntil { !log.choices.isEmpty })
      #expect(log.choices == [HostMoveChoice(hostID: "new", workspace: "/Users/me")])
      #expect(await screen.waitUntil { log.closes == 1 })

      log.homes = []
      let multi = Self.hosts + [HostMoveTarget(id: "third", name: "Third", isOnline: true)]
      let pickerScreen = OffscreenWindow(
        HostMoveSheet(
          kind: .switchHost(currentHostID: "old"), actions: moveActions(hosts: .success(multi))
        ) {}.makeView(in: .init()))
      defer { pickerScreen.close() }
      await pickerScreen.drainTasks()
      let picker = try pickerScreen.menu(at: 0)
      try pickerScreen.choose("Third", in: picker)
      await pickerScreen.drainTasks()
      #expect(log.homes == ["new", "third"])
    }

    @Test("Resume submits preferred host, workspace and worktree branch; failed moves stay open")
    func resumeAndFailure() async throws {
      let kind = HostMoveKind.resume(preferredHostID: "new", workspace: "/src/app")
      let screen = sheet(kind, moveActions())
      defer { screen.close() }
      await screen.drainTasks()
      try screen.type("feature", intoField: 1)
      screen.settle()
      try screen.type("main", intoField: 2)
      try screen.tapButton(fromEnd: 0)
      await screen.drainTasks()
      var expected = HostMoveChoice(hostID: "new", workspace: "/src/app")
      expected.branch = "feature"
      expected.baseBranch = "main"
      #expect(log.choices == [expected])

      log.closes = 0
      let failed = sheet(
        .switchHost(currentHostID: "old"), moveActions(outcome: .failed("Denied")))
      defer { failed.close() }
      await failed.drainTasks()
      try failed.tapButton(fromEnd: 0)
      await failed.drainTasks()
      #expect(log.closes == 0)

      let relative = sheet(.switchHost(currentHostID: "old"), moveActions())
      defer { relative.close() }
      await relative.drainTasks()
      let field = try #require(relative.fields.first)
      _ = relative.activeWindow.makeFirstResponder(field)
      field.currentEditor()?.selectAll(nil)
      try relative.type("relative")
      let confirm = try #require(relative.buttons.last)
      try relative.click(relative.clickPoint(confirm))
      await relative.drainTasks()
      #expect(log.closes == 1)

      let failedHosts = OffscreenWindow(
        HostMoveSheet(
          kind: .resume(preferredHostID: nil, workspace: nil),
          actions: moveActions(hosts: .failure(FolderBrowseError(message: "Server down")))
        ) {}.makeView(in: .init()))
      defer { failedHosts.close() }
      #expect(try MainLoop.settle(until: { try failedHosts.shows("Server down") }))

      let none = OffscreenWindow(
        HostMoveSheet(
          kind: .switchHost(currentHostID: "only"),
          actions: moveActions(
            hosts: .success([HostMoveTarget(id: "only", name: "O", isOnline: true)]))
        ) {}.makeView(in: .init()))
      defer { none.close() }
      #expect(try MainLoop.settle(until: { try none.shows("No other hosts are online.") }))
    }

    @Test("Sandbox switch validates repository/branch and surfaces unconfirmed outcomes")
    func sandboxSwitch() async throws {
      let actions = moveActions(
        hosts: .success([HostMoveTarget.sandbox("modal", name: "Modal Sandbox")]),
        home: nil,
        sandboxProblem: { repository, branch in
          repository.isEmpty && !branch.isEmpty
            ? HostMoveRepoProblem(
              isBranch: false, message: "Add the repository this branch belongs to.")
            : nil
        })
      let screen = sheet(.switchHost(currentHostID: "old"), actions)
      defer { screen.close() }
      await screen.drainTasks()
      try screen.type("main", intoField: 1)
      screen.settle()
      #expect(try screen.shows("Add the repository this branch belongs to."))
      try screen.type("https://github.com/org/repo", intoField: 0)
      screen.settle()
      try screen.tapButton(fromEnd: 0)
      #expect(await screen.waitUntil { !log.choices.isEmpty })
      var expected = HostMoveChoice(hostID: "__sandbox__:modal", workspace: "")
      expected.sandbox = HostMoveSandbox(
        provider: "modal", repository: "https://github.com/org/repo", branch: "main")
      #expect(log.choices == [expected])

      let unconfirmed = sheet(
        .switchHost(currentHostID: "old"),
        moveActions(
          hosts: .success([HostMoveTarget.sandbox("modal", name: "Modal Sandbox")]), home: nil,
          outcome: .unconfirmed("Sandbox quota reached")))
      defer { unconfirmed.close() }
      await unconfirmed.drainTasks()
      try unconfirmed.tapButton(fromEnd: 0)
      #expect(await unconfirmed.waitUntil { log.choices.count == 2 })
      unconfirmed.settle()
      #expect(try unconfirmed.shows("Sandbox quota reached"))
    }

    @Test("Goal sheet submits objective/budget and Rewind picker filters and selects prompts")
    func goalAndRewindSheets() async throws {
      let log = log
      let goalScreen = OffscreenWindow(
        GoalSheet(
          state: GoalSheetState(mode: .managed(goal: nil)),
          actions: GoalSheetActions(
            submit: { log.events.append("submit:\($0):\($1.map(String.init) ?? "none")") },
            setActive: { _ in }, clear: {}, dismiss: { log.events.append("dismiss") })
        ).makeView(in: .init()))
      defer { goalScreen.close() }
      let editor = try #require(
        goalScreen.drawnViews.compactMap { $0 as? NSTextView }.first {
          $0.accessibilityIdentifier() == "goal-objective"
        })
      try #require(goalScreen.activeWindow.makeFirstResponder(editor))
      try goalScreen.type("Ship it")
      try goalScreen.type("1,000", intoField: 0)
      await goalScreen.settleTasks()
      try goalScreen.tapButton(fromEnd: 0)
      #expect(log.events == ["submit:Ship it:1000"])

      log.events = []
      let prompts = [
        RewindPickerState.Prompt(id: "msg_3", text: "Add a test for the parser"),
        RewindPickerState.Prompt(id: "msg_1", text: "Fix the parser"),
      ]
      let rewind = OffscreenWindow(
        RewindPickerSheet(
          state: RewindPickerState(phase: .loaded, prompts: prompts, older: .available),
          actions: RewindPickerActions(
            choose: { log.events.append("choose:\($0)") },
            loadOlder: { log.events.append("older") },
            dismiss: { log.events.append("dismiss") })
        ).makeView(in: .init()))
      defer { rewind.close() }
      try rewind.type("fix", intoField: 0)
      try rewind.pressReturn()
      #expect(try rewind.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: []))
      #expect(log.events == ["choose:msg_1", "dismiss"])
    }
  }
#endif
