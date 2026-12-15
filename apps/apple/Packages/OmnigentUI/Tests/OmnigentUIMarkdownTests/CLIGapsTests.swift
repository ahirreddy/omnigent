#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Transcript CLI: small gaps", .serialized)
  @MainActor
  struct CLIGapsTests {
    init() {
      SystemSideEffects.reset()
    }

    private func preferences() throws -> TranscriptPreferences {
      let suite = "cli-gaps-\(UUID().uuidString)"
      return TranscriptPreferences(defaults: try #require(UserDefaults(suiteName: suite)))
    }

    private func menuItems(
      _ preferences: TranscriptPreferences, style: TranscriptStyle,
      store: TranscriptWindowStyleStore
    ) -> NSMenu {
      let controls = TranscriptWindowControls(
        style: style, preferences: preferences, window: store)
      let menu = NSMenu(title: "View")
      TranscriptMenuItems(window: controls).append(to: menu)
      return menu
    }

    private func choose(_ title: String, from group: String, in menu: NSMenu) throws {
      let submenus = menu.items.compactMap(\.submenu)
      #expect(submenus.count == 3)
      let options = try #require(submenus.first { $0.title == group })
      let index = options.indexOfItem(withTitle: title)
      try #require(index >= 0)
      options.performActionForItem(at: index)
    }

    @Test("The View menu's style applies to this window; the device default stays")
    func menuStyle() throws {
      let preferences = try preferences()
      preferences.style = .chat
      let store = TranscriptWindowStyleStore()
      var stored = ""
      store.storage = NativeValue(get: { stored }, set: { stored = $0 })
      let menu = menuItems(preferences, style: .chat, store: store)
      try choose(TranscriptStyle.cli.title, from: "Transcript Style", in: menu)
      #expect(stored == TranscriptStyle.cli.rawValue)
      #expect(preferences.style == .chat)
    }

    @Test("The View menu's rendering and width apply to the window's style only")
    func menuRenderingAndWidth() throws {
      let preferences = try preferences()
      let rendering = try #require(OutputRendering.allCases.last)
      let width = try #require(TranscriptContentWidth.allCases.last)
      let other = TranscriptContentWidth.allCases[0]
      preferences.setOutputRendering(OutputRendering.allCases[0], for: .chat)
      preferences.setOutputRendering(OutputRendering.allCases[0], for: .cli)
      preferences.setContentWidth(other, for: .chat)
      preferences.setContentWidth(other, for: .cli)
      let menu = menuItems(preferences, style: .cli, store: TranscriptWindowStyleStore())
      try choose(rendering.title, from: "Output Rendering", in: menu)
      try choose(width.title, from: "Content Width", in: menu)
      #expect(preferences.outputRendering(for: .cli) == rendering)
      #expect(preferences.contentWidth(for: .cli) == width)
      #expect(preferences.outputRendering(for: .chat) == OutputRendering.allCases[0])
      #expect(preferences.contentWidth(for: .chat) == other)
    }

    @Test("Text size commands use the focused window's style and respect its limits")
    func textSizeCommands() throws {
      let prefs = try preferences()
      let controls = TranscriptWindowControls(
        style: .chat, preferences: prefs, window: TranscriptWindowStyleStore())
      let cli = prefs.fontSize
      let chat = prefs.chatFontSize
      controls.adjustTextSize(by: 1)
      #expect(prefs.chatFontSize == chat + 1 && prefs.fontSize == cli)
      controls.adjustTextSize(by: -100)
      #expect(prefs.chatFontSize == TranscriptAppearance.chatFontSizes.lowerBound)
      prefs.fontSize = cli + 2
      controls.resetTextSize()
      #expect(
        prefs.chatFontSize == TranscriptAppearance.defaultChatFontSize && prefs.fontSize == cli + 2)
      let cliControls = TranscriptWindowControls(
        style: .cli, preferences: prefs, window: TranscriptWindowStyleStore())
      prefs.chatFontSize = chat + 1
      cliControls.resetTextSize()
      #expect(
        prefs.fontSize == TranscriptAppearance.defaultFontSize && prefs.chatFontSize == chat + 1)
    }

    @Test("The commands build their group with nothing focused")
    func commandsBuild() {
      let menu = NSMenu(title: "View")
      TranscriptCommands().append(to: menu)
      #expect(menu.items.isEmpty)
    }

    @Test("On the Mac, opening Appearance goes to the window's Settings page, not a sheet")
    func openSettingsOnMac() throws {
      let suite = "cli-gaps-\(UUID().uuidString)"
      let preferences = ThemePreferences(defaults: try #require(UserDefaults(suiteName: suite)))
      var opened = 0
      let page = SettingsScreenPresenter()
      page.open = { opened += 1 }
      let root = NSView()
      let screen = transcriptScreen(root)
      defer { screen.close() }
      var context = NativeViewContext(view: root)
      context.openSettingsPage = OpenSettingsScreenAction(presenter: page)
      context.appearanceSettings(preferences)
      let openSettings = try #require(context.openAppearanceSettings)
      openSettings()
      screen.settle()
      #expect(opened == 1)
      #expect(screen.window.attachedSheet == nil)
      #expect(SystemSideEffects.record.shownWindowTitles.isEmpty)
    }

    @Test("On the Mac, a window with no Settings page opens nothing for Appearance")
    func openSettingsWithoutAPage() throws {
      let suite = "cli-gaps-\(UUID().uuidString)"
      let preferences = ThemePreferences(defaults: try #require(UserDefaults(suiteName: suite)))
      let root = NSView()
      let screen = transcriptScreen(root)
      defer { screen.close() }
      var context = NativeViewContext(view: root)
      context.appearanceSettings(preferences)
      let openSettings = try #require(context.openAppearanceSettings)
      openSettings()
      screen.settle()
      #expect(screen.window.attachedSheet == nil)
      #expect(SystemSideEffects.record.shownWindowTitles.isEmpty)
    }

    @Test("A color that can't reach the contrast either way falls back to the preferred end")
    func impossibleContrast() {
      let mid = SRGB(red: 0.5, green: 0.5, blue: 0.5)
      // 21:1 is black on white, so 30:1 is out of reach for any color.
      #expect(mid.ensuringContrast(30, against: [.black]) == .white)
      #expect(mid.ensuringContrast(30, against: [.white]) == .black)
    }

    private func toolLine(result: Row) -> OffscreenWindow<NSView> {
      let call = TranscriptFixture.toolCall("c", title: "Bash", summary: "ls", status: "completed")
      return transcriptScreen { context in
        let appearance = TranscriptAppearance(style: .cli, outputRendering: .styled)
        return CLIToolLines(entries: [ToolEntry(call: call, result: result)])
          .makeView(in: context.setting(\.transcriptAppearance, appearance))
      }
    }

    @Test("A result with text but no output section shows that text when opened")
    func resultTextOnly() throws {
      let screen = toolLine(result: Row(id: "r", role: .tool, text: "plain text", callId: "c"))
      defer { screen.close() }
      let menu = try #require(try screen.firstContextMenu())
      try screen.choose("Show output", in: menu)
      #expect(try screen.shows("plain text"))
    }

    @Test("A result with empty text counts as no output")
    func resultTextEmpty() throws {
      let screen = toolLine(result: Row(id: "r", role: .tool, text: "", callId: "c"))
      defer { screen.close() }
      let menu = try #require(try screen.firstContextMenu())
      try screen.choose("Show output", in: menu)
      #expect(try screen.shows("(no output)"))
    }

    @Test("A line's defaults: no color and no bold unless asked")
    func lineParts() {
      var line = CLILineText()
      line.append("plain")
      #expect(line.parts.first?.bold == false)
      #expect(line.parts.first?.color == nil)
      #expect(line.plain == "plain")
    }
  }
#endif
