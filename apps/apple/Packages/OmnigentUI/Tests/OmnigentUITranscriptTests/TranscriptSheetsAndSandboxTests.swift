import Foundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Vision

  private typealias ForkSt = ForkViewState
  private typealias ForkOpt = ForkOptions
  private typealias SbxNote = SandboxLaunchNote

  @MainActor @Suite("Fork, share, sandbox & plan", .serialized)
  struct TranscriptSheetsAndSandboxTests {
    private let log = ActionLog()
    private let picked = Val<ForkChoices?>(nil)
    private let agents = [
      CreationAgent(id: "a", name: "Agent A", harness: "claude"),
      .init(id: "b", name: "Agent B", harness: "codex"),
    ]
    private func forkState(
      _ kind: ForkSt.Kind = .session, opts: ForkOpt = ForkOpt(), recent: [String] = [],
      _ edit: (inout ForkSt) -> Void = { _ in }
    ) -> ForkSt {
      var val = ForkSt(
        id: "f", kind: kind, agents: agents, agentID: "a", directory: "/repo",
        recentDirectories: recent, isForking: false, errorMessage: nil, startUnavailableReason: nil)
      val.options = opts
      if opts.hosts.isEmpty && !opts.offersSandbox {
        val.options.hosts = [.init(id: "h", name: "Box")]
      }
      val.options.sourceHostID = opts.sourceHostID ?? val.options.hosts.first?.id
      edit(&val)
      return val
    }
    private func forkActs(_ edit: (inout ForkActions) -> Void = { _ in }) -> ForkActions {
      let (log, picked) = (log, picked)
      var acts = ForkActions(
        forkWith: {
          picked.value = $0
          log.add("fork start=\($0.start)")
        }, selectionChanged: { log.add("selection \($0.agentID) \($0.hostID ?? "-")") },
        cancel: log.tap("cancel"))
      acts.sandboxSelected = { log.add("sandbox \($0 ?? "-")") }
      edit(&acts)
      return acts
    }
    private func forkView(_ state: ForkSt, _ acts: ForkActions? = nil) -> NSView {
      ForkSheet(state: state, actions: acts ?? forkActs()).makeView()
    }
    @Test func forkDestinationsAndSandbox() async throws {
      try await withWindow(
        ComposerSheetHost(size: ForkSheet.preferredSize) {
          ForkSheet(state: forkState(), actions: forkActs()).makeView(in: $0)
        }, width: 700, height: 800
      ) {
        try await $0.drive(
          log.got(["selection a h"]), .popID("Agent B", "fork-agent"), .wait, .hit("fork-clone"),
          .exp(
            picked.value?.start == true && picked.value?.agentID == "b"
              && picked.value?.directory == "/repo"), .esc, .exp(log.take().last == "cancel"))
      }
      var late = forkState { ($0.options, $0.isLoadingCatalog) = (ForkOpt(), true) }
      var hostOpts = ForkOpt(hosts: [
        .init(id: "down", name: "Down box", unavailableReason: "It's asleep."),
        .init(id: "up", name: "Up box"),
      ])
      var sbxOpts = ForkOpt(hosts: [.init(id: "h", name: "Box")], offersSandbox: true)
      var probOpts = ForkOpt(offersSandbox: true)
      (hostOpts.sourceHostID, probOpts.sandboxProblem) = ("down", "Not a git repo")
      sbxOpts.profiles = .init(profiles: [
        .init(id: "small", name: "Small", description: "", revision: "1"),
        .init(id: "large", name: "Large", description: "", revision: "1"),
      ])
      let lateActs = forkActs()
      let sbxActs = forkActs {
        $0.profiles = .init(select: { log.add("profile \($0.id)") })
        $0.repositories = .init(
          setRepos: { log.add("repos \($0.map(\.url))") }, urlProblem: { _, _ in nil },
          branchProblem: { _, _ in nil }, repoName: { $0 }, isSameRepo: { $0 == $1 })
      }
      let lateView = forkView(late, lateActs)
      try await withSlot(
        forkView(forkState { $0.needsDestination = false }), width: 700, height: 800
      ) { win in
        try await win.drive(
          .exp(try win.tabButton("fork-clone").title == "Clone"), .hit("fork-clone"),
          .exp(picked.value?.start == false), .run { _ = log.take() },
          .show(forkView(forkState(opts: hostOpts))), log.got(["selection a up"]),
          .exp(
            try win.openMenu(win.firstPopUp()).item(named: "Down box (unavailable)")?.isEnabled
              == false), .show(lateView),
          .run {
            late.isLoadingCatalog = false
            late.options = ForkOpt(hosts: [.init(id: "h", name: "Box")])
            ForkSheet(state: late, actions: lateActs).update(lateView, in: Ctx())
          }, .wait, .exp(log.take().last == "selection a h"),
          .show(forkView(forkState(opts: sbxOpts), sbxActs)), .popID("New sandbox", "fork-host"),
          .wait, .exp(log.take().contains("sandbox -")), .not("Directory"), .hit("sandbox-profile"),
          .exp(win.sheet != nil),
          .act { try $0.click(try req($0.views(NSButton.self).first { $0.axLbl == "Large" })) },
          .exp(log.take().last == "profile large" && win.sheet == nil),
          .act { try $0.click($0.view(NSTextField.self, id: "sandbox-repository-url")) },
          .type(" https://example.test/acme/app "), .ret,
          .exp(log.take().last == #"repos ["https://example.test/acme/app"]"#),
          .show(forkView(forkState(opts: probOpts))), .popID("New sandbox", "fork-host"), .wait,
          .exp(try !win.tabButton("fork-clone").isEnabled))
      }
    }
    @Test func forkConfigOverridesAdvancedBrowseAndCancel() async throws {
      var cfgOpts = ForkOpt(
        models: [
          .init(id: "opus", displayName: "Opus", supportedReasoningEfforts: ["low", "high"]),
          .init(id: "hidden", hidden: true), .init(id: "basic", displayName: "Basic"),
        ],
        approvalModes: [
          "a": [
            .init(id: "ask", label: "Ask", detail: "Asks first"),
            .init(id: "yolo", label: "Yolo", risk: .fullAccess),
          ]
        ])
      (cfgOpts.selectedModel, cfgOpts.selectedEffort, cfgOpts.originalApprovalMode) = (
        "opus", "high", "ask"
      )
      let advActs = forkActs {
        $0.browse = { host, path in
          also(
            { log.add("browse \(host ?? "-") \(path ?? "-")") },
            .success(
              FolderListing(
                path: path, parent: "/", folders: [.init(path: "/repo/sub", name: "sub")])))
        }
      }
      let recView = forkView(
        forkState(.anotherDirectory) {
          ($0.options.hosts, $0.directory) = ([.init(id: "host_a", name: "Online")], "")
        })
      let retryView = forkView(
        forkState {
          ($0.errorMessage, $0.rejectedDirectory) = ("The host did not answer.", $0.directory)
        })
      try await withSlot(forkView(forkState(opts: cfgOpts)), width: 700, height: 800) { win in
        try await win.drive(
          .hit("fork-clone"), .wait,
          .exp(
            picked.value != nil && picked.value?.model == nil && picked.value?.effort == nil
              && picked.value?.approvalMode == nil), .popID("Yolo", "fork-permissions"), .wait,
          .has("Danger: this fork runs the agent with Yolo"), .popID("Basic", "fork-model"), .wait,
          .hit("fork-clone"),
          .exp(
            picked.value?.model == "basic" && picked.value?.effort == "default"
              && picked.value?.approvalMode == "yolo"), .run { picked.value = nil }, .show(recView),
          .lastCtl, .exp(picked.value == nil), .fldIn("/new"), .wait, .lastCtl,
          .exp(picked.value?.directory == "/new"), .run { picked.value = nil },
          .show(forkView(forkState(recent: ["/one", "/two"]), advActs)), .hit("fork-advanced"),
          .wait, .fill("Fork of the original", "Second attempt"),
          .fill("feature/my-branch", "fix/crash"), .popID("/two", "fork-recent-directories"), .wait,
          .lastCtl,
          .exp(
            picked.value?.title == "Second attempt" && picked.value?.branch == "fix/crash"
              && picked.value?.directory == "/two"), .hit("fork-browse-folders"),
          .act { _ in try await Task.sleep(for: .milliseconds(30)) }, .slp(0.05),
          .act {
            let tbl = try req($0.list)
            let frm = tbl.convert(
              tbl.rect(ofRow: try $0.rowIndex(containing: "sub")), to: $0.activeWindow.contentView)
            try $0.click(pos(frm.minX + 40, frm.midY))
          }, .wait, .lastCtl, .wait,
          .exp(try win.view(NSTextField.self, id: "fork-directory").stringValue == "/repo/sub"),
          .run { picked.value = nil }, .showA(retryView),
          .has("The host did not answer.", "Name (optional)"), .hit("fork-clone"),
          .exp(picked.value?.directory == "/repo"), .run { picked.value = nil },
          .show(forkView(forkState { $0.isForking = true })), .hit("fork-cancel"),
          .exp(picked.value == nil && log.take().last == "cancel"))
      }
      var destOpts = ForkOpt(
        hosts: [.init(id: "h", name: "Box")], offersSandbox: true,
        sandboxes: [.init(provider: "one", label: "One"), .init(provider: "two", label: "Two")])
      destOpts.sourceSandboxProvider = "two"
      var dest = forkState(opts: destOpts)
      var picks = dest.initialChoices
      (picks.model, picks.effort, picks.approvalMode) = ("local", "high", "plan")
      dest.options.modelSelection = picks.selection
      picks.selectHost(nil, sandbox: true, provider: "one")
      let loadingOK =
        dest.startProblem(picks) == "Loading models…" && picks.model == nil && picks.effort == nil
        && picks.approvalMode == "plan"
      picks.selectAgent("b")
      let cleared = picks.approvalMode == nil
      picks.selectHost("h")
      chk(loadingOK, cleared, dest.startProblem(picks) == "Choose a working directory.")
    }
    @Test func shareSheetAndQRCodes() async throws {
      func shareActs(_ log: ActionLog) -> ShareActions {
        .init(
          setGeneralAccess: log.tap("access"), setWorkspaceFiles: log.tap("files"),
          addGrant: { log.add("add \($0) \($1.rawValue)") },
          setRole: { log.add("role \($0.id) \($1.rawValue)") },
          removeGrant: { log.add("remove \($0.id)") })
      }
      let (actLog, link) = (ActionLog(), try reqURL("https://example.test/s"))
      let ada = ShareGrant(id: "ada", principal: "ada@example.com", role: .read)
      try await withWindow(
        ComposerSheetHost(size: dim(520, 520)) {
          ShareSheet(state: .init(grants: [ada], link: link), actions: shareActs(actLog)) {
            actLog.add("done")
          }.makeView(in: $0)
        }, width: 700, height: 700
      ) { win in
        try await win.drive(
          .pick("Anyone in the workspace can view"),
          .act { try $0.tabButton("share-workspace-files").performClick(nil) },
          .popID("Edit", "share-role-ada"), .hit("share-remove-ada"), .fldIn("  bob@example.com "),
          .wait, .popID("Edit", "share-add-role"), .hit("share-add"), .wait,
          .hit("share-copy-link"), .wait, .blur, .ret,
          .exp(
            win.firstTextField?.stringValue.isEmpty == true
              && copiedText() == "https://example.test/s"),
          actLog.got([
            "access Anyone in the workspace can view", "files true", "role ada edit", "remove ada",
            "add bob@example.com edit", "done",
          ]))
      }
      let sessURL = try reqURL("omnigent://example.com/c/conv_a")
      let fileURL = try reqURL("omnigent://example.com/c/conv_a?file=work%2Bnotes.md&fullscreen=1")
      try await withSlot(width: 700, height: 700) { win in
        for confirmed in [false, true] {
          var (state, acts) = (ShareViewState(), shareActs(actLog))
          (state.mobileLink, acts.mobileFile) = (sessURL, { ("work+notes.md", fileURL) })
          acts.prepareMobileFile = { also({ actLog.add("prepare") }, confirmed) }
          try await win.drive(
            .show(ShareSheet(state: state, actions: acts) {}.makeView()), .hit("share-mobile-file"),
            .wait, actLog.got(["prepare"]))
          if confirmed {
            let sheet = try req(win.sheet?.contentView)
            let bmp = try req(sheet.bitmapImageRepForCachingDisplay(in: sheet.bounds))
            sheet.cacheDisplay(in: sheet.bounds, to: bmp)
            let scan = VNDetectBarcodesRequest()
            scan.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: req(bmp.cgImage)).perform([scan])
            chk(scan.results?.first?.payloadStringValue == fileURL.absoluteString)
          } else {
            try await win.drive(
              .exp(win.sheet == nil), .has("Workspace file access could not be confirmed"))
          }
        }
      }
    }
    @Test func sandboxLivenessAndPanel() async throws {
      let cloning = SbxNote(stage: .cloning, provider: nil, details: nil, error: nil)
      let waiting = SbxNote(
        stage: .actionRequired, provider: nil, details: "Sign in on your laptop.", error: nil)
      let failed = SbxNote(stage: .failed, provider: nil, details: nil, error: "No capacity")
      func derive(_ launch: SbxNote?, hostID: String? = nil) -> SessionLiveness {
        var sig = SessionLiveness.Signals(
          runnerOnline: false, hostOnline: hostID == nil ? nil : false, hostID: hostID)
        sig.launch = launch
        return SessionLiveness.derive(sig)
      }
      chk(derive(nil) == .stranded, derive(cloning) == .launching(cloning))
      chk(!SessionLiveness.launching(cloning).isUnreachable, derive(failed) == .stranded)
      chk(derive(failed, hostID: "sbx") == .hostOffline(isOwner: true))
      let sheets = SessionLivenessSheets()
      var liveActs = SessionLivenessActions()
      liveActs.sheets = sheets
      func livenessRow(_ liveness: SessionLiveness, failedLaunch: SbxNote? = nil) -> NSView {
        var val = SessionLivenessNotice(
          liveness: liveness, sessionID: "conv_1", serverURL: "http://127.0.0.1:6767", wrapper: nil,
          harness: "codex-native")
        val.failedLaunch = failedLaunch
        return SessionLivenessRow(notice: val, actions: liveActs).makeView(in: Ctx())
      }
      func panel(
        _ state: SandboxStatusState, _ log: HostLog, refusal: String? = nil,
        model: SandboxPanelModel = SandboxPanelModel()
      ) -> NSView {
        SandboxStatusPanel(
          state: state, actions: SandboxFixture.actions(log, refusal: refusal), model: model
        ).makeView(in: Ctx())
      }
      var runSt = SandboxFixture.running
      runSt.isTurnRunning = true
      let (hostLog, pMod) = (HostLog(), SandboxPanelModel())
      try await withSlot { win in
        try await win.drive(
          .show(livenessRow(.launching(cloning))), .has("Cloning repository\u{2026}"),
          .exp(win.buttons.isEmpty), .show(livenessRow(.launching(waiting))),
          .has("Provisioning sandbox: Sign in on your laptop."),
          .show(livenessRow(.stranded, failedLaunch: failed)),
          .has("Sandbox launch failed: No capacity \u{2014} reconnect\u{2026}"), .tap(0), .slp(0.5),
          .exp(sheets.shown == .reconnect), .show(panel(runSt, hostLog, model: pMod)))
        for (id, want) in [
          ("sandbox-operation-stop", "stop" as String?), ("sandbox-operation-stop-cancel", nil),
          ("sandbox-operation-stop", "stop"),
        ] { try await win.drive(.hit(id), .til(pMod.confirmingID == want), hostLog.none()) }
        try await win.drive(
          .hit("sandbox-operation-stop-confirm"), .til(hostLog.entries == ["stop"]),
          .show(
            panel(
              SandboxFixture.state(.resting, "Asleep"), HostLog(),
              refusal: "No runner is available.")), .hit("sandbox-operation-wake"),
          .sees("Wake failed: No runner is available."))
      }
      let model = SandboxPanelModel(openDelay: .milliseconds(1), closeDelay: .milliseconds(1))
      _ = (model.toggle(), model.pointerChanged(overControl: false))
      let pinned = model.isPresented && model.isPinned && model.pending == nil
      _ = (model.toggle(), model.pointerChanged(overControl: true))
      await model.pending?.value
      let hovered = model.isPresented && !model.isPinned
      _ = (model.pointerChanged(overControl: false), model.pointerChanged(overPanel: true))
      let held = model.pending == nil && model.isPresented
      model.pointerChanged(overPanel: false)
      await model.pending?.value
      chk(pinned, hovered, held, !model.isPresented)
    }
    @Test func conversationToolbarChipsAndPlanAccordion() async throws {
      func readChips(_ win: Win) async throws -> (String?, NSView?) {
        try #require(
          await win.waitUntil { win.window.toolbar?.items.contains(where: \.isVisible) == true })
        win.settle()
        return try win.withAccessibilityTree {
          var (browser, sbxView): (String?, NSView?) = (nil, nil)
          for item in win.window.toolbar?.items ?? [] where item.isVisible {
            if let view = item.view {
              let info = axInfo(under: view)
              browser = info["header-browser-target"] ?? browser
              if info["header-sandbox"] != nil { sbxView = view }
            } else if item.toolTip?.hasPrefix("Browser:") == true {
              browser = item.toolTip
            }
          }
          return (browser, sbxView)
        }
      }
      func makeShell(_ state: ConversationViewState, _ ext: ConversationExtras) -> NSView {
        let convo = ConversationScreen(
          state: state, composer: .init(), draft: .init(.local("")), showsInspector: .local(false),
          mode: .local(.chat), actions: .init(), composerActions: .init(send: {}), extras: ext
        ) { _ in NSView() }
        return AppShell(
          sidebar: .init(list: .init(sessions: [])), selection: .local(.session(state.header.id)),
          searchText: .local(""), actions: .init(sessions: .init())
        ) { _, env in convo.makeView(in: env) }.makeView()
      }
      let wakeLog = HostLog()
      var state = ConversationViewState(header: TFix.header, rows: [TFix.answer("a")])
      var sbx = SandboxFixture.state(.resting, "Asleep")
      var ext = ConversationExtras(sandbox: SandboxFixture.actions(wakeLog))
      (sbx.hint, ext.chooseBrowserTarget) = ("The next message wakes it.", { _ in })
      (state.summary, state.browserTarget, state.sandbox) = (
        .init(id: "session-1", title: "A session"), .init(choice: .remote), sbx
      )
      try await withSlot(
        makeShell(state, ext), width: 1_100, height: 700,
        styleMask: [.titled, .resizable, .fullSizeContentView]
      ) { win in
        let (browser, sbxView) = try await readChips(win)
        try win.click(try req(sbxView))
        let popOpen = await win.waitUntil { win.popoverWindow != nil }
        let popText = try win.shownText(under: req(win.popoverWindow?.contentView))
        try req(win.popoverViews.compactMap { $0 as? NSButton }.first { $0.title == "Wake" })
          .performClick(nil)
        state.browserTarget = .init(choice: .local)
        win.show(makeShell(state, ext))
        let (localBrowser, _) = try await readChips(win)
        (state.browserTarget, state.sandbox) = (nil, nil)
        win.show(makeShell(state, ConversationExtras()))
        let (noBrowser, noSbx) = try await readChips(win)
        chk(browser?.contains("Agent\u{2019}s machine") == true, popOpen)
        chk(popText.contains { $0.contains("Modal Sandbox") }, wakeLog.entries.contains("wake"))
        chk(localBrowser?.contains("This Mac") == true, noBrowser == nil, noSbx == nil)
      }
      let plan = EventSection(
        id: "todos", title: "Plan", summary: "",
        details: [
          .init(id: "1", title: "Completed: first", text: "Read the code"),
          .init(id: "2", title: "In progress: second", text: "Write the test"),
          .init(id: "3", title: "Pending: third", text: "Ship it"),
        ])
      var emptyPlan = plan
      emptyPlan.details = []
      try await withSlot(PlanAccordion(section: plan).makeView(), width: 500, height: 600) {
        try await $0.drive(
          .see(["Plan · 1 of 3 done", "Write the test"], hidden: ["Ship it"]), .ctl(0),
          .has("Read the code", "Ship it"), .ctl(0), .slp(0.3), .not("Ship it"),
          .show(PlanAccordion(section: emptyPlan).makeView()), .has("Plan · 0 of 0 done"))
      }
    }
  }
#endif
