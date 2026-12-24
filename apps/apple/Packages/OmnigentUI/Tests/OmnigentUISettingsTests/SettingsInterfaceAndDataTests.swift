import Foundation
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI

  @testable import OmnigentUITestSupport
#endif

@Suite("Settings search index, portability and picker visibility")
@MainActor
struct SettingsCrossPlatformLogicTests {
  @Test("Search index filters by scope and ranks words and keyboard chords")
  func searchIndex() {
    let entries = SettingsSearchIndex.entries(
      SettingsSearchScope(
        categories: ["General", "Appearance", "Servers"],
        serverPanes: [.harnesses, .archived], serversCategory: "Servers", isMac: true))
    #expect(entries.contains { $0.title == "Send with Command-Return" })
    #expect(entries.contains { $0.target == .serverPane(.archived) && $0.anchor != nil })
    #expect(!entries.contains { $0.target == .serverPane(.advisor) })

    let touch = SettingsSearchIndex.entries(
      SettingsSearchScope(
        categories: ["General", "Appearance"], serverPanes: [.harnesses], serversCategory: nil,
        isMac: false))
    #expect(!touch.contains { $0.title == "Browser engine" })
    #expect(touch.contains { $0.target == .serverPane(.harnesses) && $0.location == "Server" })

    #expect(
      SettingsSearchIndex.results("send", in: entries).first?.title == "Send with Command-Return")
    for query in ["opt cmd s", "⌥⌘S", "cmd+option+s"] {
      #expect(
        SettingsSearchIndex.results(query, in: entries).map(\.title) == [
          "Find a session by name"
        ])
    }
    #expect(
      !SettingsSearchIndex.results("cmd a", in: entries).map(\.title).contains(
        "Archive current session"))
  }

  @Test("Settings portability exports web JSON, validates imports, overwrites, and resets appearance")
  func portability() throws {
    let suite = "SettingsPortability-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    defaults.set("dark", forKey: "web-theme")
    defaults.set(true, forKey: GitPreferences.alwaysUseWorktreeKey)
    defaults.set(14.0, forKey: "omnigent:ui-font-size")
    defaults.set("nope", forKey: "omnigent:not-exported")
    let data = try SettingsPortability.export(defaults)
    let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(file["version"] as? Int == 1)
    #expect(
      file["settings"] as? [String: String] == [
        "web-theme": "dark", GitPreferences.alwaysUseWorktreeKey: "true",
        "omnigent:ui-font-size": "14",
      ])
    #expect(try SettingsPortability.settings(in: data).count == 3)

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
    #expect(count == 3)
    #expect(defaults.object(forKey: "omnigent:terminal-theme") == nil)
    #expect(defaults.object(forKey: "omnigent:ui-font-size") as? Double == 16)

    defaults.set("dark", forKey: ThemePreferences.modeKey)
    defaults.set("main", forKey: GitPreferences.defaultBaseBranchKey)
    let theme = ThemePreferences(defaults: defaults)
    SettingsPortability.resetAppearance(defaults)
    theme.reload(from: defaults)
    #expect(theme.mode == .system)
    #expect(defaults.string(forKey: GitPreferences.defaultBaseBranchKey) == "main")
  }

  @Test("Picker visibility round-trips storage and keeps the selected hidden entry visible")
  func pickerVisibility() {
    let entries = [
      PickerVisibilityEntry(name: "claude-native-ui", title: "Claude Code", group: .harnesses),
      PickerVisibilityEntry(name: "debby", title: "debby", group: .agents),
      PickerVisibilityEntry(name: "polly", title: "polly", group: .agents),
    ]
    let stored = PickerVisibility.stored(["polly", "debby"])
    #expect(stored == #"["debby","polly"]"#)
    #expect(PickerVisibility.hiddenNames(stored) == ["debby", "polly"])
    #expect(PickerVisibility.hiddenNames("{not json").isEmpty)

    let shown = PickerVisibility.shown(
      entries, name: \.name, id: \.name, selectedID: "debby", hidden: ["debby", "polly"])
    #expect(shown.map(\.name) == ["claude-native-ui", "debby"])
    #expect(
      PickerVisibility.summary(entries, hidden: ["debby", "polly"])
        == "Showing 1 of 3. Hidden: debby and polly.")
  }
}

#if os(macOS)
  @Suite("Settings page navigation and live search", .serialized)
  @MainActor
  struct SettingsPageAndSearchTests {
    private let selection = EditedValue("General")
    private let focusRequest = EditedValue(false)
    private let darkCanvas = EditedValue(false)
    private let family = EditedValue("")
    private let familyReady = EditedValue(true)
    private let log = ActionLog()

    private final class FontRow: NativeLayoutView {
      private let field: ContentField
      private let ready: EditedValue<Bool>
      private let observation = NativeObservation()
      private var context: NativeViewContext
      private lazy var request = AppKitSettingsRow(
        "settings.code-font-family", row: field, control: field.field)

      init(ready: EditedValue<Bool>, family: EditedValue<String>, in context: NativeViewContext) {
        self.context = context
        self.ready = ready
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

    private var categories: [SettingsPageCategory] {
      let darkCanvas = darkCanvas
      return [
        SettingsPageCategory(
          "General", systemImage: "gearshape",
          content: NSTextField(labelWithString: "General pane")),
        SettingsPageCategory(
          "Appearance", systemImage: "paintpalette",
          make: { context in
            let toggle = SettingsSwitchRow(
              title: "Dark canvas", detail: "", identifier: "settings.appearance",
              isOn: darkCanvas.binding)
            return NativeStack(
              spacing: 12,
              views: [
                toggle.makeView(in: context),
                FontRow(ready: familyReady, family: family, in: context),
              ])
          },
          update: { pane, context in
            (pane.subviews.last as? FontRow)?.update(context)
          }),
        SettingsPageCategory(
          "Servers", systemImage: "network", isWide: true,
          content: NSTextField(labelWithString: "Servers pane")),
      ]
    }

    private func screen() -> OffscreenWindow<NSView> {
      SystemSideEffects.reset()
      let log = log
      let entries = SettingsSearchIndex.entries(
        SettingsSearchScope(
          categories: categories.map(\.id), serverPanes: [.archived], serversCategory: "Servers",
          isMac: true))
      let search = SettingsSearchConfiguration(
        entries: entries, focusRequest: focusRequest.binding,
        openServerPane: { log.record("pane \($0.rawValue)") })
      var context = NativeViewContext()
      context.flattensGlass = true
      return OffscreenWindow(
        SettingsPage(
          categories: categories, selection: selection.binding, search: search,
          back: { log.record("back") }
        ).makeView(in: context), width: 900, height: 600)
    }

    private func type(_ text: String, in screen: OffscreenWindow<NSView>) throws {
      let field = try #require(screen.searchFields.first)
      screen.window.makeFirstResponder(field)
      try screen.type(text)
      screen.settle(0.1)
    }

    @Test("Sidebar switches panes, writes controls through, falls back for unknown selection, and leaves via Back/Escape/Cmd-W")
    func navigationAndLeaving() throws {
      selection.value = "No such category"
      let screen = screen()
      defer { screen.close() }
      #expect(try screen.shows("General pane"))

      try screen.clickRow(1)
      #expect(selection.value == "Appearance")
      try screen.set(#require(screen.switches.first), isOn: true)
      #expect(darkCanvas.value)

      try screen.selectRow(2)
      #expect(try selection.value == "Servers" && screen.shows("Servers pane"))

      let back = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "settings-back" && !$0.visibleRect.isEmpty
        })
      try screen.click(back)
      #expect(try screen.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: []))
      #expect(try screen.pressShortcut(keyCode: 13, characters: "w", modifiers: .command))
      #expect(log.entries == ["back", "back", "back"])
    }

    @Test("Search opens matched pane, focuses delayed controls, opens server panes, and Escape clears query first")
    func liveSearch() async throws {
      familyReady.value = false
      let screen = screen()
      defer { screen.close() }

      try type("code font family", in: screen)
      try screen.press(keyCode: 36, characters: "\r")
      await screen.settleTasks()
      #expect(selection.value == "Appearance")
      familyReady.value = true
      await screen.settleTasks()
      screen.settle()
      try screen.type("Mono")
      #expect(family.value == "Mono")

      try type("archived sessions", in: screen)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.entries == ["pane archived"])

      try type("theme", in: screen)
      try screen.press(keyCode: 53, characters: "\u{1B}")
      screen.settle(0.1)
      #expect(log.entries == ["pane archived"])
      #expect(try #require(screen.searchFields.first).stringValue.isEmpty)
      #expect(try screen.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: []))
      #expect(log.entries == ["pane archived", "back"])
    }

    @Test("A newer search cancels pending delayed focus, and focusRequest focuses the search field")
    func searchFocusCoordination() async throws {
      familyReady.value = false
      focusRequest.value = true
      let screen = screen()
      defer { screen.close() }
      await screen.settleTasks()
      screen.settle(0.1)
      let field = try #require(screen.searchFields.first)
      let delegate = unsafe (screen.window.firstResponder as? NSText)?.delegate
      #expect(delegate === field && !focusRequest.value)

      try type("code font family", in: screen)
      try screen.press(keyCode: 36, characters: "\r")
      await screen.settleTasks()
      try type("keyboard", in: screen)
      familyReady.value = true
      await screen.settleTasks()
      try screen.type(" x")
      #expect(field.stringValue == "keyboard x" && family.value.isEmpty)
    }
  }

  @Suite("Interface preferences and picker visibility", .serialized)
  @MainActor
  struct SettingsPreferencesTests {
    private let store: UserDefaults

    init() throws {
      store = try #require(UserDefaults(suiteName: "settings-prefs-\(UUID())"))
    }

    @Test("Composer, session, project board, links, workspace defaults and typography write their keys")
    func preferenceControls() async throws {
      let composer = settingsForm(store: store) { ComposerSettingsSection() }
      defer { composer.close() }
      try composer.click(composer.switches[0])
      #expect(store.bool(forKey: ComposerPreferences.submitWithCommandReturnKey))
      await composer.settleTasks()
      #expect(try composer.shows("Return inserts a new line; Command-Return sends."))
      try composer.click(composer.switches[1])
      #expect(store.object(forKey: ComposerPreferences.alwaysSteerKey) as? Bool == false)

      let sessions = settingsForm(store: store) { SessionSettingsSection() }
      defer { sessions.close() }
      try sessions.click(try #require(sessions.switches.first))
      #expect(store.object(forKey: SessionSettingsSection.backgroundTitlesKey) as? Bool == false)

      let board = settingsForm(store: store) { ProjectBoardSettingsSection() }
      defer { board.close() }
      try board.click(try #require(board.allViews.compactMap { $0 as? SettingsSwitchView }.first))
      #expect(store.object(forKey: InterfacePreferences.projectBoardKey) as? Bool == false)

      let links = settingsForm(store: store) { LinksAndSessionsSettingsSection() }
      defer { links.close() }
      try links.click(links.switches[0])
      try links.click(links.switches[1])
      #expect(store.bool(forKey: InterfacePreferences.openLinksInAppKey))
      #expect(store.bool(forKey: InterfacePreferences.openSubagentsInPanelKey))

      let code = CodeTypography.shared
      let defaults = UserDefaults.standard
      defer {
        for key in [CodeTypography.sizeKey, CodeTypography.familyKey, CodeTypography.weightKey] {
          defaults.removeObject(forKey: key)
        }
        code.reload()
      }
      code.size = CodeTypography.defaultSize
      let appearance = settingsForm(store: store) { InterfaceAppearanceSections() }
      defer { appearance.close() }
      try appearance.click(try #require(appearance.switches.first))
      #expect(store.bool(forKey: InterfacePreferences.hideUnconfiguredHarnessesKey))
      try appearance.choose(
        TranscriptViewDefault.terminal.title,
        inPopUp: try #require(
          appearance.popUps.first { $0.title == TranscriptViewDefault.chat.title }))
      #expect(
        store.string(forKey: TranscriptViewDefault.key) == TranscriptViewDefault.terminal.rawValue)
      try appearance.choose(
        WorkspacePanelDefault.open.title,
        inPopUp: try #require(
          appearance.popUps.first { $0.title == WorkspacePanelDefault.collapsed.title }))
      #expect(store.string(forKey: InterfacePreferences.workspacePanelKey) == "open")
      try appearance.choose(
        DefaultWorkspaceTab.changes.title,
        inPopUp: try #require(
          appearance.popUps.first { $0.title == DefaultWorkspaceTab.files.title }))
      #expect(
        store.string(forKey: InterfacePreferences.defaultWorkspaceTabKey)
          == DefaultWorkspaceTab.changes.rawValue)
      try appearance.replaceText(in: try #require(appearance.textFields.last), with: "Menlo")
      try appearance.click(try #require(appearance.switches.last))
      #expect(code.family == "Menlo" && code.isHeavier)
    }

    private final class ServerSwitchingSetting: NativeSlot {
      private let observation = NativeObservation()

      init(source: EditedValue<PickerVisibilitySource>, store: UserDefaults) {
        super.init(frame: .zero)
        var context = NativeViewContext(view: self)
        context.settingsDefaults = store
        let controls = PickerVisibilityControls(source: source.value, in: context)
        content = controls
        observation.bind {
          source.value
        } update: {
          controls.update($0, in: context)
        }
      }
    }

    @Test("Picker visibility edits checklist, retries failures, resets via Show All, and drops stale server loads")
    func pickerVisibilityFlow() async throws {
      let entries = [
        PickerVisibilityEntry(name: "codex", title: "Codex", group: .harnesses),
        PickerVisibilityEntry(name: "polly", title: "Polly", group: .agents),
      ]
      let attempts = EditedValue(0)
      let retryScreen = settingsForm(store: store, height: 400) {
        PickerVisibilitySetting(
          source: PickerVisibilitySource(server: "one") {
            attempts.value += 1
            return attempts.value == 1 ? .failed("Offline") : .loaded(entries)
          })
      }
      defer { retryScreen.close() }
      try await retryScreen.letTasksRun()
      #expect(try retryScreen.shows("Couldn't load this server's harnesses and agents: Offline"))
      try retryScreen.clickButton(at: 0)
      try await retryScreen.letTasksRun()
      #expect(try retryScreen.shows("Showing all 2."))

      try retryScreen.clickButton(at: 0)
      #expect(MainLoop.settle(until: { retryScreen.window.attachedSheet != nil }))
      let polly = try #require(
        retryScreen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "settings.picker-visibility-toggle-polly"
        })
      let point = polly.convert(
        CGPoint(x: 8, y: polly.bounds.midY), to: retryScreen.activeWindow.contentView)
      try retryScreen.click(point)
      #expect(PickerVisibility.hiddenNames(store.string(forKey: PickerVisibility.key)) == ["polly"])
      let done = try #require(
        retryScreen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "sheet-done"
        })
      try retryScreen.click(done)
      #expect(MainLoop.settle(until: { retryScreen.window.attachedSheet == nil }))
      #expect(try retryScreen.shows("Showing 1 of 2. Hidden: Polly."))
      try retryScreen.clickButton(at: 1)  // Show All
      #expect(store.string(forKey: PickerVisibility.key) == nil)

      let gate = AsyncGate()
      let source = EditedValue(
        PickerVisibilitySource(server: "one") {
          await gate.wait()
          return .failed("The last server")
        })
      SystemSideEffects.reset()
      let switchScreen = OffscreenWindow(
        ServerSwitchingSetting(source: source, store: store), width: 800, height: 400)
      defer { switchScreen.close() }
      try await switchScreen.letTasksRun()
      source.value = PickerVisibilitySource(server: "two") { .loaded(entries) }
      try await switchScreen.letTasksRun()
      gate.open()
      try await switchScreen.letTasksRun()
      #expect(try switchScreen.shows("Showing all 2.") && !switchScreen.shows("The last server"))
    }
  }

  @Suite("Settings data, Git and session import", .serialized)
  @MainActor
  struct SettingsDataAndImportTests {
    private struct PanelFailure: LocalizedError {
      var errorDescription: String? { "the disk is full" }
    }

    private let log = ActionLog()
    private let store: UserDefaults

    init() throws {
      store = try #require(UserDefaults(suiteName: "settings-data-\(UUID())"))
    }

    private func file(_ text: String) throws -> URL {
      let url = FileManager.default.temporaryDirectory.appending(path: "settings-\(UUID()).json")
      try Data(text.utf8).write(to: url)
      return url
    }

    @Test("Settings data flow exports, imports to live theme, reports failures, resets, and round-trips documents")
    func dataFlowAndDocuments() async throws {
      store.set("17", forKey: "omnigent:ui-font-size")
      let theme = ThemePreferences(defaults: store)
      let flow = SettingsDataFlow(theme: theme, defaults: store)

      let screen = settingsForm(store: store) { SettingsDataSection(flow: flow) }
      defer { screen.close() }
      try screen.clickButton(at: 0)
      #expect(flow.isExporting)
      let exported = try #require(flow.exporting).data
      #expect(try SettingsPortability.settings(in: exported)["omnigent:ui-font-size"] == "17")
      flow.isExporting = false
      #expect(flow.exporting == nil)

      let good = try file(
        #"{"version":1,"settings":{"\#(ThemePreferences.modeKey)":"dark","omnigent:ui-font-size":"18"}}"#
      )
      defer { try? FileManager.default.removeItem(at: good) }
      flow.finishImport(.success(good))
      #expect(store.string(forKey: "omnigent:ui-font-size") == "18" && theme.mode == .dark)

      flow.finishExport(.failure(PanelFailure()))
      try await screen.letTasksRun()
      #expect(try screen.shows("Could not export: the disk is full"))
      flow.finishExport(.success(FileManager.default.temporaryDirectory))
      try await screen.letTasksRun()
      #expect(try screen.shows("Settings exported."))

      flow.resetAppearance()
      #expect(store.object(forKey: "omnigent:ui-font-size") == nil)
      #expect(flow.status == "Appearance reset.")

      let textDoc = try TextExportDocument(
        file: TextExportDocument(text: "héllo").fileWrapper())
      #expect(textDoc.text == "héllo")
      #expect(throws: CocoaError.self) {
        try TextExportDocument(file: FileWrapper(regularFileWithContents: Data([0xFF, 0xFE])))
      }

      SystemSideEffects.reset()
      let host = NSView()
      let alertScreen = OffscreenWindow(host, width: 300, height: 200)
      defer { alertScreen.close() }
      let missing = FileManager.default.temporaryDirectory.appending(path: "\(UUID())/no-write.txt")
      SystemSideEffects.answer(panel: .OK, panelURL: missing)
      MessageTextExport.save("text", name: "sample.txt", from: host)
      alertScreen.settle(0.2)
      #expect(SystemSideEffects.record.alertMessages == ["Could Not Save"])
    }

    @Test("Git preferences write their keys and session import handles recent, by-ID, Return, and progress")
    func gitAndSessionImport() async throws {
      let gitScreen = settingsForm(store: store) { GitSettingsPane(archiveWorktreeCleanup: true) }
      defer { gitScreen.close() }
      try gitScreen.click(try #require(gitScreen.switches.first))
      try gitScreen.replaceText(in: try #require(gitScreen.textFields.first), with: "main")
      try gitScreen.choose("Delete the worktree", inPopUp: try #require(gitScreen.popUps.first))
      #expect(store.bool(forKey: GitPreferences.alwaysUseWorktreeKey))
      #expect(store.string(forKey: GitPreferences.defaultBaseBranchKey) == "main")
      #expect(store.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey) == "true")

      let hosts = [
        SettingChoice(id: "m1", title: "Build Mac"), SettingChoice(id: "m2", title: "Laptop"),
      ]
      let sources = [
        SettingChoice(id: "all", title: "All harnesses"),
        SettingChoice(id: "codex", title: "Codex"),
        SettingChoice(id: "claude", title: "Claude Code"),
      ]
      let gate = AsyncGate()
      var actions = ServerSettingsActions()
      let log = log
      actions.importSessions = { host, source, limit, exact in
        log.record("import \(host) \(source) \(limit) \(exact ?? "-")")
        await gate.wait()
        return "Imported 3"
      }

      let screen = settingsForm(store: store) {
        ImportSessionsPane(hosts: hosts, sources: sources, actions: actions)
      }
      defer { screen.close() }
      try screen.choose("Laptop", inPopUp: try #require(screen.popUps.first { $0.title == "Build Mac" }))
      try screen.choose("Codex", inPopUp: try #require(screen.popUps.first { $0.title == "All harnesses" }))
      try screen.choose("100 sessions", inPopUp: try #require(screen.popUps.first { $0.title == "25 sessions" }))
      try screen.clickButton(at: 0)
      try await screen.letTasksRun()
      #expect(screen.allViews.contains { $0 is NSProgressIndicator })
      #expect(screen.buttonFrames.isEmpty, "Import disabled while running")
      gate.open()
      try await screen.letTasksRun()
      #expect(log.entries == ["import m2 codex 100 -"])
      #expect(try screen.shows("Imported 3"))

      let singleScreen = settingsForm(store: store) {
        ImportSessionsPane(hosts: hosts, sources: sources, actions: actions)
      }
      defer { singleScreen.close() }
      try singleScreen.choose(
        "Session by ID",
        inPopUp: try #require(singleScreen.popUps.first { $0.title == "Recent sessions" }))
      #expect(singleScreen.popUps.contains { $0.title == "Claude Code" }, "All is not one harness")
      #expect(singleScreen.buttonFrames.isEmpty, "Import off without session ID")
      let idField = try #require(singleScreen.textFields.first)
      try singleScreen.replaceText(in: idField, with: " abc ")
      try singleScreen.press(keyCode: 36, characters: "\r")
      try await singleScreen.letTasksRun()
      #expect(log.entries.last == "import m1 claude 25 abc")
    }
  }
#endif
