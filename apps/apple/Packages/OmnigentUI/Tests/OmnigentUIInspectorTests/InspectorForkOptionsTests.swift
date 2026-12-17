#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Inspector: the fork sheet's options", .serialized)
  @MainActor
  struct InspectorForkOptionsTests {
    @Test("Picking a sandbox hides the directory and starts on Clone")
    func sandbox() async throws {
      let log = SheetLog()
      let options = ForkOptions(hosts: [ForkHostOption(id: "h", name: "Box")], offersSandbox: true)
      let screen = forkSheet(forkState(options: options), forkActions(log))
      defer { screen.close() }
      try screen.pick("New sandbox", in: try screen.tabButton("fork-host"))
      await screen.settleTasks()
      #expect(log.calls.contains("sandbox -"))
      #expect(try !screen.shows("Directory"))
      try screen.clickBar()
      #expect(log.choices?.start == true)
      #expect(log.choices?.isSandbox == true)
      #expect(log.choices?.hostID == nil)
    }

    @Test("A sandbox with profiles offers the picker; repositories edit until branches are read")
    func sandboxChoices() async throws {
      let log = SheetLog()
      var options = ForkOptions(
        hosts: [ForkHostOption(id: "h", name: "Box")], offersSandbox: true)
      options.profiles = SandboxProfilesState(
        profiles: [SandboxProfileOption(id: "p", name: "Large", description: "", revision: "1")])
      var actions = forkActions(log)
      actions.profiles = SandboxProfilesActions(select: { log.calls.append("profile \($0.id)") })
      actions.repositories = SandboxRepositoriesActions(
        setRepos: { log.calls.append("repos \($0.count)") }, urlProblem: { _, _ in nil },
        branchProblem: { _, _ in nil }, repoName: { $0 }, isSameRepo: { $0 == $1 })
      let screen = forkSheet(forkState(options: options), actions)
      defer { screen.close() }
      try screen.pick("New sandbox", in: try screen.tabButton("fork-host"))
      await screen.settleTasks()
      #expect(try screen.shows("Sandbox profile"))
      #expect(try !screen.shows("Checking current branches\u{2026}"))
      #expect(screen.firstTextField != nil)

      options.isCheckingBranches = true
      let checking = forkSheet(forkState(options: options), actions)
      defer { checking.close() }
      try checking.pick("New sandbox", in: try checking.tabButton("fork-host"))
      await checking.settleTasks()
      #expect(try checking.shows("Checking current branches\u{2026}"))
    }

    @Test("A repository URL typed for a new sandbox is added to its repositories")
    func sandboxRepository() async throws {
      let log = SheetLog()
      let options = ForkOptions(hosts: [ForkHostOption(id: "h", name: "Box")], offersSandbox: true)
      var actions = forkActions(log)
      actions.repositories = SandboxRepositoriesActions(
        setRepos: { log.calls.append("repos \($0.map(\.url))") }, urlProblem: { _, _ in nil },
        branchProblem: { _, _ in nil }, repoName: { $0 }, isSameRepo: { $0 == $1 })
      let screen = forkSheet(forkState(options: options), actions)
      defer { screen.close() }
      try screen.pick("New sandbox", in: try screen.tabButton("fork-host"))
      await screen.settleTasks()
      let fields = screen.allViews.compactMap { $0 as? NSTextField }
      let url = try #require(
        fields.first { $0.accessibilityIdentifier() == "sandbox-repository-url" })
      try screen.click(url)
      try screen.type(" https://example.test/acme/app ")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.calls.last == #"repos ["https://example.test/acme/app"]"#)
      #expect(url.stringValue.isEmpty, "the added URL leaves the field")
      try screen.clickBar()
      #expect(log.choices?.isSandbox == true)
    }

    @Test("A title and branch typed under Advanced go into what Clone & start sends")
    func titleAndBranch() async throws {
      let log = SheetLog()
      let screen = forkSheet(forkState(), forkActions(log))
      defer { screen.close() }
      try screen.clickElement("fork-advanced")
      await screen.settleTasks()
      let fields = screen.allViews.compactMap { $0 as? NSTextField }
      let title = try #require(fields.first { $0.placeholderString == "Fork of the original" })
      let branch = try #require(fields.first { $0.placeholderString == "feature/my-branch" })
      try screen.click(title)
      try screen.type("Second try")
      try screen.click(branch)
      try screen.type("fix/crash")
      try screen.clickBar()
      #expect(log.choices?.title == "Second try")
      #expect(log.choices?.branch == "fix/crash")
      #expect(log.choices?.start == true)
      #expect(log.choices?.directory == "/repo")
    }

    @Test("Named sandboxes report their provider")
    func namedSandbox() async throws {
      let log = SheetLog()
      let options = ForkOptions(
        offersSandbox: true, sandboxes: [ForkSandboxOption(provider: "e2b", label: "E2B")])
      let screen = forkSheet(forkState(options: options), forkActions(log))
      defer { screen.close() }
      try screen.pick("E2B", in: try screen.tabButton("fork-host"))
      await screen.settleTasks()
      #expect(log.calls.last == "sandbox e2b")
    }

    @Test("A sandbox problem blocks Clone; checking branches says so")
    func sandboxProblem() async throws {
      let log = SheetLog()
      var options = ForkOptions(offersSandbox: true)
      options.sandboxProblem = "Not a git repo"
      let screen = forkSheet(forkState(options: options), forkActions(log))
      defer { screen.close() }
      try screen.pick("New sandbox", in: try screen.tabButton("fork-host"))
      await screen.settleTasks()
      #expect(try !screen.tabButton("fork-clone").isEnabled)
      try screen.clickElement("fork-cancel")
      #expect(log.choices == nil)
      #expect(log.calls.last == "cancel")
      var checking = ForkOptions(offersSandbox: true)
      checking.isCheckingBranches = true
      let waiting = forkSheet(forkState(options: checking), forkActions(log))
      defer { waiting.close() }
      try waiting.pick("New sandbox", in: try waiting.tabButton("fork-host"))
      await waiting.settleTasks()
      #expect(try waiting.shows("Checking current branches\u{2026}"))
    }

    @Test("The permission picker's title follows the harness")
    func modeTitle() {
      #expect(ForkOptionsSections.modeTitle(harness: "codex-native") == "Approval")
      #expect(ForkOptionsSections.modeTitle(harness: "Cursor") == "Mode")
      #expect(ForkOptionsSections.modeTitle(harness: "claude") == "Permissions")
      #expect(ForkOptionsSections.modeTitle(harness: nil) == "Permissions")
    }

    @Test(
      "Model, effort and permissions go into the choices, with a danger warning for full access")
    func runConfiguration() async throws {
      let log = SheetLog()
      let options = ForkOptions(
        models: [
          ModelOption(id: "opus", displayName: "Opus", supportedReasoningEfforts: ["low", "high"]),
          ModelOption(id: "hidden", hidden: true),
          ModelOption(id: "plain"),
        ],
        approvalModes: [
          "a": [
            ApprovalModeOption(id: "ask", label: "Ask", detail: "Asks first"),
            ApprovalModeOption(id: "yolo", label: "Yolo", risk: .fullAccess),
          ]
        ])
      let screen = forkSheet(forkState(options: options), forkActions(log))
      defer { screen.close() }
      #expect(try screen.shows("Asks first"))
      // Host, Agent, Model, Permissions.
      let modelMenu = try screen.openMenu(try screen.tabButton("fork-model"))
      #expect(modelMenu.item(named: "hidden") == nil)
      #expect(modelMenu.item(named: "plain") != nil)
      try screen.choose("Opus", in: modelMenu)
      await screen.settleTasks()
      // Host, Agent, Model, Effort, Permissions.
      #expect(screen.pickers.count == 5)
      try screen.pick("High", in: try screen.tabButton("fork-effort"))
      await screen.settleTasks()
      try screen.pick("Yolo", in: try screen.tabButton("fork-permissions"))
      await screen.settleTasks()
      #expect(try screen.shows(containing: "Danger: this fork runs the agent with Yolo"))
      try screen.clickElement("fork-clone")
      #expect(log.choices?.model == "opus")
      #expect(log.choices?.effort == "high")
      #expect(log.choices?.approvalMode == "yolo")
    }

    @Test("The original settings are displayed without rewriting them on submit")
    func inheritedPicks() async throws {
      let log = SheetLog()
      var options = ForkOptions(
        models: [
          ModelOption(id: "opus", displayName: "Opus", supportedReasoningEfforts: ["high"]),
          ModelOption(id: "basic", displayName: "Basic"),
        ],
        approvalModes: [
          "a": [
            ApprovalModeOption(id: "ask", label: "Ask"),
            ApprovalModeOption(id: "plan", label: "Plan"),
          ]
        ])
      options.selectedModel = "opus"
      options.selectedEffort = "high"
      options.originalApprovalMode = "plan"
      let screen = forkSheet(forkState(options: options), forkActions(log))
      defer { screen.close() }
      #expect(try screen.tabButton("fork-model").title == "Opus")
      #expect(try screen.tabButton("fork-effort").title == "High")
      #expect(try screen.tabButton("fork-permissions").title == "Plan")
      try screen.clickElement("fork-clone")
      let inherited = try #require(log.choices)
      #expect(inherited.model == nil)
      #expect(inherited.effort == nil)
      #expect(inherited.approvalMode == nil)

      await screen.settleTasks()
      try screen.pick("Ask", in: screen.tabButton("fork-permissions"))
      await screen.settleTasks()
      #expect(try screen.tabButton("fork-permissions").title == "Ask")
      try screen.pick("Basic", in: screen.tabButton("fork-model"))
      await screen.settleTasks()
      try screen.clickElement("fork-clone")
      #expect(log.choices?.model == "basic")
      #expect(log.choices?.effort == "default")
      #expect(log.choices?.approvalMode == "ask")
    }

    @Test("Changing providers rejects stale catalogs and switching agents clears permission edits")
    func destinationChanges() {
      var options = ForkOptions(
        hosts: [ForkHostOption(id: "h", name: "Box")], offersSandbox: true,
        sandboxes: [
          ForkSandboxOption(provider: "one", label: "One"),
          ForkSandboxOption(provider: "two", label: "Two"),
        ])
      options.sourceSandboxProvider = "two"
      var state = forkState(options: options)
      var picks = state.initialChoices
      #expect(picks.isSandbox)
      #expect(picks.sandboxProvider == "two")
      picks.model = "local"
      picks.effort = "high"
      picks.approvalMode = "plan"
      state.options.modelSelection = picks.selection
      state.options.modelNotice = "Could not read the model list."
      #expect(state.startProblem(picks) == nil)
      state.options.modelProblem = "Unsupported"
      #expect(state.startProblem(picks) == "Unsupported")
      picks.selectHost(nil, sandbox: true, provider: "one")
      #expect(state.startProblem(picks) == "Loading models…")
      #expect(picks.model == nil)
      #expect(picks.effort == nil)
      #expect(picks.approvalMode == "plan")
      picks.selectAgent("b")
      #expect(picks.approvalMode == nil)
      picks.selectHost("h")
      #expect(picks.directory.isEmpty)
      #expect(state.startProblem(picks) == "Choose a working directory.")
    }

    @Test("Advanced has title and, when it starts on a host, branch")
    func advanced() async throws {
      let log = SheetLog()
      let screen = forkSheet(forkState(), forkActions(log))
      defer { screen.close() }
      #expect(try !screen.shows("Name (optional)"))
      try screen.clickElement("fork-advanced")
      await screen.settleTasks()
      let branchHint = "Enter a new branch name for a separate worktree."
      #expect(try screen.shows(containing: branchHint))
    }
  }
#endif
