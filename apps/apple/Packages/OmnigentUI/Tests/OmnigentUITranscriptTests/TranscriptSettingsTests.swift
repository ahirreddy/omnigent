#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Transcript settings", .serialized)
  @MainActor
  struct TranscriptSettingsTests {
    init() {
      SystemSideEffects.reset()
    }

    private func privateDefaults() throws -> UserDefaults {
      try #require(UserDefaults(suiteName: "transcript-settings-\(UUID().uuidString)"))
    }

    private func settings(_ preferences: TranscriptPreferences) -> OffscreenWindow<NSView> {
      transcriptScreen(
        { TranscriptSettingsSection(preferences: preferences).makeView(in: $0) },
        width: 620, height: 500)
    }

    @Test("Each style explains itself and offers its own text size")
    func styleText() throws {
      let preferences = TranscriptPreferences(defaults: try privateDefaults())
      preferences.style = .chat
      let chat = settings(preferences)
      defer { chat.close() }
      #expect(try chat.shows("Text size"))
      #expect(try !chat.shows("CLI font size"))
      #expect(try chat.shows("Chat shows your messages in bubbles on the right."))
      #expect(try chat.shows(preferences.outputRendering.detail))

      preferences.style = .cli
      chat.settle()
      #expect(try chat.shows("CLI font size"))
      #expect(try !chat.shows("Text size"))
      #expect(
        try chat.shows(
          "CLI shows the conversation like a terminal. Copy, Fork and other actions appear "
            + "on hover."))
    }

    @Test("Clicking the style control switches the device's style and its text size row")
    func styleControl() throws {
      let preferences = TranscriptPreferences(defaults: try privateDefaults())
      preferences.style = .chat
      let screen = settings(preferences)
      defer { screen.close() }
      let segmented = try #require(screen.allViews.compactMap { $0 as? NSSegmentedControl }.first)
      let bounds = segmented.convert(segmented.bounds, to: screen.host)
      try screen.click(CGPoint(x: bounds.maxX - 8, y: bounds.midY))
      #expect(preferences.style == TranscriptStyle.allCases.last)
      #expect(try screen.shows("CLI font size"))
    }

    @Test("The steppers change the text size for the style on show, inside its range")
    func steppers() throws {
      let preferences = TranscriptPreferences(defaults: try privateDefaults())
      preferences.style = .chat
      preferences.chatFontSize = 15
      let screen = settings(preferences)
      defer { screen.close() }
      #expect(try screen.shows("15 pt"))
      let stepper = try #require(screen.allViews.compactMap { $0 as? NSStepper }.first)
      try stepUp(stepper, on: screen)
      #expect(preferences.chatFontSize == 16)
      #expect(try screen.shows("16 pt"))

      preferences.style = .cli
      preferences.fontSize = TranscriptAppearance.fontSizes.upperBound
      screen.settle()
      let cliStepper = try #require(screen.allViews.compactMap { $0 as? NSStepper }.first)
      try stepUp(cliStepper, on: screen)
      #expect(preferences.fontSize == TranscriptAppearance.fontSizes.upperBound)
    }

    private func stepUp(_ stepper: NSStepper, on screen: OffscreenWindow<NSView>) throws {
      let frame = stepper.convert(stepper.bounds, to: screen.host)
      try screen.click(CGPoint(x: frame.midX, y: frame.midY - frame.height / 4))
    }

    @Test("The pickers remember their choice for the style on show")
    func pickers() throws {
      let preferences = TranscriptPreferences(defaults: try privateDefaults())
      preferences.style = .chat
      preferences.setOutputRendering(.allCases[0], for: .cli)
      let screen = settings(preferences)
      defer { screen.close() }
      let popUps = screen.allViews.compactMap { $0 as? NSPopUpButton }
      #expect(popUps.count == 2)
      let rendering = try #require(popUps.first)
      let last = try #require(OutputRendering.allCases.last)
      let frame = rendering.convert(rendering.bounds, to: screen.host)
      let menu = try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
      try screen.choose(last.title, in: menu)
      #expect(preferences.outputRendering(for: .chat) == last)
      #expect(preferences.outputRendering(for: .cli) == OutputRendering.allCases[0])

      let width = try #require(popUps.last)
      let chosen = try #require(
        TranscriptContentWidth.allCases.last { $0 != preferences.contentWidth(for: .chat) })
      let untouched = preferences.contentWidth(for: .cli)
      let widthFrame = width.convert(width.bounds, to: screen.host)
      let widths = try screen.openMenu(CGPoint(x: widthFrame.midX, y: widthFrame.midY))
      #expect(titles(of: widths) == TranscriptContentWidth.allCases.map(\.title))
      try screen.choose(chosen.title, in: widths)
      #expect(preferences.contentWidth(for: .chat) == chosen)
      #expect(preferences.contentWidth(for: .cli) == untouched)
    }

    @Test("A stored setting that can't be read says so under the section")
    func readErrors() throws {
      let defaults = try privateDefaults()
      defaults.set("sideways", forKey: TranscriptPreferences.styleKey)
      let preferences = TranscriptPreferences(defaults: defaults)
      let error = try #require(preferences.readErrors.first)
      let screen = settings(preferences)
      defer { screen.close() }
      #expect(try screen.shows(error.description))
    }

    @Test("A window with no style of its own follows the device")
    func followsDevice() throws {
      let preferences = TranscriptPreferences(defaults: try privateDefaults())
      preferences.style = .chat
      var context = NativeViewContext()
      context.transcriptAppearance(from: preferences)
      #expect(!context.transcriptAppearance.isCLI)
      #expect(context.transcriptWindow?.style == .chat)
      preferences.style = .cli
      context.transcriptAppearance(from: preferences)
      #expect(context.transcriptAppearance.isCLI)
      #expect(context.transcriptWindow?.style == .cli)
    }

    @Test("A restored AppKit style overrides the device until the window clears its choice")
    func restoredAppKitStyle() throws {
      let style = NativeValue.local("cli")
      let preferences = TranscriptPreferences(defaults: try privateDefaults())
      preferences.style = .chat
      var context = NativeViewContext()
      context.windowTranscriptStyle = style
      context.transcriptAppearance(from: preferences)
      #expect(context.transcriptAppearance.isCLI)
      #expect(context.transcriptWindow?.style == .cli)
      style.value = ""
      context.transcriptAppearance(from: preferences)
      #expect(!context.transcriptAppearance.isCLI)
      #expect(context.transcriptWindow?.style == .chat)
    }

    private func titleMenu(
      window: TranscriptWindowControls? = nil, appearance: OpenAppearanceSettingsAction? = nil
    ) -> NSMenu {
      let menu = NSMenu()
      let source = TranscriptTitleMenu(window: window, openAppearance: appearance)
      MacTabMenu.append(transcriptTitleMenuItems(source), to: menu)
      return menu
    }

    @Test("The title menu switches this window's style; the device's own style clears the choice")
    func titleMenuStyle() throws {
      let preferences = TranscriptPreferences(defaults: try privateDefaults())
      preferences.style = .chat
      var stored = ""
      let store = TranscriptWindowStyleStore()
      store.storage = NativeValue(get: { stored }, set: { stored = $0 })

      let onChat = titleMenu(
        window: TranscriptWindowControls(style: .chat, preferences: preferences, window: store))
      try #require(titles(of: onChat) == ["Use CLI Style"])
      onChat.performActionForItem(at: 0)
      #expect(stored == TranscriptStyle.cli.rawValue)
      #expect(preferences.style == .chat)

      let onCLI = titleMenu(
        window: TranscriptWindowControls(style: .cli, preferences: preferences, window: store))
      try #require(titles(of: onCLI) == ["Use Chat Style"])
      onCLI.performActionForItem(at: 0)
      #expect(stored.isEmpty)
    }

    @Test("Controls are equal only for the same style, preferences and window")
    func controlsEquality() throws {
      let preferences = TranscriptPreferences(defaults: try privateDefaults())
      let store = TranscriptWindowStyleStore()
      let controls = TranscriptWindowControls(style: .chat, preferences: preferences, window: store)
      #expect(
        controls == TranscriptWindowControls(style: .chat, preferences: preferences, window: store))
      #expect(
        controls != TranscriptWindowControls(style: .cli, preferences: preferences, window: store))
      #expect(
        controls
          != TranscriptWindowControls(
            style: .chat, preferences: preferences, window: TranscriptWindowStyleStore()))
      #expect(
        controls
          != TranscriptWindowControls(
            style: .chat, preferences: TranscriptPreferences(defaults: try privateDefaults()),
            window: store))
    }

    @Test("A window without restoration storage remembers its own style")
    func storeWithoutStorage() {
      let store = TranscriptWindowStyleStore()
      store.setStyle("cli")
      #expect(store.style == "cli")
      #expect(TranscriptWindowStyleStore().style.isEmpty)
    }

    @Test("The title menu's Appearance item opens the host's settings")
    func titleMenuAppearance() throws {
      let presenter = AppearanceSettingsPresenter()
      let log = HostLog()
      presenter.open = { log.add("opened") }
      let menu = titleMenu(appearance: OpenAppearanceSettingsAction(presenter: presenter))
      try #require(titles(of: menu) == ["Appearance…"])
      menu.performActionForItem(at: 0)
      #expect(log.entries == ["opened"])
      let samePresenter = OpenAppearanceSettingsAction(presenter: presenter)
      #expect(OpenAppearanceSettingsAction(presenter: presenter) == samePresenter)
      #expect(
        samePresenter != OpenAppearanceSettingsAction(presenter: AppearanceSettingsPresenter()))
    }

    @Test("A presenter with nothing to open does nothing")
    func presenterWithoutOpen() {
      OpenAppearanceSettingsAction(presenter: AppearanceSettingsPresenter())()
    }

    @Test("The appearance host publishes the settings action and preferences to what's below")
    func appearanceHost() throws {
      let preferences = ThemePreferences(defaults: try privateDefaults())
      var context = NativeViewContext()
      context.appearanceSettings(preferences)
      #expect(context.themePreferences === preferences)
      #expect(context.openAppearanceSettings != nil)
      #expect(context.transcriptWindow?.preferences === preferences.transcript)
    }

    @Test("Appearance as its own screen shows the settings, and Done dismisses it")
    func appearanceScreen() throws {
      let preferences = ThemePreferences(defaults: try privateDefaults())
      let root = NSTextField(labelWithString: "sheet is up")
      let screen = transcriptScreen(root, width: 620, height: 520)
      defer { screen.close() }
      let context = NativeViewContext(view: root)
      context.presentSheet(
        "Appearance", size: CGSize(width: 500, height: 400),
        onDismiss: { root.stringValue = "sheet went away" },
        content: { AppearanceSettingsView(preferences: preferences).makeView(in: $0) })
      screen.settle()
      #expect(screen.window.attachedSheet != nil)
      #expect(try screen.shows("Transcript"))
      let done = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "sheet-done"
        })
      #expect(done.title == "Done")
      try screen.click(done)
      screen.settle()
      #expect(screen.window.attachedSheet == nil)
      #expect(try screen.shows("sheet went away"))
    }
  }
#endif
