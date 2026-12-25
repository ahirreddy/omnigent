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
    @Test func serverSettingsWindowAndPanes() async throws {
      let log = log
      var acts = SrvActs()
      (acts.load, acts.setHarnessEnabled, acts.saveTitleInstructions) = (
        { log.add("load \($0.rawValue)") }, { log.add("harness \($0.id) \($1)") }, { _ in true }
      )
      let (server, pane) = (Val<String?>("one"), Val<SrvPane?>(nil))
      try await withSlot(
        srvView(srvState(), server: server, actions: acts), width: 900, height: 700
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
            let shown = try win.shownText()
            chk(
              shown.contains("Admin"), shown.contains("Customize"), log.entries == ["load account"],
              SrvPane.allCases.allSatisfy { shown.contains($0.title) })
            try win.click(win.center(ofRow: win.rowIndex(containing: SrvPane.mcp.title)))
            for _ in 0..<40 where log.entries.count < 2 { try await win.letTasksRun() }
          }, .has("No MCP services."), .exp(log.entries == ["load account", "load mcp"]),
          show(srvState(panes: [.git, .mcp]), to: .members), .exp(log.last == "load git"),
          .not("Admin"), show(srvState(), to: .git),
          .act {
            try $0.choose("Two", inPopUp: $0.view(NSPopUpButton.self, id: "server-settings-picker"))
          }, .tasks,
          .exp(server.value == "two" && log.entries.suffix(2) == ["load git", "load git"]),
          show(srvState(panes: [])), .has("Sign in to a server to see its settings."))
        for (instr, want): (TitleInstructionsState, [String]) in [
          (.ready(saved: "Use French.", maxChars: 4000), ["11 / 4000 characters", "Clear"]),
          (.ready(saved: "Too long", maxChars: 3), ["8 / 3 characters \u{2014} shorten to save"]),
          (.failed, ["Couldn't load your title instructions.", "Retry"]),
        ] {
          try await scr.drive(
            show(srvState(panes: [.sessions]) { $0.titleInstructions = instr }, to: .sessions),
            .see(want, hidden: []))
        }
        try await scr.drive(
          show(srvState(), to: .harnesses), .has("Set up"), .swi(0),
          .exp(log.entries.contains("harness codex false")),
          show(srvState(panes: [.harnesses]) { $0.isSaving = true }), .swi(0),
          .exp(log.entries.count { $0.hasPrefix("harness") } == 1),
          show(srvState(panes: [.git]) { $0.errorMessage = "The server is unreachable" }, to: .git),
          .has("The server is unreachable", "Worktrees"),
          show(srvState()) { $0 == .git ? lbl("Host's own Git") : nil },
          .see(["Host's own Git"], hidden: ["Worktrees"]))
      }
    }
    @Test func membersAccountAndPasswordFlow() async throws {
      let (gate, log) = (AsyncGate(), log)
      var (acts, refused) = (SrvActs(), SrvActs())
      (acts.resetPassword, acts.removeMember, acts.invite, acts.signOut, refused.changePassword) = (
        { val in also({ log.add("reset \(val.id)") }, "new-secret") }, { log.add("remove \($0.id)") },
        { admin in
          also(
            { log.add("invite admin=\(admin)") },
            .init(url: "https://x.dev/register/abc", expiresAt: nil, isAdmin: false))
        }, log.tap("out"), { _, _ in false }
      )
      acts.changePassword = { old, new in
        _ = (log.add("change \(old) \(new)"), await gate.wait())
        return true
      }
      let now = epoch(1_700_000_000)
      let member = ServerMemberRecord(
        id: "ada", isAdmin: true, createdAt: nil, lastLoginAt: Int64(now.timeIntervalSince1970),
        hasPassword: true)
      try await withSlot(
        formRoot(MembersPane(members: [member], now: now, actions: acts)), width: 800, height: 800
      ) { scr in
        @MainActor func form<Pane: SettingsContent>(_ pane: Pane) -> UIStep {
          .act { _ = (Side.reset(), $0.show(formRoot(pane))) }
        }
        @MainActor func fill(_ vals: [String]) -> UIStep {
          .act { win in
            try #require(win.secureFields.count == 3)
            for (fld, val) in zip(win.secureFields, vals) {
              try win.replaceText(in: fld, with: val)
            }
          }
        }
        let menu = try scr.button("settings.member-actions")
        try await scr.drive(
          .alr1, .act { try $0.choose("Remove\u{2026}", inPopUp: menu) },
          .exp(Side.record.alertMessages == ["Remove ada?"] && log.entries.isEmpty), .alr2,
          .act {
            for item in ["Remove\u{2026}", "Reset Password\u{2026}"] {
              try $0.choose(item, inPopUp: menu)
            }
          }, .tasks,
          .exp(log.take() == ["remove ada", "reset ada"] && copiedText() == "new-secret"),
          form(MembersPane(members: [], actions: acts)), .ctl(0), .sht(), .btn(0, 2), .tasks,
          log.got(["invite admin=true"]), .has("https://x.dev/register/abc"), .btn(0),
          .exp(copiedText() == "https://x.dev/register/abc"), .btn(1), .sht(false),
          form(
            AccountSettingsPane(
              account: .init(userID: "ada@example.com", isAdmin: true), actions: acts)),
          .has("Administrator"), .exp(scr.secureFields.isEmpty), .alr1, .ctl(0),
          .exp(log.last != "out"), .alr2, .ctl(0), .exp(log.last == "out"),
          form(ChangePasswordPane(actions: acts)), fill(["old", "new", "other"]),
          .has("The new passwords don't match."), .exp(scr.controlFrames.isEmpty),
          fill(["old", "new", "new"]),
          .act { win in
            let btn = try req(win.controlFrames.first)
            for _ in 0..<2 { _ = (try win.click(btn.center), try await win.letTasksRun()) }
          }, .exp(log.entries.count { $0 == "change old new" } == 1), .run { gate.open() }, .tasks,
          .exp(scr.secureFields.allSatisfy { $0.stringValue.isEmpty }), .has("Password changed"),
          form(ChangePasswordPane(actions: refused)), fill(["old", "new", "new"]), .ctl(0), .tasks,
          .exp(scr.secureFields[0].stringValue == "old"), .not("Password changed"))
      }
    }
    @Test func policiesListAndTemplates() async throws {
      let log = log
      var acts = SrvActs()
      (acts.setPolicyEnabled, acts.deletePolicy, acts.addPolicy) = (
        { log.add("enabled \($0.stableID) \($1)") }, { log.add("delete \($0.stableID)") },
        { tmpl, name, vals in
          let pairs = vals.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
          log.add("add \(tmpl.id) [\(name)] \(pairs)")
          return true
        }
      )
      let rows = [
        ServerSettingRow(id: "p1", name: "One", detail: "First"),
        .init(id: "p2", name: "Managed", isReadOnly: true),
      ]
      let tmpl = PolicyTemplate(
        id: "kinds", name: "Budget", detail: "Limits spend", suggestedName: "budget-1",
        params: [
          .init(id: "flag", kind: .boolean, detail: "A switch", defaultValue: "false"),
          .init(id: "pick", kind: .choice, options: ["x", "y"]),
          .init(id: "many", kind: .multiChoice, options: ["m", "n"]),
          .init(id: "list", kind: .list), .init(id: "object", kind: .object),
        ])
      try await withSlot(
        PoliciesPane(policies: rows, actions: acts).makeView(in: Ctx()), width: 800, height: 800
      ) { scr in
        let del = try req(scr.views(NSButton.self).first { $0.axLbl == "Delete One" })
        try await scr.drive(
          .act { win in
            for lbl in ["One", "Managed"] {
              try win.click(req(win.switches.first { $0.axLbl == lbl }))
            }
          }, log.got(["enabled p1 false"]), .alr1, .clk(del), log.got([]), .alr2, .clk(del),
          log.got(["delete p1"]),
          .show(formRoot(PoliciesPane(policies: [], templates: [tmpl], actions: acts))), .ctl(0),
          .sht(), .btn(0), .slp(0.2), .fld("   "), .exp(scr.buttonFrames.count == 2),
          .fld(" kept "), .act { for idx in [0, 1] { try $0.set($0.switches[idx], isOn: true) } },
          .pick("y"), .fill("JSON object", #"{"k":1}"#), .fill("Comma-separated", "a, b"), .btn(2),
          .tasks, .sht(false),
          .exp(
            ["[kept]", "flag=true", "pick=y", "many=m", #""list=a, b""#].allSatisfy(
              (try req(log.last)).contains)))
      }
    }
    @Test func mcpIntegrationsAndSharing() async throws {
      let (connects, log) = (Val(false), log)
      var acts = SrvActs()
      (
        acts.connectMCP, acts.disconnectMCP, acts.testMCP, acts.openInBrowser,
        acts.disconnectProvider, acts.changeSharing
      ) = (
        { val, arg in also({ log.add("connect \(val.id) [\(arg)]") }, connects.value) },
        { log.add("disconnect \($0.id)") },
        { val in also({ log.add("test \(val.id)") }, "3 tools OK") },
        { log.add("browser \($0.rawValue)") }, { log.add("provider-off \($0.id)") },
        { log.add("\($0)") }
      )
      func sharing(mode: String = "on", isPublic: Bool = true, editable: Bool = true) -> NSView {
        SharingPane(
          sharing: .init(
            SharingSettingsRecord(
              mode: mode, modeEditable: editable,
              modeOptions: ["on", "read_only", "restricted_read_only", "off"],
              publicSharing: isPublic, publicSharingEditable: editable, publicMaxLevel: "read",
              publicMaxLevelEditable: editable, publicMaxLevelOptions: ["read", "edit"],
              defaultPublicSessions: "off", defaultPublicSessionsEditable: editable,
              defaultPublicSessionsOptions: ["off", "all"])), actions: acts
        ).makeView(in: Ctx())
      }
      try await withSlot(
        formRoot(
          MCPPane(
            services: [.init(id: "docs", name: "Docs", isConnected: false, acceptsToken: true)],
            actions: acts, errorMessage: "Bad token")), width: 800, height: 800
      ) { scr in
        try await scr.drive(
          .ctl(0), .sht(), .exp(scr.buttonFrames.count == 1), .sec(" bad "), .btn(1), .tasks,
          .exp(scr.sheet != nil), .has("Bad token"), .run { connects.value = true },
          .sec(" secret "), .not("Bad token"), .btn(1), .tasks, .sht(false),
          log.got(["connect docs [bad]", "connect docs [secret]"]),
          .show(
            formRoot(
              MCPPane(
                services: [
                  .init(
                    id: "docs", name: "Docs", detail: "The docs", isConnected: true, tools: ["a"],
                    canDisconnect: true)
                ], actions: acts))), .ctl(0), .tasks, .has("3 tools OK"), .ctl(1),
          .not("3 tools OK"),
          .show(
            formRoot(
              IntegrationsPane(
                connections: [
                  .init(id: "gh", name: "GitHub", isConnected: true, account: "ada"),
                  .init(id: "cloud", name: "Acme Cloud", isConnected: false),
                ], actions: acts))), .ctl(0, 1),
          log.got(["test docs", "disconnect docs", "provider-off gh", "browser integrations"]),
          .show(sharing()), .pop("Off", "Anyone can share"), .swi(0), .pop("Edit", "Read"),
          .pop("All sessions", "Off"),
          log.got([
            "\(SharingChange.mode("off"))", "\(SharingChange.publicSharing(false))",
            "\(SharingChange.publicLevel("edit"))", "\(SharingChange.defaultPublic("all"))",
          ]), .show(sharing(mode: "off")),
          .exp(
            !(try scr.firstSwitch()).isEnabled
              && (try scr.firstSwitch() as? NSSwitch)?.state == .off),
          .show(sharing(isPublic: false)),
          .exp(scr.popUps.first { $0.title == "Off" }?.isEnabled == false),
          .show(sharing(editable: false)), .has("Managed by this deployment"),
          .exp(scr.popUps.allSatisfy { !$0.isEnabled }))
      }
    }
    @Test func archivedSessionsPane() async throws {
      let log = log
      var acts = SrvActs()
      (
        acts.unarchive, acts.delete, acts.openSession, acts.loadMoreArchived,
        acts.selectArchiveProject
      ) = (
        { log.add("unarchive \($0.sorted())") }, { log.add("delete \($0.sorted())") },
        log.tap("open"), log.tap("more"), { log.add("project \($0?.title ?? "All")") }
      )
      let now = Int64(Date.now.timeIntervalSince1970)
      let old = now - 40 * 86_400
      let base = [
        SessionSummary(
          id: "mine", title: "My session", updatedAt: now, workspace: "repo", agentName: "Codex"),
        SessionSummary(id: "theirs", title: "Their session", updatedAt: now),
      ]
      let info = [
        "mine": ArchivedSessionInfo(projectID: "p1", archivedAt: old, canDelete: true),
        "theirs": ArchivedSessionInfo(projectID: "p2", archivedAt: old, canDelete: false),
      ]
      func pane(_ list: [OmnigentUIComponents.SessionSummary] = base, more: Bool = false, projs: [SettingChoice] = [])
        -> NSView
      {
        formRoot(
          ArchivedSessionsPane(
            sessions: list, info: info, projects: projs, hasMore: more, actions: acts))
      }
      @MainActor func arc(_ idx: Int, alert: ModalResp? = nil) -> UIStep {
        .act { win in
          if let alert { Side.answer(alert: alert) }
          let frms = win.archiveButtonFrames
          try #require(frms.indices.contains(idx))
          try win.click(frms[idx].center)
        }
      }
      try await withSlot(pane(), width: 800, height: 800) { scr in
        try await scr.drive(
          .exp(scr.archiveButtonFrames.count == 6), arc(2),
          log.got(["unarchive [\"mine\"]", "open mine"]), arc(3, alert: .alertFirstButtonReturn),
          .exp(Side.record.alertMessages == ["Delete 1 session?"] && log.entries.isEmpty),
          arc(3, alert: .alertSecondButtonReturn), log.got(["delete [\"mine\"]"]), arc(0),
          .has("2 selected"), arc(2, alert: .alertSecondButtonReturn),
          log.got(["delete [\"mine\"]"]), .has("1 selected"), arc(1),
          log.got(["unarchive [\"theirs\"]"]), .has("Select all"), .run { Side.reset() },
          .show(
            pane(more: true, projs: [.init(id: "p1", title: "One"), .init(id: "p2", title: "Two")])),
          .pick("After 30 days"), .exp(store.string(forKey: ArchivedRetention.key) == "30"),
          .has("1 session on loaded pages past the 30-day retention"),
          arc(0, alert: .alertSecondButtonReturn), log.got(["delete [\"mine\"]"]), .pick("Never"),
          .exp(store.string(forKey: ArchivedRetention.key) == nil), arc(0), .popLast("Two"),
          log.got(["project Two"]), .see(["Their session", "1 selected"], hidden: ["My session"]),
          arc(1), log.got(["unarchive [\"theirs\"]"]), .show(pane([], more: true)),
          .has("No archived sessions on this page."), arc(0), log.got(["more"]))
      }
    }
  }
  @MainActor @Suite("Harnesses and custom agents settings", .serialized)
  struct SettingsHarnessesAndAgentsTests {
    private let log = ActionLog()
    private let store: UserDefaults
    init() throws { store = try makeDefs("settings-harnesses") }
    @Test func harnessListDetailFixAndSetupSheets() async throws {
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
      var (withCat, cat) = (detSt, HarnessCatalogState())
      cat.servers = [.init(id: "s", title: "GitHub", detail: "api.example.com", isOff: true)]
      cat.skills = [.init(name: "review", title: "review", description: "Review a diff")]
      withCat.catalog = cat
      var withSkill = withCat
      withSkill.skillPage = .init(
        name: "toolkit:lint", backTitle: "toolkit", description: "Lint", content: "Run linter.",
        truncated: true)
      func detView(_ state: HarnessDetailState) -> NSView {
        HarnessDetailView(state: state, actions: detActs).makeView()
      }
      try await withSlot(
        settingsFormRoot(store: store, HarnessesSettingsSection(state: listSt, actions: listActs)),
        width: 800, height: 800
      ) { scr in
        try await scr.drive(
          .exp(try scr.titles(inPopUp: scr.firstPopUp()) == ["Mac", "Old (offline)"]),
          .pick("Old (offline)"), .allBtns,
          log.got(["host old", "refresh", "open codex", "setup claude", "open claude"]), .seg(1),
          .see(["Codex"], hidden: ["Claude Code"]), .seg(0), .fld("anthropic"),
          .see(["Claude Code"], hidden: ["Codex"]), .fld("zzz"),
          .has("No harnesses match \u{201C}zzz\u{201D}."), .show(detView(detSt)), .allBtns,
          log.got(["back", "warning", "credential"]), .has("/bin/codex", "Executable not found."),
          .show(detView(withCat)), .see(["GitHub"], hidden: ["Signed out"]),
          .show(detView(withSkill)), .has("toolkit:lint", "Contents truncated (256 KiB limit)."),
          .btn(0), log.got(["close skill"]))
      }
    }
    @Test func harnessFixAndSetupSheets() async throws {
      let log = log
      let fixActs = HarnessFixActions(
        confirmSwitch: { log.add("switch \($0 ?? "nil")") }, checkAgain: log.tap("check"),
        retry: log.tap("retry"), continueSetup: log.tap("continue"), close: log.tap("close"))
      let setupActs = HarnessSetupActions(
        install: log.tap("install"), saveCredential: log.tap("save"),
        credentialFormOpened: log.tap("opened"), close: log.tap("close"))
      func step(_ id: String, _ ctrl: HStep.Control, login: String? = nil) -> HStep {
        .init(
          id: id, title: "Step \(id)", detail: "Detail \(id)", status: .todo, control: ctrl,
          loginCommand: login)
      }
      let (link, slot) = (try exURL("device"), ViewSlot(NSView()))
      try await withWindow(NSView(), width: 800, height: 700) { scr in
        Ctx(view: scr.host).presentSheet("Settings", showsDone: false) { _ in slot }
        scr.settle(0.3)
        @MainActor func fix(_ phase: HFix.Phase) -> UIStep {
          .act {
            slot.show(
              HarnessFixSheet(
                state: .init(title: "Switch Account", hostName: "Mac", phase: phase),
                actions: fixActs
              ).makeView(), on: $0)
          }
        }
        @MainActor func setup(_ steps: [HStep], adopt: String? = nil) -> UIStep {
          .act {
            slot.show(
              HarnessSetupSheet(
                state: .init(name: "Codex", hostName: "Mac", steps: steps, adoptableSource: adopt),
                actions: setupActs
              ).makeView(), on: $0)
          }
        }
        for (phase, email, copied, tail): (HFix.Phase, String?, String?, [String]) in [
          (
            .confirmSwitch(account: "ada@example.com", asksForEmail: true), " bob@example.com ",
            nil, ["close", "switch bob@example.com"]
          ),
          (
            .runCommand(command: "codex login", hint: "Hint", stillNotReady: true), nil,
            "codex login", ["close", "check"]
          ), (.failed("The host refused"), nil, nil, ["close", "retry"]),
        ] {
          try await scr.drive(
            fix(phase), .act { if let email { try $0.fillField(email) } }, .allBtns,
            .exp((copied == nil || copiedText() == copied) && log.take().suffix(2) == tail))
        }
        try await scr.drive(
          fix(.deviceCode(link: link, code: "ABCD-1234", expiresAt: .now.addingTimeInterval(90))),
          .btn(0, 2), .exp(Side.record.openedURLs == [link] && copiedText() == "ABCD-1234"),
          setup([step("i", .install), step("c", .command("codex trust ."))]), .btn(0, 1),
          .exp(log.take() == ["install"] && copiedText() == "codex trust ."),
          setup(
            [step("k", .credential(enabled: true), login: "codex login")],
            adopt: "~/.codex/auth.json"), .btn(0), .slp(0.1), .btn(1),
          .exp(log.take().suffix(2) == ["opened", "save \(HarnessCredentialChoice.adopt)"]),
          setup([step("k", .credential(enabled: true))]), .btn(0), .slp(0.1), .sec(" sk-1 "), .ret,
          .exp(log.last == "save \(HarnessCredentialChoice.apiKey("sk-1"))"),
          .fld(" https://proxy.test "),
          .act { try $0.replaceText(in: req($0.secureFields.last), with: " gk ") }, .ret,
          .exp(
            log.last
              == "save \(HarnessCredentialChoice.gateway(baseURL: "https://proxy.test", apiKey: "gk"))"
          ))
      }
    }
    private var customAgentActs: CustomAgentsSettingsActions {
      let log = log
      return .init(
        create: log.tap("create"), edit: { log.add("edit \($0.id)") },
        save: { frm in
          log.add(
            "save \(frm.description) \(frm.model) \(frm.harness) \(frm.instructions) removed=\(frm.removedMCPServers.sorted()) edits=\(frm.mcpEdits.keys.sorted())"
          )
        }, remove: { log.add("remove \($0) \($1)") }, closeEditor: log.tap("close"))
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
          id: id, name: "Agent \(id)", description: desc, harness: "codex", created: epoch(0),
          edited: epoch(86_400))
      }
      var (cur, empty) = (
        AgentSt(
          editing: customAgentForm,
          harnesses: [.init(id: "codex", label: "Codex"), .init(id: "claude", label: "Claude")]),
        customAgentForm
      )
      (cur.inUseMessage, empty.mcpServers) = ("2 sessions use it", [])
      let saved = Val<[MCPServerEdit]>([])
      func section(_ state: AgentSt) -> NSView {
        settingsFormRoot(
          store: store, CustomAgentsSettingsSection(state: state, actions: customAgentActs))
      }
      func editor(_ srv: MCPServerEdit) -> NSView {
        MCPServerEditorSheet(server: srv, taken: [], save: { saved.value.append($0) }, cancel: {})
          .makeView(in: Ctx())
      }
      try await withSlot(
        section(.init(serverAgents: [row("server", desc: "Finds bugs")], myAgents: [row("mine")])),
        width: 800, height: 1_000
      ) { scr in
        try await scr.drive(
          .btn(0, 1), log.got(["create", "edit mine"]), .srch("bugs"),
          .see(["Agent server"], hidden: ["Agent mine"]), .srch(""),
          .act { win in
            let btn = try req(win.buttonFrames.last)
            let menu = try req(win.contextMenu(at: pos(60, btn.midY - 6)))
            Side.answer(alert: .alertSecondButtonReturn)
            try win.choose("Delete\u{2026}", in: menu)
          }, log.got(["remove mine false"]), .show(section(cur)),
          .act { win in
            let view = try req(win.views(NSTextView.self).first { $0.isEditable })
            _ = (try win.click(view), view.selectAll(nil))
          }, .type("Review"), .fld("New"),
          .act { try $0.replaceText(in: req($0.textFields.last), with: "m2") }, .pick("Claude"),
          .btn(3), .has("Keep"), .lastBtn,
          log.got([#"save New m2 claude Review removed=["docs"] edits=[]"#]), .alr2, .btn(3),
          log.got(["remove mine false"]), .has("2 sessions use it"), .btn(1),
          log.got(["remove mine true"]), .show(section(.init(editing: empty))), .btn(1),
          .exp(try settled { try scr.shows("Add MCP Server") }), .fld("wiki"),
          .act {
            try $0.replaceText(in: req($0.textFields.dropFirst().first), with: "https://w.test")
          }, .lastBtn, .sht(false), .has("wiki"), .btn(2), .sht(), .fld("docs2"), .lastBtn,
          .sht(false), .see(["docs2"], hidden: ["wiki"]), .lastBtn,
          .exp(log.last?.contains(#"edits=["docs2"]"#) == true),
          .show(editor(.init(name: "tool", isNew: true))), .pick("Command"), .fill("npx", "uvx"),
          .fill("-y @scope/server", "-q docs-mcp"),
          .act { win in
            try win.clickButton(at: win.buttonFrames.count - 3)
            let val = try win.firstSecure()
            let rowY = val.frameIn(win.activeWindow.contentView).midY
            let name = try req(
              win.textFields.first { abs($0.frameIn(win.activeWindow.contentView).midY - rowY) < 8 }
            )
            try win.replaceText(in: name, with: "API_TOKEN")
            try win.replaceText(in: val, with: "secret")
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
          .exp(scr.textFields.first?.isEnabled == false && scr.popUps.first?.isEnabled == false),
          .popLast("Replace"), .exp(scr.secureFields.count == 1), .popLast("Remove"),
          .has("Removed"), .popLast("Keep"), .has("Stored"))
      }
    }
  }
#endif
