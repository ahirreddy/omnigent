import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading

  @testable import OmnigentUITestSupport
#endif

@Suite("MCP editor validation rules")
struct SettingsMCPLogicTests {
  @Test("MCP server validation enforces unique name, valid endpoint, and named credentials")
  func mcpProblemsAndFinish() {
    func problem(
      name: String = "docs", transport: String = "http", url: String = "https://x.dev/mcp",
      command: String = "", credentials: [MCPCredentialEdit] = [], taken: Set<String> = []
    ) -> String? {
      MCPServerEditorSheet.problem(
        in: MCPServerEdit(
          name: name, isNew: true, transport: transport, url: url, command: command,
          credentials: credentials), taken: taken)
    }
    #expect(problem() == nil)
    #expect(problem(name: "  ") == "Name the server.")
    #expect(problem(name: " docs ", taken: ["docs"]) == "Another MCP server has this name.")
    #expect(problem(url: "ftp://x.dev") == "Use an HTTP or HTTPS URL.")
    #expect(problem(transport: "stdio", url: "", command: "  ") == "Enter the command.")
    #expect(problem(transport: "stdio", url: "", command: "npx") == nil)
    let unnamed = [MCPCredentialEdit(name: " ", existing: false)]
    #expect(problem(credentials: unnamed) == "Name each header.")
    #expect(
      problem(transport: "stdio", command: "npx", credentials: unnamed) == "Name each variable.")

    let trimmed = MCPServerEditorSheet.finished(
      MCPServerEdit(name: " docs ", isNew: true, url: " https://x.dev ", command: " npx "))
    #expect(trimmed.name == "docs" && trimmed.originalName == "docs")
    #expect(trimmed.url == "https://x.dev" && trimmed.command == "npx")
  }
}

#if os(macOS)
  @Suite("Account and password", .serialized)
  @MainActor
  struct SettingsAccountTests {
    private let log = ActionLog()
    private let store: UserDefaults

    init() throws {
      store = try #require(UserDefaults(suiteName: "settings-account-\(UUID())"))
    }

    private func fill<Content>(
      _ screen: OffscreenWindow<Content>, current: String, new: String, confirmation: String
    ) throws {
      let fields = screen.secureFields
      try #require(fields.count == 3)
      try screen.replaceText(in: fields[0], with: current)
      try screen.replaceText(in: fields[1], with: new)
      try screen.replaceText(in: fields[2], with: confirmation)
    }

    @Test("Sign out asks first and only confirmed sign-out runs")
    func signOut() throws {
      var actions = ServerSettingsActions()
      let log = log
      actions.signOut = { log.record("out") }
      let screen = settingsForm(store: store) {
        AccountSettingsPane(
          account: ServerAccountState(userID: "ada@example.com", isAdmin: true), actions: actions)
      }
      defer { screen.close() }
      #expect(try screen.shows("Administrator"))
      #expect(screen.secureFields.isEmpty)
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try screen.clickControl(at: 0)
      #expect(log.entries.isEmpty)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.clickControl(at: 0)
      #expect(log.entries == ["out"])
    }

    @Test("Password change validates match, blocks double-send, clears on success, and retains on refusal")
    func changePassword() async throws {
      let gate = AsyncGate()
      var actions = ServerSettingsActions()
      let log = log
      actions.changePassword = { old, new in
        log.record("change \(old) \(new)")
        await gate.wait()
        return true
      }
      let screen = settingsForm(store: store) { ChangePasswordPane(actions: actions) }
      defer { screen.close() }

      try fill(screen, current: "old", new: "new", confirmation: "other")
      #expect(try screen.shows("The new passwords don't match."))
      #expect(screen.controlFrames.isEmpty)

      try fill(screen, current: "old", new: "new", confirmation: "new")
      let button = try #require(screen.controlFrames.first)
      try screen.clickControl(at: 0)
      try await screen.letTasksRun()
      try screen.click(button.center)
      try await screen.letTasksRun()
      #expect(log.entries == ["change old new"])
      gate.open()
      try await screen.letTasksRun()
      #expect(screen.secureFields.allSatisfy { $0.stringValue.isEmpty })
      #expect(try screen.shows("Password changed"))

      var refusedActions = ServerSettingsActions()
      refusedActions.changePassword = { _, _ in false }
      let refused = settingsForm(store: store) { ChangePasswordPane(actions: refusedActions) }
      defer { refused.close() }
      try fill(refused, current: "old", new: "new", confirmation: "new")
      try refused.clickControl(at: 0)
      try await refused.letTasksRun()
      #expect(refused.secureFields[0].stringValue == "old")
      #expect(try !refused.shows("Password changed"))
    }
  }

  @Suite("Harnesses list, detail, fix and setup", .serialized)
  @MainActor
  struct SettingsHarnessTests {
    private let log = ActionLog()
    private let store: UserDefaults

    init() throws {
      store = try #require(UserDefaults(suiteName: "settings-harness-\(UUID())"))
    }

    private var listActions: HarnessesSettingsActions {
      let log = log
      return HarnessesSettingsActions(
        selectHost: { log.record("host \($0)") }, setUp: { log.record("setup \($0.id)") },
        refresh: { log.record("refresh") }, open: { log.record("open \($0.id)") })
    }

    private var listState: HarnessesSettingsState {
      HarnessesSettingsState(
        hosts: [
          HarnessesSettingsHost(id: "mac", name: "Mac", isOnline: true),
          HarnessesSettingsHost(id: "old", name: "Old", isOnline: false),
        ],
        selectedHostID: "mac",
        rows: [
          HarnessesSettingsRow(
            id: "codex", name: "Codex", description: "From OpenAI", status: "Configured",
            isReady: true, needsSetup: false),
          HarnessesSettingsRow(
            id: "claude", name: "Claude Code", description: "From Anthropic",
            status: "Needs sign-in", isReady: false, needsSetup: true),
        ])
    }

    @Test("Harness list switches host, runs row actions, filters configured rows, and searches")
    func harnessList() throws {
      let screen = settingsForm(store: store) {
        HarnessesSettingsSection(state: listState, actions: listActions)
      }
      defer { screen.close() }
      let picker = try #require(screen.popUps.first)
      #expect(try screen.titles(inPopUp: picker) == ["Mac", "Old (offline)"])
      try screen.choose("Old (offline)", inPopUp: picker)
      for button in screen.buttonFrames { try screen.click(button.center) }
      #expect(log.entries == ["host old", "refresh", "open codex", "setup claude", "open claude"])

      let filter = try #require(screen.segmentedControls.first)
      try screen.click(segment: 1, of: filter)
      #expect(try screen.shows("Codex") && !screen.shows("Claude Code"))
      try screen.click(segment: 0, of: filter)

      let search = try #require(screen.textFields.first)
      try screen.replaceText(in: search, with: "anthropic")
      #expect(try screen.shows("Claude Code") && !screen.shows("Codex"))
      try screen.replaceText(in: search, with: "zzz")
      #expect(try screen.shows("No harnesses match \u{201C}zzz\u{201D}."))
    }

    @Test("Harness detail triggers fixes, switches catalog tabs, displays skill page, and lists startup")
    func harnessDetail() throws {
      let log = log
      var actions = HarnessDetailActions(
        back: { log.record("back") }, fixWarning: { log.record("warning") },
        fixCredential: { log.record("credential") })
      actions.closeSkill = { log.record("close skill") }
      var state = HarnessDetailState(
        harness: "codex", name: "Codex", hostName: "Mac", status: "Needs sign-in",
        warning: .init(message: "Out of date", action: "Update"), credentialLabel: "ChatGPT",
        credentialDescription: "Signed out", credentialWarning: true,
        credentialAction: "Sign In Again", notice: "Updated to 1.2",
        startup: .loaded(
          HarnessStartupState(
            command: "/bin/codex", found: false, source: "From the host.", listsEnvironment: true,
            environment: [.init(name: "TOKEN", value: "abc")], environmentNote: "Inherited",
            arguments: ["--flag"], argumentsNote: "")))
      let screen = settingsForm(store: store) { HarnessDetailView(state: state, actions: actions) }
      defer { screen.close() }
      for button in screen.buttonFrames { try screen.click(button.center) }
      #expect(log.entries == ["back", "warning", "credential"])
      #expect(try screen.shows("/bin/codex") && screen.shows("Executable not found."))

      var catalog = HarnessCatalogState()
      catalog.servers = [.init(id: "s", title: "GitHub", detail: "api.example.com", isOff: true)]
      catalog.skills = [.init(name: "review", title: "review", description: "Review a diff")]
      state.catalog = catalog
      let tabbed = settingsForm(store: store) { HarnessDetailView(state: state, actions: actions) }
      defer { tabbed.close() }
      #expect(try tabbed.shows("GitHub") && !tabbed.shows("Signed out"))

      state.skillPage = HarnessSkillPageState(
        name: "toolkit:lint", backTitle: "toolkit", description: "Lint the code",
        content: "Run the linter.", truncated: true)
      let skill = settingsForm(store: store) { HarnessDetailView(state: state, actions: actions) }
      defer { skill.close() }
      #expect(try skill.shows("toolkit:lint") && skill.shows("Contents truncated (256 KiB limit)."))
      try skill.click(try #require(skill.buttonFrames.first).center)
      #expect(log.entries.last == "close skill")
    }

    @Test("Harness fix sheet handles switch confirmation, command check, device code, and failure retry")
    func harnessFixSheet() throws {
      let log = log
      let actions = HarnessFixActions(
        confirmSwitch: { log.record("switch \($0 ?? "nil")") },
        checkAgain: { log.record("check") }, retry: { log.record("retry") },
        continueSetup: { log.record("continue") }, close: { log.record("close") })
      func sheet(_ phase: HarnessFixSheetState.Phase) -> OffscreenWindow<NSView> {
        let state = HarnessFixSheetState(title: "Switch Account", hostName: "Mac", phase: phase)
        return sheetScreen { HarnessFixSheet(state: state, actions: actions) }
      }

      let confirm = sheet(.confirmSwitch(account: "ada@example.com", asksForEmail: true))
      defer { confirm.close() }
      try confirm.replaceText(in: try #require(confirm.textFields.first), with: " bob@example.com ")
      for button in confirm.sheetButtons { try confirm.click(button.center) }
      #expect(log.entries == ["close", "switch bob@example.com"])

      let command = sheet(.runCommand(command: "codex login", hint: "Hint", stillNotReady: true))
      defer { command.close() }
      for button in command.sheetButtons { try command.click(button.center) }
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "codex login")
      #expect(log.entries.suffix(2) == ["close", "check"])

      let link = try #require(URL(string: "https://example.com/device"))
      let device = sheet(.deviceCode(link: link, code: "ABCD-1234", expiresAt: .now.addingTimeInterval(90)))
      defer { device.close() }
      try device.clickSheetButton(at: 0)
      #expect(SystemSideEffects.record.openedURLs == [link])
      try device.clickSheetButton(at: 2)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "ABCD-1234")

      let failed = sheet(.failed("The host refused"))
      defer { failed.close() }
      for button in failed.sheetButtons { try failed.click(button.center) }
      #expect(log.entries.suffix(2) == ["close", "retry"])
    }

    @Test("Harness setup sheet installs, copies commands, adopts credentials, and saves API key or gateway")
    func harnessSetupSheet() throws {
      let log = log
      let actions = HarnessSetupActions(
        install: { log.record("install") }, saveCredential: { log.record("save \($0)") },
        credentialFormOpened: { log.record("opened") }, close: { log.record("close") })
      func step(
        _ id: String, _ control: HarnessSetupStepState.Control, login: String? = nil
      ) -> HarnessSetupStepState {
        HarnessSetupStepState(
          id: id, title: "Step \(id)", detail: "Detail \(id)", status: .todo, control: control,
          loginCommand: login)
      }

      let installScreen = sheetScreen {
        HarnessSetupSheet(
          state: HarnessSetupSheetState(
            name: "Codex", hostName: "Mac",
            steps: [step("i", .install), step("c", .command("codex trust ."))]),
          actions: actions)
      }
      defer { installScreen.close() }
      try installScreen.clickSheetButton(at: 0)
      try installScreen.clickSheetButton(at: 1)
      #expect(log.entries == ["install"])
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "codex trust .")

      let adoptScreen = sheetScreen {
        HarnessSetupSheet(
          state: HarnessSetupSheetState(
            name: "Codex", hostName: "Mac",
            steps: [step("k", .credential(enabled: true), login: "codex login")],
            adoptableSource: "~/.codex/auth.json"),
          actions: actions)
      }
      defer { adoptScreen.close() }
      try adoptScreen.clickSheetButton(at: 0)
      adoptScreen.settle(0.1)
      #expect(log.entries == ["install", "opened"])
      try adoptScreen.clickSheetButton(at: 1)
      #expect(log.entries.last == "save \(HarnessCredentialChoice.adopt)")

      let keyScreen = sheetScreen {
        HarnessSetupSheet(
          state: HarnessSetupSheetState(
            name: "Codex", hostName: "Mac",
            steps: [step("k", .credential(enabled: true))]),
          actions: actions)
      }
      defer { keyScreen.close() }
      try keyScreen.clickSheetButton(at: 0)
      keyScreen.settle(0.1)
      let apiKey = try #require(keyScreen.secureFields.first)
      try keyScreen.replaceText(in: apiKey, with: " sk-1 ")
      try keyScreen.press(keyCode: 36, characters: "\r")
      #expect(log.entries.last == "save \(HarnessCredentialChoice.apiKey("sk-1"))")

      let url = try #require(keyScreen.textFields.first)
      let gatewayKey = try #require(keyScreen.secureFields.last)
      try keyScreen.replaceText(in: url, with: " https://proxy.test ")
      try keyScreen.replaceText(in: gatewayKey, with: " gk ")
      try keyScreen.press(keyCode: 36, characters: "\r")
      #expect(
        log.entries.last
          == "save \(HarnessCredentialChoice.gateway(baseURL: "https://proxy.test", apiKey: "gk"))")
    }
  }

  @Suite("Custom agents and MCP server editor", .serialized)
  @MainActor
  struct SettingsCustomAgentsTests {
    private let log = ActionLog()
    private let store: UserDefaults

    init() throws {
      store = try #require(UserDefaults(suiteName: "settings-agents-\(UUID())"))
    }

    private func row(_ id: String, description: String? = nil) -> CustomAgentRow {
      CustomAgentRow(
        id: id, name: "Agent \(id)", description: description, harness: "codex",
        created: Date(timeIntervalSince1970: 0), edited: Date(timeIntervalSince1970: 86_400))
    }

    private var actions: CustomAgentsSettingsActions {
      let log = log
      return CustomAgentsSettingsActions(
        create: { log.record("create") }, edit: { log.record("edit \($0.id)") },
        save: { form in
          log.record(
            "save \(form.description) \(form.model) \(form.harness) \(form.instructions)"
              + " removed=\(form.removedMCPServers.sorted()) edits=\(form.mcpEdits.keys.sorted())")
        },
        remove: { log.record("remove \($0) \($1)") }, closeEditor: { log.record("close") })
    }

    private var form: CustomAgentConfigForm {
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

    private func screen(_ state: CustomAgentsSettingsState) -> OffscreenWindow<NSView> {
      settingsForm(store: store, height: 1_000) {
        CustomAgentsSettingsSection(state: state, actions: actions)
      }
    }

    @Test("Custom agents list searches, triggers create/edit, and confirms context-menu delete")
    func listSearchAndDelete() throws {
      let state = CustomAgentsSettingsState(
        serverAgents: [row("server", description: "Finds bugs")], myAgents: [row("mine")])
      let screen = screen(state)
      defer { screen.close() }
      try screen.clickButton(at: 0)
      try screen.clickButton(at: 1)
      #expect(log.entries == ["create", "edit mine"])

      let field = try #require(screen.searchFields.first)
      try screen.replaceText(in: field, with: "bugs")
      #expect(try screen.shows("Agent server") && !screen.shows("Agent mine"))
      try screen.replaceText(in: field, with: "")

      let edit = try #require(screen.buttonFrames.last)
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: 60, y: edit.midY - 6)))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Delete\u{2026}", in: menu)
      #expect(log.entries.last == "remove mine false")
    }

    @Test("Custom agent editor saves edits, manages MCP servers, and forces in-use delete")
    func editorFlow() throws {
      let harnesses = [
        AgentHarnessOption(id: "codex", label: "Codex"),
        AgentHarnessOption(id: "claude", label: "Claude"),
      ]
      var state = CustomAgentsSettingsState(editing: form, harnesses: harnesses)
      state.inUseMessage = "2 sessions use it"
      let screen = screen(state)
      defer { screen.close() }

      let editor = try #require(
        screen.allViews.lazy.compactMap { $0 as? NSTextView }.first { $0.isEditable })
      try screen.click(editor)
      editor.selectAll(nil)
      try screen.type("Review")
      try screen.replaceText(in: try #require(screen.textFields.first), with: "New")
      try screen.replaceText(in: try #require(screen.textFields.last), with: "m2")
      try screen.choose("Claude", inPopUp: try #require(screen.popUps.first))
      try screen.clickButton(at: 3)  // Remove docs MCP server
      #expect(try screen.shows("Keep"))
      try screen.click(try #require(screen.buttonFrames.last).center)
      #expect(log.entries.last == #"save New m2 claude Review removed=["docs"] edits=[]"#)

      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.clickButton(at: 3)  // Delete Agent
      #expect(log.entries.last == "remove mine false")
      #expect(try screen.shows("2 sessions use it"))
      try screen.clickButton(at: 1)  // Remove Anyway
      #expect(log.entries.last == "remove mine true")
    }

    @Test("Custom agent editor adds and renames new MCP server cleanly")
    func addAndRenameMCPServer() throws {
      var empty = form
      empty.mcpServers = []
      let screen = screen(CustomAgentsSettingsState(editing: empty))
      defer { screen.close() }
      try screen.clickButton(at: 1)
      #expect(try MainLoop.settle(until: { try screen.shows("Add MCP Server") }))
      try screen.replaceText(in: try #require(screen.textFields.first), with: "wiki")
      try screen.replaceText(
        in: try #require(screen.textFields.dropFirst().first), with: "https://w.test")
      try screen.click(try #require(screen.sheetButtons.last).center)
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      #expect(try screen.shows("wiki"))

      try screen.clickButton(at: 2)
      #expect(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      try screen.replaceText(in: try #require(screen.textFields.first), with: "docs2")
      try screen.click(try #require(screen.sheetButtons.last).center)
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      #expect(try screen.shows("docs2") && !screen.shows("wiki"))
      try screen.click(try #require(screen.buttonFrames.last).center)
      #expect(log.entries.last?.contains(#"edits=["docs2"]"#) == true)
    }

    @Test("MCP server editor validates command transport, headers, and stored credentials")
    func mcpServerEditor() throws {
      let saved = EditedValue<[MCPServerEdit]>([])
      let cmdScreen = sheetScreen {
        MCPServerEditorSheet(
          server: MCPServerEdit(name: "tool", isNew: true), taken: [],
          save: { saved.value.append($0) }, cancel: {})
      }
      defer { cmdScreen.close() }
      try cmdScreen.choose("Command", inPopUp: try #require(cmdScreen.popUps.first))
      try cmdScreen.replaceText(
        in: try #require(cmdScreen.textFields.first { $0.placeholderString == "npx" }), with: "uvx")
      try cmdScreen.replaceText(
        in: try #require(cmdScreen.textFields.first { $0.placeholderString == "-y @scope/server" }),
        with: "-q docs-mcp")
      try cmdScreen.clickSheetButton(at: cmdScreen.sheetButtons.count - 3)
      let value = try #require(cmdScreen.secureFields.first)
      let rowY = value.convert(value.bounds, to: cmdScreen.activeWindow.contentView).midY
      let name = try #require(
        cmdScreen.textFields.first {
          abs($0.convert($0.bounds, to: cmdScreen.activeWindow.contentView).midY - rowY) < 8
        })
      try cmdScreen.replaceText(in: name, with: "API_TOKEN")
      try cmdScreen.replaceText(in: value, with: "secret")
      try cmdScreen.click(try #require(cmdScreen.sheetButtons.last).center)
      let edit = try #require(saved.value.first)
      #expect(edit.transport == "stdio" && edit.command == "uvx" && edit.arguments == "-q docs-mcp")
      #expect(edit.credentials.map(\.name) == ["API_TOKEN"])
      #expect(edit.credentials.map(\.action) == [.replace])

      let stored = MCPServerEdit(
        name: "docs", originalName: "docs", isNew: false, url: "https://docs.test",
        credentials: [MCPCredentialEdit(name: "AUTH", existing: true)])
      let storedScreen = sheetScreen {
        MCPServerEditorSheet(server: stored, taken: [], save: { _ in }, cancel: {})
      }
      defer { storedScreen.close() }
      #expect(storedScreen.textFields.first?.isEnabled == false)
      #expect(storedScreen.popUps.first?.isEnabled == false)
      let change = try #require(storedScreen.popUps.last)
      try storedScreen.choose("Replace", inPopUp: change)
      #expect(storedScreen.secureFields.count == 1)
      try storedScreen.choose("Remove", inPopUp: try #require(storedScreen.popUps.last))
      #expect(try storedScreen.shows("Removed"))
      try storedScreen.choose("Keep", inPopUp: try #require(storedScreen.popUps.last))
      #expect(try storedScreen.shows("Stored"))
    }
  }
#endif
