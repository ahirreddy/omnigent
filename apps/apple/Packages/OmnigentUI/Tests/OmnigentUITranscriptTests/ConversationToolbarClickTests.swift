#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow {
    fileprivate var toolbarDescription: String {
      drawnViews.compactMap { ($0 as? NSButton)?.accessibilityIdentifier() }.joined(separator: ", ")
    }

    /// The middle of a toolbar item's view, from the top left of the content view.
    fileprivate func center(of view: NSView) -> CGPoint {
      let frame = view.convert(view.bounds, to: host)
      return CGPoint(x: frame.midX, y: frame.midY)
    }
  }

  /// The conversation's real toolbar items, in a window with a titlebar, taking real clicks.
  @Suite("Conversation toolbar: clicks", .serialized)
  @MainActor
  struct ConversationToolbarClickTests {
    private let log = HostLog()

    init() {
      SystemSideEffects.reset()
    }

    private func conversation() -> ConversationViewState {
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: [TranscriptFixture.answer("a")])
      state.summary = SessionSummary(id: "session-1", title: "A session")
      return state
    }

    private var sharing: ConversationExtras {
      let log = self.log
      return ConversationExtras(
        share: (state: ShareViewState(), actions: ShareActions()),
        shareOpened: { log.add("share opened") })
    }

    /// A window with a titlebar, so the screen's toolbar has somewhere to go.
    private func titled(
      _ model: ConversationTestModel, extras: ConversationExtras = ConversationExtras()
    ) async throws -> OffscreenWindow<NSView> {
      let screen = transcriptScreen(
        { context in ConversationTestHost(model: model, extras: extras).makeView(in: context) },
        width: 1_100, height: 700)
      screen.window.styleMask = [.titled, .resizable]
      let hasToolbar = await screen.waitUntil {
        screen.visibleTranscriptButton("toggle-inspector")?.visibleRect.isEmpty == false
      }
      try #require(hasToolbar, "No conversation controls: \(screen.toolbarDescription)")
      return screen
    }

    @Test("Share in the toolbar opens the share sheet and tells the host to read the grants")
    func shareButton() async throws {
      let screen = try await titled(ConversationTestModel(conversation()), extras: sharing)
      defer { screen.close() }
      let share = try #require(
        screen.visibleTranscriptButton("header-share"), "\(screen.toolbarDescription)")
      #expect(screen.window.attachedSheet == nil)
      try screen.click(share)
      #expect(
        await screen.waitUntil { screen.window.attachedSheet != nil },
        "\(screen.toolbarDescription)")
      #expect(log.entries == ["share opened"])
    }

    @Test("A session that can't be shared keeps Share off")
    func shareButtonUnavailable() async throws {
      var state = conversation()
      state.shareUnavailableReason = "Only the owner can share this session."
      let screen = try await titled(ConversationTestModel(state), extras: sharing)
      defer { screen.close() }
      let share = try #require(
        screen.visibleTranscriptButton("header-share"), "\(screen.toolbarDescription)")
      try screen.click(share)
      try await letTasksRun(screen, milliseconds: 200)
      #expect(screen.window.attachedSheet == nil)
      #expect(log.entries.isEmpty)
    }

    @Test("Agent info in the toolbar opens what the agent has, and closes it at a second click")
    func agentInfoButton() async throws {
      var state = conversation()
      state.agentInfo = AgentInfo(name: "Otto", tools: ["Bash"], policies: ["No main"])
      let screen = try await titled(ConversationTestModel(state))
      defer { screen.close() }
      let info = try #require(
        screen.visibleTranscriptButton("header-agent-info"), "\(screen.toolbarDescription)")
      #expect(screen.popoverWindow == nil)
      try screen.click(info)
      #expect(
        await screen.waitUntil { screen.popoverWindow != nil },
        "\(screen.toolbarDescription)")
      let popover = try #require(screen.popoverWindow?.contentView)
      let shown = try screen.shownText(under: popover)
      for text in ["Otto", "Bash", "No main"] {
        #expect(shown.contains { $0.contains(text) }, "\(text) in \(shown)")
      }
      try screen.click(info)
      #expect(await screen.waitUntil { screen.popoverWindow == nil })
    }

    @Test("Beside the tabs, the session menu's Share opens the same sheet")
    func sessionMenuShare() async throws {
      let model = ConversationTestModel(conversation())
      model.tabsInTitlebar = true
      let screen = try await titled(model, extras: sharing)
      defer { screen.close() }
      let button = try #require(
        screen.visibleTranscriptButton("header-session-menu"),
        "\(screen.toolbarDescription)")
      let menu = try screen.openMenu(screen.center(of: button))
      try screen.choose("Share", in: menu)
      #expect(
        await screen.waitUntil { screen.window.attachedSheet != nil },
        "\(menuTitles(menu))")
      #expect(log.entries == ["share opened"])
    }
  }
#endif
