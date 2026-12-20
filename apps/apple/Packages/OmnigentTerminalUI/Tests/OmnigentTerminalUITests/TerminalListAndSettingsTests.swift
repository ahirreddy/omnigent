#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentTerminalUI

  /// What the list asked its owner to do.
  @MainActor
  private final class ListActions {
    var created: [String] = []
    var closed: [String] = []
    var selection: String?
  }

  extension OffscreenWindow {
    /// The points of the list's rows, top to bottom.
    fileprivate var rowPoints: [CGPoint] {
      allViews.compactMap { $0 as? NSTableRowView }
        .map { $0.convert($0.bounds, to: host) }
        .sorted { $0.minY < $1.minY }
        .map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    /// A popup button's menu, filled as for opening it but not opened.
    fileprivate func popupMenu(at index: Int) throws -> NSMenu {
      let popups = allViews.compactMap { $0 as? NSPopUpButton }
        .sorted { $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY }
      let menu = try #require(popups[index].menu)
      return menu
    }

    /// The titles of the menu items that have one.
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
    @Test("rows and the last error show; an empty list says so")
    func rowsAndEmpty() throws {
      let empty = listScreen(items: [], errorMessage: "could not load")
      defer { empty.close() }
      #expect(try empty.shows("No terminals yet."))
      #expect(try empty.shows("could not load"))
      let full = listScreen(items: [shell, agent])
      defer { full.close() }
      #expect(try full.shows("zsh · one"))
      #expect(try full.shows("agent · two"))
      #expect(try !full.shows("No terminals yet."))
    }

    @Test("closing a shell asks first, and only Close Terminal closes it")
    func closeAsksFirst() throws {
      let actions = ListActions()
      let screen = listScreen(items: [shell], actions: actions)
      defer {
        screen.close()
        SystemSideEffects.answer()
      }
      let menu = try #require(try screen.contextMenu(at: screen.rowPoints[0]))

      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try screen.choose("Close Terminal", in: menu)
      screen.settle()
      #expect(SystemSideEffects.record.alertMessages.count == 1)
      #expect(actions.closed.isEmpty)

      SystemSideEffects.answer()
      try screen.choose("Close Terminal", in: menu)
      screen.settle()
      #expect(SystemSideEffects.record.alertMessages.count == 2)
      #expect(actions.closed == ["terminal_zsh"])
    }

    @Test("an agent's terminal can't be closed from the list, and read-only access can't close")
    func nothingToClose() throws {
      for (item, canEdit) in [(agent, true), (shell, false)] {
        let screen = listScreen(items: [item], canEdit: canEdit)
        defer { screen.close() }
        let menu = try screen.contextMenu(at: screen.rowPoints[0])
        #expect(menu?.items.contains { $0.title == "Close Terminal" } != true, "\(item.title)")
      }
    }

    @Test("New Terminal offers the declared shells and launches the chosen one")
    func newTerminalMenu() throws {
      SystemSideEffects.install()
      var created: [String] = []
      let screen = OffscreenWindow(
        NewTerminalMenu(shellChoices: ["zsh", "bash"]) { created.append($0) }, width: 200,
        height: 60)
      defer { screen.close() }
      screen.settle()
      let menu = try screen.popupMenu(at: 0)
      #expect(screen.titles(of: menu).suffix(2) == ["zsh", "bash"])
      try screen.choose("bash", in: menu)
      #expect(created == ["bash"])
    }
  }

  @Suite("Terminal settings", .serialized)
  struct TerminalSettingsTests {
    /// Puts the shared runtime and the stored settings back after a test changes them.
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
        do {
          try runtime.update(appearance: appearance)
        } catch {
          Issue.record("restoring the terminal's appearance failed: \(error)")
        }
        for (key, value) in previous {
          UserDefaults.standard.set(value, forKey: key)
        }
      }
      try await body()
    }

    private func checkSwitches(_ screen: OffscreenWindow<NSView>, runtime: GhosttyRuntime) throws {
      let defaults = UserDefaults.standard
      let switches = screen.allViews.compactMap { $0 as? NSSwitch }.map {
        $0.convert($0.bounds, to: screen.host)
      }.sorted { $0.midY < $1.midY }
      let optionAsAlt = runtime.appearance.optionAsAlt
      try screen.click(CGPoint(x: switches[0].midX, y: switches[0].midY))
      screen.settle()
      #expect(runtime.appearance.optionAsAlt != optionAsAlt)
      #expect(defaults.bool(forKey: TerminalPreferences.optionAsAltKey) != optionAsAlt)
      let blink = runtime.appearance.cursorBlink
      try screen.click(CGPoint(x: switches[1].midX, y: switches[1].midY))
      screen.settle()
      #expect(runtime.appearance.cursorBlink != blink)
      #expect(defaults.bool(forKey: TerminalPreferences.cursorBlinkKey) != blink)

    }

    @Test("each control changes the running terminals and is kept for the next launch")
    func controls() async throws {
      try await withRestoredSettings {
        SystemSideEffects.install()
        let runtime = try GhosttyRuntime.shared()
        let defaults = UserDefaults.standard
        let screen = OffscreenWindow(TerminalSettingsView(), width: 600, height: 700)
        defer { screen.close() }
        await screen.settleTasks()
        let startingSize = runtime.appearance.fontSize

        // The stepper's upper half makes the font bigger.
        let stepper = try #require(screen.allViews.first { $0 is NSStepper })
        let stepperFrame = stepper.convert(stepper.bounds, to: screen.host)
        try screen.click(CGPoint(x: stepperFrame.midX, y: stepperFrame.minY + 6))
        screen.settle()
        #expect(runtime.appearance.fontSize == startingSize + 1)
        #expect(defaults.double(forKey: TerminalPreferences.fontSizeKey) == startingSize + 1)
        #expect(try screen.shows("\(Int(startingSize) + 1) pt"))

        // The family menu lists fonts after the system choice, and returning to it forgets the font.
        try screen.choose("24 pt", in: try screen.settingsMenu("font-size-choices"))
        screen.settle()
        #expect(runtime.appearance.fontSize == 24)
        #expect(defaults.double(forKey: TerminalPreferences.fontSizeKey) == 24)
        let families = try screen.settingsMenu("font-family")
        let family = try #require(screen.titles(of: families).first { !$0.hasPrefix("System") })
        try screen.choose(family, in: families)
        screen.settle()
        #expect(runtime.appearance.fontFamily == family)
        #expect(defaults.string(forKey: TerminalPreferences.fontFamilyKey) == family)
        let system = try #require(screen.titles(of: families).first { $0.hasPrefix("System") })
        try screen.choose(system, in: try screen.settingsMenu("font-family"))
        screen.settle()
        #expect(runtime.appearance.fontFamily == nil)
        #expect(defaults.object(forKey: TerminalPreferences.fontFamilyKey) == nil)

        let scrollback = try #require(
          TerminalScrollback.allCases.first { $0 != runtime.appearance.scrollback })
        try screen.choose(scrollback.label, in: try screen.settingsMenu("scrollback"))
        screen.settle()
        #expect(runtime.appearance.scrollback == scrollback)
        #expect(defaults.integer(forKey: TerminalPreferences.scrollbackKey) == scrollback.rawValue)

        try checkSwitches(screen, runtime: runtime)

        try screen.choose(
          TerminalClipboardPolicy.block.title, in: try screen.settingsMenu("clipboard"))
        screen.settle()
        #expect(TerminalClipboardPolicy.current() == .block)
        #expect(try screen.shows(TerminalClipboardPolicy.block.title))
      }
    }

    @Test("the preview follows the selected light or dark mode with no open surface")
    func previewColors() async throws {
      try await withRestoredSettings {
        SystemSideEffects.install()
        let screen = OffscreenWindow(TerminalSettingsView(), width: 600, height: 1000)
        defer { screen.close() }
        await screen.settleTasks()
        let well = try #require(
          screen.allViews.compactMap { $0 as? NSColorWell }.first {
            $0.accessibilityLabel() == "Background"
          })
        let runtime = try GhosttyRuntime.shared()
        for mode in [TerminalColorScheme.light, .dark] {
          UserDefaults.standard.set(mode.rawValue, forKey: TerminalThemeMode.key)
          var expected = runtime.appearance
          expected.colorScheme = mode
          #expect(
            await screen.waitUntil(timeout: .seconds(1)) {
              well.color == expected.color(for: .background)
            })
        }
      }
    }

    @Test("a rejected startup configuration stays editable across a light or dark switch")
    func startupOverrides() async {
      // libghostty allows only one app per process, so exercise startup in a fresh one.
      await #expect(processExitsWith: .success) {
        try await TerminalSettingsTests.recoverOverrides()
      }
    }

    private static func recoverOverrides() throws {
      SystemSideEffects.install()
      let saved = TerminalAppearance(
        colorScheme: .dark, customConfig: "unknown-terminal-setting = 3")
      let runtime = try GhosttyRuntime.restoring(saved)
      try runtime.followColorScheme(.light)
      let screen = OffscreenWindow(
        TerminalSettingsView(runtimeSource: { runtime }), width: 600, height: 1200)
      defer { screen.close() }
      screen.settle()
      let skipped = try #require(runtime.skippedConfiguration)
      let editor = try #require(screen.allViews.compactMap { $0 as? TerminalConfigEditor }.first)
      try #require(
        runtime.appearance.customConfig.isEmpty && runtime.appearance.colorScheme == .light)
      try #require(editor.draft == saved.customConfig)
      try #require(try screen.shows(skipped.warning))
      try runtime.update(appearance: runtime.appearance)
      try #require(runtime.skippedConfiguration == nil)
    }

    @Test("preset, color wells and text overrides share one validated live configuration")
    func paletteEditor() async throws {
      try await withRestoredSettings {
        SystemSideEffects.install()
        let runtime = try GhosttyRuntime.shared()
        let screen = OffscreenWindow(TerminalSettingsView(), width: 490, height: 760)
        defer { screen.close() }
        await screen.settleTasks()
        try screen.choose(TerminalPreset.ghostty.label, in: try screen.settingsMenu("preset"))
        screen.settle()
        #expect(runtime.appearance.preset == .ghostty)
        #expect(runtime.appearance.fontSize == 12)
        #expect(runtime.appearance.fontFamily == "Monaco")
        let wells = screen.allViews.compactMap { $0 as? NSColorWell }
        #expect(wells.count == 22)
        let editor = try #require(screen.allViews.compactMap { $0 as? TerminalConfigEditor }.first)
        let buttons = screen.allViews.compactMap { $0 as? NSButton }
        let apply = try #require(buttons.first { $0.title == "Apply" })
        let before = runtime.appearance
        editor.draft = "unknown-terminal-setting = 3"
        #expect(wells.allSatisfy { !$0.isEnabled })
        apply.performClick(nil)
        screen.settle()
        #expect(runtime.appearance == before)
        #expect(editor.isDirty && editor.draft == "unknown-terminal-setting = 3")
        editor.draft = "cursor-style = bar\npalette = 1=#223344"
        apply.performClick(nil)
        screen.settle()
        #expect(runtime.appearance.colorHex(.ansi(1)) == "#223344")
        #expect(!editor.isDirty && wells.allSatisfy { $0.isEnabled })
        let well = try #require(wells.first { $0.accessibilityLabel() == "Red" })
        // Color panels can resend the current value before the next adjustment.
        #expect(well.sendAction(well.action, to: well.target))
        well.color = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
        #expect(well.sendAction(well.action, to: well.target))
        screen.settle()
        #expect(runtime.appearance.colorHex(.ansi(1)) == "#ff0000")
        #expect(editor.draft == runtime.appearance.customConfig)
        let reset = try #require(buttons.first { $0.title == "Reset colors" })
        reset.performClick(nil)
        screen.settle()
        #expect(editor.draft == "cursor-style = bar")
        #expect(TerminalPreferences.load(over: .system()).customConfig == editor.draft)
      }
    }
  }
#endif
