import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI
#endif

@MainActor @Suite("Settings logic: search, portability, picker visibility, archive and MCP")
struct SettingsCrossPlatformLogicTests {
  @Test func searchIndexAndPortability() throws {
    let entries = SettingsSearchIndex.entries(
      SettingsSearchScope(
        categories: ["General", "Appearance", "Servers"], serverPanes: [.harnesses, .archived],
        serversCategory: "Servers", isMac: true))
    let touch = SettingsSearchIndex.entries(
      SettingsSearchScope(
        categories: ["General", "Appearance"], serverPanes: [.harnesses], serversCategory: nil,
        isMac: false))
    #expect(
      entries.contains { $0.title == "Send with Command-Return" }
        && entries.contains { $0.target == .serverPane(.archived) && $0.anchor != nil }
        && !entries.contains { $0.target == .serverPane(.advisor) }
        && !touch.contains { $0.title == "Browser engine" }
        && touch.contains { $0.target == .serverPane(.harnesses) && $0.location == "Server" }
        && SettingsSearchIndex.results("send", in: entries).first?.title
          == "Send with Command-Return"
        && !SettingsSearchIndex.results("cmd a", in: entries).map(\.title).contains(
          "Archive current session")
        && ["opt cmd s", "⌥⌘S", "cmd+option+s"].allSatisfy {
          SettingsSearchIndex.results($0, in: entries).map(\.title) == ["Find a session by name"]
        })
    try withScratchDefaults("SettingsPortability") { defaults in
      defaults.set("dark", forKey: "web-theme")
      defaults.set(true, forKey: GitPreferences.alwaysUseWorktreeKey)
      defaults.set(14.0, forKey: "omnigent:ui-font-size")
      defaults.set("nope", forKey: "omnigent:not-exported")
      let data = try SettingsPortability.export(defaults)
      let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      let exportedCount = try SettingsPortability.settings(in: data).count
      #expect(
        file["version"] as? Int == 1
          && file["settings"] as? [String: String] == [
            "web-theme": "dark", GitPreferences.alwaysUseWorktreeKey: "true",
            "omnigent:ui-font-size": "14",
          ] && exportedCount == 3)
      #expect(throws: SettingsPortability.ImportError.invalidJSON) {
        try SettingsPortability.settings(in: Data("{".utf8))
      }
      for bad in [
        #"{"settings":{}}"#, #"{"version":1,"settings":{"evil":"x"}}"#,
        #"{"version":1,"settings":{"web-theme":3}}"#, #"{"version":true,"settings":{}}"#,
      ] {
        #expect(throws: SettingsPortability.ImportError.notSettings) {
          try SettingsPortability.settings(in: Data(bad.utf8))
        }
      }
      defaults.set("light", forKey: "omnigent:terminal-theme")
      let count = SettingsPortability.apply(
        [
          GitPreferences.alwaysUseWorktreeKey: "true", "omnigent:ui-font-size": "16",
          "web-theme": "dark",
        ], to: defaults)
      #expect(
        count == 3 && defaults.object(forKey: "omnigent:terminal-theme") == nil
          && defaults.object(forKey: "omnigent:ui-font-size") as? Double == 16)
      defaults.set("dark", forKey: ThemePreferences.modeKey)
      defaults.set("main", forKey: GitPreferences.defaultBaseBranchKey)
      let theme = ThemePreferences(defaults: defaults)
      SettingsPortability.resetAppearance(defaults)
      theme.reload(from: defaults)
      #expect(
        theme.mode == .system
          && defaults.string(forKey: GitPreferences.defaultBaseBranchKey) == "main")
    }
  }

  @Test func pickerArchiveAndMCPValidation() {
    let entries = [
      PickerVisibilityEntry(name: "claude-native-ui", title: "Claude Code", group: .harnesses),
      PickerVisibilityEntry(name: "debby", title: "debby", group: .agents),
      PickerVisibilityEntry(name: "polly", title: "polly", group: .agents),
    ]
    let stored = PickerVisibility.stored(["polly", "debby"])
    #expect(
      stored == #"["debby","polly"]"# && PickerVisibility.hiddenNames(stored) == ["debby", "polly"]
        && PickerVisibility.hiddenNames("{not json").isEmpty
        && PickerVisibility.shown(
          entries, name: \.name, id: \.name, selectedID: "debby", hidden: ["debby", "polly"]
        ).map(\.name) == ["claude-native-ui", "debby"]
        && PickerVisibility.summary(entries, hidden: ["debby", "polly"])
          == "Showing 1 of 3. Hidden: debby and polly."
    )
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    let now = Date(timeIntervalSince1970: 1_793_880_000)
    let stamp = Int64(now.timeIntervalSince1970)
    func session(_ id: String, daysAgo: Double) -> OmnigentUIComponents.SessionSummary {
      var item = PreviewData.sessions[0]
      (item.id, item.updatedAt) = (id, Int64(now.timeIntervalSince1970 - daysAgo * 86_400))
      return item
    }
    let sessions = [
      session("today-1", daysAgo: 0.1), session("old", daysAgo: 90),
      session("today-2", daysAgo: 0.2), session("yesterday", daysAgo: 1),
      session("week", daysAgo: 3), session("month", daysAgo: 20),
    ]
    let groups = ArchivedGroup.groups(sessions, now: now, calendar: cal)
    let info = [
      "old": ArchivedSessionInfo(archivedAt: stamp - 40 * 86_400, canDelete: true),
      "month": ArchivedSessionInfo(archivedAt: stamp - 40 * 86_400, canDelete: false),
      "today-1": ArchivedSessionInfo(archivedAt: stamp - 2 * 86_400, canDelete: true),
    ]
    let unnamed = [MCPCredentialEdit(name: " ", existing: false)]
    func mcp(
      _ name: String = "docs", _ trans: String = "http", _ url: String = "https://x.dev/mcp",
      cmd: String = "", creds: [MCPCredentialEdit] = []
    ) -> MCPServerEdit {
      .init(name: name, isNew: true, transport: trans, url: url, command: cmd, credentials: creds)
    }
    let trimmed = MCPServerEditorSheet.finished(
      MCPServerEdit(name: " docs ", isNew: true, url: " https://x.dev ", command: " npx "))
    #expect(
      Set(groups.map(\.label)).count == groups.count && groups.count == 5
        && [
          ("Today", ["today-1", "today-2"]), ("Yesterday", ["yesterday"]),
          ("Previous 7 days", ["week"]), ("Previous 30 days", ["month"]),
        ].allSatisfy { label, ids in groups.first { $0.label == label }?.sessions.map(\.id) == ids }
        && ArchivedRetention.expired(sessions, info: info, days: 30, now: now) == ["old"]
        && ArchivedRetention.expired(sessions, info: info, days: nil, now: now).isEmpty
        && ArchivedRetention.expired(sessions, info: info, days: Int.max, now: now).isEmpty
        && ArchivedRetention.days("30") == 30 && ArchivedRetention.days("0") == nil
        && ArchivedRetention.days("-7") == nil
        && ServerSettingsPane.allCases.filter(\.isAdmin) == [
          .adminGeneral, .members, .policies, .sharing,
        ]
        && ([
          (mcp(), [], nil), (mcp("  "), [], "Name the server."),
          (mcp(" docs "), ["docs"], "Another MCP server has this name."),
          (mcp("docs", "http", "ftp://x.dev"), [], "Use an HTTP or HTTPS URL."),
          (mcp("docs", "stdio", "", cmd: "  "), [], "Enter the command."),
          (mcp("docs", "stdio", "", cmd: "npx"), [], nil),
          (mcp(creds: unnamed), [], "Name each header."),
          (mcp("docs", "stdio", "", cmd: "npx", creds: unnamed), [], "Name each variable."),
        ] as [(MCPServerEdit, Set<String>, String?)]).allSatisfy {
          MCPServerEditorSheet.problem(in: $0.0, taken: $0.1) == $0.2
        } && trimmed.name == "docs" && trimmed.originalName == "docs"
        && trimmed.url == "https://x.dev" && trimmed.command == "npx")
  }
}

#if os(macOS)
  @MainActor @Suite("Settings page, preferences, data and import", .serialized)
  struct SettingsPageAndPreferencesTests {
    private struct PanelFailure: LocalizedError {
      var errorDescription: String? { "the disk is full" }
    }
    private final class FontRow: NativeLayoutView {
      private let field: ContentField
      private let ready: EditedValue<Bool>
      private let observation = NativeObservation()
      private var context: NativeViewContext
      private lazy var request = AppKitSettingsRow(
        "settings.code-font-family", row: field, control: field.field)
      init(ready: EditedValue<Bool>, family: EditedValue<String>, in context: NativeViewContext) {
        (self.context, self.ready) = (context, ready)
        field = ContentField("Font family", text: family.binding, in: context)
        super.init(frame: .zero)
        addSubview(field)
        observation.bind {
          ready.value
        } update: { [weak self] loaded in
          guard let self else { return }
          field.isHidden = !loaded
          update(self.context)
        }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      func update(_ context: NativeViewContext) {
        self.context = context
        if ready.value { _ = request.update(in: context) }
      }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        request.revealIfMounted()
      }
      override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
        field.preferredSize(in: limit)
      }
    }
    private let log = ActionLog()
    private let store: UserDefaults
    init() throws { store = try makeScratchDefaults("settings-ui") }

    @Test func settingsPageNavigationAndSearch() async throws {
      let (selection, focusRequest, darkCanvas, family, familyReady) = (
        EditedValue("No such category"), EditedValue(true), EditedValue(false), EditedValue(""),
        EditedValue(false)
      )
      let categories = [
        SettingsPageCategory(
          "General", systemImage: "gearshape", content: NSTextField(labelWithString: "General pane")
        ),
        SettingsPageCategory(
          "Appearance", systemImage: "paintpalette",
          make: { ctx in
            NativeStack(
              spacing: 12,
              views: [
                SettingsSwitchRow(
                  title: "Dark canvas", detail: "", identifier: "settings.appearance",
                  isOn: darkCanvas.binding
                ).makeView(in: ctx), FontRow(ready: familyReady, family: family, in: ctx),
              ])
          }, update: { pane, ctx in (pane.subviews.last as? FontRow)?.update(ctx) }),
        SettingsPageCategory(
          "Servers", systemImage: "network", isWide: true,
          content: NSTextField(labelWithString: "Servers pane")),
      ]
      let entries = SettingsSearchIndex.entries(
        SettingsSearchScope(
          categories: categories.map(\.id), serverPanes: [.archived], serversCategory: "Servers",
          isMac: true))
      let search = SettingsSearchConfiguration(
        entries: entries, focusRequest: focusRequest.binding,
        openServerPane: { [log] in log.record("pane \($0.rawValue)") })
      var ctx = NativeViewContext()
      ctx.flattensGlass = true
      try await withWindow(
        SettingsPage(
          categories: categories, selection: selection.binding, search: search,
          back: log.tap("back")
        ).makeView(in: ctx), width: 900, height: 600
      ) { screen in
        await screen.settleTasks()
        screen.settle(0.1)
        try screen.expectShows("General pane")
        let field = try screen.firstSearch()
        let delegate = unsafe (screen.window.firstResponder as? NSText)?.delegate
        #expect(delegate === field && !focusRequest.value)
        @MainActor func searchQuery(_ text: String) throws {
          try screen.replaceText(in: field, with: text)
          screen.settle(0.1)
        }
        try searchQuery("code font family")
        try screen.pressReturn()
        await screen.settleTasks()
        try searchQuery("keyboard")
        familyReady.value = true
        await screen.settleTasks()
        try screen.type(" x")
        #expect(field.stringValue == "keyboard x" && family.value.isEmpty)
        familyReady.value = false
        await screen.settleTasks()
        try searchQuery("code font family")
        try screen.pressReturn()
        await screen.settleTasks()
        #expect(selection.value == "Appearance")
        familyReady.value = true
        await screen.settleTasks()
        screen.settle()
        try screen.type("Mono")
        #expect(family.value == "Mono")
        try searchQuery("archived sessions")
        try screen.pressReturn()
        #expect(log.entries == ["pane archived"])
        try searchQuery("theme")
        try screen.pressEscape()
        screen.settle(0.1)
        let escCleared = log.entries == ["pane archived"] && field.stringValue.isEmpty
        let escBack = try screen.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: [])
        try screen.click(try screen.center(ofRow: 1))
        let pickedApp = selection.value == "Appearance"
        try screen.set(try screen.firstSwitch(), isOn: true)
        try screen.selectRow(2)
        try screen.expectShows("Servers pane")
        try screen.clickButton(id: "settings-back", visibleOnly: true)
        let cmdW = try screen.pressShortcut(keyCode: 13, characters: "w", modifiers: .command)
        #expect(
          escCleared && escBack && pickedApp && darkCanvas.value && selection.value == "Servers"
            && cmdW && log.entries == ["pane archived", "back", "back", "back"])
      }
    }

    @Test func preferenceControlsExportAndImportSessions() async throws {
      let (code, defaults) = (CodeTypography.shared, UserDefaults.standard)
      defer {
        for key in [CodeTypography.sizeKey, CodeTypography.familyKey, CodeTypography.weightKey] {
          defaults.removeObject(forKey: key)
        }
        code.reload()
      }
      code.size = CodeTypography.defaultSize
      #expect(
        try TextExportDocument(file: TextExportDocument(text: "héllo").fileWrapper()).text
          == "héllo")
      #expect(throws: CocoaError.self) {
        try TextExportDocument(file: FileWrapper(regularFileWithContents: Data([0xFF, 0xFE])))
      }
      let hosts = [
        SettingChoice(id: "m1", title: "Build Mac"), SettingChoice(id: "m2", title: "Laptop"),
      ]
      let sources = [
        SettingChoice(id: "all", title: "All harnesses"),
        SettingChoice(id: "codex", title: "Codex"),
        SettingChoice(id: "claude", title: "Claude Code"),
      ]
      let (importGate, log) = (AsyncGate(), log)
      var actions = ServerSettingsActions()
      actions.importSessions = { host, source, limit, exact in
        log.record("import \(host) \(source) \(limit) \(exact ?? "-")")
        await importGate.wait()
        return "Imported 3"
      }
      try await withSlot(
        settingsFormRoot(store: store, ComposerSettingsSection()), width: 800, height: 800
      ) { screen in
        @MainActor func show<Pane: SettingsContent>(_ pane: Pane) {
          screen.show(settingsFormRoot(store: store, pane))
        }
        try screen.click(screen.switches[0])
        #expect(store.bool(forKey: ComposerPreferences.submitWithCommandReturnKey))
        await screen.settleTasks()
        try screen.expectShows("Return inserts a new line; Command-Return sends.")
        try screen.click(screen.switches[1])
        show(SessionSettingsSection())
        try screen.click(try screen.firstSwitch())
        show(ProjectBoardSettingsSection())
        try screen.click(try screen.first(SettingsSwitchView.self))
        show(LinksAndSessionsSettingsSection())
        for idx in [0, 1] { try screen.click(screen.switches[idx]) }
        show(InterfaceAppearanceSections())
        try screen.click(try screen.firstSwitch())
        for (choice, titled) in [
          (TranscriptViewDefault.terminal.title, TranscriptViewDefault.chat.title),
          (WorkspacePanelDefault.open.title, WorkspacePanelDefault.collapsed.title),
          (DefaultWorkspaceTab.changes.title, DefaultWorkspaceTab.files.title),
        ] { try screen.choose(choice, inPopUpTitled: titled) }
        try screen.replaceText(in: try #require(screen.textFields.last), with: "Menlo")
        try screen.click(try #require(screen.switches.last))
        show(GitSettingsPane(archiveWorktreeCleanup: true))
        try screen.click(try screen.firstSwitch())
        try screen.fillField("main")
        try screen.choose("Delete the worktree", inPopUp: try screen.firstPopUp())
        #expect(
          store.object(forKey: ComposerPreferences.alwaysSteerKey) as? Bool == false
            && store.object(forKey: SessionSettingsSection.backgroundTitlesKey) as? Bool == false
            && store.object(forKey: InterfacePreferences.projectBoardKey) as? Bool == false
            && store.object(forKey: InterfacePreferences.openLinksInAppKey) as? Bool == false
            && store.bool(forKey: InterfacePreferences.openSubagentsInPanelKey)
            && store.bool(forKey: InterfacePreferences.hideUnconfiguredHarnessesKey)
            && store.string(forKey: TranscriptViewDefault.key)
              == TranscriptViewDefault.terminal.rawValue
            && store.string(forKey: InterfacePreferences.workspacePanelKey) == "open"
            && store.string(forKey: InterfacePreferences.defaultWorkspaceTabKey)
              == DefaultWorkspaceTab.changes.rawValue
            && code.family == "Menlo" && code.isHeavier
            && store.bool(forKey: GitPreferences.alwaysUseWorktreeKey)
            && store.string(forKey: GitPreferences.defaultBaseBranchKey) == "main"
            && store.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey) == "true")
        show(ImportSessionsPane(hosts: hosts, sources: sources, actions: actions))
        SystemSideEffects.answer(panel: .OK, panelURL: tempURL("\(UUID())/no-write.txt"))
        MessageTextExport.save("text", name: "sample.txt", from: screen.host)
        screen.settle(0.2)
        #expect(SystemSideEffects.record.alertMessages == ["Could Not Save"])
        for (choice, titled) in [
          ("Laptop", "Build Mac"), ("Codex", "All harnesses"), ("100 sessions", "25 sessions"),
        ] { try screen.choose(choice, inPopUpTitled: titled) }
        try screen.clickButton(at: 0)
        try await screen.letTasksRun()
        #expect(
          screen.allViews.contains { $0 is NSProgressIndicator } && screen.buttonFrames.isEmpty)
        importGate.open()
        try await screen.letTasksRun()
        #expect(log.take() == ["import m2 codex 100 -"])
        try screen.expectShows("Imported 3")
        show(ImportSessionsPane(hosts: hosts, sources: sources, actions: actions))
        try screen.choose("Session by ID", inPopUpTitled: "Recent sessions")
        #expect(
          screen.popUps.contains { $0.title == "Claude Code" } && screen.buttonFrames.isEmpty)
        try screen.fillField(" abc ")
        try screen.pressReturn()
        try await screen.letTasksRun()
        #expect(log.take() == ["import m1 claude 25 abc"])
      }
    }

    @Test func pickerVisibilityDataFlowDocumentsAndImport() async throws {
      let entries = [
        PickerVisibilityEntry(name: "codex", title: "Codex", group: .harnesses),
        PickerVisibilityEntry(name: "polly", title: "Polly", group: .agents),
      ]
      let (attempts, store) = (EditedValue(0), store)
      try await withSlot(
        settingsFormRoot(
          store: store,
          PickerVisibilitySetting(
            source: PickerVisibilitySource(server: "one") {
              attempts.value += 1
              return attempts.value == 1 ? .failed("Offline") : .loaded(entries)
            })), width: 800, height: 400
      ) { screen in
        try await screen.letTasksRun()
        try screen.expectShows("Couldn't load this server's harnesses and agents: Offline")
        try screen.clickButton(at: 0)
        try await screen.letTasksRun()
        try screen.expectShows("Showing all 2.")
        try screen.clickButton(at: 0)
        #expect(screen.waitSheet())
        let polly = try screen.button("settings.picker-visibility-toggle-polly")
        try screen.click(
          polly.convert(CGPoint(x: 8, y: polly.bounds.midY), to: screen.activeWindow.contentView))
        #expect(
          PickerVisibility.hiddenNames(store.string(forKey: PickerVisibility.key)) == ["polly"])
        try screen.clickButton(id: "sheet-done")
        #expect(screen.waitSheet(false))
        try screen.expectShows("Showing 1 of 2. Hidden: Polly.")
        try screen.clickButton(at: 1)
        #expect(store.string(forKey: PickerVisibility.key) == nil)
        let staleGate = AsyncGate()
        let source = EditedValue(
          PickerVisibilitySource(server: "one") {
            await staleGate.wait()
            return .failed("The last server")
          })
        screen.show(
          ObservedSlot(
            { source.value },
            apply: { next, inner in
              var ctx = NativeViewContext(view: inner)
              ctx.settingsDefaults = store
              inner.mount(
                make: { PickerVisibilityControls(source: next, in: ctx) },
                update: { ($0 as? PickerVisibilityControls)?.update(next, in: ctx) })
            }))
        try await screen.letTasksRun()
        source.value = PickerVisibilitySource(server: "two") { .loaded(entries) }
        try await screen.letTasksRun()
        staleGate.open()
        try await screen.letTasksRun()
        try screen.expectShows("Showing all 2.", hidden: ["The last server"])
        store.set("17", forKey: "omnigent:ui-font-size")
        let theme = ThemePreferences(defaults: store)
        let flow = SettingsDataFlow(theme: theme, defaults: store)
        screen.window.setContentSize(NSSize(width: 800, height: 800))
        screen.show(settingsFormRoot(store: store, SettingsDataSection(flow: flow)))
        try screen.clickButton(at: 0)
        let exportedSettings = try SettingsPortability.settings(
          in: try #require(flow.exporting).data)
        #expect(flow.isExporting && exportedSettings["omnigent:ui-font-size"] == "17")
        flow.isExporting = false
        #expect(flow.exporting == nil)
        let goodURL = tempURL("settings-\(UUID()).json")
        try Data(
          #"{"version":1,"settings":{"\#(ThemePreferences.modeKey)":"dark","omnigent:ui-font-size":"18"}}"#
            .utf8
        ).write(to: goodURL)
        defer { try? FileManager.default.removeItem(at: goodURL) }
        flow.finishImport(.success(goodURL))
        #expect(store.string(forKey: "omnigent:ui-font-size") == "18" && theme.mode == .dark)
        flow.finishExport(.failure(PanelFailure()))
        try await screen.letTasksRun()
        try screen.expectShows("Could not export: the disk is full")
        flow.finishExport(.success(FileManager.default.temporaryDirectory))
        try await screen.letTasksRun()
        try screen.expectShows("Settings exported.")
        flow.resetAppearance()
        #expect(
          store.object(forKey: "omnigent:ui-font-size") == nil && flow.status == "Appearance reset."
        )
      }
    }
  }
#endif
