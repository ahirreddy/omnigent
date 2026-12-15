#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import notify
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// A window that says it's visible, so a view inside runs what only runs on screen. It's never
  /// ordered in.
  private final class ReportsVisibleWindow: NSWindow {
    override var occlusionState: NSWindow.OcclusionState { .visible }
  }

  /// Timers, hover and popovers across the design system, new session page and sheets.
  @Suite("View behavior edges", .serialized)
  @MainActor
  struct ViewBehaviorGapsTests {
    init() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
    }

    private func bitmapData(_ screen: OffscreenWindow<NSView>) throws -> Data {
      let bitmap = try #require(screen.host.bitmapImageRepForCachingDisplay(in: screen.host.bounds))
      screen.host.cacheDisplay(in: screen.host.bounds, to: bitmap)
      return try #require(bitmap.tiffRepresentation)
    }

    @Test("A custom theme JSON can't hold isn't written, and the store keeps the last good one")
    func unencodableTheme() throws {
      var theme = CustomTheme.default
      #expect(throws: Never.self) { try ThemePreferences.encodeCustom(theme).get() }
      theme.contrast = .nan
      let key = ThemePreferences.customKey
      #expect(ThemePreferences.encodeCustom(theme) == .failure(.malformed(key: key)))
      #expect(ThemePreferences.storedJSON(Data([0xFF, 0xFE])) == .failure(.malformed(key: key)))

      let store = try #require(UserDefaults(suiteName: "theme-gaps-\(UUID())"))
      let preferences = ThemePreferences(defaults: store)
      preferences.custom = .default
      let saved = store.string(forKey: key)
      preferences.custom = theme
      #expect(preferences.readErrors == [.malformed(key: key)])
      #expect(store.string(forKey: key) == saved)
    }

    @Test("A stored custom theme decodes from any text, and bad text is reported")
    func decodesStoredTheme() throws {
      #expect(ThemePreferences.decodeCustom(nil) == .success(.default))
      let json = try ThemePreferences.encodeCustom(.default).get()
      #expect(ThemePreferences.decodeCustom(json) == .success(.default))
      let key = ThemePreferences.customKey
      #expect(ThemePreferences.decodeCustom("not json \u{1F680}") == .failure(.malformed(key: key)))
    }

    @Test("Copied goes back to the copy label after a moment")
    func copyConfirmationEnds() async throws {
      let screen = OffscreenWindow(
        CopyButton(
          text: "abc", label: "Copy code", showsLabel: true,
          confirmationDuration: .milliseconds(30)
        ).makeView(in: .init()), width: 300, height: 100)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "abc")
      #expect(try screen.shows("Copied"))
      try await screen.letTasksRun(passes: 8)
      #expect(try !screen.shows("Copied"))
      #expect(try screen.shows("Copy code"))
    }

    @Test("A banner hides by itself, clearing its binding")
    func bannerExpires() async throws {
      let banner = EditedValue<TransientBanner?>(TransientBanner(message: "Saved"))
      let screen = OffscreenWindow(
        NSView().transientBanner(banner.binding, in: .init(), duration: .milliseconds(20)),
        width: 300, height: 200)
      defer { screen.close() }
      #expect(try screen.shows("Saved"))
      try await screen.letTasksRun(passes: 8)
      #expect(banner.value == nil)
      #expect(try !screen.shows("Saved"))
    }

    @Test("An indicator on screen starts its loop, and stops when it's no longer wanted")
    func loopStartsOnScreen() throws {
      let window = ReportsVisibleWindow(
        contentRect: CGRect(x: -20_000, y: -20_000, width: 40, height: 20),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let host = LoopingLayerHost()
      host.frame = CGRect(x: 0, y: 0, width: 40, height: 20)
      window.contentView = host
      defer { window.contentView = nil }
      let colors = LoopingColors(.secondary, for: .dot(diameter: 8), in: NativeViewContext())
      let fade = LoopingMotion.fade(low: 0.25, duration: 0.5, stagger: 0)
      host.configure(shape: .dot(diameter: 8), motion: fade, colors: colors, isAnimating: true)
      let part = try #require(host.layer?.sublayers?.first?.sublayers?.first)
      #expect(host.isAnimating)
      #expect(part.animationKeys()?.isEmpty == false)
      host.configure(shape: .dot(diameter: 8), motion: fade, colors: colors, isAnimating: false)
      #expect(part.animationKeys() == nil)
    }

    @Test("The perf hooks open and close the palette")
    func paletteHooks() async throws {
      let root = NSView()
      var context = NativeViewContext(view: root)
      let palette = PalettePresentation()
      palette.update(
        context: &context,
        state: {
          PaletteViewState(scope: "Studio", sessions: [], servers: [], hasNextRequest: false)
        }, actions: PaletteActions { _ in })
      let screen = OffscreenWindow(root, width: 640, height: 560)
      defer { withExtendedLifetime(palette) { screen.close() } }
      try await screen.letTasksRun()
      #expect(screen.window.attachedSheet == nil)
      _ = unsafe notify_post("ai.omnigent.perf.palette")
      for _ in 0..<100 where screen.window.attachedSheet == nil {
        try await screen.letTasksRun(passes: 1)
      }
      #expect(screen.window.attachedSheet != nil)
      _ = unsafe notify_post("ai.omnigent.perf.palette.close")
      for _ in 0..<100 where screen.window.attachedSheet != nil {
        try await screen.letTasksRun(passes: 1)
      }
      #expect(screen.window.attachedSheet == nil)
    }

    @Test("The split item finder takes no clicks of its own")
    func detailFinderPassesClicks() throws {
      var clicks = 0
      let screen = OffscreenWindow(
        ContentAction("Under", in: .init()) { clicks += 1 }.detailBesideSidebar(), width: 200,
        height: 100)
      defer { screen.close() }
      let finder = try #require(
        screen.allViews.first { String(describing: type(of: $0)).contains("DetailColumnProbe") })
      #expect(finder.hitTest(CGPoint(x: 1, y: 1)) == nil)
      try screen.clickControl(at: 0)
      #expect(clicks == 1)
    }

    @Test("Copied! goes back to Copy link after a moment")
    func shareCopiedEnds() async throws {
      let link = try #require(URL(string: "https://example.test/s"))
      let root = NSView()
      let screen = OffscreenWindow(root, width: 700, height: 700)
      defer { screen.close() }
      NativeViewContext(view: root).presentSheet("Share", showsDone: false) { context in
        var sheet = ShareSheet(state: ShareViewState(link: link), actions: ShareActions()) {
          context.dismiss()
        }
        sheet.copiedDuration = .milliseconds(30)
        return sheet.makeView(in: context)
      }
      #expect(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      screen.settle()
      let copy = try #require(
        screen.allViews.first { $0.accessibilityIdentifier() == "share-copy-link" })
      try screen.click(copy)
      #expect(try screen.shows("Copied!"))
      #expect(try await screen.waitUntil { try !screen.shows("Copied!") })
      #expect(try screen.shows("Copy link"))
    }

    @Test("Otto's eyes follow the pointer over the page's heading, and rest when it leaves")
    func heroGaze() throws {
      var state = ComposerViewState()
      state.purpose = .start
      let screen = OffscreenWindow(
        NewSessionPage(
          draft: .constant(""), composer: state, actions: ComposerActions(send: {}), heading: "Hi",
          importSessions: nil, options: nil, optionActions: NewSessionOptionActions()
        ).makeView(in: .init()),
        width: 800, height: 600)
      defer { screen.close() }
      let resting = try bitmapData(screen)
      var moved = false
      for row in stride(from: 40, to: 560, by: 40) where !moved {
        try screen.hover(CGPoint(x: 400, y: row))
        screen.settle(0.2)
        moved = try bitmapData(screen) != resting
      }
      #expect(moved, "the eyes moved")
      try screen.endHover()
      screen.settle(0.2)
      #expect(try bitmapData(screen) == resting)
    }

    @Test("Use Branch in the worktree form picks it and closes the form")
    func worktreeForm() throws {
      var chosen: [NewSessionWorktreeChoice] = []
      var options = NewSessionOptions(folder: "/src/app", offersWorktrees: true)
      options.worktree = .new(branch: "feature/x", base: "main")
      let actions = NewSessionOptionActions(selectWorktree: { chosen.append($0) })
      let screen = transcriptScreen(
        { context in NewSessionOptionsBar(options: options, actions: actions).makeView(in: context)
        },
        width: 800, height: 600)
      defer { screen.close() }
      let control = try #require(
        screen.allViews.first {
          $0.accessibilityIdentifier() == "new-session-worktree"
        })
      try screen.choose("New Worktree…", in: try screen.openMenu(control))
      #expect(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      let use = try #require(
        screen.allViews.first {
          $0.accessibilityIdentifier() == "new-session-use-branch"
        })
      try screen.click(use)
      #expect(chosen == [.new(branch: "feature/x", base: "main")])
      #expect(screen.window.attachedSheet == nil)
    }

    @Test("Choose opens the system's character palette for the project's icon")
    func chooseProjectIcon() throws {
      // The real palette is a window on the user's screen, so the test keeps it from opening.
      let selector = #selector(NSApplication.orderFrontCharacterPalette(_:))
      guard let method = unsafe class_getInstanceMethod(NSApplication.self, selector) else {
        Issue.record("NSApplication has no character palette")
        return
      }
      nonisolated(unsafe) var opened = 0
      let record: @convention(block) (NSApplication, Any?) -> Void = { _, _ in unsafe opened += 1 }
      let original = unsafe method_setImplementation(method, imp_implementationWithBlock(record))
      defer { unsafe method_setImplementation(method, original) }

      var state = SidebarFixture.state
      state.projects = [SessionProject(id: "p1", name: "Work", sessionIds: ["beta"])]
      state.projectSort = .alphabetical
      let spy = SidebarSpy(state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      try screen.choose("Rename project\u{2026}", in: try #require(try screen.menu(ofRow: 8)))
      let choose = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.title == "Choose…"
        })
      try screen.click(choose)
      #expect(unsafe opened == 1)
    }

    @Test("Reply to a selection in a conversation quotes it for the composer")
    func replyFromConversation() async throws {
      let log = HostLog()
      var actions = ConversationActions()
      actions.replyWithSelection = { log.add($0) }
      let draft = EditedValue("")
      let inspector = EditedValue(false)
      let state = ConversationViewState(
        header: TranscriptFixture.header,
        rows: [TranscriptFixture.answer("a", "A long answer to select from.")])
      let screen = transcriptScreen(
        { context in
          ConversationScreen(
            state: state, composer: ComposerViewState(), draft: ComposerDraft(draft.binding),
            showsInspector: inspector.binding, mode: .constant(.chat), fork: .constant(nil),
            actions: actions, composerActions: ComposerActions(send: {}),
            extras: ConversationExtras()
          ) { _ in NSView() }.makeView(in: context)
        }, actions: actions, width: 800, height: 600)
      defer { screen.close() }
      try await letTasksRun(screen, milliseconds: 200)
      try screen.click(CGPoint(x: 90, y: 60), clickCount: 2)
      try await announceSelection(screen)
      try screen.clickControl(at: 0)
      try await letTasksRun(screen, milliseconds: 100)
      #expect(log.entries == ["answer"])
      #expect(screen.window.firstResponder === screen.textView, "the composer takes the typing")
    }
  }

  extension ViewBehaviorGapsTests {
    @Test("The toolbar has an icon-only Share, no viewers or project tag, and the panel toggle")
    func toolbarItems() throws {
      let inspector = EditedValue(false)
      let shared = EditedValue(0)
      var state = ConversationViewState(
        header: TranscriptFixture.header,
        sections: [EventSection(id: "presence", title: "Viewers", summary: "")])
      state.summary = SessionSummary(id: "session-1", title: "A session")
      var extras = ConversationExtras(
        share: (ShareViewState(), ShareActions()),
        menuContext: SessionMenuContext(
          projects: [SessionProject(id: "p1", name: "Work", sessionIds: [])]))
      extras.sessionActions.moveToProject = { _, _ in }
      let items = ConversationToolbarItems(
        state: state, extras: extras, offersTerminal: false, tabsInTitlebar: false,
        isRegular: true, mode: .constant(.chat), showsInspector: inspector.binding,
        showsInfo: .constant(false), showShare: { shared.value += 1 },
        titleMenu: { [] })
      let screen = toolbarWindow(items)
      defer { screen.close() }
      let share = try #require(
        screen.allViews.first { $0.accessibilityIdentifier() == "header-share" })
      let toggle = try #require(
        screen.allViews.first { $0.accessibilityIdentifier() == "toggle-inspector" })
      #expect(screen.allViews.compactMap { $0 as? ContentAction }.count == 2)
      // A titled Share was twice its neighbour's width.
      #expect(
        abs(share.frame.width - toggle.frame.width) < 8,
        "an icon, about as wide as its neighbour: \(share.frame.width) \(toggle.frame.width)")
      let frame = share.convert(share.bounds, to: screen.host)
      try screen.click(CGPoint(x: frame.midX, y: frame.midY))
      #expect(shared.value == 1)
      try screen.press(keyCode: 30, characters: "]", modifiers: [.command, .option])
      #expect(inspector.value)
      try screen.press(keyCode: 30, characters: "]", modifiers: [.command, .option])
      #expect(!inspector.value)
    }

    @Test("Share is disabled, with its reason, where the server turned sharing off")
    func shareUnavailable() throws {
      let shared = EditedValue(0)
      var state = ConversationViewState(header: TranscriptFixture.header)
      state.shareUnavailableReason = "Sharing has been disabled for this Omnigent server."
      let items = ConversationToolbarItems(
        state: state, extras: ConversationExtras(share: (ShareViewState(), ShareActions())),
        offersTerminal: false, tabsInTitlebar: false, isRegular: true, mode: .constant(.chat),
        showsInspector: .constant(false), showsInfo: .constant(false),
        showShare: { shared.value += 1 }, titleMenu: { [] })
      let screen = toolbarWindow(items)
      defer { screen.close() }
      let share = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "header-share"
        })
      #expect(!share.isEnabled)
      #expect(share.toolTip == state.shareUnavailableReason)
      let frame = share.convert(share.bounds, to: screen.host)
      try screen.click(CGPoint(x: frame.midX, y: frame.midY))
      #expect(shared.value == 0, "a disabled Share opens nothing")
    }

    private func toolbarWindow(_ items: ConversationToolbarItems) -> OffscreenWindow<NSView> {
      transcriptScreen(
        { context in ConversationToolbar(items: items).makeView(in: context) },
        width: 900, height: 40)
    }

    /// The labels of the toolbar items a chat with a ready terminal shows, spaces left out.
    private func toolbarLabels(
      offersTerminal: Bool, tabsInTitlebar: Bool, tabCarriesViewSwitch: Bool = false
    ) -> [String] {
      let items = ConversationToolbarItems(
        state: ConversationViewState(header: TranscriptFixture.header, terminal: .ready),
        extras: ConversationExtras(), offersTerminal: offersTerminal,
        tabsInTitlebar: tabsInTitlebar, isRegular: true,
        tabCarriesViewSwitch: tabCarriesViewSwitch, mode: .constant(.chat),
        showsInspector: .constant(false), showsInfo: .constant(false),
        showShare: {}, titleMenu: { [] })
      let screen = toolbarWindow(items)
      defer { screen.close() }
      return screen.allViews.compactMap { view in
        if view is MacTabModeButtons { return "View" }
        return (view as? ContentAction)?.accessibilityLabel()
      }
    }

    @Test("Chat / Terminal leads the trailing toolbar items unless the chat's tab carries it")
    func viewSwitchBesideTheTabs() {
      #expect(
        toolbarLabels(offersTerminal: true, tabsInTitlebar: true)
          == ["View", "Session", "Right panel"])
      #expect(
        toolbarLabels(offersTerminal: true, tabsInTitlebar: true, tabCarriesViewSwitch: true)
          == ["Session", "Right panel"], "the tab has the switch, so the toolbar has none")
      #expect(
        toolbarLabels(offersTerminal: false, tabsInTitlebar: true)
          == ["Session", "Right panel"], "a chat without a terminal has no switch")
      #expect(
        toolbarLabels(offersTerminal: true, tabsInTitlebar: false) == ["View", "Right panel"],
        "without tabs the switch holds the middle")
    }
  }
#endif
