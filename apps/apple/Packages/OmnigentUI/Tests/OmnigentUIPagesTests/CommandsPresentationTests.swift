#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents

  @MainActor
  private final class CommandLog {
    var events: [String] = []
    var palette: PaletteCommandActions?
  }

  /// A window's root with the palette attached, publishing a session's commands like a real one.
  private final class PaletteRoot: NSView {
    private let presentation = PalettePresentation()
    private var context = NativeViewContext()

    init(
      log: CommandLog, initiallyPresented: Bool = false, publishesCommands: Bool = true,
      tabs: TabCommandActions? = nil
    ) {
      super.init(frame: .zero)
      let button = NSButton(title: "Open", target: self, action: #selector(open))
      button.sizeToFit()
      addSubview(button)
      if publishesCommands {
        var session = SessionCommandActions()
        session.focusComposer = { log.events.append("focus composer") }
        session.toggleViewMode = { log.events.append("toggle view") }
        session.openChanges = { log.events.append("open changes") }
        session.toggleInspector = { log.events.append("toggle inspector") }
        context.sessionCommands = session
      }
      context.tabCommands = tabs
      context.presentationAnchor = self
      presentation.update(
        context: &context,
        state: {
          PaletteViewState(
            scope: "Studio",
            sessions: [
              PaletteEntry(
                id: "a", title: "Alpha", detail: "", symbol: "bubble.left", target: .session("a"))
            ], servers: [], hasNextRequest: false)
        },
        actions: PaletteActions { log.events.append("perform \($0)") },
        initiallyPresented: initiallyPresented)
      log.palette = context.paletteCommands
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func open() { context.openCommandPalette?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let menu = OmnigentCommands(context: { [weak self] in self?.context }).menu(
        "Tab", groups: [.tabs, .aliases])
      return menu.performKeyEquivalent(with: event) || super.performKeyEquivalent(with: event)
    }
  }

  @Suite("Commands: the palette presented over a window", .serialized)
  @MainActor
  struct CommandsPresentationTests {
    private func field<V>(_ screen: OffscreenWindow<V>) throws -> NSTextField {
      try #require(searchField(screen))
    }

    /// The palette's search field, if it shows: a wait can ask without recording an issue.
    private func searchField<V>(_ screen: OffscreenWindow<V>) -> NSTextField? {
      screen.allViews.compactMap { $0 as? NSTextField }.first(where: \.isEditable)
    }

    private func open(_ log: CommandLog, publishes: Bool = true) throws
      -> OffscreenWindow<NSView>
    {
      let screen = OffscreenWindow(
        PaletteRoot(log: log, publishesCommands: publishes), width: 640, height: 560)
      try screen.clickControl(at: 0)
      #expect(screen.window.attachedSheet != nil)
      return screen
    }

    @Test("the environment's action opens it, and the result runs after it closes")
    func runsAfterClosing() throws {
      let log = CommandLog()
      let screen = try open(log)
      defer { screen.close() }
      #expect(log.events.isEmpty)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(MainLoop.settle(until: { log.events == ["perform session(\"a\")"] }))
      #expect(screen.window.attachedSheet == nil)
    }

    @Test("Escape closes it without running anything")
    func escapeCloses() async throws {
      let log = CommandLog()
      let screen = OffscreenWindow(
        PaletteRoot(log: log, initiallyPresented: true), width: 640, height: 560)
      defer { screen.close() }
      await screen.settleTasks()
      #expect(screen.window.attachedSheet != nil)
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      #expect(log.events.isEmpty)
    }

    @Test("the session actions run the commands focused when the palette opened")
    func sessionActions() throws {
      let log = CommandLog()
      // Down from Alpha: New chat, Inbox, Settings, Sidebar, Workspace, Find, Changes, Composer,
      // Terminal, each enabled because a session is focused.
      let expected: [(downs: Int, event: String)] = [
        (8, "focus composer"), (9, "toggle view"), (7, "open changes"), (5, "toggle inspector"),
      ]
      for (downs, event) in expected {
        log.events = []
        let screen = try open(log)
        defer { screen.close() }
        for _ in 0..<downs { try screen.press(keyCode: 125, characters: "\u{F701}") }
        try screen.press(keyCode: 36, characters: "\r")
        #expect(MainLoop.settle(until: { log.events == [event] }), "\(downs)")
      }
    }

    @Test("without a focused session its actions can't run")
    func noSession() throws {
      let log = CommandLog()
      let screen = try open(log, publishes: false)
      defer { screen.close() }
      // Down from Alpha: New chat, Inbox, Settings, Sidebar, Find, Search settings, Switch
      // server: nothing else.
      for _ in 0..<7 { try screen.press(keyCode: 125, characters: "\u{F701}") }
      #expect(screen.window.attachedSheet != nil)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(
        MainLoop.settle(until: { searchField(screen)?.placeholderString == "Find a server" }))
      #expect(log.events.isEmpty)
      #expect(screen.window.attachedSheet != nil)
    }

    @Test("the menu's Find Session opens scoped, and Keyboard Shortcuts opens its sheet")
    func menuCommands() throws {
      let log = CommandLog()
      let screen = OffscreenWindow(PaletteRoot(log: log), width: 640, height: 560)
      defer { screen.close() }
      let palette = try #require(log.palette)
      palette.findSession()
      #expect(
        MainLoop.settle(until: {
          searchField(screen)?.placeholderString == "Search sessions by name"
        }))
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      palette.openPalette()
      #expect(
        MainLoop.settle(until: {
          searchField(screen)?.placeholderString == "Search sessions or run a command"
        }))
      try screen.press(keyCode: 53, characters: "\u{1B}")
      _ = MainLoop.settle(until: { screen.window.attachedSheet == nil })
      palette.openShortcuts()
      #expect(try MainLoop.settle(until: { try screen.shows("Keyboard shortcuts") }))
      #expect(screen.window.attachedSheet != nil)
      try screen.clickControl(at: screen.controlFrames.count - 1)
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
    }

    /// Presses a key as a real keyboard reports it: Option changes the characters but not the
    /// ones ignoring modifiers.
    private func pressReal<V>(
      _ screen: OffscreenWindow<V>, _ characters: String, ignoring: String,
      _ flags: NSEvent.ModifierFlags
    ) throws {
      let event = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
          windowNumber: screen.window.windowNumber, context: nil, characters: characters,
          charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: 33))
      screen.window.sendEvent(event)
      screen.settle(0.02)
    }

    @Test("Option-Command-[ toggles the sidebar even in a split window; Shift moves between panes")
    func aliases() throws {
      let log = CommandLog()
      var tabs = TabCommandActions()
      tabs.focusPane = { log.events.append("pane \($0)") }
      let screen = OffscreenWindow(PaletteRoot(log: log, tabs: tabs), width: 640, height: 560)
      defer { screen.close() }
      try pressReal(screen, "\u{201C}", ignoring: "[", [.command, .option])
      #expect(log.events == ["perform toggleSidebar"])
      log.events = []
      try pressReal(screen, "\u{201D}", ignoring: "{", [.command, .option, .shift])
      try pressReal(screen, "\u{2019}", ignoring: "}", [.command, .option, .shift])
      #expect(log.events == ["pane leading", "pane trailing"])
    }

    @Test("Shift-Command-] and Shift-Command-[ show the next and previous tab")
    func tabAliases() throws {
      let log = CommandLog()
      var tabs = TabCommandActions()
      tabs.selectNextTab = { log.events.append("next tab") }
      tabs.selectPreviousTab = { log.events.append("previous tab") }
      let screen = OffscreenWindow(PaletteRoot(log: log, tabs: tabs), width: 640, height: 560)
      defer { screen.close() }
      try pressReal(screen, "}", ignoring: "}", [.command, .shift])
      try pressReal(screen, "{", ignoring: "{", [.command, .shift])
      #expect(log.events == ["next tab", "previous tab"])
    }

    @Test("with one tab the tab keys do nothing")
    func tabAliasesWithOneTab() throws {
      let log = CommandLog()
      let screen = OffscreenWindow(
        PaletteRoot(log: log, tabs: TabCommandActions()), width: 640, height: 560)
      defer { screen.close() }
      try pressReal(screen, "}", ignoring: "}", [.command, .shift])
      #expect(log.events.isEmpty)
    }

    @Test("without split panes the pane keys do nothing, and the sidebar key still works")
    func aliasesWithoutSplit() throws {
      let log = CommandLog()
      let screen = OffscreenWindow(PaletteRoot(log: log), width: 640, height: 560)
      defer { screen.close() }
      try pressReal(screen, "\u{201D}", ignoring: "{", [.command, .option, .shift])
      #expect(log.events.isEmpty)
      try pressReal(screen, "\u{201C}", ignoring: "[", [.command, .option])
      #expect(log.events == ["perform toggleSidebar"])
    }

    @Test("the shortcuts sheet lists the guide's rows, and send keys follow the preference")
    func shortcutsSheet() throws {
      defer {
        UserDefaults.standard.removeObject(forKey: ComposerPreferences.submitWithCommandReturnKey)
      }
      UserDefaults.standard.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
      let commandReturn = OffscreenWindow(KeyboardShortcutsSheet(), width: 560, height: 700)
      defer { commandReturn.close() }
      let groups = ShortcutGuide.groups(submitWithCommandReturn: true, isMac: true)
      let first = try #require(groups.first?.rows.first)
      #expect(try commandReturn.shows(first.title))
      #expect(try commandReturn.shows(first.keys))
    }
  }
#endif
