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
  @MainActor @Suite("Server settings window and native panes", .serialized)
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
    @Test func serverSettingsWindowAccountSessionsAdvisorAndFallbackPanes() async throws {
      let (gate, log) = (AsyncGate(), log)
      var acts = SrvActs()
      (acts.load, acts.signOut, acts.saveTitleInstructions) = (
        { log.add("load \($0.rawValue)") }, log.tap("out"), { _ in true }
      )
      acts.changePassword = { old, new in
        _ = (log.add("change \(old) \(new)"), await gate.wait())
        return true
      }
      acts.advisor.setEnabled = { log.add("advisor \($0)") }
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
          }, .has("MCP is available when connected online to this server."),
          .exp(log.take() == ["load account", "load mcp"]),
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
          show(
            srvState(panes: [.advisor]) {
              $0.advisor = AdvisorViewState(
                settings: .ready(
                  AdvisorSettingsRecord(enabled: true, workspaceEnabled: true, showsOn: true)))
            }, to: .advisor), .swi(0), .exp(log.entries.contains("advisor false")),
          show(srvState(), to: .git) { $0 == .git ? lbl("Host's own Git") : nil },
          .see(["Host's own Git"], hidden: ["Worktrees"]))
        _ = log.take()
        @MainActor func form<Pane: SettingsContent>(_ pane: Pane) -> UIStep {
          .act { _ = (Side.reset(), $0.show(formRoot(pane))) }
        }
        try await scr.drive(
          form(
            AccountSettingsPane(
              account: .init(userID: "ada@example.com", isAdmin: true), actions: acts)), .alr2,
          .ctl(0), .exp(log.last == "out"), form(ChangePasswordPane(actions: acts)),
          .act { win in
            for (fld, val) in zip(win.secureFields, ["old", "new", "new"]) {
              try win.replaceText(in: fld, with: val)
            }
          }, .ctl(0), .tasks, .run { gate.open() }, .tasks, .has("Password changed"))
      }
    }
  }
  @MainActor @Suite("Harness fix and setup sheets", .serialized)
  struct SettingsHarnessesAndAgentsTests {
    private let log = ActionLog()
    @Test func harnessFixAndSetupSheets() async throws {
      let log = log
      let fixActs = HarnessFixActions(
        checkAgain: log.tap("check"), retry: log.tap("retry"),
        continueSetup: log.tap("continue"), close: log.tap("close"))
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
                title: "Sign In", hostName: "Mac",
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
