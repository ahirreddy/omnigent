#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import QuartzCore
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private struct PresentationHarness {
    let host: WorkspaceHost
    var isActivePane = true
    var slots = WorkspaceSlots.filled
    var sessionID = "s"
    var width = NativeValue<CGFloat?>.local(nil)

    var presentation: WorkspaceInspectorPresentation {
      WorkspaceInspectorPresentation(
        state: ConversationViewState(header: .init(id: sessionID, title: "Session")),
        actions: ConversationActions(), slots: slots, isPresented: host.presentedBinding,
        tab: host.tabBinding, preferredWidth: width)
    }

    func makeView() -> NSView {
      var context = NativeViewContext()
      context.isActiveTabPane = isActivePane
      return presentation.makeView(
        content: NSTextField(labelWithString: "conversation"), in: context)
    }
  }

  @Suite("Inspector: presenting the right panel", .serialized)
  @MainActor
  struct InspectorPresentationTests {
    private func screen(_ harness: PresentationHarness) -> OffscreenWindow<NSView> {
      OffscreenWindow(harness.makeView(), width: 1_000, height: 600)
    }

    @Test("The panel shows beside the conversation only while it's presented")
    func presented() async throws {
      let host = WorkspaceHost()
      let screen = screen(PresentationHarness(host: host))
      defer { screen.close() }
      #expect(try screen.shows("conversation"))
      #expect(try screen.shows("files slot"))
      #expect(!screen.sideColumnCollapsed)
      host.isPresented = false
      await screen.settleTasks()
      #expect(screen.sideColumnCollapsed)
    }

    @Test("A retained column follows the focused pane when the presentation binding changes")
    func switchingPresentedPane() async {
      let first = WorkspaceHost()
      let second = WorkspaceHost()
      second.isPresented = false
      let root = PresentationHarness(host: first).makeView()
      let screen = OffscreenWindow(root, width: 1_000, height: 600)
      defer { screen.close() }
      #expect(!screen.sideColumnCollapsed)

      PresentationHarness(host: second).presentation.update(root, in: .init())
      await screen.settleTasks()
      #expect(screen.sideColumnCollapsed)
      #expect(first.isPresented)
      second.isPresented = true
      await screen.settleTasks()
      #expect(!screen.sideColumnCollapsed)
      second.isPresented = false
      await screen.settleTasks()
      #expect(screen.sideColumnCollapsed)
      #expect(first.isPresented)
    }

    @Test("Reopening and switching sessions at the same width fills the existing column")
    func remountPanel() async throws {
      let first = PresentationHarness(host: WorkspaceHost())
      let second = PresentationHarness(host: WorkspaceHost(), sessionID: "other")
      let root = try #require(first.makeView() as? InspectorChrome)
      let screen = OffscreenWindow(root, width: 1_000, height: 600)
      defer { screen.close() }
      let column = root.split.control.inspector
      first.host.isPresented = false
      await screen.settleTasks()
      first.host.isPresented = true
      await screen.settleTasks()
      #expect(try #require(first.slots.files).frame.width == column.bounds.width)
      second.presentation.update(root, in: .init())
      await screen.settleTasks()
      let files = try #require(second.slots.files)
      #expect(files.frame.width == column.bounds.width)
      #expect(files.frame.height > 0)
      #expect(unsafe files.window === screen.window)
    }

    @Test("A divider drag sets the session width, layout and window changes do not")
    func resizePanel() async throws {
      let first = PresentationHarness(host: WorkspaceHost())
      let second = PresentationHarness(host: WorkspaceHost(), sessionID: "other")
      let root = try #require(first.makeView() as? InspectorChrome)
      let screen = OffscreenWindow(root, width: 1_000, height: 600)
      defer { screen.close() }
      let column = root.split.control.inspector
      #expect(column.frame.width == 360)
      try screen.dragPanel(column, by: -320)
      let wide = try #require(first.width.value)
      #expect(abs(wide - 680) < 6)
      #expect(column.frame.width == wide)
      screen.window.setContentSize(NSSize(width: 650, height: 600))
      screen.settle()
      #expect(column.frame.width < wide)
      #expect(first.width.value == wide)
      second.presentation.update(root, in: .init())
      screen.settle()
      #expect(column.frame.width == 360)
      try screen.dragPanel(column, by: 145)
      let narrow = try #require(second.width.value)
      #expect(abs(narrow - 215) < 6)
      first.presentation.update(root, in: .init())
      screen.settle()
      screen.window.setContentSize(NSSize(width: 1_000, height: 600))
      screen.settle()
      #expect(column.frame.width == wide)
      #expect(second.width.value == narrow)
      first.host.isPresented = false
      await screen.settleTasks()
      #expect(screen.sideColumnCollapsed)
      first.host.isPresented = true
      await screen.settleTasks()
      #expect(column.frame.width == wide)
    }

    @Test(
      "A toggle slides the inspector from the trailing edge without resizing the chat per frame")
    func slideInspector() async throws {
      guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        SidebarSlideMode.launchValue != .instant
      else { return }
      let host = WorkspaceHost()
      host.isPresented = false
      let root = try #require(PresentationHarness(host: host).makeView() as? InspectorChrome)
      let screen = OffscreenWindow(root, width: 1_000, height: 600)
      defer { screen.close() }
      let controller = root.split.control
      host.isPresented = true
      await screen.settleTasks()
      let move = try #require(
        controller.inspector.layer?.animation(forKey: SidebarSlide.animationKey)
          as? CABasicAnimation)
      #expect(SidebarSlide.collapsesAtOnce(controller.splitViewItems[1]))
      #expect(controller.splitView.layer?.animation(forKey: kCATransition) == nil)
      let travel = try #require(move.fromValue as? CGFloat)
      #expect(abs(travel - controller.inspector.frame.width) < 1)
      let width = controller.main.frame.width
      let finished = await MainLoop.waitUntil(timeout: .seconds(1), windows: [screen.window]) {
        controller.inspector.layer?.animation(forKey: SidebarSlide.animationKey) == nil
      }
      #expect(finished)
      #expect(controller.main.frame.width == width)
      host.isPresented = false
      await screen.settleTasks()
      let chat = try #require(
        controller.main.layer?.animation(forKey: SidebarSlide.animationKey) as? CABasicAnimation)
      let shift = try #require(chat.fromValue as? CGFloat)
      let margin = (root.bounds.width - Theme.transcriptWidth) / 2 - Theme.Spacing.gutter
      #expect(shift == -margin)
      #expect(controller.main.frame.width == root.bounds.width)
      let exiting = try #require(controller.outgoingPanel)
      #expect(unsafe exiting.window === screen.window)
      let exit = try #require(
        exiting.layer?.animation(forKey: SidebarSlide.animationKey) as? CABasicAnimation)
      #expect(exit.fromValue as? CGFloat == 0)
      #expect(exit.toValue as? CGFloat == travel)
      #expect(exit.duration == move.duration)
      #expect(controller.splitView.layer?.animation(forKey: kCATransition) == nil)
      let closed = await MainLoop.waitUntil(timeout: .seconds(1), windows: [screen.window]) {
        controller.outgoingPanel == nil
      }
      #expect(closed)
      #expect(unsafe exiting.superview == nil)

      host.tab = .changes
      host.isPresented = true
      await screen.settleTasks()
      #expect(exiting.isDescendant(of: controller.inspector))
      #expect(try screen.shows("changes slot"))
    }

    @Test("Reversing a slide reuses the live panel and switching sessions cancels its exit")
    func interruptSlide() async throws {
      guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        SidebarSlideMode.launchValue != .instant
      else { return }
      let first = PresentationHarness(host: WorkspaceHost())
      let root = try #require(first.makeView() as? InspectorChrome)
      let screen = OffscreenWindow(root, width: 1_000, height: 600)
      defer { screen.close() }
      let controller = root.split.control
      var context = NativeViewContext()
      context.transcriptAppearance = .init(contentWidth: .edgeToEdge)
      first.presentation.update(root, in: context)
      first.host.isPresented = false
      await screen.settleTasks()
      let panel = try #require(controller.outgoingPanel)
      #expect(controller.main.layer?.animation(forKey: SidebarSlide.animationKey) == nil)
      first.host.isPresented = true
      await screen.settleTasks()
      #expect(controller.outgoingPanel == nil)
      #expect(panel.isDescendant(of: controller.inspector))
      let opened = await MainLoop.waitUntil(timeout: .seconds(1), windows: [screen.window]) {
        controller.inspector.layer?.animation(forKey: SidebarSlide.animationKey) == nil
      }
      #expect(opened)
      #expect(unsafe panel.window === screen.window)

      first.host.isPresented = false
      await screen.settleTasks()
      #expect(controller.outgoingPanel === panel)
      let second = PresentationHarness(host: WorkspaceHost(), sessionID: "other")
      second.presentation.update(root, in: .init())
      await screen.settleTasks()
      #expect(controller.outgoingPanel == nil)
      #expect(unsafe panel.superview == nil)
      #expect(controller.main.layer?.animation(forKey: SidebarSlide.animationKey) == nil)
      #expect(try #require(second.slots.files).isDescendant(of: controller.inspector))
    }

    @Test("Full screen swaps the side column for a cover, and hiding the panel leaves full screen")
    func maximized() async throws {
      let host = WorkspaceHost()
      let screen = screen(PresentationHarness(host: host))
      defer { screen.close() }
      try screen.clickFullScreen()
      // The cover's own Files tab is at the window's left, over the conversation.
      #expect(screen.inspectorControlFrames.first?.minX == Theme.Spacing.small)
      #expect(screen.sideColumnCollapsed)
      screen.settle(0.3)
      #expect(screen.inspectorFullScreen?.accessibilityLabel() == "Exit full screen")

      host.isPresented = false
      await screen.settleTasks()
      host.isPresented = true
      await screen.settleTasks()
      #expect(screen.inspectorFullScreen?.accessibilityLabel() == "Full screen")
    }

    @Test("Shift-Command-F opens the panel on Search from wherever it was")
    func searchShortcut() throws {
      let host = WorkspaceHost()
      host.isPresented = false
      host.selectedDocument = "one"
      var slots = WorkspaceSlots.filled
      slots.documents = host.documents
      let screen = screen(PresentationHarness(host: host, slots: slots))
      defer { screen.close() }
      try screen.press(keyCode: 3, characters: "f", modifiers: [.command, .shift])
      #expect(host.tab == .search)
      #expect(host.isPresented)
      #expect(host.calls == ["show panel"])
    }

    @Test("Option-Command-2 opens the panel's second tab")
    func tabShortcut() throws {
      let host = WorkspaceHost()
      host.isPresented = false
      let screen = screen(PresentationHarness(host: host))
      defer { screen.close() }
      try screen.press(keyCode: 19, characters: "2", modifiers: [.command, .option])
      #expect(host.tab == .changes)
      #expect(host.isPresented)
    }

    @Test("A pane that isn't focused leaves those shortcuts to the focused one")
    func inactivePane() throws {
      let host = WorkspaceHost()
      host.isPresented = false
      let screen = screen(PresentationHarness(host: host, isActivePane: false))
      defer { screen.close() }
      try screen.press(keyCode: 3, characters: "f", modifiers: [.command, .shift])
      try screen.press(keyCode: 19, characters: "2", modifiers: [.command, .option])
      #expect(host.tab == .files)
      #expect(!host.isPresented)
    }

    @Test("Shift-Command-F does nothing on a server without search")
    func noSearchShortcut() throws {
      let host = WorkspaceHost()
      host.isPresented = false
      let screen = screen(PresentationHarness(host: host, slots: WorkspaceSlots()))
      defer { screen.close() }
      try screen.press(keyCode: 3, characters: "f", modifiers: [.command, .shift])
      #expect(host.tab == .files)
      #expect(!host.isPresented)
    }
  }

  extension OffscreenWindow {
    /// The split view tracks the drag and release inside mouseDown.
    fileprivate func dragPanel(_ panel: NSView, by distance: CGFloat) throws {
      let start = panel.convert(CGPoint(x: 0, y: 150), to: host)
      for kind in [NSEvent.EventType.leftMouseUp, .leftMouseDragged] {
        let event = try #require(
          NSEvent.mouseEvent(
            with: kind, location: host.convert(CGPoint(x: start.x + distance, y: start.y), to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: 1))
        NSApp.postEvent(event, atStart: true)
      }
      try sendMouse(.leftMouseDown, start)
    }

    /// Whether the panel's column is folded away.
    fileprivate var sideColumnCollapsed: Bool {
      let splitView = allViews.lazy.compactMap { $0 as? NSSplitView }.first
      let controller = splitView?.delegate as? NSSplitViewController
      return controller?.splitViewItems.last?.isCollapsed ?? false
    }

    /// Clicks the panel's full screen button: the last control of its tab row.
    fileprivate func clickFullScreen() throws {
      let lastInRow = inspectorControlFrames.lastIndex { $0.minY < 40 }
      try clickInspectorControl(at: #require(lastInRow))
    }
  }
#endif
