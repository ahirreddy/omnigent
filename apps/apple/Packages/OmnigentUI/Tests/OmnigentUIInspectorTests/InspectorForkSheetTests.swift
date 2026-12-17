#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private let forkAgents = [
    CreationAgent(id: "a", name: "Agent A", harness: "claude"),
    CreationAgent(id: "b", name: "Agent B", harness: "codex"),
  ]

  func forkState(
    _ kind: ForkViewState.Kind = .session, options: ForkOptions = ForkOptions(),
    recent: [String] = [], isForking: Bool = false, error: String? = nil,
    unavailable: String? = nil
  ) -> ForkViewState {
    var state = ForkViewState(
      id: "f", kind: kind, agents: forkAgents, agentID: "a", directory: "/repo",
      recentDirectories: recent, isForking: isForking, errorMessage: error,
      startUnavailableReason: unavailable)
    state.options = options
    if options.hosts.isEmpty && !options.offersSandbox && unavailable == nil {
      state.options.hosts = [ForkHostOption(id: "h", name: "Box")]
    }
    state.options.sourceHostID = options.sourceHostID ?? state.options.hosts.first?.id
    return state
  }

  @MainActor
  func forkActions(_ log: SheetLog) -> ForkActions {
    var actions = ForkActions(
      forkWith: {
        log.choices = $0
        log.calls.append("fork start=\($0.start)")
      },
      selectionChanged: { log.calls.append("selection \($0.agentID) \($0.hostID ?? "-")") },
      cancel: { log.calls.append("cancel") })
    actions.sandboxSelected = { log.calls.append("sandbox \($0 ?? "-")") }
    return actions
  }

  @MainActor
  func forkSheet(_ state: ForkViewState, _ actions: ForkActions) -> OffscreenWindow<NSView> {
    let root = ComposerSheetHost(size: ForkSheet.preferredSize) { context in
      ForkSheet(state: state, actions: actions).makeView(in: context)
    }
    return OffscreenWindow(root, width: 700, height: 800)
  }

  @Suite("Inspector: the fork sheet", .serialized)
  @MainActor
  struct InspectorForkSheetTests {
    @Test("Each kind has its title and verbs")
    func kinds() {
      #expect(forkState(.session).title == "Clone session")
      #expect(forkState(.session).verb == "Clone")
      #expect(forkState(.fromMessage(rowID: "r")).title == "Fork from this response")
      #expect(forkState(.fromMessage(rowID: "r")).verb == "Fork")
      #expect(forkState(.anotherDirectory).title == "Continue in another directory")
      #expect(forkState(.anotherDirectory).verb == "Continue")
    }

    @Test("Opening reports the selection; Cancel cancels")
    func cancel() throws {
      let log = SheetLog()
      let screen = forkSheet(forkState(), forkActions(log))
      defer { screen.close() }
      #expect(log.calls == ["selection a h"])
      #expect(try screen.shows("Clone session"))
      try screen.clickElement("fork-cancel")
      #expect(log.calls.last == "cancel")
    }

    @Test("Only workspace sessions offer to start a runner")
    func cloneAndStart() throws {
      let log = SheetLog()
      let coding = forkSheet(forkState(), forkActions(log))
      defer { coding.close() }
      #expect(try coding.tabButton("fork-clone").title == "Clone & start")
      try coding.clickElement("fork-clone")
      #expect(log.choices?.start == true)
      #expect(log.choices?.directory == "/repo")
      #expect(log.choices?.agentID == "a")

      var state = forkState()
      state.needsDestination = false
      let chat = forkSheet(state, forkActions(log))
      defer { chat.close() }
      #expect(try chat.tabButton("fork-clone").title == "Clone")
      try chat.clickElement("fork-clone")
      #expect(log.choices?.start == false)
    }

    @Test("From a message the verb is Fork")
    func fromMessage() throws {
      let screen = forkSheet(forkState(.fromMessage(rowID: "r")), forkActions(SheetLog()))
      defer { screen.close() }
      #expect(try screen.shows("Fork from this response"))
      #expect(try screen.shows("Clone & start"))
    }

    @Test("Directory recovery requires an available host and a directory on it")
    func anotherDirectory() async throws {
      let log = SheetLog()
      let offline = forkSheet(
        forkState(.anotherDirectory, unavailable: "No host"), forkActions(log))
      defer { offline.close() }
      #expect(try offline.shows("No host"))
      try offline.clickBar()
      #expect(log.choices == nil)

      var state = forkState(.anotherDirectory)
      state.options.hosts = [ForkHostOption(id: "host_a", name: "Online", unavailableReason: nil)]
      state.directory = ""
      let screen = forkSheet(state, forkActions(log))
      defer { screen.close() }
      #expect(try screen.shows("Choose a working directory."))
      try screen.clickBar()
      #expect(log.choices == nil)
      let directory = try #require(screen.firstTextField)
      try screen.click(directory)
      try screen.type("/new")
      await screen.settleTasks()
      try screen.clickBar()
      #expect(log.choices?.start == true)
      #expect(log.choices?.directory == "/new")
    }

    @Test("Changing the agent reports it")
    func agentChange() async throws {
      let log = SheetLog()
      let screen = forkSheet(forkState(), forkActions(log))
      defer { screen.close() }
      try screen.pick("Agent B", in: screen.tabButton("fork-agent"))
      await screen.settleTasks()
      #expect(log.calls == ["selection a h", "selection b h"])
      try screen.clickBar()
      #expect(log.choices?.agentID == "b")
    }

    @Test("An unavailable host explains why the copy cannot start")
    func unavailable() throws {
      let log = SheetLog()
      let screen = forkSheet(forkState(unavailable: "The host is offline."), forkActions(log))
      defer { screen.close() }
      #expect(try screen.shows("The host is offline."))
      #expect(try !screen.tabButton("fork-clone").isEnabled)
      #expect(log.choices == nil)
    }

    @Test("The first available host is selected and unavailable hosts are disabled")
    func hostReason() throws {
      var options = ForkOptions(hosts: [
        ForkHostOption(id: "down", name: "Down box", unavailableReason: "It's asleep."),
        ForkHostOption(id: "up", name: "Up box"),
      ])
      options.sourceHostID = "down"
      let log = SheetLog()
      let screen = forkSheet(forkState(options: options), forkActions(log))
      defer { screen.close() }
      #expect(log.calls == ["selection a up"])
      #expect(try screen.shows("Choose a working directory."))
      let menu = try screen.openMenu(try #require(screen.pickers.first))
      #expect(menu.item(named: "Down box (unavailable)")?.isEnabled == false)
    }

    @Test("A host list that arrives after opening starts on the first host")
    func lateHosts() async throws {
      let log = SheetLog()
      var state = forkState()
      state.options = ForkOptions()
      state.isLoadingCatalog = true
      let actions = forkActions(log)
      let screen = forkSheet(state, actions)
      defer { screen.close() }
      let sheet = try #require(screen.window.attachedSheet?.contentView)
      #expect(log.calls.isEmpty)
      state.isLoadingCatalog = false
      state.options = ForkOptions(hosts: [ForkHostOption(id: "h", name: "Box")])
      let content = try #require(
        screen.allViews.first { $0.accessibilityIdentifier() == "fork-sheet" })
      ForkSheet(state: state, actions: actions).update(content, in: NativeViewContext(view: sheet))
      await screen.settleTasks()
      #expect(log.calls.last == "selection a h")
    }

    @Test("An error shows; while forking the buttons are off and a spinner shows")
    func errorAndForking() throws {
      let failed = forkSheet(forkState(error: "It broke"), forkActions(SheetLog()))
      defer { failed.close() }
      #expect(try failed.shows("It broke"))
      let log = SheetLog()
      let busy = forkSheet(forkState(isForking: true), forkActions(log))
      defer { busy.close() }
      #expect(try busy.shows("Clone & start"))
      // Only Cancel still takes a click.
      try busy.clickElement("fork-cancel")
      #expect(log.choices == nil)
      #expect(log.calls.last == "cancel")
      #expect(
        busy.allViews.contains { String(describing: Swift.type(of: $0)).contains("Progress") })
    }

  }

  extension InspectorForkSheetTests {
    @Test("A rejected source directory opens Advanced and can be checked again")
    func retryDirectory() async throws {
      var state = forkState(error: "The host did not answer.")
      state.rejectedDirectory = state.directory
      let log = SheetLog()
      let screen = forkSheet(state, forkActions(log))
      defer { screen.close() }
      await screen.settleTasks()
      #expect(try screen.shows("The host did not answer."))
      #expect(try screen.shows("Name (optional)"))
      try screen.clickElement("fork-clone")
      #expect(log.choices?.directory == "/repo")
    }

    @Test("A recent directory fills the field")
    func recentDirectory() async throws {
      let log = SheetLog()
      let screen = forkSheet(forkState(recent: ["/one", "/two"]), forkActions(log))
      defer { screen.close() }
      try screen.clickElement("fork-advanced")
      await screen.settleTasks()
      try screen.pick("/two", in: screen.tabButton("fork-recent-directories"))
      try screen.clickBar()
      #expect(log.choices?.directory == "/two")
    }

    @Test("A typed directory is what forks")
    func typedDirectory() async throws {
      let log = SheetLog()
      let screen = forkSheet(forkState(), forkActions(log))
      defer { screen.close() }
      try screen.clickElement("fork-advanced")
      await screen.settleTasks()
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "/repo" })
      try screen.click(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      try screen.type("/x")
      try screen.clickBar()
      #expect(log.choices?.directory == "/x/repo")
    }

    private func browsing(_ log: SheetLog) -> ForkActions {
      var withBrowse = forkActions(log)
      withBrowse.browse = { host, path in
        log.calls.append("browse \(host ?? "-") \(path ?? "-")")
        return .success(
          FolderListing(path: path, parent: "/", folders: [.init(path: "/repo/sub", name: "sub")]))
      }
      return withBrowse
    }

    /// The form as a window's root, so the browser it opens is the window's first sheet.
    private func rootForm(_ state: ForkViewState, _ actions: ForkActions) -> OffscreenWindow<NSView>
    {
      OffscreenWindow(
        ForkSheet(state: state, actions: actions).makeView(in: .init()), width: 700, height: 800)
    }

    @Test("Browse opens the folder browser at the directory, and Choose fills the field")
    func browse() async throws {
      let log = SheetLog()
      let screen = rootForm(forkState(), browsing(log))
      defer { screen.close() }
      try screen.clickElement("fork-advanced")
      await screen.settleTasks()
      try screen.clickElement("fork-browse-folders")
      #expect(screen.window.attachedSheet != nil)
      try await Task.sleep(for: .milliseconds(30))
      screen.settle(0.05)
      #expect(log.calls.contains("browse h /repo"))
      #expect(try screen.shows("Choose a Folder"))
      #expect(try screen.shows("sub"))
      let list = try #require(screen.list)
      let row = try (0..<list.numberOfRows).first { row in
        guard let view = list.rowView(atRow: row, makeIfNecessary: false) else { return false }
        return try screen.shownText(under: view).contains("sub")
      }
      let frame = list.convert(
        list.rect(ofRow: try #require(row)), to: screen.activeWindow.contentView)
      try screen.click(CGPoint(x: frame.minX + 40, y: frame.midY))
      await screen.settleTasks()
      try screen.clickControl(at: screen.controlFrames.count - 1)
      await screen.settleTasks()
      #expect(screen.window.attachedSheet == nil)
      let directory = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }
          .first { $0.accessibilityIdentifier() == "fork-directory" })
      #expect(directory.stringValue == "/repo/sub")
    }

    @Test("Cancelling the browser leaves the directory alone")
    func browseCancel() async throws {
      let log = SheetLog()
      let screen = rootForm(forkState(), browsing(log))
      defer { screen.close() }
      try screen.clickElement("fork-advanced")
      await screen.settleTasks()
      try screen.clickElement("fork-browse-folders")
      try await Task.sleep(for: .milliseconds(30))
      screen.settle(0.05)
      // Cancel, then Choose.
      try screen.clickControl(at: screen.controlFrames.count - 2)
      #expect(screen.window.attachedSheet == nil)
    }

    @Test("With no directory set the browser starts at the host's default")
    func browseFromNothing() async throws {
      let log = SheetLog()
      var empty = forkState()
      empty.directory = ""
      let screen = rootForm(empty, browsing(log))
      defer { screen.close() }
      try screen.clickElement("fork-browse-folders")
      try await Task.sleep(for: .milliseconds(30))
      screen.settle(0.05)
      #expect(log.calls.contains("browse h -"))
    }

    @Test("The sheet's identity follows the fork in progress, and clearing it clears the fork")
    func sheetID() {
      var fork: ForkViewState? = forkState()
      let binding = ForkSheetID.binding(
        NativeValue(get: { fork }, set: { fork = $0 }))
      #expect(binding.wrappedValue?.id == "f")
      binding.wrappedValue = ForkSheetID(id: "other")
      #expect(fork != nil)
      binding.wrappedValue = nil
      #expect(fork == nil)
    }
  }

  extension OffscreenWindow {
    /// Clicks a button in the sheet's bar, counted from the last.
    func clickBar(fromLast offset: Int = 0) throws {
      try clickControl(at: controlFrames.count - 1 - offset)
    }
  }
#endif
