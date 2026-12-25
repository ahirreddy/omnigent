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
    private func serverState(
      panes: [ServerSettingsPane] = ServerSettingsPane.allCases,
      _ edit: (inout ServerSettingsViewState) -> Void = { _ in }
    ) -> ServerSettingsViewState {
      var state = ServerSettingsViewState(
        servers: [
          .init(id: "one", name: "One", url: "https://one.test"),
          .init(id: "two", name: "Two", url: "https://two.test"),
        ], panes: panes)
      state.harnesses = [
        .init(id: "codex", name: "Codex", harness: "codex", isEnabled: true, note: "Set up")
      ]
      edit(&state)
      return state
    }
    private func serverView(
      _ state: ServerSettingsViewState, server: EditedValue<String?>,
      pane: EditedValue<ServerSettingsPane?>? = nil, actions: ServerSettingsActions,
      hosted: @escaping @MainActor (ServerSettingsPane) -> NSView? = { _ in nil }
    ) -> NSView {
      pane.map {
        ServerSettingsView(
          state: state, selectedServer: server.binding, selectedPane: $0.binding,
          actions: actions, hostedPane: hosted
        ).makeView()
      }
        ?? ServerSettingsView(state: state, selectedServer: server.binding, actions: actions)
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
        ) -> UIStep {
          .act { scr in
            if let next { pane.value = next }
            scr.show(
              serverView(state, server: server, pane: pane, actions: actions, hosted: hosted))
            try await scr.letTasksRun()
          }
        }
        try await screen.drive(
          .tasks,
          .act { scr in
            let shown = try scr.shownText()
            #expect(
              shown.contains("Admin") && shown.contains("Customize")
                && log.entries == ["load account"]
                && ServerSettingsPane.allCases.allSatisfy { shown.contains($0.title) })
            let list = try #require(scr.list)
            let mcpRow = try (0..<list.numberOfRows).first { row in
              try list.rowView(atRow: row, makeIfNecessary: false).map {
                try scr.shownText(under: $0).contains(ServerSettingsPane.mcp.title)
              } ?? false
            }
            try scr.click(try scr.center(ofRow: try #require(mcpRow)))
            for _ in 0..<40 where log.entries.count < 2 { try await scr.letTasksRun() }
          }, .has("No MCP services."), .exp(log.entries == ["load account", "load mcp"]),
          show(serverState(panes: [.git, .mcp]), to: .members),
          .exp(log.entries.last == "load git"), .not("Admin"), show(serverState(), to: .git),
          .act {
            try $0.choose(
              "Two", inPopUp: try $0.view(NSPopUpButton.self, id: "server-settings-picker"))
          }, .tasks,
          .exp(server.value == "two" && log.entries.suffix(2) == ["load git", "load git"]),
          show(serverState(panes: [])), .has("Sign in to a server to see its settings."))
        for (instructions, expected): (TitleInstructionsState, [String]) in [
          (.ready(saved: "Use French.", maxChars: 4000), ["11 / 4000 characters", "Clear"]),
          (.ready(saved: "Too long", maxChars: 3), ["8 / 3 characters \u{2014} shorten to save"]),
          (.failed, ["Couldn't load your title instructions.", "Retry"]),
        ] {
          try await screen.drive(
            show(
              serverState(panes: [.sessions]) { $0.titleInstructions = instructions }, to: .sessions
            ), .see(expected, hidden: []))
        }
        try await screen.drive(
          show(serverState(), to: .harnesses), .has("Set up"), .swi(0),
          .exp(log.entries.contains("harness codex false")),
          show(serverState(panes: [.harnesses]) { $0.isSaving = true }), .swi(0),
          .exp(log.entries.count { $0.hasPrefix("harness") } == 1),
          show(
            serverState(panes: [.git]) { $0.errorMessage = "The server is unreachable" }, to: .git),
          .has("The server is unreachable", "Worktrees"),
          show(serverState()) { $0 == .git ? NSTextField(labelWithString: "Host's own Git") : nil },
          .see(["Host's own Git"], hidden: ["Worktrees"]))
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
        return .init(url: "https://x.dev/register/abc", expiresAt: nil, isAdmin: false)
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
      var refused = ServerSettingsActions()
      refused.changePassword = { _, _ in false }
      try await withSlot(
        formRoot(MembersPane(members: [member], now: now, actions: actions)), width: 800,
        height: 800
      ) { screen in
        @MainActor func form<Pane: SettingsContent>(_ pane: Pane) -> UIStep {
          .act {
            SystemSideEffects.reset()
            $0.show(formRoot(pane))
          }
        }
        @MainActor func fill(_ vals: [String]) -> UIStep {
          .act { scr in
            try #require(scr.secureFields.count == 3)
            for (field, val) in zip(scr.secureFields, vals) {
              try scr.replaceText(in: field, with: val)
            }
          }
        }
        let menu = try screen.button("settings.member-actions")
        try await screen.drive(
          .alr(.alertFirstButtonReturn), .act { try $0.choose("Remove\u{2026}", inPopUp: menu) },
          .exp(SystemSideEffects.record.alertMessages == ["Remove ada?"] && log.entries.isEmpty),
          .alr(.alertSecondButtonReturn),
          .act {
            for item in ["Remove\u{2026}", "Reset Password\u{2026}"] {
              try $0.choose(item, inPopUp: menu)
            }
          }, .tasks,
          .exp(log.take() == ["remove ada", "reset ada"] && copiedText() == "new-secret"),
          form(MembersPane(members: [], actions: actions)), .ctl(0), .sht(), .btn(0, 2), .tasks,
          .exp(log.take() == ["invite admin=true"]), .has("https://x.dev/register/abc"), .btn(0),
          .exp(copiedText() == "https://x.dev/register/abc"), .btn(1), .sht(false),
          form(
            AccountSettingsPane(
              account: .init(userID: "ada@example.com", isAdmin: true), actions: actions)),
          .has("Administrator"), .exp(screen.secureFields.isEmpty),
          .alr(.alertFirstButtonReturn), .ctl(0), .exp(log.entries.last != "out"),
          .alr(.alertSecondButtonReturn), .ctl(0), .exp(log.entries.last == "out"),
          form(ChangePasswordPane(actions: actions)), fill(["old", "new", "other"]),
          .has("The new passwords don't match."), .exp(screen.controlFrames.isEmpty),
          fill(["old", "new", "new"]),
          .act { scr in
            let btn = try #require(scr.controlFrames.first)
            for _ in 0..<2 {
              try scr.click(btn.center)
              try await scr.letTasksRun()
            }
          }, .exp(log.entries.count { $0 == "change old new" } == 1), .act { _ in gate.open() },
          .tasks, .exp(screen.secureFields.allSatisfy { $0.stringValue.isEmpty }),
          .has("Password changed"), form(ChangePasswordPane(actions: refused)),
          fill(["old", "new", "new"]), .ctl(0), .tasks,
          .exp(screen.secureFields[0].stringValue == "old"), .not("Password changed"))
      }
    }

    @Test func policiesListAndTemplates() async throws {
      let log = log
      var actions = ServerSettingsActions()
      actions.setPolicyEnabled = { log.record("enabled \($0.stableID) \($1)") }
      actions.deletePolicy = { log.record("delete \($0.stableID)") }
      actions.addPolicy = { tmpl, name, vals in
        log.record(
          "add \(tmpl.id) [\(name)] \(vals.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })"
        )
        return true
      }
      let rows = [
        ServerSettingRow(id: "p1", name: "One", detail: "First"),
        .init(id: "p2", name: "Managed", isReadOnly: true),
      ]
      let template = PolicyTemplate(
        id: "kinds", name: "Budget", detail: "Limits spend", suggestedName: "budget-1",
        params: [
          .init(id: "flag", kind: .boolean, detail: "A switch", defaultValue: "false"),
          .init(id: "pick", kind: .choice, options: ["x", "y"]),
          .init(id: "many", kind: .multiChoice, options: ["m", "n"]),
          .init(id: "list", kind: .list), .init(id: "object", kind: .object),
        ])
      try await withSlot(
        PoliciesPane(policies: rows, actions: actions).makeView(in: .init()), width: 800,
        height: 800
      ) { screen in
        let del = try #require(
          screen.views(NSButton.self).first { $0.accessibilityLabel() == "Delete One" })
        try await screen.drive(
          .act { scr in
            for label in ["One", "Managed"] {
              try scr.click(try #require(scr.switches.first { $0.accessibilityLabel() == label }))
            }
          }, .exp(log.take() == ["enabled p1 false"]),
          .alr(.alertFirstButtonReturn), .act { try $0.click(del) }, .exp(log.take().isEmpty),
          .alr(.alertSecondButtonReturn), .act { try $0.click(del) },
          .exp(log.take() == ["delete p1"]),
          .show(formRoot(PoliciesPane(policies: [], templates: [template], actions: actions))),
          .ctl(0), .sht(), .btn(0), .slp(0.2), .fld("   "), .exp(screen.buttonFrames.count == 2),
          .fld(" kept "),
          .act { for idx in [0, 1] { try $0.set($0.switches[idx], isOn: true) } }, .pick("y"),
          .fill("JSON object", #"{"k":1}"#), .fill("Comma-separated", "a, b"), .btn(2), .tasks,
          .sht(false),
          .exp(
            ["[kept]", "flag=true", "pick=y", "many=m", #""list=a, b""#].allSatisfy(
              (try #require(log.entries.last)).contains)))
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
      func sharingView(mode: String = "on", isPublic: Bool = true, editable: Bool = true) -> NSView
      {
        SharingPane(
          sharing: .init(
            SharingSettingsRecord(
              mode: mode, modeEditable: editable,
              modeOptions: ["on", "read_only", "restricted_read_only", "off"],
              publicSharing: isPublic, publicSharingEditable: editable, publicMaxLevel: "read",
              publicMaxLevelEditable: editable, publicMaxLevelOptions: ["read", "edit"],
              defaultPublicSessions: "off", defaultPublicSessionsEditable: editable,
              defaultPublicSessionsOptions: ["off", "all"])), actions: actions
        ).makeView(in: .init())
      }
      try await withSlot(
        formRoot(
          MCPPane(
            services: [.init(id: "docs", name: "Docs", isConnected: false, acceptsToken: true)],
            actions: actions, errorMessage: "Bad token")), width: 800, height: 800
      ) { screen in
        try await screen.drive(
          .ctl(0), .sht(), .exp(screen.buttonFrames.count == 1), .sec(" bad "), .btn(1), .tasks,
          .exp(screen.window.attachedSheet != nil), .has("Bad token"),
          .act { _ in connects.value = true }, .sec(" secret "), .not("Bad token"), .btn(1), .tasks,
          .sht(false), .exp(log.take() == ["connect docs [bad]", "connect docs [secret]"]),
          .show(
            formRoot(
              MCPPane(
                services: [
                  .init(
                    id: "docs", name: "Docs", detail: "The docs", isConnected: true, tools: ["a"],
                    canDisconnect: true)
                ], actions: actions))), .ctl(0), .tasks, .has("3 tools OK"), .ctl(1),
          .not("3 tools OK"),
          .show(
            formRoot(
              IntegrationsPane(
                connections: [
                  .init(id: "gh", name: "GitHub", isConnected: true, account: "ada"),
                  .init(id: "cloud", name: "Acme Cloud", isConnected: false),
                ], actions: actions))), .ctl(0, 1),
          .exp(
            log.take() == [
              "test docs", "disconnect docs", "provider-off gh", "browser integrations",
            ]),
          .show(sharingView()), .pop("Off", "Anyone can share"), .swi(0), .pop("Edit", "Read"),
          .pop("All sessions", "Off"),
          .exp(
            log.take() == [
              "\(SharingChange.mode("off"))", "\(SharingChange.publicSharing(false))",
              "\(SharingChange.publicLevel("edit"))", "\(SharingChange.defaultPublic("all"))",
            ]), .show(sharingView(mode: "off")),
          .exp(
            !(try screen.firstSwitch()).isEnabled
              && (try screen.firstSwitch() as? NSSwitch)?.state == .off),
          .show(sharingView(isPublic: false)),
          .exp(screen.popUps.first { $0.title == "Off" }?.isEnabled == false),
          .show(sharingView(editable: false)), .has("Managed by this deployment"),
          .exp(screen.popUps.allSatisfy { !$0.isEnabled }))
      }
    }

    @Test func archivedSessionsPane() async throws {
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
        sessions: [SessionSummary] = defaultSessions, hasMore: Bool = false,
        projects: [SettingChoice] = []
      ) -> NSView {
        formRoot(
          ArchivedSessionsPane(
            sessions: sessions, info: info, projects: projects, hasMore: hasMore, actions: actions))
      }
      @MainActor func arc(_ idx: Int, alert: NSApplication.ModalResponse? = nil) -> UIStep {
        .act { scr in
          if let alert { SystemSideEffects.answer(alert: alert) }
          let frames = scr.archiveButtonFrames
          try #require(frames.indices.contains(idx))
          try scr.click(frames[idx].center)
        }
      }
      try await withSlot(pane(), width: 800, height: 800) { screen in
        try await screen.drive(
          .exp(screen.archiveButtonFrames.count == 6), arc(2),
          .exp(log.take() == ["unarchive [\"mine\"]", "open mine"]),
          arc(3, alert: .alertFirstButtonReturn),
          .exp(
            SystemSideEffects.record.alertMessages == ["Delete 1 session?"] && log.entries.isEmpty),
          arc(3, alert: .alertSecondButtonReturn), .exp(log.take() == ["delete [\"mine\"]"]),
          arc(0),
          .has("2 selected"), arc(2, alert: .alertSecondButtonReturn),
          .exp(log.take() == ["delete [\"mine\"]"]), .has("1 selected"), arc(1),
          .exp(log.take() == ["unarchive [\"theirs\"]"]), .has("Select all"),
          .act { _ in SystemSideEffects.reset() },
          .show(
            pane(
              hasMore: true,
              projects: [.init(id: "p1", title: "One"), .init(id: "p2", title: "Two")])),
          .pick("After 30 days"), .exp(store.string(forKey: ArchivedRetention.key) == "30"),
          .has("1 session on loaded pages past the 30-day retention"),
          arc(0, alert: .alertSecondButtonReturn), .exp(log.take() == ["delete [\"mine\"]"]),
          .pick("Never"), .exp(store.string(forKey: ArchivedRetention.key) == nil), arc(0),
          .popLast("Two"), .exp(log.take() == ["project Two"]),
          .see(["Their session", "1 selected"], hidden: ["My session"]), arc(1),
          .exp(log.take() == ["unarchive [\"theirs\"]"]), .show(pane(sessions: [], hasMore: true)),
          .has("No archived sessions on this page."), arc(0), .exp(log.take() == ["more"]))
      }
    }
  }

  @MainActor @Suite("Harnesses and custom agents settings", .serialized)
  struct SettingsHarnessesAndAgentsTests {
    private let log = ActionLog()
    private let store: UserDefaults
    init() throws { store = try makeScratchDefaults("settings-harnesses") }

    @Test func harnessListDetailFixAndSetupSheets() async throws {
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
      let detailState = HarnessDetailState(
        harness: "codex", name: "Codex", hostName: "Mac", status: "Needs sign-in",
        warning: .init(message: "Out of date", action: "Update"), credentialLabel: "ChatGPT",
        credentialDescription: "Signed out", credentialWarning: true,
        credentialAction: "Sign In Again", notice: "Updated to 1.2",
        startup: .loaded(
          .init(
            command: "/bin/codex", found: false, source: "From the host.", listsEnvironment: true,
            environment: [.init(name: "TOKEN", value: "abc")], environmentNote: "Inherited",
            arguments: ["--flag"], argumentsNote: "")))
      var withCatalog = detailState
      var catalog = HarnessCatalogState()
      catalog.servers = [.init(id: "s", title: "GitHub", detail: "api.example.com", isOff: true)]
      catalog.skills = [.init(name: "review", title: "review", description: "Review a diff")]
      withCatalog.catalog = catalog
      var withSkill = withCatalog
      withSkill.skillPage = .init(
        name: "toolkit:lint", backTitle: "toolkit", description: "Lint", content: "Run linter.",
        truncated: true)
      func detView(_ st: HarnessDetailState) -> NSView {
        HarnessDetailView(state: st, actions: detailActions).makeView()
      }
      try await withSlot(
        settingsFormRoot(
          store: store, HarnessesSettingsSection(state: listState, actions: listActions)),
        width: 800, height: 800
      ) { screen in
        try await screen.drive(
          .exp(try screen.titles(inPopUp: try screen.firstPopUp()) == ["Mac", "Old (offline)"]),
          .pick("Old (offline)"), .allBtns,
          .exp(log.take() == ["host old", "refresh", "open codex", "setup claude", "open claude"]),
          .seg(1), .see(["Codex"], hidden: ["Claude Code"]), .seg(0), .fld("anthropic"),
          .see(["Claude Code"], hidden: ["Codex"]), .fld("zzz"),
          .has("No harnesses match \u{201C}zzz\u{201D}."), .show(detView(detailState)), .allBtns,
          .exp(log.take() == ["back", "warning", "credential"]),
          .has("/bin/codex", "Executable not found."), .show(detView(withCatalog)),
          .see(["GitHub"], hidden: ["Signed out"]), .show(detView(withSkill)),
          .has("toolkit:lint", "Contents truncated (256 KiB limit)."), .btn(0),
          .exp(log.take() == ["close skill"]))
      }
    }

    @Test func harnessFixAndSetupSheets() async throws {
      let log = log
      let fixActions = HarnessFixActions(
        confirmSwitch: { log.record("switch \($0 ?? "nil")") }, checkAgain: log.tap("check"),
        retry: log.tap("retry"), continueSetup: log.tap("continue"), close: log.tap("close"))
      let setupActions = HarnessSetupActions(
        install: log.tap("install"), saveCredential: log.tap("save"),
        credentialFormOpened: log.tap("opened"), close: log.tap("close"))
      func step(_ id: String, _ ctrl: HarnessSetupStepState.Control, login: String? = nil)
        -> HarnessSetupStepState
      {
        .init(
          id: id, title: "Step \(id)", detail: "Detail \(id)", status: .todo, control: ctrl,
          loginCommand: login)
      }
      let (link, slot) = (try reqURL("https://example.com/device"), ViewSlot(NSView()))
      try await withWindow(NSView(), width: 800, height: 700) { screen in
        NativeViewContext(view: screen.host).presentSheet("Settings", showsDone: false) { _ in slot
        }
        screen.settle(0.3)
        @MainActor func fix(_ phase: HarnessFixSheetState.Phase) -> UIStep {
          .act {
            slot.show(
              HarnessFixSheet(
                state: .init(title: "Switch Account", hostName: "Mac", phase: phase),
                actions: fixActions
              ).makeView(), on: $0)
          }
        }
        @MainActor func setup(_ steps: [HarnessSetupStepState], adoptable: String? = nil) -> UIStep
        {
          .act {
            slot.show(
              HarnessSetupSheet(
                state: .init(
                  name: "Codex", hostName: "Mac", steps: steps, adoptableSource: adoptable),
                actions: setupActions
              ).makeView(), on: $0)
          }
        }
        for (phase, email, copied, tail): (HarnessFixSheetState.Phase, String?, String?, [String])
          in [
            (
              .confirmSwitch(account: "ada@example.com", asksForEmail: true), " bob@example.com ",
              nil, ["close", "switch bob@example.com"]
            ),
            (
              .runCommand(command: "codex login", hint: "Hint", stillNotReady: true), nil,
              "codex login", ["close", "check"]
            ),
            (.failed("The host refused"), nil, nil, ["close", "retry"]),
          ]
        {
          try await screen.drive(
            fix(phase), .act { if let email { try $0.fillField(email) } }, .allBtns,
            .exp((copied == nil || copiedText() == copied) && log.take().suffix(2) == tail))
        }
        try await screen.drive(
          fix(.deviceCode(link: link, code: "ABCD-1234", expiresAt: .now.addingTimeInterval(90))),
          .btn(0, 2),
          .exp(SystemSideEffects.record.openedURLs == [link] && copiedText() == "ABCD-1234"),
          setup([step("i", .install), step("c", .command("codex trust ."))]), .btn(0, 1),
          .exp(log.take() == ["install"] && copiedText() == "codex trust ."),
          setup(
            [step("k", .credential(enabled: true), login: "codex login")],
            adoptable: "~/.codex/auth.json"),
          .btn(0), .slp(0.1), .btn(1),
          .exp(log.take().suffix(2) == ["opened", "save \(HarnessCredentialChoice.adopt)"]),
          setup([step("k", .credential(enabled: true))]), .btn(0), .slp(0.1), .sec(" sk-1 "), .ret,
          .exp(log.entries.last == "save \(HarnessCredentialChoice.apiKey("sk-1"))"),
          .fld(" https://proxy.test "),
          .act { try $0.replaceText(in: try #require($0.secureFields.last), with: " gk ") }, .ret,
          .exp(
            log.entries.last
              == "save \(HarnessCredentialChoice.gateway(baseURL: "https://proxy.test", apiKey: "gk"))"
          ))
      }
    }

    private var customAgentActions: CustomAgentsSettingsActions {
      let log = log
      return .init(
        create: log.tap("create"), edit: { log.record("edit \($0.id)") },
        save: { form in
          log.record(
            "save \(form.description) \(form.model) \(form.harness) \(form.instructions) removed=\(form.removedMCPServers.sorted()) edits=\(form.mcpEdits.keys.sorted())"
          )
        }, remove: { log.record("remove \($0) \($1)") }, closeEditor: log.tap("close"))
    }
    private var customAgentForm: CustomAgentConfigForm {
      .init(
        id: "mine", name: "Mine", description: "Old", instructions: "Do", model: "m1",
        harness: "codex",
        mcpServers: [
          .init(
            id: "docs", summary: "http \u{00B7} https://docs.test", isEditable: true,
            edit: .init(name: "docs", originalName: "docs", isNew: false, url: "https://docs.test")),
          .init(id: "managed", summary: "stdio", isEditable: false),
        ])
    }

    @Test func customAgentsListEditorAndMCPSheets() async throws {
      func row(_ id: String, desc: String? = nil) -> CustomAgentRow {
        .init(
          id: id, name: "Agent \(id)", description: desc, harness: "codex",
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
      func editor(_ srv: MCPServerEdit) -> NSView {
        MCPServerEditorSheet(server: srv, taken: [], save: { saved.value.append($0) }, cancel: {})
          .makeView(in: .init())
      }
      try await withSlot(
        section(.init(serverAgents: [row("server", desc: "Finds bugs")], myAgents: [row("mine")])),
        width: 800, height: 1_000
      ) { screen in
        try await screen.drive(
          .btn(0, 1), .exp(log.take() == ["create", "edit mine"]),
          .act { try $0.replaceText(in: try $0.firstSearch(), with: "bugs") },
          .see(["Agent server"], hidden: ["Agent mine"]),
          .act { scr in
            try scr.replaceText(in: try scr.firstSearch(), with: "")
            let btn = try #require(scr.buttonFrames.last)
            let menu = try #require(try scr.contextMenu(at: CGPoint(x: 60, y: btn.midY - 6)))
            SystemSideEffects.answer(alert: .alertSecondButtonReturn)
            try scr.choose("Delete\u{2026}", in: menu)
          }, .exp(log.take() == ["remove mine false"]), .show(section(state)),
          .act { scr in
            let view = try #require(scr.views(NSTextView.self).first { $0.isEditable })
            try scr.click(view)
            view.selectAll(nil)
          }, .type("Review"), .fld("New"),
          .act { try $0.replaceText(in: try #require($0.textFields.last), with: "m2") },
          .pick("Claude"), .btn(3), .has("Keep"), .lastBtn,
          .exp(log.take() == [#"save New m2 claude Review removed=["docs"] edits=[]"#]),
          .alr(.alertSecondButtonReturn), .btn(3), .exp(log.take() == ["remove mine false"]),
          .has("2 sessions use it"), .btn(1), .exp(log.take() == ["remove mine true"]),
          .show(section(.init(editing: empty))), .btn(1),
          .exp(try MainLoop.settle(until: { try screen.shows("Add MCP Server") })), .fld("wiki"),
          .act {
            try $0.replaceText(
              in: try #require($0.textFields.dropFirst().first), with: "https://w.test")
          }, .lastBtn, .sht(false), .has("wiki"), .btn(2), .sht(), .fld("docs2"), .lastBtn,
          .sht(false), .see(["docs2"], hidden: ["wiki"]), .lastBtn,
          .exp(log.entries.last?.contains(#"edits=["docs2"]"#) == true),
          .show(editor(.init(name: "tool", isNew: true))), .pick("Command"), .fill("npx", "uvx"),
          .fill("-y @scope/server", "-q docs-mcp"),
          .act { scr in
            try scr.clickButton(at: scr.buttonFrames.count - 3)
            let val = try scr.firstSecure()
            let rowY = val.convert(val.bounds, to: scr.activeWindow.contentView).midY
            let name = try #require(
              scr.textFields.first {
                abs($0.convert($0.bounds, to: scr.activeWindow.contentView).midY - rowY) < 8
              })
            try scr.replaceText(in: name, with: "API_TOKEN")
            try scr.replaceText(in: val, with: "secret")
          }, .lastBtn,
          .exp(
            saved.value.first?.transport == "stdio" && saved.value.first?.command == "uvx"
              && saved.value.first?.arguments == "-q docs-mcp"
              && saved.value.first?.credentials.map(\.name) == ["API_TOKEN"]
              && saved.value.first?.credentials.map(\.action) == [.replace]),
          .show(
            editor(
              .init(
                name: "docs", originalName: "docs", isNew: false, url: "https://docs.test",
                credentials: [.init(name: "AUTH", existing: true)]))),
          .exp(
            screen.textFields.first?.isEnabled == false && screen.popUps.first?.isEnabled == false),
          .popLast("Replace"), .exp(screen.secureFields.count == 1), .popLast("Remove"),
          .has("Removed"), .popLast("Keep"), .has("Stored"))
      }
    }
  }
#endif
