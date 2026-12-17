#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private struct ChromeTab: Identifiable {
    let id: String
  }

  /// A window's session and tabs, changed from the test.
  @MainActor
  @Observable
  final class ChromeModel {
    var shownID = "chat"
    var split: TabSplitState?
    var hasSession = true
    var showsInspector = false
    var inspectorTab = InspectorTab.files
    var mode = SessionViewMode.chat
    var fork: ForkViewState?
    /// The room the window's toolbar items ask the titlebar's tabs to leave.
    @ObservationIgnored var trailingItems: Int?
    /// The commands the menus would run.
    @ObservationIgnored var commands: SessionCommandActions?
    /// What the session's controls and the hosted chat asked the host to do.
    @ObservationIgnored var log: [String] = []

    func binding<Value>(_ key: ReferenceWritableKeyPath<ChromeModel, Value>) -> NativeValue<Value> {
      NativeValue(get: { self[keyPath: key] }, set: { self[keyPath: key] = $0 })
    }
  }

  /// The session as the window and its chat show it.
  @MainActor
  private enum ChromeSession {
    static var state: ConversationViewState {
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: [TranscriptFixture.answer("a")],
        sections: [EventSection(id: "presence", title: "Viewers", summary: "")],
        terminal: .ready)
      state.summary = SessionSummary(id: "session-1", title: "A session")
      return state
    }
  }

  private final class ChromeHost: NativeSlot {
    let model: ChromeModel
    private let observation = NativeObservation()
    private let mount = NativeSlot(frame: .zero)
    private let draft = NativeValue.local("")
    private let ownPanel = NativeValue.local(false)

    init(model: ChromeModel, reduceMotion: Bool) {
      self.model = model
      super.init(frame: .zero)
      let visibility = WindowSidebarVisibility()
      visibility.restore(isHidden: true)
      var context = NativeViewContext()
      context.windowSidebarVisibility = visibility
      context.flattensGlass = true
      context.accessibilityReduceMotion = reduceMotion
      context.workspaceCommands = { model.commands = $0?.sessionCommands }
      let shell = AppShell(
        sidebar: SidebarSamples.empty, selection: .constant(nil), searchText: .constant(""),
        actions: SidebarActions(sessions: SessionListActions()),
        tabs: (TabsState(tabs: [TabFixture.tab("chat")], selectedID: "chat"), TabActions())
      ) { [weak self] _, local in
        let view = SessionChromeView(content: self?.mount ?? NSView())
        self?.observe(view, in: local)
        return view
      }
      content = shell.makeView(in: context)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var chat: ConversationScreen {
      var extras = ConversationExtras()
      extras.showPanelTab = { [model] in model.log.append("show \($0.rawValue)") }
      return ConversationScreen(
        state: ChromeSession.state, composer: ComposerViewState(), draft: ComposerDraft(draft),
        showsInspector: ownPanel, mode: model.binding(\.mode), actions: ConversationActions(),
        composerActions: ComposerActions(send: {}), extras: extras
      ) { _ in NSTextField(labelWithString: "the terminal surface") }
    }

    private var extras: ConversationExtras {
      let model = model
      var extras = ConversationExtras(
        slots: .filled, share: (ShareViewState(), ShareActions()),
        forkActions: { ForkActions(forkWith: { _ in }, cancel: {}) },
        menuContext: SessionMenuContext(
          projects: [SessionProject(id: "p1", name: "Work", sessionIds: [])]),
        exportTranscript: { model.log.append("export") },
        shareOpened: { model.log.append("share opened") })
      extras.sessionActions.setUnread = { session, _ in model.log.append("unread \(session.id)") }
      extras.sessionActions.moveToProject = { session, project in
        model.log.append("move \(session.id) to \(project?.name ?? "no project")")
      }
      return extras
    }

    private var chrome: SessionChrome {
      SessionChrome(
        state: ChromeSession.state, extras: extras, actions: ConversationActions(),
        mode: model.binding(\.mode),
        showsInspector: model.binding(\.showsInspector),
        inspectorTab: model.binding(\.inspectorTab),
        fork: model.binding(\.fork))
    }

    private func observe(_ view: SessionChromeView, in context: NativeViewContext) {
      var local = context
      local.titlebarTrailingItems = { [model] count in
        model.trailingItems = count
        context.titlebarTrailingItems?(count)
      }
      observation.start { [model] in
        (model.hasSession, model.shownID, model.split)
      } deliver: { [weak self, weak view, local] hasSession, shownID, split in
        guard let self, let view else { return }
        view.update(hasSession ? chrome : nil, in: local)
        let pages = TabSplitView(
          ["chat", "page"].map(ChromeTab.init(id:)), shownID: shownID, split: split,
          actions: TabActions(),
          updateContent: { [weak self] content, tab, values in
            if tab.id == "chat" {
              self?.chat.update(content, in: values)
            } else {
              values.titlebarTrailingItems?(1)
            }
          },
          content: { [weak self] tab, values in
            if tab.id == "chat", let self { return chat.makeView(in: values) }
            values.titlebarTrailingItems?(1)
            return NSTextField(labelWithString: "a page")
          })
        if let existing = mount.content {
          pages.update(existing, in: view.childContext)
        } else {
          mount.content = pages.makeView(in: view.childContext)
        }
      }
    }
  }

  /// The session's toolbar controls and right panel around a window's tabs.
  @Suite("Session chrome around the tabs", .serialized)
  @MainActor
  struct SessionChromeTests {
    /// The trailing cluster: no viewers, no project tag, and no switch, which the tab carries.
    private static let controls = ["Session", "Share", "Right panel"]
    /// The toolbar's buttons by their identifiers, which AppKit's own button items label.
    private static let labels = [
      "header-session-menu": "Session", "header-share": "Share", "toggle-inspector": "Right panel",
    ]

    init() {
      SystemSideEffects.reset()
    }

    func window(_ model: ChromeModel, width: CGFloat = 1_200, reduceMotion: Bool = false)
      async throws
      -> OffscreenWindow<NSView>
    {
      let screen = titledShell(
        ChromeHost(model: model, reduceMotion: reduceMotion), width: width, height: 600)
      try await letOpeningEnd(screen)
      // The toolbar places its items in the first layout pass after the window has them.
      screen.window.setContentSize(CGSize(width: screen.window.frame.width, height: 601))
      try await letTasksRun(screen, milliseconds: 300)
      return screen
    }

    private func labels(_ screen: OffscreenWindow<NSView>) -> [String] {
      screen.visibleToolbarControls.compactMap { Self.labels[$0.accessibilityIdentifier()] }
    }

    private func frame(of identifier: String, in screen: OffscreenWindow<NSView>) throws -> CGRect {
      let control = try #require(
        screen.visibleToolbarControls.first {
          $0.accessibilityIdentifier() == identifier
        })
      return control.convert(control.bounds, to: screen.host)
    }

    /// Clicks a toolbar control once it has a place: the toolbar places its items in a deferred
    /// pass that a settle can't see, so this waits for a frame read twice alike.
    private func click(_ identifier: String, in screen: OffscreenWindow<NSView>) throws {
      var last: CGRect?
      _ = MainLoop.settle(until: {
        let current = try? self.frame(of: identifier, in: screen)
        defer { last = current }
        guard let current, !current.isEmpty else { return false }
        return current == last
      })
      let frame = try frame(of: identifier, in: screen)
      try screen.click(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func sessionMenu(_ screen: OffscreenWindow<NSView>) throws -> NSMenu {
      let frame = try frame(of: "header-session-menu", in: screen)
      return try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func inspectorSplits(_ screen: OffscreenWindow<NSView>) -> [NSSplitView] {
      screen.allViews.compactMap { $0 as? NSSplitView }.filter { split in
        let controller = split.delegate as? NSSplitViewController
        return controller?.splitViewItems.contains { $0.behavior == .sidebar } != true
      }
    }

    /// The right panel's column while it shows.
    func panel(_ screen: OffscreenWindow<NSView>) -> CGRect? {
      let splits = inspectorSplits(screen)
      let shown = splits.first {
        $0.arrangedSubviews.count == 2 && !$0.isSubviewCollapsed($0.arrangedSubviews[1])
      }
      return shown.map { $0.arrangedSubviews[1] }.map { $0.convert($0.bounds, to: screen.host) }
    }

    @Test("The session's controls stay in the toolbar whichever tab or pane has the focus")
    func controlsForEveryFocus() async throws {
      let model = ChromeModel()
      let screen = try await window(model)
      defer { screen.close() }
      #expect(labels(screen) == Self.controls, "no viewers, project tag or switch")
      let items = (screen.window.toolbar?.items ?? []).map(ObjectIdentifier.init)
      // The session menu, Share and the right-panel toggle, a button's width each, and the
      // group's margins.
      #expect(model.trailingItems == 4, "the chat reports none of its own")

      model.shownID = "page"
      #expect(
        await screen.waitUntil { model.trailingItems == 5 },
        "the session's, and the page's own")
      #expect(labels(screen) == Self.controls, "over a page")

      model.split = TabSplitState(leadingID: "chat", trailingID: "page", focused: .trailing)
      try await letTasksRun(screen, milliseconds: 200)
      #expect(labels(screen) == Self.controls, "with the page's pane focused")
      #expect((screen.window.toolbar?.items ?? []).map(ObjectIdentifier.init) == items)
      #expect(screen.window.title == "A session", "the chat's tab names the window")
    }

    @Test("The panel shows the session's files at the trailing edge, beside both panes")
    func panelAtTheTrailingEdge() async throws {
      let model = ChromeModel()
      model.shownID = "page"
      let screen = try await window(model)
      defer { screen.close() }
      #expect(panel(screen) == nil)

      try click("toggle-inspector", in: screen)
      #expect(await screen.waitUntil { model.showsInspector }, "the toggle answers over a page")
      #expect(try await screen.waitUntil { try screen.shows("files slot") })
      #expect(await screen.waitUntil { panel(screen) != nil })
      let single = try #require(panel(screen))
      #expect(single.maxX == screen.host.bounds.maxX, "\(single)")

      model.split = TabSplitState(leadingID: "chat", trailingID: "page", focused: .trailing)
      try await letTasksRun(screen, milliseconds: 300)
      let beside = try #require(panel(screen))
      #expect(beside.maxX == screen.host.bounds.maxX, "\(beside)")
      let panels = inspectorSplits(screen).count
      #expect(panels == 1, "one panel for the window; the chat inside has none")
      #expect(try screen.shows("a page") && screen.shows("files slot"))

      // Option-Command-] is the toggle's own shortcut.
      #expect(
        try screen.pressShortcut(keyCode: 30, characters: "]", modifiers: [.command, .option]))
      #expect(!model.showsInspector)
    }

    @Test("Over a page the session menu moves, marks and switches the session, and Share opens")
    func controlsAct() async throws {
      let model = ChromeModel()
      model.shownID = "page"
      let screen = try await window(model)
      defer { screen.close() }

      try screen.choose("Mark as unread", in: try sessionMenu(screen))
      try screen.choose("Export\u{2026}", in: try sessionMenu(screen))
      // The project tag's choices are the menu's Add to project.
      let menu = try sessionMenu(screen)
      #expect(menu.item(named: "Add to project")?.submenu?.item(named: "Work") != nil)
      try screen.choose("Work", in: menu)
      #expect(model.log == ["unread session-1", "export", "move session-1 to Work"])

      // The tab carries the switch; the menu keeps it for a strip that is folded away.
      try screen.choose("Terminal", in: try sessionMenu(screen))
      #expect(model.mode == .terminal)
      try screen.choose("Chat", in: try sessionMenu(screen))
      #expect(model.mode == .chat)

      try click("header-share", in: screen)
      #expect(
        await screen.waitUntil { screen.window.attachedSheet != nil }, "the Share sheet")
      #expect(model.log.last == "share opened")
    }

    @Test("A chat inside the chrome answers the menus through the window's panel")
    func hostedChatCommands() async throws {
      let model = ChromeModel()
      let screen = try await window(model)
      defer { screen.close() }
      let commands = try #require(model.commands)
      commands.openChanges?()
      #expect(model.log == ["show changes"], "the window's panel, not one of the chat's own")
      #expect(panel(screen) == nil, "the chat shows no panel")
    }

    @Test("An initial page skips the inspector controls until the window has a session")
    func firstPageInspector() async throws {
      let model = ChromeModel()
      model.hasSession = false
      model.shownID = "page"
      let screen = try await window(model)
      defer { screen.close() }
      #expect(try screen.shows("a page"))
      #expect(!screen.allViews.contains { $0 is MacWorkspaceInspectorHeader })

      model.hasSession = true
      #expect(await screen.waitUntil { labels(screen).contains("Right panel") })
      try click("toggle-inspector", in: screen)
      #expect(try await screen.waitUntil { try screen.shows("files slot") })
      #expect(await screen.waitUntil { panel(screen) != nil })
      #expect(screen.allViews.contains { $0 is MacWorkspaceInspectorHeader })
    }

    @Test("A page without a session has no controls, no panel and no fork")
    func noSession() async throws {
      let model = ChromeModel()
      model.showsInspector = true
      let screen = try await window(model)
      defer { screen.close() }
      #expect(panel(screen) != nil)

      model.hasSession = false
      model.shownID = "page"
      // The split view lets the panel go a layout pass or more later on a busy machine.
      _ = await screen.waitUntil { labels(screen).isEmpty && panel(screen) == nil }
      #expect(labels(screen).isEmpty)
      #expect(panel(screen) == nil)
      #expect(model.trailingItems == 1, "the page's own")
      #expect(try screen.shows("a page"))
    }

    @Test("The session menu's Fork shows its dialog over any tab")
    func forkSheet() async throws {
      let model = ChromeModel()
      model.shownID = "page"
      let screen = try await window(model)
      defer { screen.close() }
      #expect(screen.window.attachedSheet == nil)
      model.fork = ForkViewState(
        id: "f", kind: .anotherDirectory, agents: [], agentID: "", directory: "/work")
      #expect(await screen.waitUntil { screen.window.attachedSheet != nil })
    }

    #if DEBUG
      @Test("Showing the panel renders no chat kept behind a page")
      func hiddenChatStaysAsItIs() async throws {
        // The chat shows first, then is kept behind the page, as a chat the user left is.
        let model = ChromeModel()
        let screen = try await window(model)
        defer { screen.close() }
        model.shownID = "page"
        #expect(try await screen.waitUntil { try screen.shows("a page") })
        // The switch has settled once a stretch of the run loop renders nothing.
        let isQuiet = await screen.waitUntil {
          RenderTally.recording { screen.settle(0.3) }.isEmpty
        }
        try #require(isQuiet, "the window never stopped rendering")
        let renders = await RenderTally.recordingAsync {
          model.showsInspector = true
          await screen.settleTasks()
        }
        #expect(panel(screen) != nil)
        let chat = renders.filter { ["screen", "transcript", "rows", "composer"].contains($0.key) }
        #expect(chat.isEmpty, "the hidden chat rendered: \(renders)")
      }
    #endif
  }
#endif
