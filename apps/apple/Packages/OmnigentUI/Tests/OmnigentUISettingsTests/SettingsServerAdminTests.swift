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

  private typealias SessionSummary = OmnigentUIComponents.SessionSummary

  extension OffscreenWindow {
    fileprivate var archiveButtonFrames: [CGRect] {
      buttonFrames { view in unsafe view is NSButton && view.superview is MacArchiveSessionCell }
    }
  }

  @MainActor @Suite("Server settings window and admin panes", .serialized)
  struct SettingsServerAdminTests {
    private let log = ActionLog()
    private let store: UserDefaults
    init() throws { store = try makeScratchDefaults("settings-server") }
    private func serverState(panes: [ServerSettingsPane] = ServerSettingsPane.allCases)
      -> ServerSettingsViewState
    {
      var state = ServerSettingsViewState(
        servers: [
          ServerChoice(id: "one", name: "One", url: "https://one.test"),
          ServerChoice(id: "two", name: "Two", url: "https://two.test"),
        ], panes: panes)
      state.harnesses = [
        ServerHarness(id: "codex", name: "Codex", harness: "codex", isEnabled: true, note: "Set up")
      ]
      return state
    }
    private func serverView(
      _ state: ServerSettingsViewState, server: EditedValue<String?>,
      pane: EditedValue<ServerSettingsPane?>? = nil, actions: ServerSettingsActions,
      hosted: @escaping @MainActor (ServerSettingsPane) -> NSView? = { _ in nil }
    ) -> NSView {
      if let pane {
        return ServerSettingsView(
          state: state, selectedServer: server.binding, selectedPane: pane.binding,
          actions: actions, hostedPane: hosted
        ).makeView()
      }
      return ServerSettingsView(state: state, selectedServer: server.binding, actions: actions)
        .makeView()
    }
    private func formRoot<Pane: SettingsContent>(_ pane: Pane) -> NSView {
      settingsFormRoot(store: store, pane)
    }

    @Test func serverSettingsWindowAndPanes() async throws {
      let log = log
      var actions = ServerSettingsActions()
      actions.load = { log.record("load \($0.rawValue)") }
      actions.setHarnessEnabled = { log.record("harness \($0.id) \($1)") }
      actions.saveTitleInstructions = { _ in true }
      let (server, pane) = (EditedValue<String?>("one"), EditedValue<ServerSettingsPane?>(nil))
      try await withSlot(
        serverView(serverState(), server: server, actions: actions), width: 900, height: 700
      ) { screen in
        @MainActor func show(
          _ state: ServerSettingsViewState, to next: ServerSettingsPane? = nil,
          hosted: @escaping @MainActor (ServerSettingsPane) -> NSView? = { _ in nil }
        ) async throws {
          if let next { pane.value = next }
          screen.show(
            serverView(state, server: server, pane: pane, actions: actions, hosted: hosted))
          try await screen.letTasksRun()
        }
        try await screen.letTasksRun()
        let shown = try screen.shownText()
        #expect(
          shown.contains("Admin") && shown.contains("Customize") && log.entries == ["load account"]
            && ServerSettingsPane.allCases.allSatisfy { shown.contains($0.title) })
        let list = try #require(screen.list)
        let mcpRow = try (0..<list.numberOfRows).first { row in
          guard let view = list.rowView(atRow: row, makeIfNecessary: false) else { return false }
          return try screen.shownText(under: view).contains(ServerSettingsPane.mcp.title)
        }
        try screen.click(try screen.center(ofRow: try #require(mcpRow)))
        for _ in 0..<40 where log.entries.count < 2 { try await screen.letTasksRun() }
        try screen.expectShows("No MCP services.")
        #expect(log.entries == ["load account", "load mcp"])
        try await show(serverState(panes: [.git, .mcp]), to: .members)
        #expect(log.entries.last == "load git")
        try screen.expectShows(hidden: ["Admin"])
        try await show(serverState(), to: .git)
        try screen.choose(
          "Two", inPopUp: try screen.view(NSPopUpButton.self, id: "server-settings-picker"))
        try await screen.letTasksRun()
        #expect(server.value == "two" && log.entries.suffix(2) == ["load git", "load git"])
        try await show(serverState(panes: []))
        try screen.expectShows("Sign in to a server to see its settings.")
        for (instructions, expected) in [
          (.ready(saved: "Use French.", maxChars: 4000), ["11 / 4000 characters", "Clear"]),
          (.ready(saved: "Too long", maxChars: 3), ["8 / 3 characters \u{2014} shorten to save"]),
          (.failed, ["Couldn't load your title instructions.", "Retry"]),
        ] as [(TitleInstructionsState, [String])] {
          var state = serverState(panes: [.sessions])
          state.titleInstructions = instructions
          try await show(state, to: .sessions)
          for text in expected { try screen.expectShows(text) }
        }
        try await show(serverState(), to: .harnesses)
        try screen.expectShows("Set up")
        try screen.click(try screen.firstSwitch())
        #expect(log.entries.contains("harness codex false"))
        var saving = serverState(panes: [.harnesses])
        saving.isSaving = true
        try await show(saving)
        try screen.click(try screen.firstSwitch())
        #expect(log.entries.filter { $0.hasPrefix("harness") }.count == 1)
        var errored = serverState(panes: [.git])
        errored.errorMessage = "The server is unreachable"
        try await show(errored, to: .git)
        try screen.expectShows("The server is unreachable", "Worktrees")
        try await show(serverState()) {
          $0 == .git ? NSTextField(labelWithString: "Host's own Git") : nil
        }
        try screen.expectShows("Host's own Git", hidden: ["Worktrees"])
      }
    }

    @Test func membersAccountAndPasswordFlow() async throws {
      let (gate, log) = (AsyncGate(), log)
      var actions = ServerSettingsActions()
      actions.resetPassword = {
        log.record("reset \($0.id)")
        return "new-secret"
      }
      actions.removeMember = { log.record("remove \($0.id)") }
      actions.invite = {
        log.record("invite admin=\($0)")
        return MemberInviteLink(url: "https://x.dev/register/abc", expiresAt: nil, isAdmin: false)
      }
      actions.signOut = log.tap("out")
      actions.changePassword = { old, new in
        log.record("change \(old) \(new)")
        await gate.wait()
        return true
      }
      let now = Date(timeIntervalSince1970: 1_700_000_000)
      let member = ServerMemberRecord(
        id: "ada", isAdmin: true, createdAt: nil, lastLoginAt: Int64(now.timeIntervalSince1970),
        hasPassword: true)
      try await withSlot(
        formRoot(MembersPane(members: [member], now: now, actions: actions)), width: 800,
        height: 800
      ) { screen in
        @MainActor func show<Pane: SettingsContent>(_ pane: Pane) {
          SystemSideEffects.reset()
          screen.show(formRoot(pane))
        }
        let menu = try screen.button("settings.member-actions")
        SystemSideEffects.answer(alert: .alertFirstButtonReturn)
        try screen.choose("Remove\u{2026}", inPopUp: menu)
        #expect(SystemSideEffects.record.alertMessages == ["Remove ada?"] && log.entries.isEmpty)
        SystemSideEffects.answer(alert: .alertSecondButtonReturn)
        for item in ["Remove\u{2026}", "Reset Password\u{2026}"] {
          try screen.choose(item, inPopUp: menu)
        }
        try await screen.letTasksRun()
        #expect(log.take() == ["remove ada", "reset ada"] && copiedText() == "new-secret")
        show(MembersPane(members: [], actions: actions))
        try screen.clickControl(at: 0)
        try #require(screen.waitSheet())
        for idx in [0, 2] { try screen.clickButton(at: idx) }
        try await screen.letTasksRun()
        #expect(log.take() == ["invite admin=true"])
        try screen.expectShows("https://x.dev/register/abc")
        try screen.clickButton(at: 0)
        #expect(copiedText() == "https://x.dev/register/abc")
        try screen.clickButton(at: 1)
        #expect(screen.waitSheet(false))
        show(
          AccountSettingsPane(
            account: ServerAccountState(userID: "ada@example.com", isAdmin: true), actions: actions)
        )
        try screen.expectShows("Administrator")
        #expect(screen.secureFields.isEmpty)
        for (ans, expected) in [
          (NSApplication.ModalResponse.alertFirstButtonReturn, false),
          (.alertSecondButtonReturn, true),
        ] {
          SystemSideEffects.answer(alert: ans)
          try screen.clickControl(at: 0)
          #expect((log.entries.last == "out") == expected)
        }
        @MainActor func fill(_ vals: [String]) throws {
          try #require(screen.secureFields.count == 3)
          for (field, val) in zip(screen.secureFields, vals) {
            try screen.replaceText(in: field, with: val)
          }
        }
        show(ChangePasswordPane(actions: actions))
        try fill(["old", "new", "other"])
        try screen.expectShows("The new passwords don't match.")
        #expect(screen.controlFrames.isEmpty)
        try fill(["old", "new", "new"])
        let button = try #require(screen.controlFrames.first)
        try screen.clickControl(at: 0)
        try await screen.letTasksRun()
        try screen.click(button.center)
        try await screen.letTasksRun()
        #expect(log.entries.filter { $0 == "change old new" }.count == 1)
        gate.open()
        try await screen.letTasksRun()
        #expect(screen.secureFields.allSatisfy { $0.stringValue.isEmpty })
        try screen.expectShows("Password changed")
        var refusedActions = ServerSettingsActions()
        refusedActions.changePassword = { _, _ in false }
        show(ChangePasswordPane(actions: refusedActions))
        try fill(["old", "new", "new"])
        try screen.clickControl(at: 0)
        try await screen.letTasksRun()
        #expect(screen.secureFields[0].stringValue == "old")
        try screen.expectShows(hidden: ["Password changed"])
      }
    }

    @Test func policiesListAndTemplates() async throws {
      let log = log
      var actions = ServerSettingsActions()
      actions.setPolicyEnabled = { log.record("enabled \($0.stableID) \($1)") }
      actions.deletePolicy = { log.record("delete \($0.stableID)") }
      actions.addPolicy = { template, name, values in
        log.record(
          "add \(template.id) [\(name)] \(values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })"
        )
        return true
      }
      let rows = [
        ServerSettingRow(id: "p1", name: "One", detail: "First"),
        ServerSettingRow(id: "p2", name: "Managed", isReadOnly: true),
      ]
      typealias Param = PolicyTemplate.Param
      let template = PolicyTemplate(
        id: "kinds", name: "Budget", detail: "Limits spend", suggestedName: "budget-1",
        params: [
          Param(id: "flag", kind: .boolean, detail: "A switch", defaultValue: "false"),
          Param(id: "pick", kind: .choice, options: ["x", "y"]),
          Param(id: "many", kind: .multiChoice, options: ["m", "n"]),
          Param(id: "list", kind: .list), Param(id: "object", kind: .object),
        ])
      try await withSlot(
        PoliciesPane(policies: rows, actions: actions).makeView(in: .init()), width: 800,
        height: 800
      ) { screen in
        for label in ["One", "Managed"] {
          try screen.click(try #require(screen.switches.first { $0.accessibilityLabel() == label }))
        }
        #expect(log.take() == ["enabled p1 false"])
        let del = try #require(
          screen.views(NSButton.self).first { $0.accessibilityLabel() == "Delete One" })
        for (ans, expected) in [
          (NSApplication.ModalResponse.alertFirstButtonReturn, [] as [String]),
          (.alertSecondButtonReturn, ["delete p1"]),
        ] {
          SystemSideEffects.answer(alert: ans)
          try screen.click(del)
          #expect(log.take() == expected)
        }
        screen.show(formRoot(PoliciesPane(policies: [], templates: [template], actions: actions)))
        try screen.clickControl(at: 0)
        try #require(screen.waitSheet())
        try screen.clickButton(at: 0)
        screen.settle(0.2)
        try screen.fillField("   ")
        #expect(screen.buttonFrames.count == 2)
        try screen.fillField(" kept ")
        for idx in [0, 1] { try screen.set(screen.switches[idx], isOn: true) }
        try screen.choose("y", inPopUp: try screen.firstPopUp())
        for (ph, val) in [("JSON object", #"{"k":1}"#), ("Comma-separated", "a, b")] {
          try screen.fill(ph, val)
        }
        try screen.clickButton(at: 2)
        try await screen.letTasksRun()
        let sent = try #require(log.entries.last)
        #expect(
          screen.waitSheet(false) && sent.contains("[kept]") && sent.contains("flag=true")
            && sent.contains("pick=y") && sent.contains("many=m") && sent.contains(#""list=a, b""#))
      }
    }

    @Test func mcpIntegrationsAndSharing() async throws {
      let (connects, log) = (EditedValue(false), log)
      var actions = ServerSettingsActions()
      actions.connectMCP = {
        log.record("connect \($0.id) [\($1)]")
        return connects.value
      }
      actions.disconnectMCP = { log.record("disconnect \($0.id)") }
      actions.testMCP = {
        log.record("test \($0.id)")
        return "3 tools OK"
      }
      actions.openInBrowser = { log.record("browser \($0.rawValue)") }
      actions.disconnectProvider = { log.record("provider-off \($0.id)") }
      actions.changeSharing = { log.record("\($0)") }
      func makeSharing(mode: String = "on", isPublic: Bool = true, editable: Bool = true)
        -> SharingViewState
      {
        SharingViewState(
          SharingSettingsRecord(
            mode: mode, modeEditable: editable,
            modeOptions: ["on", "read_only", "restricted_read_only", "off"],
            publicSharing: isPublic, publicSharingEditable: editable, publicMaxLevel: "read",
            publicMaxLevelEditable: editable, publicMaxLevelOptions: ["read", "edit"],
            defaultPublicSessions: "off", defaultPublicSessionsEditable: editable,
            defaultPublicSessionsOptions: ["off", "all"]))
      }
      try await withSlot(
        formRoot(
          MCPPane(
            services: [
              MCPServiceRow(id: "docs", name: "Docs", isConnected: false, acceptsToken: true)
            ], actions: actions, errorMessage: "Bad token")), width: 800, height: 800
      ) { screen in
        try screen.clickControl(at: 0)
        try #require(screen.waitSheet())
        let initBtns = screen.buttonFrames.count
        let field = try screen.firstSecure()
        try screen.replaceText(in: field, with: " bad ")
        try screen.clickButton(at: 1)
        try await screen.letTasksRun()
        let stayedOpen = screen.window.attachedSheet != nil
        try screen.expectShows("Bad token")
        connects.value = true
        try screen.replaceText(in: field, with: " secret ")
        try screen.expectShows(hidden: ["Bad token"])
        try screen.clickButton(at: 1)
        try await screen.letTasksRun()
        let connectOK =
          initBtns == 1 && stayedOpen && screen.waitSheet(false)
          && log.take() == ["connect docs [bad]", "connect docs [secret]"]
        #expect(connectOK)
        screen.show(
          formRoot(
            MCPPane(
              services: [
                MCPServiceRow(
                  id: "docs", name: "Docs", detail: "The docs", isConnected: true, tools: ["a"],
                  canDisconnect: true)
              ], actions: actions)))
        try screen.clickControl(at: 0)
        try await screen.letTasksRun()
        try screen.expectShows("3 tools OK")
        try screen.clickControl(at: 1)
        try screen.expectShows(hidden: ["3 tools OK"])
        screen.show(
          formRoot(
            IntegrationsPane(
              connections: [
                ProviderConnectionRow(id: "gh", name: "GitHub", isConnected: true, account: "ada"),
                ProviderConnectionRow(id: "cloud", name: "Acme Cloud", isConnected: false),
              ], actions: actions)))
        for idx in [0, 1] { try screen.clickControl(at: idx) }
        let mcpCalls = log.take()
        screen.show(SharingPane(sharing: makeSharing(), actions: actions).makeView(in: .init()))
        try screen.choose("Off", inPopUpTitled: "Anyone can share")
        try screen.click(try screen.firstSwitch())
        for (item, titled) in [("Edit", "Read"), ("All sessions", "Off")] {
          try screen.choose(item, inPopUpTitled: titled)
        }
        let shareCalls = log.take()
        screen.show(
          SharingPane(sharing: makeSharing(mode: "off"), actions: actions).makeView(in: .init()))
        let toggle = try screen.firstSwitch()
        let offOK = !toggle.isEnabled && (toggle as? NSSwitch)?.state == .off
        screen.show(
          SharingPane(sharing: makeSharing(isPublic: false), actions: actions).makeView(
            in: .init()))
        let nonPubOK = screen.popUps.first { $0.title == "Off" }?.isEnabled == false
        screen.show(
          SharingPane(sharing: makeSharing(editable: false), actions: actions).makeView(
            in: .init()))
        try screen.expectShows("Managed by this deployment")
        #expect(
          mcpCalls == ["test docs", "disconnect docs", "provider-off gh", "browser integrations"]
            && shareCalls == [
              "\(SharingChange.mode("off"))", "\(SharingChange.publicSharing(false))",
              "\(SharingChange.publicLevel("edit"))", "\(SharingChange.defaultPublic("all"))",
            ] && offOK && nonPubOK && screen.popUps.allSatisfy { !$0.isEnabled })
      }
    }

    @Test func archivedSessionsPane() throws {
      let log = log
      var actions = ServerSettingsActions()
      actions.unarchive = { log.record("unarchive \($0.sorted())") }
      actions.delete = { log.record("delete \($0.sorted())") }
      (actions.openSession, actions.loadMoreArchived, actions.selectArchiveProject) = (
        log.tap("open"), log.tap("more"), { log.record("project \($0?.title ?? "All")") }
      )
      let now = Int64(Date.now.timeIntervalSince1970)
      let old = now - 40 * 86_400
      let defaultSessions = [
        SessionSummary(
          id: "mine", title: "My session", updatedAt: now, workspace: "repo", agentName: "Codex"),
        SessionSummary(id: "theirs", title: "Their session", updatedAt: now),
      ]
      let info = [
        "mine": ArchivedSessionInfo(projectID: "p1", archivedAt: old, canDelete: true),
        "theirs": ArchivedSessionInfo(projectID: "p2", archivedAt: old, canDelete: false),
      ]
      func pane(
        sessions: [OmnigentUIComponents.SessionSummary] = defaultSessions, hasMore: Bool = false,
        projects: [SettingChoice] = []
      ) -> NSView {
        formRoot(
          ArchivedSessionsPane(
            sessions: sessions, info: info, projects: projects, hasMore: hasMore, actions: actions))
      }
      try withSlot(pane(), width: 800, height: 800) { screen in
        @MainActor func click(_ idx: Int, alert: NSApplication.ModalResponse? = nil) throws {
          if let alert { SystemSideEffects.answer(alert: alert) }
          let frames = screen.archiveButtonFrames
          try #require(frames.indices.contains(idx))
          try screen.click(frames[idx].center)
        }
        #expect(screen.archiveButtonFrames.count == 6)
        try click(2)
        #expect(log.take() == ["unarchive [\"mine\"]", "open mine"])
        try click(3, alert: .alertFirstButtonReturn)
        #expect(
          SystemSideEffects.record.alertMessages == ["Delete 1 session?"] && log.entries.isEmpty)
        try click(3, alert: .alertSecondButtonReturn)
        #expect(log.take() == ["delete [\"mine\"]"])
        try click(0)
        try screen.expectShows("2 selected")
        try click(2, alert: .alertSecondButtonReturn)
        #expect(log.take() == ["delete [\"mine\"]"])
        try screen.expectShows("1 selected")
        try click(1)
        #expect(log.take() == ["unarchive [\"theirs\"]"])
        try screen.expectShows("Select all")
        SystemSideEffects.reset()
        screen.show(
          pane(
            hasMore: true,
            projects: [.init(id: "p1", title: "One"), .init(id: "p2", title: "Two")]))
        try screen.choose("After 30 days", inPopUp: try screen.firstPopUp())
        #expect(store.string(forKey: ArchivedRetention.key) == "30")
        try screen.expectShows("1 session on loaded pages past the 30-day retention")
        try click(0, alert: .alertSecondButtonReturn)
        #expect(log.take() == ["delete [\"mine\"]"])
        try screen.choose("Never", inPopUp: try screen.firstPopUp())
        #expect(store.string(forKey: ArchivedRetention.key) == nil)
        try click(0)
        try screen.choose("Two", inPopUp: try #require(screen.popUps.last))
        #expect(log.take() == ["project Two"])
        try screen.expectShows("Their session", "1 selected", hidden: ["My session"])
        try click(1)
        #expect(log.take() == ["unarchive [\"theirs\"]"])
        screen.show(pane(sessions: [], hasMore: true))
        try screen.expectShows("No archived sessions on this page.")
        try click(0)
        #expect(log.take() == ["more"])
      }
    }
  }

  @MainActor @Suite("Harnesses and custom agents settings", .serialized)
  struct SettingsHarnessesAndAgentsTests {
    private let log = ActionLog()
    private let store: UserDefaults
    init() throws { store = try makeScratchDefaults("settings-harnesses") }

    @Test func harnessListDetailFixAndSetupSheets() throws {
      let log = log
      let listActions = HarnessesSettingsActions(
        selectHost: log.tap("host"), setUp: { log.record("setup \($0.id)") },
        refresh: log.tap("refresh"), open: { log.record("open \($0.id)") })
      let listState = HarnessesSettingsState(
        hosts: [
          .init(id: "mac", name: "Mac", isOnline: true),
          .init(id: "old", name: "Old", isOnline: false),
        ], selectedHostID: "mac",
        rows: [
          .init(
            id: "codex", name: "Codex", description: "From OpenAI", status: "Configured",
            isReady: true, needsSetup: false),
          .init(
            id: "claude", name: "Claude Code", description: "From Anthropic",
            status: "Needs sign-in", isReady: false, needsSetup: true),
        ])
      var detailActions = HarnessDetailActions(
        back: log.tap("back"), fixWarning: log.tap("warning"), fixCredential: log.tap("credential"))
      detailActions.closeSkill = log.tap("close skill")
      var detailState = HarnessDetailState(
        harness: "codex", name: "Codex", hostName: "Mac", status: "Needs sign-in",
        warning: .init(message: "Out of date", action: "Update"), credentialLabel: "ChatGPT",
        credentialDescription: "Signed out", credentialWarning: true,
        credentialAction: "Sign In Again", notice: "Updated to 1.2",
        startup: .loaded(
          .init(
            command: "/bin/codex", found: false, source: "From the host.", listsEnvironment: true,
            environment: [.init(name: "TOKEN", value: "abc")], environmentNote: "Inherited",
            arguments: ["--flag"], argumentsNote: "")))
      try withSlot(
        settingsFormRoot(
          store: store, HarnessesSettingsSection(state: listState, actions: listActions)),
        width: 800, height: 800
      ) { screen in
        let picker = try screen.firstPopUp()
        #expect(try screen.titles(inPopUp: picker) == ["Mac", "Old (offline)"])
        try screen.choose("Old (offline)", inPopUp: picker)
        for button in screen.buttonFrames { try screen.click(button.center) }
        #expect(
          log.take() == ["host old", "refresh", "open codex", "setup claude", "open claude"])
        let filter = try #require(screen.segmentedControls.first)
        try screen.click(segment: 1, of: filter)
        try screen.expectShows("Codex", hidden: ["Claude Code"])
        try screen.click(segment: 0, of: filter)
        try screen.fillField("anthropic")
        try screen.expectShows("Claude Code", hidden: ["Codex"])
        try screen.fillField("zzz")
        try screen.expectShows("No harnesses match \u{201C}zzz\u{201D}.")
        @MainActor func showDetail() {
          screen.show(HarnessDetailView(state: detailState, actions: detailActions).makeView())
        }
        showDetail()
        for button in screen.buttonFrames { try screen.click(button.center) }
        #expect(log.take() == ["back", "warning", "credential"])
        try screen.expectShows("/bin/codex", "Executable not found.")
        var catalog = HarnessCatalogState()
        catalog.servers = [.init(id: "s", title: "GitHub", detail: "api.example.com", isOff: true)]
        catalog.skills = [.init(name: "review", title: "review", description: "Review a diff")]
        detailState.catalog = catalog
        showDetail()
        try screen.expectShows("GitHub", hidden: ["Signed out"])
        detailState.skillPage = HarnessSkillPageState(
          name: "toolkit:lint", backTitle: "toolkit", description: "Lint", content: "Run linter.",
          truncated: true)
        showDetail()
        try screen.expectShows("toolkit:lint", "Contents truncated (256 KiB limit).")
        try screen.clickButton(at: 0)
        #expect(log.take() == ["close skill"])
      }
    }

    @Test func harnessFixAndSetupSheets() throws {
      let log = log
      let fixActions = HarnessFixActions(
        confirmSwitch: { log.record("switch \($0 ?? "nil")") }, checkAgain: log.tap("check"),
        retry: log.tap("retry"), continueSetup: log.tap("continue"), close: log.tap("close"))
      let setupActions = HarnessSetupActions(
        install: log.tap("install"), saveCredential: log.tap("save"),
        credentialFormOpened: log.tap("opened"), close: log.tap("close"))
      func step(_ id: String, _ control: HarnessSetupStepState.Control, login: String? = nil)
        -> HarnessSetupStepState
      {
        HarnessSetupStepState(
          id: id, title: "Step \(id)", detail: "Detail \(id)", status: .todo, control: control,
          loginCommand: login)
      }
      let link = try reqURL("https://example.com/device")
      let slot = ViewSlot(NSView())
      try withWindow(NSView(), width: 800, height: 700) { screen in
        NativeViewContext(view: screen.host).presentSheet("Settings", showsDone: false) { _ in slot
        }
        screen.settle(0.3)
        @MainActor func showFix(_ phase: HarnessFixSheetState.Phase) {
          slot.show(
            HarnessFixSheet(
              state: .init(title: "Switch Account", hostName: "Mac", phase: phase),
              actions: fixActions
            ).makeView(), on: screen)
        }
        @MainActor func showSetup(_ steps: [HarnessSetupStepState], adoptable: String? = nil) {
          slot.show(
            HarnessSetupSheet(
              state: .init(
                name: "Codex", hostName: "Mac", steps: steps, adoptableSource: adoptable),
              actions: setupActions
            ).makeView(), on: screen)
        }
        for (phase, email, copied, tail) in [
          (
            .confirmSwitch(account: "ada@example.com", asksForEmail: true), " bob@example.com ",
            nil, ["close", "switch bob@example.com"]
          ),
          (
            .runCommand(command: "codex login", hint: "Hint", stillNotReady: true), nil,
            "codex login", ["close", "check"]
          ),
          (.failed("The host refused"), nil, nil, ["close", "retry"]),
        ] as [(HarnessFixSheetState.Phase, String?, String?, [String])] {
          showFix(phase)
          if let email { try screen.fillField(email) }
          for button in screen.buttonFrames { try screen.click(button.center) }
          #expect((copied == nil || copiedText() == copied) && log.take().suffix(2) == tail)
        }
        showFix(.deviceCode(link: link, code: "ABCD-1234", expiresAt: .now.addingTimeInterval(90)))
        for idx in [0, 2] { try screen.clickButton(at: idx) }
        #expect(SystemSideEffects.record.openedURLs == [link] && copiedText() == "ABCD-1234")
        showSetup([step("i", .install), step("c", .command("codex trust ."))])
        for idx in [0, 1] { try screen.clickButton(at: idx) }
        #expect(log.take() == ["install"] && copiedText() == "codex trust .")
        showSetup(
          [step("k", .credential(enabled: true), login: "codex login")],
          adoptable: "~/.codex/auth.json")
        try screen.clickButton(at: 0)
        screen.settle(0.1)
        try screen.clickButton(at: 1)
        #expect(log.take().suffix(2) == ["opened", "save \(HarnessCredentialChoice.adopt)"])
        showSetup([step("k", .credential(enabled: true))])
        try screen.clickButton(at: 0)
        screen.settle(0.1)
        try screen.replaceText(in: try screen.firstSecure(), with: " sk-1 ")
        try screen.pressReturn()
        #expect(log.entries.last == "save \(HarnessCredentialChoice.apiKey("sk-1"))")
        try screen.fillField(" https://proxy.test ")
        try screen.replaceText(in: try #require(screen.secureFields.last), with: " gk ")
        try screen.pressReturn()
        #expect(
          log.entries.last
            == "save \(HarnessCredentialChoice.gateway(baseURL: "https://proxy.test", apiKey: "gk"))"
        )
      }
    }

    private var customAgentActions: CustomAgentsSettingsActions {
      let log = log
      return CustomAgentsSettingsActions(
        create: log.tap("create"), edit: { log.record("edit \($0.id)") },
        save: { form in
          log.record(
            "save \(form.description) \(form.model) \(form.harness) \(form.instructions) removed=\(form.removedMCPServers.sorted()) edits=\(form.mcpEdits.keys.sorted())"
          )
        }, remove: { log.record("remove \($0) \($1)") }, closeEditor: log.tap("close"))
    }
    private var customAgentForm: CustomAgentConfigForm {
      CustomAgentConfigForm(
        id: "mine", name: "Mine", description: "Old", instructions: "Do", model: "m1",
        harness: "codex",
        mcpServers: [
          CustomAgentMCPServer(
            id: "docs", summary: "http \u{00B7} https://docs.test", isEditable: true,
            edit: MCPServerEdit(
              name: "docs", originalName: "docs", isNew: false, url: "https://docs.test")),
          CustomAgentMCPServer(id: "managed", summary: "stdio", isEditable: false),
        ])
    }

    @Test func customAgentsListEditorAndMCPSheets() throws {
      func row(_ id: String, description: String? = nil) -> CustomAgentRow {
        CustomAgentRow(
          id: id, name: "Agent \(id)", description: description, harness: "codex",
          created: Date(timeIntervalSince1970: 0), edited: Date(timeIntervalSince1970: 86_400))
      }
      var (state, empty) = (
        CustomAgentsSettingsState(
          editing: customAgentForm,
          harnesses: [.init(id: "codex", label: "Codex"), .init(id: "claude", label: "Claude")]),
        customAgentForm
      )
      (state.inUseMessage, empty.mcpServers) = ("2 sessions use it", [])
      let saved = EditedValue<[MCPServerEdit]>([])
      func section(_ st: CustomAgentsSettingsState) -> NSView {
        settingsFormRoot(
          store: store, CustomAgentsSettingsSection(state: st, actions: customAgentActions))
      }
      try withSlot(
        section(
          CustomAgentsSettingsState(
            serverAgents: [row("server", description: "Finds bugs")], myAgents: [row("mine")])),
        width: 800, height: 1_000
      ) { screen in
        for idx in [0, 1] { try screen.clickButton(at: idx) }
        let listCalls = log.take()
        let field = try screen.firstSearch()
        try screen.replaceText(in: field, with: "bugs")
        try screen.expectShows("Agent server", hidden: ["Agent mine"])
        try screen.replaceText(in: field, with: "")
        let editBtn = try #require(screen.buttonFrames.last)
        let menu = try #require(try screen.contextMenu(at: CGPoint(x: 60, y: editBtn.midY - 6)))
        SystemSideEffects.answer(alert: .alertSecondButtonReturn)
        try screen.choose("Delete\u{2026}", in: menu)
        let delCall = log.take()
        screen.show(section(state))
        let editor = try #require(screen.views(NSTextView.self).first { $0.isEditable })
        try screen.click(editor)
        editor.selectAll(nil)
        try screen.type("Review")
        try screen.fillField("New")
        try screen.replaceText(in: try #require(screen.textFields.last), with: "m2")
        try screen.choose("Claude", inPopUp: try screen.firstPopUp())
        try screen.clickButton(at: 3)
        try screen.expectShows("Keep")
        try screen.clickLastButton()
        let saveCall = log.take()
        SystemSideEffects.answer(alert: .alertSecondButtonReturn)
        try screen.clickButton(at: 3)
        let del2 = log.take()
        try screen.expectShows("2 sessions use it")
        try screen.clickButton(at: 1)
        let agentCallsOK =
          listCalls == ["create", "edit mine"] && delCall == ["remove mine false"]
          && saveCall == [#"save New m2 claude Review removed=["docs"] edits=[]"#]
          && del2 == ["remove mine false"] && log.take() == ["remove mine true"]
        #expect(agentCallsOK)
        screen.show(section(CustomAgentsSettingsState(editing: empty)))
        try screen.clickButton(at: 1)
        let addSheet = try MainLoop.settle(until: { try screen.shows("Add MCP Server") })
        try screen.fillField("wiki")
        try screen.replaceText(
          in: try #require(screen.textFields.dropFirst().first), with: "https://w.test")
        try screen.clickLastButton()
        let added = screen.waitSheet(false)
        try screen.expectShows("wiki")
        try screen.clickButton(at: 2)
        let editOpen = screen.waitSheet()
        try screen.fillField("docs2")
        try screen.clickLastButton()
        let editClosed = screen.waitSheet(false)
        try screen.expectShows("docs2", hidden: ["wiki"])
        try screen.clickLastButton()
        let mcpEdited = log.entries.last?.contains(#"edits=["docs2"]"#) == true
        @MainActor func showEditor(_ server: MCPServerEdit) {
          screen.show(
            MCPServerEditorSheet(
              server: server, taken: [], save: { saved.value.append($0) }, cancel: {}
            ).makeView(in: .init()))
        }
        showEditor(MCPServerEdit(name: "tool", isNew: true))
        try screen.choose("Command", inPopUp: try screen.firstPopUp())
        for (ph, val) in [("npx", "uvx"), ("-y @scope/server", "-q docs-mcp")] {
          try screen.fill(ph, val)
        }
        try screen.clickButton(at: screen.buttonFrames.count - 3)
        let value = try screen.firstSecure()
        let rowY = value.convert(value.bounds, to: screen.activeWindow.contentView).midY
        let name = try #require(
          screen.textFields.first {
            abs($0.convert($0.bounds, to: screen.activeWindow.contentView).midY - rowY) < 8
          })
        try screen.replaceText(in: name, with: "API_TOKEN")
        try screen.replaceText(in: value, with: "secret")
        try screen.clickLastButton()
        let edit = try #require(saved.value.first)
        showEditor(
          MCPServerEdit(
            name: "docs", originalName: "docs", isNew: false, url: "https://docs.test",
            credentials: [MCPCredentialEdit(name: "AUTH", existing: true)]))
        let locked =
          screen.textFields.first?.isEnabled == false && screen.popUps.first?.isEnabled == false
        try screen.choose("Replace", inPopUp: try #require(screen.popUps.last))
        let hasSecure = screen.secureFields.count == 1
        for (choice, shown) in [("Remove", "Removed"), ("Keep", "Stored")] {
          try screen.choose(choice, inPopUp: try #require(screen.popUps.last))
          try screen.expectShows(shown)
        }
        let editorOK =
          addSheet && added && editOpen && editClosed && mcpEdited && edit.transport == "stdio"
          && edit.command == "uvx" && edit.arguments == "-q docs-mcp"
          && edit.credentials.map(\.name) == ["API_TOKEN"]
          && edit.credentials.map(\.action) == [.replace] && locked && hasSecure
        #expect(editorOK)
      }
    }
  }
#endif
