#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentTerminalUI

  @MainActor
  private final class ListActions {
    var created: [String] = []
    var closed: [String] = []
    var selection: String?
  }

  extension OffscreenWindow {
    fileprivate var rowPoints: [CGPoint] {
      allViews.compactMap { $0 as? NSTableRowView }
        .map { $0.convert($0.bounds, to: host) }
        .sorted { $0.minY < $1.minY }
        .map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    fileprivate func popupMenu(at index: Int) throws -> NSMenu {
      let popups = allViews.compactMap { $0 as? NSPopUpButton }
        .sorted { $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY }
      return try #require(popups[index].menu)
    }

    fileprivate func titles(of menu: NSMenu) -> [String] {
      menu.items.map(\.title).filter { !$0.isEmpty }
    }

    fileprivate func settingsMenu(_ suffix: String) throws -> NSMenu {
      let menu = allViews.compactMap { $0 as? NSPopUpButton }.first {
        $0.accessibilityIdentifier() == "settings.terminal-" + suffix
      }?.menu
      return try #require(menu)
    }
  }

  @MainActor
  private func listScreen(
    items: [TerminalListItem], shellChoices: [String] = ["zsh", "bash"], canEdit: Bool = true,
    errorMessage: String? = nil, actions: ListActions = ListActions()
  ) -> OffscreenWindow<NSView> {
    SystemSideEffects.install()
    SystemSideEffects.reset()
    let selection = NativeValue(get: { actions.selection }, set: { actions.selection = $0 })
    let screen = OffscreenWindow(
      TerminalListView(
        items: items, shellChoices: shellChoices, canEdit: canEdit, errorMessage: errorMessage,
        selection: selection, onCreate: { actions.created.append($0) },
        onClose: { actions.closed.append($0) }), width: 500, height: 400)
    screen.settle()
    return screen
  }

  private let shell = TerminalListItem(
    id: "terminal_zsh", title: "zsh · one", status: .active, isAgentTerminal: false)
  private let agent = TerminalListItem(
    id: "terminal_agent", title: "agent · two", status: .idle, isAgentTerminal: true)

  @Suite("The terminal list", .serialized)
  struct TerminalListTests {
    @Test("renders empty/populated rows, launches shells, and confirms closing editable shells only")
    func listBehavior() throws {
      let empty = listScreen(items: [], errorMessage: "could not load")
      defer { empty.close() }
      #expect(try empty.shows("No terminals yet.") && empty.shows("could not load"))

      let actions = ListActions()
      let screen = listScreen(items: [shell, agent], actions: actions)
      defer {
        screen.close()
        SystemSideEffects.answer()
      }
      #expect(try screen.shows("zsh · one") && screen.shows("agent · two"))

      let shellMenu = try #require(try screen.contextMenu(at: screen.rowPoints[0]))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Close Terminal", in: shellMenu)
      screen.settle()
      #expect(actions.closed.isEmpty)

      SystemSideEffects.answer()
      try screen.choose("Close Terminal", in: shellMenu)
      screen.settle()
      #expect(actions.closed == ["terminal_zsh"])

      let agentMenu = try screen.contextMenu(at: screen.rowPoints[1])
      #expect(agentMenu?.items.contains { $0.title == "Close Terminal" } != true)

      let readOnly = listScreen(items: [shell], canEdit: false)
      defer { readOnly.close() }
      let roMenu = try readOnly.contextMenu(at: readOnly.rowPoints[0])
      #expect(roMenu?.items.contains { $0.title == "Close Terminal" } != true)

      var created: [String] = []
      let newMenu = OffscreenWindow(
        NewTerminalMenu(shellChoices: ["zsh", "bash"]) { created.append($0) }, width: 200,
        height: 60)
      defer { newMenu.close() }
      newMenu.settle()
      let menu = try newMenu.popupMenu(at: 0)
      #expect(newMenu.titles(of: menu).suffix(2) == ["zsh", "bash"])
      try newMenu.choose("bash", in: menu)
      #expect(created == ["bash"])
    }
  }

  @Suite("Terminal settings", .serialized)
  struct TerminalSettingsTests {
    private func withRestoredSettings(_ body: () async throws -> Void) async throws {
      let runtime = try GhosttyRuntime.shared()
      let appearance = runtime.appearance
      let keys = [
        TerminalPreferences.presetKey, TerminalPreferences.customConfigKey, TerminalThemeMode.key,
        TerminalPreferences.fontSizeKey, TerminalPreferences.fontFamilyKey,
        TerminalPreferences.scrollbackKey, TerminalPreferences.optionAsAltKey,
        TerminalPreferences.cursorBlinkKey, TerminalClipboardPolicy.key,
      ]
      let previous = keys.map { ($0, UserDefaults.standard.object(forKey: $0)) }
      defer {
        try? runtime.update(appearance: appearance)
        for (key, value) in previous { UserDefaults.standard.set(value, forKey: key) }
      }
      try await body()
    }

    @Test("settings controls update the live runtime and persist to UserDefaults")
    func controls() async throws {
      try await withRestoredSettings {
        SystemSideEffects.install()
        let runtime = try GhosttyRuntime.shared()
        let defaults = UserDefaults.standard
        let screen = OffscreenWindow(TerminalSettingsView(), width: 600, height: 700)
        defer { screen.close() }
        await screen.settleTasks()

        try screen.choose("24 pt", in: try screen.settingsMenu("font-size-choices"))
        screen.settle()
        #expect(runtime.appearance.fontSize == 24)
        #expect(defaults.double(forKey: TerminalPreferences.fontSizeKey) == 24)

        let families = try screen.settingsMenu("font-family")
        let family = try #require(screen.titles(of: families).first { !$0.hasPrefix("System") })
        try screen.choose(family, in: families)
        screen.settle()
        #expect(runtime.appearance.fontFamily == family)
        let system = try #require(screen.titles(of: families).first { $0.hasPrefix("System") })
        try screen.choose(system, in: try screen.settingsMenu("font-family"))
        screen.settle()
        #expect(runtime.appearance.fontFamily == nil)

        let scrollback = try #require(
          TerminalScrollback.allCases.first { $0 != runtime.appearance.scrollback })
        try screen.choose(scrollback.label, in: try screen.settingsMenu("scrollback"))
        screen.settle()
        #expect(runtime.appearance.scrollback == scrollback)

        let switches = screen.allViews.compactMap { $0 as? NSSwitch }.map {
          $0.convert($0.bounds, to: screen.host)
        }.sorted { $0.midY < $1.midY }
        let optionAsAlt = runtime.appearance.optionAsAlt
        try screen.click(CGPoint(x: switches[0].midX, y: switches[0].midY))
        screen.settle()
        #expect(runtime.appearance.optionAsAlt != optionAsAlt)

        try screen.choose(
          TerminalClipboardPolicy.block.title, in: try screen.settingsMenu("clipboard"))
        screen.settle()
        #expect(TerminalClipboardPolicy.current() == .block)
      }
    }

    @Test("preset, color wells, and text overrides share one validated live configuration")
    func paletteEditor() async throws {
      try await withRestoredSettings {
        SystemSideEffects.install()
        let runtime = try GhosttyRuntime.shared()
        let screen = OffscreenWindow(TerminalSettingsView(), width: 490, height: 760)
        defer { screen.close() }
        await screen.settleTasks()
        try screen.choose(TerminalPreset.ghostty.label, in: try screen.settingsMenu("preset"))
        screen.settle()
        #expect(runtime.appearance.preset == .ghostty && runtime.appearance.fontSize == 12)

        let wells = screen.allViews.compactMap { $0 as? NSColorWell }
        let editor = try #require(screen.allViews.compactMap { $0 as? TerminalConfigEditor }.first)
        let buttons = screen.allViews.compactMap { $0 as? NSButton }
        let apply = try #require(buttons.first { $0.title == "Apply" })
        let before = runtime.appearance

        editor.draft = "unknown-terminal-setting = 3"
        #expect(wells.allSatisfy { !$0.isEnabled })
        apply.performClick(nil)
        screen.settle()
        #expect(runtime.appearance == before && editor.isDirty)

        editor.draft = "cursor-style = bar\npalette = 1=#223344"
        apply.performClick(nil)
        screen.settle()
        #expect(runtime.appearance.colorHex(.ansi(1)) == "#223344" && !editor.isDirty)

        let well = try #require(wells.first { $0.accessibilityLabel() == "Red" })
        well.color = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
        #expect(well.sendAction(well.action, to: well.target))
        screen.settle()
        #expect(runtime.appearance.colorHex(.ansi(1)) == "#ff0000")

        let reset = try #require(buttons.first { $0.title == "Reset colors" })
        reset.performClick(nil)
        screen.settle()
        #expect(editor.draft == "cursor-style = bar")
      }
    }
  }
#endif
