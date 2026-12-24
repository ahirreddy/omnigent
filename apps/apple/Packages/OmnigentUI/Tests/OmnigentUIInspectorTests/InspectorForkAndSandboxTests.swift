#if os(macOS)
  import enum OmnigentCoreFFI.ApprovalRisk
  import struct OmnigentCoreFFI.CreationAgent
  import struct OmnigentCoreFFI.ForkHost
  import struct OmnigentCoreFFI.SandboxProfile
  import struct OmnigentCoreFFI.SandboxProviderOption
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing
  import Vision

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  private final class SheetLog {
    var calls: [String] = []
    var choices: ForkChoices?
  }

  private let forkAgents = [
    CreationAgent(id: "a", name: "Agent A", harness: "claude"),
    CreationAgent(id: "b", name: "Agent B", harness: "codex"),
  ]

  private func forkState(
    _ kind: ForkViewState.Kind = .session, options: ForkOptions = ForkOptions(),
    recent: [String] = [], isForking: Bool = false, error: String? = nil,
    unavailable: String? = nil
  ) -> ForkViewState {
    var state = ForkViewState(
      id: "f", kind: kind, agents: forkAgents, agentID: "a", directory: "/repo",
      recentDirectories: recent, isForking: isForking, errorMessage: error,
      startUnavailableReason: unavailable)
    state.options = options
    if options.hosts.isEmpty && !options.offersSandbox && unavailable == nil {
      state.options.hosts = [ForkHostOption(id: "h", name: "Box")]
    }
    state.options.sourceHostID = options.sourceHostID ?? state.options.hosts.first?.id
    return state
  }

  @MainActor
  private func forkActions(_ log: SheetLog) -> ForkActions {
    var actions = ForkActions(
      forkWith: {
        log.choices = $0
        log.calls.append("fork start=\($0.start)")
      },
      selectionChanged: { log.calls.append("selection \($0.agentID) \($0.hostID ?? "-")") },
      cancel: { log.calls.append("cancel") })
    actions.sandboxSelected = { log.calls.append("sandbox \($0 ?? "-")") }
    return actions
  }

  @MainActor
  private func forkSheet(_ state: ForkViewState, _ actions: ForkActions) -> OffscreenWindow<NSView> {
    let root = ComposerSheetHost(size: ForkSheet.preferredSize) { context in
      ForkSheet(state: state, actions: actions).makeView(in: context)
    }
    return OffscreenWindow(root, width: 700, height: 800)
  }

  private extension OffscreenWindow {
    func clickBar(fromLast offset: Int = 0) throws {
      try clickControl(at: controlFrames.count - 1 - offset)
    }
  }

  @Suite("Inspector fork sheet", .serialized)
  @MainActor
  struct InspectorForkSheetTests {
    @Test("Clone/start, chat-only Clone, Escape cancel, agent/host switches, and late host loading")
    func coreForkAndHosts() async throws {
      let log = SheetLog()
      let coding = forkSheet(forkState(), forkActions(log))
      defer { coding.close() }
      #expect(log.calls == ["selection a h"])
      try coding.pick("Agent B", in: coding.tabButton("fork-agent"))
      await coding.settleTasks()
      try coding.clickElement("fork-clone")
      #expect(log.choices?.start == true && log.choices?.agentID == "b" && log.choices?.directory == "/repo")

      let chatLog = SheetLog()
      var chatState = forkState()
      chatState.needsDestination = false
      let chat = forkSheet(chatState, forkActions(chatLog))
      defer { chat.close() }
      #expect(try chat.tabButton("fork-clone").title == "Clone")
      try chat.clickElement("fork-clone")
      #expect(chatLog.choices?.start == false)

      let escLog = SheetLog()
      let esc = forkSheet(forkState(), forkActions(escLog))
      defer { esc.close() }
      try esc.press(keyCode: 53, characters: "\u{1B}")
      #expect(escLog.calls.last == "cancel" && escLog.choices == nil)

      var hostOptions = ForkOptions(hosts: [
        ForkHostOption(id: "down", name: "Down box", unavailableReason: "It's asleep."),
        ForkHostOption(id: "up", name: "Up box"),
      ])
      hostOptions.sourceHostID = "down"
      let hostLog = SheetLog()
      let hostScreen = forkSheet(forkState(options: hostOptions), forkActions(hostLog))
      defer { hostScreen.close() }
      #expect(hostLog.calls == ["selection a up"])
      let menu = try hostScreen.openMenu(try #require(hostScreen.pickers.first))
      #expect(menu.item(named: "Down box (unavailable)")?.isEnabled == false)

      let lateLog = SheetLog()
      var lateState = forkState()
      lateState.options = ForkOptions()
      lateState.isLoadingCatalog = true
      let lateActions = forkActions(lateLog)
      let lateScreen = forkSheet(lateState, lateActions)
      defer { lateScreen.close() }
      let sheet = try #require(lateScreen.window.attachedSheet?.contentView)
      lateState.isLoadingCatalog = false
      lateState.options = ForkOptions(hosts: [ForkHostOption(id: "h", name: "Box")])
      let content = try #require(
        lateScreen.allViews.first { $0.accessibilityIdentifier() == "fork-sheet" })
      ForkSheet(state: lateState, actions: lateActions).update(
        content, in: NativeViewContext(view: sheet))
      await lateScreen.settleTasks()
      #expect(lateLog.calls.last == "selection a h")
    }

    @Test("Sandbox destination hides directory, picks profile, adds repository URL, and blocks on problems")
    func sandboxDestination() async throws {
      let log = SheetLog()
      var options = ForkOptions(
        hosts: [ForkHostOption(id: "h", name: "Box")], offersSandbox: true)
      options.profiles = SandboxProfilesState(
        profiles: [
          SandboxProfileOption(id: "small", name: "Small", description: "", revision: "1"),
          SandboxProfileOption(id: "large", name: "Large", description: "", revision: "1"),
        ])
      var actions = forkActions(log)
      actions.profiles = SandboxProfilesActions(select: { log.calls.append("profile \($0.id)") })
      actions.repositories = SandboxRepositoriesActions(
        setRepos: { log.calls.append("repos \($0.map(\.url))") }, urlProblem: { _, _ in nil },
        branchProblem: { _, _ in nil }, repoName: { $0 }, isSameRepo: { $0 == $1 })
      let screen = OffscreenWindow(
        ForkSheet(state: forkState(options: options), actions: actions).makeView(in: .init()),
        width: 700, height: 800)
      defer { screen.close() }
      try screen.pick("New sandbox", in: try screen.tabButton("fork-host"))
      await screen.settleTasks()
      #expect(try log.calls.contains("sandbox -") && !screen.shows("Directory"))

      try screen.clickElement("sandbox-profile")
      try #require(screen.window.attachedSheet != nil)
      let large = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Large" })
      try screen.click(large)
      #expect(log.calls.last == "profile large" && screen.window.attachedSheet == nil)

      let url = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityIdentifier() == "sandbox-repository-url"
        })
      try screen.click(url)
      try screen.type(" https://example.test/acme/app ")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.calls.last == #"repos ["https://example.test/acme/app"]"#)

      var problemOptions = ForkOptions(offersSandbox: true)
      problemOptions.sandboxProblem = "Not a git repo"
      let blocked = forkSheet(forkState(options: problemOptions), forkActions(SheetLog()))
      defer { blocked.close() }
      try blocked.pick("New sandbox", in: try blocked.tabButton("fork-host"))
      await blocked.settleTasks()
      #expect(try !blocked.tabButton("fork-clone").isEnabled)
    }

    @Test("Run configuration handles inherited values, full-access warning, and provider/agent resets")
    func runConfigurationAndOverrides() async throws {
      let log = SheetLog()
      var options = ForkOptions(
        models: [
          ModelOption(id: "opus", displayName: "Opus", supportedReasoningEfforts: ["low", "high"]),
          ModelOption(id: "hidden", hidden: true),
          ModelOption(id: "basic", displayName: "Basic"),
        ],
        approvalModes: [
          "a": [
            ApprovalModeOption(id: "ask", label: "Ask", detail: "Asks first"),
            ApprovalModeOption(id: "yolo", label: "Yolo", risk: .fullAccess),
          ]
        ])
      options.selectedModel = "opus"
      options.selectedEffort = "high"
      options.originalApprovalMode = "ask"
      let screen = forkSheet(forkState(options: options), forkActions(log))
      defer { screen.close() }
      try screen.clickElement("fork-clone")
      let inherited = try #require(log.choices)
      #expect(inherited.model == nil && inherited.effort == nil && inherited.approvalMode == nil)

      await screen.settleTasks()
      try screen.pick("Yolo", in: try screen.tabButton("fork-permissions"))
      await screen.settleTasks()
      #expect(try screen.shows(containing: "Danger: this fork runs the agent with Yolo"))
      try screen.pick("Basic", in: try screen.tabButton("fork-model"))
      await screen.settleTasks()
      try screen.clickElement("fork-clone")
      #expect(
        log.choices?.model == "basic" && log.choices?.effort == "default"
          && log.choices?.approvalMode == "yolo")

      var destOptions = ForkOptions(
        hosts: [ForkHostOption(id: "h", name: "Box")], offersSandbox: true,
        sandboxes: [
          ForkSandboxOption(provider: "one", label: "One"),
          ForkSandboxOption(provider: "two", label: "Two"),
        ])
      destOptions.sourceSandboxProvider = "two"
      var state = forkState(options: destOptions)
      var picks = state.initialChoices
      picks.model = "local"
      picks.effort = "high"
      picks.approvalMode = "plan"
      state.options.modelSelection = picks.selection
      picks.selectHost(nil, sandbox: true, provider: "one")
      #expect(state.startProblem(picks) == "Loading models…")
      #expect(picks.model == nil && picks.effort == nil && picks.approvalMode == "plan")
      picks.selectAgent("b")
      #expect(picks.approvalMode == nil)
      picks.selectHost("h")
      #expect(state.startProblem(picks) == "Choose a working directory.")
    }

    @Test("Directory recovery, Advanced title/branch/recent/browse, and rejected-directory retry")
    func directoriesAndAdvanced() async throws {
      let recLog = SheetLog()
      var recovery = forkState(.anotherDirectory)
      recovery.options.hosts = [ForkHostOption(id: "host_a", name: "Online")]
      recovery.directory = ""
      let recScreen = forkSheet(recovery, forkActions(recLog))
      defer { recScreen.close() }
      try recScreen.clickBar()
      #expect(recLog.choices == nil)
      try recScreen.click(try #require(recScreen.firstTextField))
      try recScreen.type("/new")
      await recScreen.settleTasks()
      try recScreen.clickBar()
      #expect(recLog.choices?.directory == "/new")

      let advLog = SheetLog()
      let advScreen = forkSheet(forkState(recent: ["/one", "/two"]), forkActions(advLog))
      defer { advScreen.close() }
      try advScreen.clickElement("fork-advanced")
      await advScreen.settleTasks()
      let fields = advScreen.allViews.compactMap { $0 as? NSTextField }
      try advScreen.click(try #require(fields.first { $0.placeholderString == "Fork of the original" }))
      try advScreen.type("Second try")
      try advScreen.click(try #require(fields.first { $0.placeholderString == "feature/my-branch" }))
      try advScreen.type("fix/crash")
      try advScreen.pick("/two", in: advScreen.tabButton("fork-recent-directories"))
      await advScreen.settleTasks()
      try advScreen.clickBar()
      #expect(
        advLog.choices?.title == "Second try" && advLog.choices?.branch == "fix/crash"
          && advLog.choices?.directory == "/two")

      let browseLog = SheetLog()
      var browseActions = forkActions(browseLog)
      browseActions.browse = { host, path in
        browseLog.calls.append("browse \(host ?? "-") \(path ?? "-")")
        return .success(
          FolderListing(path: path, parent: "/", folders: [.init(path: "/repo/sub", name: "sub")]))
      }
      let browseScreen = OffscreenWindow(
        ForkSheet(state: forkState(), actions: browseActions).makeView(in: .init()),
        width: 700, height: 800)
      defer { browseScreen.close() }
      try browseScreen.clickElement("fork-advanced")
      await browseScreen.settleTasks()
      try browseScreen.clickElement("fork-browse-folders")
      try await Task.sleep(for: .milliseconds(30))
      browseScreen.settle(0.05)
      let list = try #require(browseScreen.list)
      let row = try (0..<list.numberOfRows).first { row in
        guard let view = list.rowView(atRow: row, makeIfNecessary: false) else { return false }
        return try browseScreen.shownText(under: view).contains("sub")
      }
      let frame = list.convert(
        list.rect(ofRow: try #require(row)), to: browseScreen.activeWindow.contentView)
      try browseScreen.click(CGPoint(x: frame.minX + 40, y: frame.midY))
      await browseScreen.settleTasks()
      try browseScreen.clickControl(at: browseScreen.controlFrames.count - 1)
      await browseScreen.settleTasks()
      let dirField = try #require(
        browseScreen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityIdentifier() == "fork-directory"
        })
      #expect(dirField.stringValue == "/repo/sub")

      var retryState = forkState(error: "The host did not answer.")
      retryState.rejectedDirectory = retryState.directory
      let retryLog = SheetLog()
      let retryScreen = forkSheet(retryState, forkActions(retryLog))
      defer { retryScreen.close() }
      await retryScreen.settleTasks()
      #expect(try retryScreen.shows("The host did not answer.") && retryScreen.shows("Name (optional)"))
      try retryScreen.clickElement("fork-clone")
      #expect(retryLog.choices?.directory == "/repo")

      let busyLog = SheetLog()
      let busyScreen = forkSheet(forkState(isForking: true), forkActions(busyLog))
      defer { busyScreen.close() }
      try busyScreen.clickElement("fork-cancel")
      #expect(busyLog.choices == nil && busyLog.calls.last == "cancel")
    }
  }

  @Suite("Inspector share sheet", .serialized)
  @MainActor
  struct InspectorShareSheetTests {
    private func actions(_ log: SheetLog) -> ShareActions {
      ShareActions(
        setGeneralAccess: { log.calls.append("access \($0)") },
        setWorkspaceFiles: { log.calls.append("files \($0)") },
        addGrant: { log.calls.append("add \($0) \($1.rawValue)") },
        setRole: { log.calls.append("role \($0.id) \($1.rawValue)") },
        removeGrant: { log.calls.append("remove \($0.id)") })
    }

    private func scannedQR(in view: NSView) throws -> String? {
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let image = try #require(bitmap.cgImage)
      let scan = VNDetectBarcodesRequest()
      scan.symbologies = [.qr]
      try VNImageRequestHandler(cgImage: image).perform([scan])
      return scan.results?.first?.payloadStringValue
    }

    @Test("Share sheet manages general access, workspace files, grants, copy link, and Return-to-Done")
    func accessGrantsAndLink() async throws {
      SystemSideEffects.reset()
      let log = SheetLog()
      let ada = ShareGrant(id: "ada", principal: "ada@example.com", role: .read)
      let link = try #require(URL(string: "https://example.test/s"))
      let root = ComposerSheetHost(size: CGSize(width: 520, height: 520)) { context in
        ShareSheet(state: ShareViewState(grants: [ada], link: link), actions: actions(log)) {
          log.calls.append("done")
        }.makeView(in: context)
      }
      let screen = OffscreenWindow(root, width: 700, height: 700)
      defer { screen.close() }

      try screen.pick("Anyone in the workspace can view", in: try #require(screen.pickers.first))
      try screen.tabButton("share-workspace-files").performClick(nil)
      try screen.pick("Edit", in: screen.tabButton("share-role-ada"))
      try screen.clickElement("share-remove-ada")

      let input = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
      try screen.click(input)
      try screen.type("  bob@example.com ")
      await screen.settleTasks()
      try screen.pick("Edit", in: screen.tabButton("share-add-role"))
      try screen.clickElement("share-add")
      await screen.settleTasks()
      #expect(input.stringValue.isEmpty)

      try screen.clickElement("share-copy-link")
      await screen.settleTasks()
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "https://example.test/s")

      _ = screen.activeWindow.makeFirstResponder(nil)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(
        log.calls == [
          "access Anyone in the workspace can view", "files true", "role ada edit", "remove ada",
          "add bob@example.com edit", "done",
        ])
    }

    @Test("Session QR shows without changing permissions; file QR gates on workspace confirmation", arguments: [false, true])
    func mobileQRCodes(confirmed: Bool) async throws {
      let log = SheetLog()
      let session = try #require(URL(string: "omnigent://example.com/c/conv_a"))
      let file = try #require(
        URL(string: "omnigent://example.com/c/conv_a?file=work%2Bnotes.md&fullscreen=1"))
      var state = ShareViewState()
      state.mobileLink = session
      var shareActions = actions(log)
      shareActions.mobileFile = { ("work+notes.md", file) }
      shareActions.prepareMobileFile = {
        log.calls.append("prepare")
        return confirmed
      }
      let screen = OffscreenWindow(
        ShareSheet(state: state, actions: shareActions) {}.makeView(), width: 700, height: 700)
      defer { screen.close() }
      try screen.clickElement("share-mobile-file")
      await screen.settleTasks()
      #expect(log.calls == ["prepare"])
      if confirmed {
        let sheet = try #require(screen.window.attachedSheet?.contentView)
        #expect(try scannedQR(in: sheet) == file.absoluteString)
      } else {
        #expect(screen.window.attachedSheet == nil)
        #expect(try screen.shows("Workspace file access could not be confirmed"))
      }
    }
  }

  @Suite("Inspector sandbox launch, liveness, panel and toolbar", .serialized)
  @MainActor
  struct InspectorSandboxAndToolbarTests {
    @Test("Sandbox launch liveness prioritizes active launch over host offline and names failed launches")
    func launchLiveness() throws {
      let cloning = SandboxLaunchNote(stage: .cloning, provider: nil, details: nil, error: nil)
      let waiting = SandboxLaunchNote(
        stage: .actionRequired, provider: nil, details: "Sign in on your laptop.", error: nil)
      let failed = SandboxLaunchNote(
        stage: .failed, provider: nil, details: nil, error: "No capacity")

      func derive(_ launch: SandboxLaunchNote?, hostID: String? = nil) -> SessionLiveness {
        var signals = SessionLiveness.Signals(
          runnerOnline: false, hostOnline: hostID == nil ? nil : false, hostID: hostID)
        signals.launch = launch
        return SessionLiveness.derive(signals)
      }
      #expect(derive(nil) == .stranded)
      #expect(derive(cloning) == .launching(cloning) && !SessionLiveness.launching(cloning).isUnreachable)
      #expect(derive(failed) == .stranded && derive(failed, hostID: "sbx") == .hostOffline(isOwner: true))

      func notice(_ liveness: SessionLiveness, failedLaunch: SandboxLaunchNote? = nil)
        -> SessionLivenessNotice
      {
        var value = SessionLivenessNotice(
          liveness: liveness, sessionID: "conv_1", serverURL: "http://127.0.0.1:6767",
          wrapper: nil, harness: "codex-native")
        value.failedLaunch = failedLaunch
        return value
      }

      let launchingScreen = OffscreenWindow(
        SessionLivenessRow(notice: notice(.launching(cloning)), actions: SessionLivenessActions())
          .makeView(in: .init()))
      defer { launchingScreen.close() }
      #expect(try launchingScreen.shows("Cloning repository\u{2026}") && launchingScreen.buttons.isEmpty)

      let waitingScreen = OffscreenWindow(
        SessionLivenessRow(notice: notice(.launching(waiting)), actions: SessionLivenessActions())
          .makeView(in: .init()))
      defer { waitingScreen.close() }
      #expect(try waitingScreen.shows("Provisioning sandbox: Sign in on your laptop."))

      let sheets = SessionLivenessSheets()
      var actions = SessionLivenessActions()
      actions.sheets = sheets
      let failedScreen = OffscreenWindow(
        SessionLivenessRow(notice: notice(.stranded, failedLaunch: failed), actions: actions)
          .makeView(in: .init()))
      defer { failedScreen.close() }
      #expect(
        try failedScreen.shows("Sandbox launch failed: No capacity \u{2014} reconnect\u{2026}"))
      try failedScreen.tapButton(0)
      failedScreen.settle(0.5)
      #expect(sheets.shown == .reconnect)
    }

    @Test("Sandbox panel model pins on click, opens/closes on hover, and confirms destructive operations")
    func panelModelAndOperations() async throws {
      let model = SandboxPanelModel(openDelay: .milliseconds(1), closeDelay: .milliseconds(1))
      model.toggle()
      #expect(model.isPresented && model.isPinned)
      model.pointerChanged(overControl: false)
      #expect(model.pending == nil)
      model.toggle()
      #expect(!model.isPresented)

      model.pointerChanged(overControl: true)
      await model.pending?.value
      #expect(model.isPresented && !model.isPinned)
      model.pointerChanged(overControl: false)
      model.pointerChanged(overPanel: true)
      #expect(model.pending == nil && model.isPresented)
      model.pointerChanged(overPanel: false)
      await model.pending?.value
      #expect(!model.isPresented)

      let log = HostLog()
      let panelModel = SandboxPanelModel()
      var runningState = SandboxFixture.running
      runningState.isTurnRunning = true
      let confirmScreen = transcriptScreen(
        { context in
          SandboxStatusPanel(
            state: runningState, actions: SandboxFixture.actions(log), model: panelModel
          ).makeView(in: context)
        }, width: 360, height: 520)
      defer { confirmScreen.close() }
      try confirmScreen.click(try confirmScreen.center(of: "sandbox-operation-stop"))
      #expect(try await confirmScreen.eventually { panelModel.confirmingID == "stop" })
      #expect(log.entries.isEmpty)
      try confirmScreen.click(try confirmScreen.center(of: "sandbox-operation-stop-cancel"))
      #expect(try await confirmScreen.eventually { panelModel.confirmingID == nil })
      try confirmScreen.click(try confirmScreen.center(of: "sandbox-operation-stop"))
      #expect(try await confirmScreen.eventually { panelModel.confirmingID == "stop" })
      try confirmScreen.click(try confirmScreen.center(of: "sandbox-operation-stop-confirm"))
      #expect(try await confirmScreen.eventually { log.entries == ["stop"] })

      let refuseLog = HostLog()
      let refuseModel = SandboxPanelModel()
      let refuseScreen = transcriptScreen(
        { context in
          SandboxStatusPanel(
            state: SandboxFixture.state(.resting, "Asleep"),
            actions: SandboxFixture.actions(refuseLog, refusal: "No runner is available."),
            model: refuseModel
          ).makeView(in: context)
        }, width: 360, height: 520)
      defer { refuseScreen.close() }
      try refuseScreen.click(try refuseScreen.center(of: "sandbox-operation-wake"))
      #expect(
        try await refuseScreen.eventually {
          try refuseScreen.shows("Wake failed: No runner is available.")
        })
    }

    @Test("Conversation toolbar mounts browser chip and sandbox status popover only when configured")
    func toolbarBrowserAndSandbox() async throws {
      func toolbarWindow(state: ConversationViewState, extras: ConversationExtras) async throws
        -> OffscreenWindow<NSView>
      {
        SystemSideEffects.reset()
        let conversation = ConversationScreen(
          state: state, composer: ComposerViewState(), draft: ComposerDraft(.local("")),
          showsInspector: .local(false), mode: .local(.chat), actions: ConversationActions(),
          composerActions: ComposerActions(send: {}), extras: extras
        ) { _ in NSTextField(labelWithString: "the terminal surface") }
        let shell = AppShell(
          sidebar: SidebarSamples.empty, selection: .local(.session(state.header.id)),
          searchText: .local(""), actions: SidebarActions(sessions: SessionListActions())
        ) { _, context in conversation.makeView(in: context) }
        let screen = OffscreenWindow(
          shell.makeView(), width: 1_100, height: 700,
          styleMask: [.titled, .resizable, .fullSizeContentView])
        let visible = await screen.waitUntil {
          screen.window.toolbar?.items.contains(where: \.isVisible) == true
        }
        if !visible { screen.close() }
        try #require(visible)
        screen.settle()
        return screen
      }

      func accessibilityInfo(under root: NSObject) -> [String: String] {
        var map: [String: String] = [:]
        var pending: [Any] = [root]
        var seen = Set<ObjectIdentifier>()
        while let next = pending.popLast() {
          guard let element = next as? NSObject, seen.insert(ObjectIdentifier(element)).inserted
          else { continue }
          if element.responds(to: NSSelectorFromString("accessibilityIdentifier")),
            let id = element.value(forKey: "accessibilityIdentifier") as? String
          {
            let label =
              element.responds(to: NSSelectorFromString("accessibilityLabel"))
              ? (element.value(forKey: "accessibilityLabel") as? String ?? "") : ""
            map[id] = label
          }
          if element.responds(to: NSSelectorFromString("accessibilityChildren")) {
            pending.append(contentsOf: element.value(forKey: "accessibilityChildren") as? [Any] ?? [])
          }
        }
        return map
      }

      func buttons(under root: NSView) -> [NSButton] {
        var result: [NSButton] = []
        var stack: [NSView] = [root]
        while let next = stack.popLast() {
          if let button = next as? NSButton { result.append(button) }
          stack.append(contentsOf: next.subviews)
        }
        return result
      }

      let log = HostLog()
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: [TranscriptFixture.answer("a")])
      state.summary = SessionSummary(id: "session-1", title: "A session")
      state.browserTarget = BrowserTargetState(choice: .remote)
      var sandbox = SandboxFixture.state(.resting, "Asleep")
      sandbox.hint = "The next message wakes it."
      state.sandbox = sandbox
      var extras = ConversationExtras(sandbox: SandboxFixture.actions(log))
      extras.chooseBrowserTarget = { _ in }
      let screen = try await toolbarWindow(state: state, extras: extras)
      defer { screen.close() }

      let found = try screen.withAccessibilityTree { () -> (browser: String?, sandboxView: NSView?) in
        var browser: String?
        var sandboxView: NSView?
        for item in screen.window.toolbar?.items ?? [] where item.isVisible {
          if let view = item.view {
            let info = accessibilityInfo(under: view)
            if let label = info["header-browser-target"] { browser = label }
            if info["header-sandbox"] != nil { sandboxView = view }
          } else if item.toolTip?.hasPrefix("Browser:") == true {
            browser = item.toolTip
          }
        }
        return (browser, sandboxView)
      }
      #expect(found.browser?.contains("Agent\u{2019}s machine") == true)
      let sandboxView = try #require(found.sandboxView)
      try screen.click(sandboxView)
      #expect(await screen.waitUntil { screen.popoverWindow != nil })
      let popoverContent = try #require(screen.popoverWindow?.contentView)
      let panelText = try screen.shownText(under: popoverContent)
      #expect(panelText.contains { $0.contains("Modal Sandbox") })
      let wake = try #require(buttons(under: popoverContent).first { $0.title == "Wake" })
      wake.performClick(nil)
      #expect(log.entries.contains("wake"))

      var localState = state
      localState.browserTarget = BrowserTargetState(choice: .local)
      let localScreen = try await toolbarWindow(state: localState, extras: extras)
      defer { localScreen.close() }
      let localLabel = try localScreen.withAccessibilityTree { () -> String? in
        for item in localScreen.window.toolbar?.items ?? [] where item.isVisible {
          if let view = item.view, let label = accessibilityInfo(under: view)["header-browser-target"] {
            return label
          } else if item.toolTip?.hasPrefix("Browser:") == true {
            return item.toolTip
          }
        }
        return nil
      }
      #expect(localLabel?.contains("This Mac") == true)
      let sharedBrowser = BrowserTargetState(
        choice: .remote, localUnavailableReason: BrowserTargetState.ownerOnly)
      #expect(!sharedBrowser.allows(.local) && sharedBrowser.allows(.remote) && sharedBrowser.allows(.auto))

      var plainState = ConversationViewState(
        header: TranscriptFixture.header, rows: [TranscriptFixture.answer("a")])
      plainState.summary = SessionSummary(id: "session-1", title: "A session")
      let absentScreen = try await toolbarWindow(state: plainState, extras: ConversationExtras())
      defer { absentScreen.close() }
      let absentFound = try absentScreen.withAccessibilityTree { () -> (Bool, Bool) in
        var hasBrowser = false
        var hasSandbox = false
        for item in absentScreen.window.toolbar?.items ?? [] where item.isVisible {
          if let view = item.view {
            let info = accessibilityInfo(under: view)
            if info["header-browser-target"] != nil { hasBrowser = true }
            if info["header-sandbox"] != nil { hasSandbox = true }
          } else if item.toolTip?.hasPrefix("Browser:") == true {
            hasBrowser = true
          }
        }
        return (hasBrowser, hasSandbox)
      }
      #expect(!absentFound.0 && !absentFound.1)
    }
  }
#endif
