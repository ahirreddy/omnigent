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

  private typealias SrvSt = ServerSettingsViewState
  private typealias SrvPane = ServerSettingsPane
  private typealias SrvActs = ServerSettingsActions
  private typealias HFix = HarnessFixSheetState
  private typealias HStep = HarnessSetupStepState
  private typealias AgentSt = CustomAgentsSettingsState
  extension OffscreenWindow {
    fileprivate var archiveButtonFrames: [CGRect] {
      buttonFrames { view in unsafe view is NSButton && view.superview is MacArchiveSessionCell }
    }
  }
  @MainActor @Suite("Server settings window and admin panes", .serialized)
  struct SettingsServerAdminTests {
    private let log = ActionLog()
    private let store: UserDefaults
    init() throws { store = try makeDefs("settings-server") }
    private func srvState(
      panes: [SrvPane] = SrvPane.allCases, _ edit: (inout SrvSt) -> Void = { _ in }
    ) -> SrvSt {
      var cur = SrvSt(
        servers: [
          .init(id: "one", name: "One", url: "https://one.test"),
          .init(id: "two", name: "Two", url: "https://two.test"),
        ], panes: panes)
      cur.harnesses = [
        .init(id: "codex", name: "Codex", harness: "codex", isEnabled: true, note: "Set up")
      ]
      edit(&cur)
      return cur
    }
    private func srvView(
      _ state: SrvSt, server: Val<String?>, pane: Val<SrvPane?>? = nil, actions: SrvActs,
      hosted: @escaping @MainActor (SrvPane) -> NSView? = { _ in nil }
    ) -> NSView {
      pane.map {
        ServerSettingsView(
          state: state, selectedServer: server.binding, selectedPane: $0.binding, actions: actions,
          hostedPane: hosted
        ).makeView()
      }
        ?? ServerSettingsView(state: state, selectedServer: server.binding, actions: actions)
        .makeView()
    }
    private func formRoot<Pane: SettingsContent>(_ pane: Pane) -> NSView {
      settingsFormRoot(store: store, pane)
    }
    @Test func serverSettingsWindowMembersPoliciesAndAdminPanes() async throws {
      let (gate, connects, log) = (AsyncGate(), Val(false), log)
      var acts = SrvActs()
      (acts.load, acts.setHarnessEnabled, acts.saveTitleInstructions) = (
        { log.add("load \($0.rawValue)") }, { log.add("harness \($0.id) \($1)") }, { _ in true }
      )
      (
        acts.resetPassword, acts.removeMember, acts.invite, acts.signOut, acts.setPolicyEnabled,
        acts.deletePolicy
      ) = (
        { val in also({ log.add("reset \(val.id)") }, "new-secret") },
        { log.add("remove \($0.id)") },
        { admin in
          also(
            { log.add("invite admin=\(admin)") },
            .init(url: "https://x.dev/register/abc", expiresAt: nil, isAdmin: false))
        }, log.tap("out"), { log.add("enabled \($0.stableID) \($1)") },
        { log.add("delete \($0.stableID)") }
      )
      acts.changePassword = { old, new in
        _ = (log.add("change \(old) \(new)"), await gate.wait())
        return true
      }
      acts.addPolicy = { tmpl, name, vals in
        also(
          { log.add("add \(tmpl.id) [\(name)] \(vals["flag"] ?? "") \(vals["pick"] ?? "")") }, true)
      }
      (
        acts.connectMCP, acts.disconnectMCP, acts.testMCP, acts.openInBrowser,
        acts.disconnectProvider, acts.changeSharing, acts.unarchive, acts.delete, acts.openSession,
        acts.loadMoreArchived, acts.selectArchiveProject
      ) = (
        { val, arg in also({ log.add("connect \(val.id) [\(arg)]") }, connects.value) },
        { log.add("disconnect \($0.id)") },
        { val in also({ log.add("test \(val.id)") }, "3 tools OK") },
        { log.add("browser \($0.rawValue)") }, { log.add("provider-off \($0.id)") },
        { log.add("\($0)") }, { log.add("unarchive \($0.sorted())") },
        { log.add("delete \($0.sorted())") }, log.tap("open"), log.tap("more"),
        { log.add("project \($0?.title ?? "All")") }
      )
      let (server, pane) = (Val<String?>("one"), Val<SrvPane?>(nil))
      try await withSlot(
        srvView(srvState(), server: server, actions: acts), width: 900, height: 800
      ) { scr in
        @MainActor func show(
          _ state: SrvSt, to next: SrvPane? = nil,
          hosted: @escaping @MainActor (SrvPane) -> NSView? = { _ in nil }
        ) -> UIStep {
          .act {
            if let next { pane.value = next }
            $0.show(srvView(state, server: server, pane: pane, actions: acts, hosted: hosted))
            try await $0.letTasksRun()
          }
        }
        try await scr.drive(
          .tasks,
          .act { win in
            try win.click(win.center(ofRow: win.rowIndex(containing: SrvPane.mcp.title)))
            for _ in 0..<40 where log.entries.count < 2 { try await win.letTasksRun() }
          }, .has("No MCP services."), .exp(log.take() == ["load account", "load mcp"]),
          show(srvState(panes: [.git, .mcp]), to: .members), .not("Admin"),
          show(srvState(), to: .git),
          .act {
            try $0.choose("Two", inPopUp: $0.view(NSPopUpButton.self, id: "server-settings-picker"))
          }, .tasks, .exp(server.value == "two"), show(srvState(panes: [])),
          .has("Sign in to a server to see its settings."),
          show(
            srvState(panes: [.sessions]) {
              $0.titleInstructions = .ready(saved: "Use French.", maxChars: 4000)
            }, to: .sessions), .has("11 / 4000 characters"),
          show(srvState(), to: .harnesses), .swi(0),
          .exp(log.entries.contains("harness codex false")),
          show(srvState()) { $0 == .git ? lbl("Host's own Git") : nil },
          .see(["Host's own Git"], hidden: ["Worktrees"]))
        _ = log.take()
        let now = epoch(1_700_000_000)
        let member = ServerMemberRecord(
          id: "ada", isAdmin: true, createdAt: nil, lastLoginAt: Int64(now.timeIntervalSince1970),
          hasPassword: true)
        let tmpl = PolicyTemplate(
          id: "kinds", name: "Budget", detail: "Limits", suggestedName: "budget-1",
          params: [
            .init(id: "flag", kind: .boolean, defaultValue: "false"),
            .init(id: "pick", kind: .choice, options: ["x", "y"]),
          ])
        @MainActor func form<Pane: SettingsContent>(_ pane: Pane) -> UIStep {
          .act { _ = (Side.reset(), $0.show(formRoot(pane))) }
        }
        try await scr.drive(
          form(MembersPane(members: [member], now: now, actions: acts)), .alr2,
          .act {
            let menu = try $0.button("settings.member-actions")
            for item in ["Remove\u{2026}", "Reset Password\u{2026}"] {
              try $0.choose(item, inPopUp: menu)
            }
          }, .tasks,
          .exp(log.take() == ["remove ada", "reset ada"] && copiedText() == "new-secret"),
          form(MembersPane(members: [], actions: acts)), .ctl(0), .sht(), .btn(0, 2), .tasks,
          log.got(["invite admin=true"]), .btn(1), .sht(false),
          form(
            AccountSettingsPane(
              account: .init(userID: "ada@example.com", isAdmin: true), actions: acts)), .alr2,
          .ctl(0), .exp(log.last == "out"), form(ChangePasswordPane(actions: acts)),
          .act { win in
            for (fld, val) in zip(win.secureFields, ["old", "new", "new"]) {
              try win.replaceText(in: fld, with: val)
            }
          }, .ctl(0), .tasks, .run { gate.open() }, .tasks, .has("Password changed"),
          .show(
            PoliciesPane(
              policies: [
                .init(id: "p1", name: "One"), .init(id: "p2", name: "Managed", isReadOnly: true),
              ], actions: acts
            ).makeView(in: Ctx())),
          .act { win in
            try win.click(req(win.switches.first { $0.axLbl == "One" }))
            Side.answer(alert: .alertSecondButtonReturn)
            try win.click(req(win.views(NSButton.self).first { $0.axLbl == "Delete One" }))
          }, .exp(log.take().suffix(2) == ["enabled p1 false", "delete p1"]),
          form(PoliciesPane(policies: [], templates: [tmpl], actions: acts)), .ctl(0), .sht(),
          .fld(" kept "), .act { try $0.set($0.switches[0], isOn: true) }, .pick("y"), .btn(2),
          .tasks, .sht(false), .exp(log.last == "add kinds [kept] true y"))
        let ts = Int64(Date.now.timeIntervalSince1970)
        let archBase = [
          SessionSummary(id: "mine", title: "My session", updatedAt: ts),
          SessionSummary(id: "theirs", title: "Their session", updatedAt: ts),
        ]
        let archInfo = [
          "mine": ArchivedSessionInfo(
            projectID: "p1", archivedAt: ts - 40 * 86_400, canDelete: true),
          "theirs": ArchivedSessionInfo(
            projectID: "p2", archivedAt: ts - 40 * 86_400, canDelete: false),
        ]
        try await scr.drive(
          form(
            MCPPane(
              services: [.init(id: "docs", name: "Docs", isConnected: false, acceptsToken: true)],
              actions: acts, errorMessage: "Bad token")), .ctl(0), .sht(), .sec(" bad "), .btn(1),
          .tasks, .has("Bad token"), .run { connects.value = true }, .sec(" secret "), .btn(1),
          .tasks, .sht(false), log.got(["connect docs [bad]", "connect docs [secret]"]),
          form(
            MCPPane(
              services: [
                .init(
                  id: "docs", name: "Docs", isConnected: true, tools: ["a"], canDisconnect: true)
              ], actions: acts)), .ctl(0), .tasks, .has("3 tools OK"), .ctl(1),
          form(
            IntegrationsPane(
              connections: [
                .init(id: "gh", name: "GitHub", isConnected: true, account: "ada"),
                .init(id: "cloud", name: "Acme Cloud", isConnected: false),
              ], actions: acts)), .ctl(0, 1),
          log.got(["test docs", "disconnect docs", "provider-off gh", "browser integrations"]),
          .show(
            SharingPane(
              sharing: .init(
                SharingSettingsRecord(
                  mode: "on", modeEditable: true, modeOptions: ["on", "off"], publicSharing: true,
                  publicSharingEditable: true, publicMaxLevel: "read", publicMaxLevelEditable: true,
                  publicMaxLevelOptions: ["read", "edit"], defaultPublicSessions: "off",
                  defaultPublicSessionsEditable: true, defaultPublicSessionsOptions: ["off", "all"])
              ), actions: acts
            ).makeView(in: Ctx())), .pop("Off", "Anyone can share"), .swi(0),
          log.got(["\(SharingChange.mode("off"))", "\(SharingChange.publicSharing(false))"]),
          form(
            ArchivedSessionsPane(
              sessions: archBase, info: archInfo,
              projects: [.init(id: "p1", title: "One"), .init(id: "p2", title: "Two")],
              hasMore: true, actions: acts)),
          .act { try $0.click($0.archiveButtonFrames[2].center) },
          log.got(["unarchive [\"mine\"]", "open mine"]), .pick("After 30 days"),
          .exp(store.string(forKey: ArchivedRetention.key) == "30"), .popLast("Two"),
          log.got(["project Two"]), .see(["Their session"], hidden: ["My session"]))
      }
    }
  }
  @MainActor @Suite("Harnesses and custom agents settings", .serialized)
  struct SettingsHarnessesAndAgentsTests {
    private let log = ActionLog()
    private let store: UserDefaults
    init() throws { store = try makeDefs("settings-harnesses") }
    @Test func harnessesAndCustomAgentsFlows() async throws {
      let log = log
      let listActs = HarnessesSettingsActions(
        selectHost: log.tap("host"), setUp: { log.add("setup \($0.id)") },
        refresh: log.tap("refresh"), open: { log.add("open \($0.id)") })
      let listSt = HarnessesSettingsState(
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
      var detActs = HarnessDetailActions(
        back: log.tap("back"), fixWarning: log.tap("warning"), fixCredential: log.tap("credential"))
      detActs.closeSkill = log.tap("close skill")
      let detSt = HarnessDetailState(
        harness: "codex", name: "Codex", hostName: "Mac", status: "Needs sign-in",
        warning: .init(message: "Out of date", action: "Update"), credentialLabel: "ChatGPT",
        credentialDescription: "Signed out", credentialWarning: true,
        credentialAction: "Sign In Again", notice: "Updated to 1.2",
        startup: .loaded(
          .init(
            command: "/bin/codex", found: false, source: "From the host.", listsEnvironment: true,
            environment: [.init(name: "TOKEN", value: "abc")], environmentNote: "Inherited",
            arguments: ["--flag"], argumentsNote: "")))
      let customActs = CustomAgentsSettingsActions(
        create: log.tap("create"), edit: { log.add("edit \($0.id)") },
        save: { log.add("save \($0.description) \($0.model) \($0.harness) \($0.instructions)") },
        remove: { log.add("remove \($0) \($1)") }, closeEditor: log.tap("close"))
      let form = CustomAgentConfigForm(
        id: "mine", name: "Mine", description: "Old", instructions: "Do", model: "m1",
        harness: "codex", mcpServers: [])
      let saved = Val<[MCPServerEdit]>([])
      func row(_ id: String, desc: String? = nil) -> CustomAgentRow {
        .init(
          id: id, name: "Agent \(id)", description: desc, harness: "codex", created: epoch(0),
          edited: epoch(86_400))
      }
      try await withSlot(
        settingsFormRoot(store: store, HarnessesSettingsSection(state: listSt, actions: listActs)),
        width: 800, height: 900
      ) { scr in
        try await scr.drive(
          .pick("Old (offline)"), .allBtns,
          log.got(["host old", "refresh", "open codex", "setup claude", "open claude"]), .seg(1),
          .see(["Codex"], hidden: ["Claude Code"]),
          .show(HarnessDetailView(state: detSt, actions: detActs).makeView()), .allBtns,
          log.got(["back", "warning", "credential"]), .has("/bin/codex", "Executable not found."),
          .show(
            settingsFormRoot(
              store: store,
              CustomAgentsSettingsSection(
                state: .init(
                  serverAgents: [row("server", desc: "Finds bugs")], myAgents: [row("mine")]),
                actions: customActs))), .btn(0, 1), log.got(["create", "edit mine"]), .srch("bugs"),
          .see(["Agent server"], hidden: ["Agent mine"]),
          .show(
            settingsFormRoot(
              store: store,
              CustomAgentsSettingsSection(
                state: AgentSt(
                  editing: form,
                  harnesses: [
                    .init(id: "codex", label: "Codex"), .init(id: "claude", label: "Claude"),
                  ]),
                actions: customActs))),
          .act { win in
            let view = try req(win.views(NSTextView.self).first { $0.isEditable })
            _ = (try win.click(view), view.selectAll(nil))
          }, .type("Review"), .fld("New"),
          .act { try $0.replaceText(in: req($0.textFields.last), with: "m2") }, .pick("Claude"),
          .lastBtn, log.got(["save New m2 claude Review"]),
          .show(
            MCPServerEditorSheet(
              server: .init(name: "tool", isNew: true), taken: [],
              save: { saved.value.append($0) }, cancel: {}
            ).makeView(in: Ctx())), .pick("Command"), .fill("npx", "uvx"), .lastBtn,
          .exp(saved.value.first?.transport == "stdio" && saved.value.first?.command == "uvx"))
      }
      let fixActs = HarnessFixActions(
        confirmSwitch: { log.add("switch \($0 ?? "nil")") }, checkAgain: log.tap("check"),
        retry: log.tap("retry"), continueSetup: log.tap("continue"), close: log.tap("close"))
      let setupActs = HarnessSetupActions(
        install: log.tap("install"), saveCredential: log.tap("save"),
        credentialFormOpened: log.tap("opened"), close: log.tap("close"))
      let (link, slot) = (try exURL("device"), ViewSlot(NSView()))
      try await withWindow(NSView(), width: 800, height: 700) { scr in
        Ctx(view: scr.host).presentSheet("Settings", showsDone: false) { _ in slot }
        scr.settle(0.3)
        @MainActor func showSheet(_ view: NSView) -> UIStep { .act { slot.show(view, on: $0) } }
        try await scr.drive(
          showSheet(
            HarnessFixSheet(
              state: .init(
                title: "Switch Account", hostName: "Mac",
                phase: .deviceCode(
                  link: link, code: "ABCD-1234", expiresAt: .now.addingTimeInterval(90))),
              actions: fixActs
            ).makeView()), .btn(0, 2),
          .exp(Side.record.openedURLs == [link] && copiedText() == "ABCD-1234"),
          showSheet(
            HarnessSetupSheet(
              state: .init(
                name: "Codex", hostName: "Mac",
                steps: [
                  .init(
                    id: "i", title: "Install", detail: "D", status: .todo, control: .install,
                    loginCommand: nil),
                  .init(
                    id: "k", title: "Key", detail: "D", status: .todo,
                    control: .credential(enabled: true), loginCommand: nil),
                ]), actions: setupActs
            ).makeView()), .btn(0, 1), .slp(0.1), .sec(" sk-1 "), .ret,
          .exp(
            log.take() == ["install", "opened", "save \(HarnessCredentialChoice.apiKey("sk-1"))"]))
      }
    }
  }
#endif
