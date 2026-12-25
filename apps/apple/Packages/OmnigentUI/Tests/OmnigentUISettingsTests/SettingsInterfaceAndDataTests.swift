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
  @Test func searchPortabilityPickerArchiveAndMCP() throws {
    let entries = SettingsSearchIndex.entries(
      .init(
        categories: ["General", "Appearance", "Servers"], serverPanes: [.harnesses, .archived],
        serversCategory: "Servers", isMac: true))
    let touch = SettingsSearchIndex.entries(
      .init(
        categories: ["General", "Appearance"], serverPanes: [.harnesses], serversCategory: nil,
        isMac: false))
    try withDefs("SettingsPortability") { defaults in
      defaults.set("dark", forKey: "web-theme")
      defaults.set(true, forKey: GitPreferences.alwaysUseWorktreeKey)
      defaults.set(14.0, forKey: "omnigent:ui-font-size")
      defaults.set("nope", forKey: "omnigent:not-exported")
      let data = try SettingsPortability.export(defaults)
      let file = try req(JSONSerialization.jsonObject(with: data) as? [String: Any])
      for (raw, err): (String, SettingsPortability.ImportError) in [
        ("{", .invalidJSON), (#"{"version":1,"settings":{"evil":"x"}}"#, .notSettings),
        (#"{"version":true,"settings":{}}"#, .notSettings),
      ] { #expect(throws: err) { try SettingsPortability.settings(in: Data(raw.utf8)) } }
      defaults.set("light", forKey: "omnigent:terminal-theme")
      let applied = SettingsPortability.apply(
        [GitPreferences.alwaysUseWorktreeKey: "true", "omnigent:ui-font-size": "16"], to: defaults)
      defaults.set("dark", forKey: ThemePreferences.modeKey)
      defaults.set("main", forKey: GitPreferences.defaultBaseBranchKey)
      let theme = ThemePreferences(defaults: defaults)
      _ = (SettingsPortability.resetAppearance(defaults), theme.reload(from: defaults))
      chk(
        entries.contains { $0.title == "Send with Command-Return" },
        !touch.contains { $0.title == "Browser engine" },
        SettingsSearchIndex.results("send", in: entries).first?.title == "Send with Command-Return",
        SettingsSearchIndex.results("⌥⌘S", in: entries).map(\.title) == ["Find a session by name"],
        file["version"] as? Int == 1,
        file["settings"] as? [String: String] == [
          "web-theme": "dark", GitPreferences.alwaysUseWorktreeKey: "true",
          "omnigent:ui-font-size": "14",
        ], applied == 2, defaults.object(forKey: "omnigent:terminal-theme") == nil,
        theme.mode == .system,
        defaults.string(forKey: GitPreferences.defaultBaseBranchKey) == "main"
      )
    }
    let visEntries = [
      PickerVisibilityEntry(name: "claude-native-ui", title: "Claude Code", group: .harnesses),
      .init(name: "debby", title: "debby", group: .agents),
      .init(name: "polly", title: "polly", group: .agents),
    ]
    let stored = PickerVisibility.stored(["polly", "debby"])
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    let (now, stamp) = (epoch(1_793_880_000), Int64(1_793_880_000))
    let sessions = [("today-1", 0.1), ("old", 90), ("yesterday", 1), ("month", 20)].map {
      OmnigentUIComponents.SessionSummary(
        id: $0.0, title: PData.sessions[0].title,
        updatedAt: Int64(now.timeIntervalSince1970 - $0.1 * 86_400))
    }
    let groups = ArchivedGroup.groups(sessions, now: now, calendar: cal)
    let info = [
      "old": ArchivedSessionInfo(archivedAt: stamp - 40 * 86_400, canDelete: true),
      "month": ArchivedSessionInfo(archivedAt: stamp - 40 * 86_400, canDelete: false),
    ]
    func mcp(
      _ name: String = "docs", _ trans: String = "http", _ url: String = "https://x.dev/mcp",
      cmd: String = "", creds: [MCPCredentialEdit] = []
    ) -> MCPServerEdit {
      .init(name: name, isNew: true, transport: trans, url: url, command: cmd, credentials: creds)
    }
    let trimmed = MCPServerEditorSheet.finished(
      .init(name: " docs ", isNew: true, url: " https://x.dev ", command: " npx "))
    chk(
      stored == #"["debby","polly"]"#, PickerVisibility.hiddenNames(stored) == ["debby", "polly"],
      PickerVisibility.shown(
        visEntries, name: \.name, id: \.name, selectedID: "debby", hidden: ["debby", "polly"]
      ).map(\.name) == ["claude-native-ui", "debby"],
      PickerVisibility.summary(visEntries, hidden: ["debby", "polly"])
        == "Showing 1 of 3. Hidden: debby and polly.",
      groups.first { $0.label == "Today" }?.sessions.map(\.id) == ["today-1"],
      ArchivedRetention.expired(sessions, info: info, days: 30, now: now) == ["old"],
      ArchivedRetention.days("30") == 30, ArchivedRetention.days("0") == nil,
      ServerSettingsPane.allCases.filter(\.isAdmin) == [
        .adminGeneral, .members, .policies, .sharing,
      ],
      [
        (mcp(), Set<String>(), nil as String?), (mcp("  "), [], "Name the server."),
        (mcp(" docs "), ["docs"], "Another MCP server has this name."),
        (mcp("docs", "http", "ftp://x.dev"), [], "Use an HTTP or HTTPS URL."),
        (mcp("docs", "stdio", "", cmd: "  "), [], "Enter the command."),
        (mcp(creds: [.init(name: " ", existing: false)]), [], "Name each header."),
      ].allSatisfy { MCPServerEditorSheet.problem(in: $0.0, taken: $0.1) == $0.2 },
      trimmed.name == "docs", trimmed.url == "https://x.dev")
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
      private let ready: Val<Bool>
      private let obs = NativeObservation()
      private var env: Ctx
      private lazy var rowReq = AppKitSettingsRow(
        "settings.code-font-family", row: field, control: field.field)
      init(ready: Val<Bool>, family: Val<String>, in env: Ctx) {
        (self.env, self.ready) = (env, ready)
        field = ContentField("Font family", text: family.binding, in: env)
        super.init(frame: .zero)
        addSubview(field)
        obs.bind {
          ready.value
        } update: { [weak self] loaded in
          guard let self else { return }
          field.isHidden = !loaded
          update(self.env)
        }
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      func update(_ env: Ctx) {
        self.env = env
        if ready.value { _ = rowReq.update(in: env) }
      }
      override func viewDidMoveToWindow() {
        _ = (super.viewDidMoveToWindow(), rowReq.revealIfMounted())
      }
      override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
        field.preferredSize(in: limit)
      }
    }
    private let log = ActionLog()
    private let store: UserDefaults
    init() throws { store = try makeDefs("settings-ui") }
    @Test func settingsPageNavigationAndSearch() async throws {
      let (selection, focusRequest, darkCanvas) = (Val("No such category"), Val(true), Val(false))
      let (family, familyReady) = (Val(""), Val(false))
      let categories = [
        SettingsPageCategory("General", systemImage: "gearshape", content: lbl("General pane")),
        SettingsPageCategory(
          "Appearance", systemImage: "paintpalette",
          make: { env in
            NativeStack(
              spacing: 12,
              views: [
                SettingsSwitchRow(
                  title: "Dark canvas", detail: "", identifier: "settings.appearance",
                  isOn: darkCanvas.binding
                ).makeView(in: env), FontRow(ready: familyReady, family: family, in: env),
              ])
          }, update: { pane, env in (pane.subviews.last as? FontRow)?.update(env) }),
        SettingsPageCategory(
          "Servers", systemImage: "network", isWide: true, content: lbl("Servers pane")),
      ]
      let search = SettingsSearchConfiguration(
        entries: SettingsSearchIndex.entries(
          .init(
            categories: categories.map(\.id), serverPanes: [.archived], serversCategory: "Servers",
            isMac: true)), focusRequest: focusRequest.binding,
        openServerPane: { [log] in log.add("pane \($0.rawValue)") })
      try await withWindow(
        SettingsPage(
          categories: categories, selection: selection.binding, search: search,
          back: log.tap("back")
        ).makeView(in: ctx(\.flattensGlass, true)), width: 900, height: 600
      ) { screen in
        _ = (await screen.settleTasks(), screen.settle(0.1))
        let field = try screen.firstSearch()
        let focused = unsafe (screen.responder as? NSText)?.delegate === field
        @MainActor func find(_ text: String, commit: Bool = false) -> UIStep {
          .act { scr in
            _ = (try scr.replaceText(in: field, with: text), scr.settle(0.1))
            if commit { _ = (try scr.pressReturn(), await scr.settleTasks()) }
          }
        }
        try await screen.drive(
          .has("General pane"), .exp(focused && !focusRequest.value),
          find("code font family", commit: true), .exp(selection.value == "Appearance"),
          .run { familyReady.value = true }, .wait, .tick, .type("Mono"),
          .exp(family.value == "Mono"), find("archived sessions", commit: true),
          .exp(log.entries == ["pane archived"]), find("theme"), .esc, .slp(0.1),
          .exp(field.stringValue.isEmpty),
          .act {
            try $0.click($0.center(ofRow: 1))
            try $0.set($0.firstSwitch(), isOn: true)
            try $0.selectRow(2)
          }, .has("Servers pane"), .vis("settings-back"),
          .exp(
            try screen.pressShortcut(keyCode: 13, characters: "w", modifiers: .command)
              && darkCanvas.value && selection.value == "Servers"
              && log.entries == ["pane archived", "back", "back"]))
      }
    }
    @Test func preferenceControlsPickerVisibilityAndDataFlow() async throws {
      let (code, defaults) = (CodeTypography.shared, stdDefs)
      defer {
        for key in [CodeTypography.sizeKey, CodeTypography.familyKey, CodeTypography.weightKey] {
          defaults.removeObject(forKey: key)
        }
        code.reload()
      }
      code.size = CodeTypography.defaultSize
      chk(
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
        _ = (log.add("import \(host) \(src) \(limit) \(exact ?? "-")"), await importGate.wait())
        return "Imported 3"
      }
      let entries = [
        PickerVisibilityEntry(name: "codex", title: "Codex", group: .harnesses),
        .init(name: "polly", title: "Polly", group: .agents),
      ]
      let (attempts, store, staleGate) = (Val(0), store, AsyncGate())
      let source = Val(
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
      @MainActor func form<Pane: SettingsContent>(_ pane: Pane) -> UIStep {
        .show(settingsFormRoot(store: store, pane))
      }
      try await withSlot(
        settingsFormRoot(store: store, ComposerSettingsSection()), width: 800, height: 800
      ) { screen in
        let theme = ThemePreferences(defaults: store)
        let flow = SettingsDataFlow(theme: theme, defaults: store)
        try await screen.drive(
          .swi(0), .exp(store.bool(forKey: ComposerPreferences.submitWithCommandReturnKey)),
          .swi(1), form(SessionSettingsSection()), .swi(0), form(ProjectBoardSettingsSection()),
          .act { try $0.click($0.first(SettingsSwitchView.self)) },
          form(LinksAndSessionsSettingsSection()), .swi(0, 1), form(InterfaceAppearanceSections()),
          .swi(0), .pop(TranscriptViewDefault.terminal.title, TranscriptViewDefault.chat.title),
          .pop(WorkspacePanelDefault.open.title, WorkspacePanelDefault.collapsed.title),
          .act { try $0.replaceText(in: req($0.textFields.last), with: "Menlo") }, .swiLast,
          form(GitSettingsPane(archiveWorktreeCleanup: true)), .swi(0), .fld("main"),
          .pick("Delete the worktree"),
          .exp(
            store.object(forKey: ComposerPreferences.alwaysSteerKey) as? Bool == false
              && store.object(forKey: SessionSettingsSection.backgroundTitlesKey) as? Bool == false
              && store.object(forKey: InterfacePreferences.projectBoardKey) as? Bool == false
              && store.bool(forKey: InterfacePreferences.openSubagentsInPanelKey)
              && store.string(forKey: TranscriptViewDefault.key)
                == TranscriptViewDefault.terminal.rawValue
              && code.family == "Menlo"
              && code.isHeavier && store.bool(forKey: GitPreferences.alwaysUseWorktreeKey)
              && store.string(forKey: GitPreferences.defaultBaseBranchKey) == "main"
              && store.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey) == "true"),
          form(ImportSessionsPane(hosts: hosts, sources: sources, actions: actions)),
          .act {
            Side.answer(panel: .OK, panelURL: tempURL("\(UUID())/no-write.txt"))
            _ = (MessageTextExport.save("text", name: "sample.txt", from: $0.host), $0.settle(0.2))
          }, .exp(Side.record.alertMessages == ["Could Not Save"]), .pop("Laptop", "Build Mac"),
          .pop("Codex", "All harnesses"), .pop("100 sessions", "25 sessions"), .btn(0), .tasks,
          .run { importGate.open() }, .tasks, log.got(["import m2 codex 100 -"]),
          .has("Imported 3"),
          form(
            PickerVisibilitySetting(
              source: PickerVisibilitySource(server: "one") {
                attempts.value += 1
                return attempts.value == 1 ? .failed("Offline") : .loaded(entries)
              })), .tasks, .has("Offline"), .btn(0), .tasks, .has("Showing all 2."), .btn(0),
          .sht(),
          .act { scr in
            let polly = try scr.button("settings.picker-visibility-toggle-polly")
            try scr.click(
              polly.convert(pos(8, polly.bounds.midY), to: scr.activeWindow.contentView))
          }, .btnID("sheet-done"), .sht(false), .has("Showing 1 of 2. Hidden: Polly."), .btn(1),
          .exp(store.string(forKey: PickerVisibility.key) == nil),
          .show(
            ObservedSlot(
              { source.value },
              apply: { next, inner in
                var env = Ctx(view: inner)
                env.settingsDefaults = store
                inner.mount(
                  { PickerVisibilityControls(source: next, in: env) },
                  { ($0 as? PickerVisibilityControls)?.update(next, in: env) })
              })), .tasks,
          .run { source.value = PickerVisibilitySource(server: "two") { .loaded(entries) } },
          .tasks, .run { staleGate.open() }, .tasks,
          .see(["Showing all 2."], hidden: ["The last server"]),
          .run { store.set("17", forKey: "omnigent:ui-font-size") },
          form(SettingsDataSection(flow: flow)), .btn(0),
          .exp(flow.isExporting),
          .run {
            flow.isExporting = false
            flow.finishImport(.success(goodURL))
          },
          .exp(store.string(forKey: "omnigent:ui-font-size") == "18" && theme.mode == .dark))
        flow.finishExport(.failure(PanelFailure()))
        try await screen.drive(.tasks, .has("Could not export: the disk is full"))
        flow.resetAppearance()
        chk(
          store.object(forKey: "omnigent:ui-font-size") == nil, flow.status == "Appearance reset.")
      }
    }
  }
#endif
