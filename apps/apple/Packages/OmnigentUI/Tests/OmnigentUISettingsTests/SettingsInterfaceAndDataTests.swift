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
      .init(
        categories: ["General", "Appearance", "Servers"], serverPanes: [.harnesses, .archived],
        serversCategory: "Servers", isMac: true))
    let touch = SettingsSearchIndex.entries(
      .init(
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
      for (raw, err): (String, SettingsPortability.ImportError) in [
        ("{", .invalidJSON), (#"{"settings":{}}"#, .notSettings),
        (#"{"version":1,"settings":{"evil":"x"}}"#, .notSettings),
        (#"{"version":1,"settings":{"web-theme":3}}"#, .notSettings),
        (#"{"version":true,"settings":{}}"#, .notSettings),
      ] { #expect(throws: err) { try SettingsPortability.settings(in: Data(raw.utf8)) } }
      defaults.set("light", forKey: "omnigent:terminal-theme")
      let applied = SettingsPortability.apply(
        [
          GitPreferences.alwaysUseWorktreeKey: "true", "omnigent:ui-font-size": "16",
          "web-theme": "dark",
        ], to: defaults)
      defaults.set("dark", forKey: ThemePreferences.modeKey)
      defaults.set("main", forKey: GitPreferences.defaultBaseBranchKey)
      let theme = ThemePreferences(defaults: defaults)
      SettingsPortability.resetAppearance(defaults)
      theme.reload(from: defaults)
      #expect(
        applied == 3 && defaults.object(forKey: "omnigent:terminal-theme") == nil
          && defaults.object(forKey: "omnigent:ui-font-size") as? Double == 16
          && theme.mode == .system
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
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    let now = Date(timeIntervalSince1970: 1_793_880_000)
    let stamp = Int64(now.timeIntervalSince1970)
    let sessions = [
      ("today-1", 0.1), ("old", 90), ("today-2", 0.2), ("yesterday", 1), ("week", 3), ("month", 20),
    ].map { id, ago -> OmnigentUIComponents.SessionSummary in
      var item = PreviewData.sessions[0]
      (item.id, item.updatedAt) = (id, Int64(now.timeIntervalSince1970 - ago * 86_400))
      return item
    }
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
      .init(name: " docs ", isNew: true, url: " https://x.dev ", command: " npx "))
    #expect(
      stored == #"["debby","polly"]"# && PickerVisibility.hiddenNames(stored) == ["debby", "polly"]
        && PickerVisibility.hiddenNames("{not json").isEmpty
        && PickerVisibility.shown(
          entries, name: \.name, id: \.name, selectedID: "debby", hidden: ["debby", "polly"]
        ).map(\.name) == ["claude-native-ui", "debby"]
        && PickerVisibility.summary(entries, hidden: ["debby", "polly"])
          == "Showing 1 of 3. Hidden: debby and polly."
        && Set(groups.map(\.label)).count == groups.count && groups.count == 5
        && [
          ("Today", ["today-1", "today-2"]), ("Yesterday", ["yesterday"]),
          ("Previous 7 days", ["week"]), ("Previous 30 days", ["month"]),
        ].allSatisfy { label, ids in groups.first { $0.label == label }?.sessions.map(\.id) == ids }
        && ArchivedRetention.expired(sessions, info: info, days: 30, now: now) == ["old"]
        && [nil, Int.max].allSatisfy {
          ArchivedRetention.expired(sessions, info: info, days: $0, now: now).isEmpty
        } && ArchivedRetention.days("30") == 30 && ArchivedRetention.days("0") == nil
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
      private let obs = NativeObservation()
      private var ctx: NativeViewContext
      private lazy var req = AppKitSettingsRow(
        "settings.code-font-family", row: field, control: field.field)
      init(ready: EditedValue<Bool>, family: EditedValue<String>, in ctx: NativeViewContext) {
        (self.ctx, self.ready) = (ctx, ready)
        field = ContentField("Font family", text: family.binding, in: ctx)
        super.init(frame: .zero)
        addSubview(field)
        obs.bind {
          ready.value
        } update: { [weak self] loaded in
          guard let self else { return }
          field.isHidden = !loaded
          update(self.ctx)
        }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      func update(_ ctx: NativeViewContext) {
        self.ctx = ctx
        if ready.value { _ = req.update(in: ctx) }
      }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        req.revealIfMounted()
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
                ).makeView(in: ctx),
                FontRow(ready: familyReady, family: family, in: ctx),
              ])
          }, update: { pane, ctx in (pane.subviews.last as? FontRow)?.update(ctx) }),
        SettingsPageCategory(
          "Servers", systemImage: "network", isWide: true,
          content: NSTextField(labelWithString: "Servers pane")),
      ]
      let search = SettingsSearchConfiguration(
        entries: SettingsSearchIndex.entries(
          .init(
            categories: categories.map(\.id), serverPanes: [.archived], serversCategory: "Servers",
            isMac: true)),
        focusRequest: focusRequest.binding,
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
        let field = try screen.firstSearch()
        let focused = unsafe (screen.window.firstResponder as? NSText)?.delegate === field
        @MainActor func find(_ text: String, commit: Bool = false) -> UIStep {
          .act { scr in
            try scr.replaceText(in: field, with: text)
            scr.settle(0.1)
            if commit {
              try scr.pressReturn()
              await scr.settleTasks()
            }
          }
        }
        try await screen.drive(
          .has("General pane"), .exp(focused && !focusRequest.value),
          find("code font family", commit: true), find("keyboard"),
          .act { _ in familyReady.value = true }, .wait, .type(" x"),
          .exp(field.stringValue == "keyboard x" && family.value.isEmpty),
          .act { _ in familyReady.value = false }, .wait,
          find("code font family", commit: true), .exp(selection.value == "Appearance"),
          .act { _ in familyReady.value = true }, .wait, .tick, .type("Mono"),
          .exp(family.value == "Mono"), find("archived sessions", commit: true),
          .exp(log.entries == ["pane archived"]), find("theme"), .esc, .slp(0.1),
          .exp(log.entries == ["pane archived"] && field.stringValue.isEmpty),
          .exp(try screen.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: [])),
          .act { try $0.click(try $0.center(ofRow: 1)) }, .exp(selection.value == "Appearance"),
          .act {
            try $0.set(try $0.firstSwitch(), isOn: true)
            try $0.selectRow(2)
          }, .has("Servers pane"), .btnID("settings-back", visibleOnly: true),
          .exp(
            try screen.pressShortcut(keyCode: 13, characters: "w", modifiers: .command)
              && darkCanvas.value && selection.value == "Servers"
              && log.entries == ["pane archived", "back", "back", "back"]))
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
      let hosts = [SettingChoice(id: "m1", title: "Build Mac"), .init(id: "m2", title: "Laptop")]
      let sources = [
        SettingChoice(id: "all", title: "All harnesses"), .init(id: "codex", title: "Codex"),
        .init(id: "claude", title: "Claude Code"),
      ]
      let (importGate, log) = (AsyncGate(), log)
      var actions = ServerSettingsActions()
      actions.importSessions = { host, src, limit, exact in
        log.record("import \(host) \(src) \(limit) \(exact ?? "-")")
        await importGate.wait()
        return "Imported 3"
      }
      @MainActor func form<Pane: SettingsContent>(_ pane: Pane) -> UIStep {
        .show(settingsFormRoot(store: store, pane))
      }
      try await withSlot(
        settingsFormRoot(store: store, ComposerSettingsSection()), width: 800, height: 800
      ) { screen in
        try await screen.drive(
          .swi(0), .exp(store.bool(forKey: ComposerPreferences.submitWithCommandReturnKey)), .wait,
          .has("Return inserts a new line; Command-Return sends."), .swi(1),
          form(SessionSettingsSection()), .swi(0), form(ProjectBoardSettingsSection()),
          .act { try $0.click(try $0.first(SettingsSwitchView.self)) },
          form(LinksAndSessionsSettingsSection()), .swi(0, 1),
          form(InterfaceAppearanceSections()), .swi(0),
          .pop(TranscriptViewDefault.terminal.title, TranscriptViewDefault.chat.title),
          .pop(WorkspacePanelDefault.open.title, WorkspacePanelDefault.collapsed.title),
          .pop(DefaultWorkspaceTab.changes.title, DefaultWorkspaceTab.files.title),
          .act { try $0.replaceText(in: try #require($0.textFields.last), with: "Menlo") },
          .swiLast, form(GitSettingsPane(archiveWorktreeCleanup: true)), .swi(0), .fld("main"),
          .pick("Delete the worktree"),
          .exp(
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
              && store.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey) == "true"),
          form(ImportSessionsPane(hosts: hosts, sources: sources, actions: actions)),
          .act {
            SystemSideEffects.answer(panel: .OK, panelURL: tempURL("\(UUID())/no-write.txt"))
            MessageTextExport.save("text", name: "sample.txt", from: $0.host)
            $0.settle(0.2)
          }, .exp(SystemSideEffects.record.alertMessages == ["Could Not Save"]),
          .pop("Laptop", "Build Mac"), .pop("Codex", "All harnesses"),
          .pop("100 sessions", "25 sessions"), .btn(0), .tasks,
          .exp(
            screen.allViews.contains { $0 is NSProgressIndicator } && screen.buttonFrames.isEmpty),
          .act { _ in importGate.open() }, .tasks, .exp(log.take() == ["import m2 codex 100 -"]),
          .has("Imported 3"),
          form(ImportSessionsPane(hosts: hosts, sources: sources, actions: actions)),
          .pop("Session by ID", "Recent sessions"),
          .exp(screen.popUps.contains { $0.title == "Claude Code" } && screen.buttonFrames.isEmpty),
          .fld(" abc "), .ret, .tasks, .exp(log.take() == ["import m1 claude 25 abc"]))
      }
    }

    @Test func pickerVisibilityDataFlowDocumentsAndImport() async throws {
      let entries = [
        PickerVisibilityEntry(name: "codex", title: "Codex", group: .harnesses),
        .init(name: "polly", title: "Polly", group: .agents),
      ]
      let (attempts, store, staleGate) = (EditedValue(0), store, AsyncGate())
      let source = EditedValue(
        PickerVisibilitySource(server: "one") {
          await staleGate.wait()
          return .failed("The last server")
        })
      let goodURL = tempURL("settings-\(UUID()).json")
      try Data(
        #"{"version":1,"settings":{"\#(ThemePreferences.modeKey)":"dark","omnigent:ui-font-size":"18"}}"#
          .utf8
      ).write(to: goodURL)
      defer { try? FileManager.default.removeItem(at: goodURL) }
      try await withSlot(
        settingsFormRoot(
          store: store,
          PickerVisibilitySetting(
            source: PickerVisibilitySource(server: "one") {
              attempts.value += 1
              return attempts.value == 1 ? .failed("Offline") : .loaded(entries)
            })), width: 800, height: 400
      ) { screen in
        let theme = ThemePreferences(defaults: store)
        let flow = SettingsDataFlow(theme: theme, defaults: store)
        try await screen.drive(
          .tasks, .has("Couldn't load this server's harnesses and agents: Offline"), .btn(0),
          .tasks, .has("Showing all 2."), .btn(0), .sht(),
          .act { scr in
            let polly = try scr.button("settings.picker-visibility-toggle-polly")
            try scr.click(
              polly.convert(CGPoint(x: 8, y: polly.bounds.midY), to: scr.activeWindow.contentView))
          },
          .exp(
            PickerVisibility.hiddenNames(store.string(forKey: PickerVisibility.key)) == ["polly"]),
          .btnID("sheet-done"), .sht(false), .has("Showing 1 of 2. Hidden: Polly."), .btn(1),
          .exp(store.string(forKey: PickerVisibility.key) == nil),
          .show(
            ObservedSlot(
              { source.value },
              apply: { next, inner in
                var ctx = NativeViewContext(view: inner)
                ctx.settingsDefaults = store
                inner.mount(
                  make: { PickerVisibilityControls(source: next, in: ctx) },
                  update: { ($0 as? PickerVisibilityControls)?.update(next, in: ctx) })
              })), .tasks,
          .act { _ in source.value = PickerVisibilitySource(server: "two") { .loaded(entries) } },
          .tasks, .act { _ in staleGate.open() }, .tasks,
          .see(["Showing all 2."], hidden: ["The last server"]),
          .act {
            store.set("17", forKey: "omnigent:ui-font-size")
            $0.window.setContentSize(NSSize(width: 800, height: 800))
            $0.show(settingsFormRoot(store: store, SettingsDataSection(flow: flow)))
          }, .btn(0),
          .exp(
            flow.isExporting
              && (try SettingsPortability.settings(in: try #require(flow.exporting).data))[
                "omnigent:ui-font-size"] == "17"
          ),
          .act { _ in
            flow.isExporting = false
            flow.finishImport(.success(goodURL))
          },
          .exp(
            flow.exporting == nil && store.string(forKey: "omnigent:ui-font-size") == "18"
              && theme.mode == .dark))
        for (result, expected): (Result<URL, any Error>, String) in [
          (.failure(PanelFailure()), "Could not export: the disk is full"),
          (.success(FileManager.default.temporaryDirectory), "Settings exported."),
        ] {
          flow.finishExport(result)
          try await screen.drive(.tasks, .has(expected))
        }
        flow.resetAppearance()
        #expect(
          store.object(forKey: "omnigent:ui-font-size") == nil && flow.status == "Appearance reset."
        )
      }
    }
  }
#endif
