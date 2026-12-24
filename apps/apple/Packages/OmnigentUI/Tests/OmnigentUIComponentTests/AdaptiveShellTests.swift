import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

@Suite("Short windows stay compact")
struct ShortWindowLayoutTests {
  private func layout(
    _ horizontal: WindowSizeClass?, _ vertical: WindowSizeClass?
  ) -> WindowSizeClass? {
    ShortWindowLayout.horizontalClass(horizontal: horizontal, vertical: vertical)
  }

  @Test("a phone in landscape lays out compact; tall windows keep their class")
  func horizontalClass() {
    #expect(layout(.regular, .compact) == .compact)
    #expect(layout(.compact, .compact) == .compact)
    #expect(layout(.regular, .regular) == .regular)
    #expect(layout(.compact, .regular) == .compact)
    #expect(layout(.regular, nil) == .regular)
  }
}

#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import QuartzCore

  @testable import OmnigentUITestSupport

  @Suite("Adaptive: layout helpers", .serialized)
  @MainActor
  struct AdaptiveLayoutTests {
    private func width(at width: CGFloat, forceCompact: Bool = false) -> LayoutWidth {
      let columns = WorkspaceColumns(columns: ShellColumns(.detailOnly))
      var context = NativeViewContext()
      context.layoutWidth = forceCompact ? .compact : .regular
      columns.prepare(in: context)
      let screen = OffscreenWindow(columns, width: width, height: 300)
      defer { screen.close() }
      return columns.detailContext(context).layoutWidth
    }

    @Test("A wide window is regular and a narrow one compact")
    func measuredWidth() {
      #expect(width(at: 800) == .regular)
      #expect(width(at: 400) == .compact)
    }

    @Test("A host can force the width class")
    func forcedWidth() {
      #expect(width(at: 800, forceCompact: true) == .compact)
    }

    @Test("Compact must grow past the threshold to become regular, so it can't flip on each pass")
    func hysteresis() {
      #expect(LayoutWidth.measuring(559, compactBelow: 560, previous: .regular) == .compact)
      #expect(LayoutWidth.measuring(560, compactBelow: 560, previous: .regular) == .regular)
      #expect(LayoutWidth.measuring(570, compactBelow: 560, previous: .compact) == .compact)
      #expect(
        LayoutWidth.measuring(
          560 + LayoutWidth.regularSlack, compactBelow: 560, previous: .compact) == .regular)
    }
  }

  @MainActor
  private final class Host {
    let columns = ShellColumns(.detailOnly)

    var isCollapsed: Bool {
      get { columns.sidebar?.isCollapsed == true }
      set { columns.sidebar?.isCollapsed = newValue }
    }
  }

  @Suite("Adaptive: the sidebar peek", .serialized)
  @MainActor
  struct AdaptivePeekTests {
    private func tracker(_ screen: OffscreenWindow<NSView>) -> NSView? {
      screen.allViews.first { $0 is LeadingEdgePointerTracker && !$0.isHidden }
    }

    private func peeking(_ screen: OffscreenWindow<NSView>) -> Bool {
      screen.drawnViews.contains { $0.accessibilityIdentifier() == "sidebar-peek" }
    }

    private func moved(_ screen: OffscreenWindow<NSView>, toX pointX: CGFloat) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: .mouseMoved, location: CGPoint(x: pointX, y: 100), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
    }

    private func screen(_ host: Host) -> OffscreenWindow<NSView> {
      let surface = WorkspaceColumns(columns: host.columns)
      let context = NativeViewContext()
      surface.prepare(in: context)
      let sidebar = SidebarView(
        state: SidebarFixture.state, selection: .constant(nil), searchText: .constant(""),
        actions: SidebarActions(sessions: SessionListActions()))
      surface.onPeekChange = { [weak surface] in surface?.showSidebar(sidebar, in: context) }
      surface.showSidebar(sidebar, in: context)
      return OffscreenWindow(surface, width: 800, height: 500)
    }

    private func revealed(_ host: Host) async throws -> OffscreenWindow<NSView> {
      let screen = screen(host)
      let view = try #require(tracker(screen))
      try view.mouseEntered(with: moved(screen, toX: 2))
      #expect(await screen.waitUntil { peeking(screen) })
      return screen
    }

    private func wait(_ duration: Duration, _ screen: OffscreenWindow<NSView>) async throws {
      try await Task.sleep(for: duration + .milliseconds(30))
      screen.settle(0.05)
    }

    @Test("Resting on the leading edge reveals the panel, after a moment")
    func reveals() async throws {
      let host = Host()
      let screen = screen(host)
      defer { screen.close() }
      let view = try #require(tracker(screen))
      #expect(!peeking(screen))
      try view.mouseEntered(with: moved(screen, toX: 2))
      screen.settle(0.02)
      #expect(!peeking(screen))
      #expect(await screen.waitUntil { peeking(screen) })
      #expect(try screen.shows("Beta"))
    }

    @Test("Passing over the edge doesn't flash the panel")
    func passingOver() async throws {
      let host = Host()
      let screen = screen(host)
      defer { screen.close() }
      let view = try #require(tracker(screen))
      try view.mouseMoved(with: moved(screen, toX: 2))
      screen.settle(0.005)
      for _ in 0..<3 { await Task.yield() }
      try view.mouseMoved(with: moved(screen, toX: 300))
      try await wait(SidebarPeek.revealDelay, screen)
      #expect(!peeking(screen))
    }

    @Test("Moving off the panel hides it after a moment, and leaving the window does too")
    func hides() async throws {
      let host = Host()
      let screen = try await revealed(host)
      defer { screen.close() }
      let view = try #require(tracker(screen))
      #expect(peeking(screen))
      try view.mouseMoved(with: moved(screen, toX: 100))
      try await wait(SidebarPeek.hideDelay, screen)
      #expect(peeking(screen))

      try view.mouseExited(with: moved(screen, toX: 0))
      #expect(await screen.waitUntil { !peeking(screen) })
    }

    @Test("Coming back onto the panel while it waits to hide keeps it")
    func returnsBeforeHiding() async throws {
      let host = Host()
      let screen = try await revealed(host)
      defer { screen.close() }
      let view = try #require(tracker(screen))
      try view.mouseExited(with: moved(screen, toX: 0))
      screen.settle(0.005)
      for _ in 0..<3 { await Task.yield() }
      try view.mouseMoved(with: moved(screen, toX: 100))
      screen.settle(0.005)
      try await wait(SidebarPeek.hideDelay, screen)
      #expect(peeking(screen))
    }

    @Test("A sheet over the window stops the edge from revealing the panel")
    func blockedBySheet() async throws {
      let host = Host()
      let screen = screen(host)
      defer { screen.close() }
      let view = try #require(tracker(screen))
      let sheet = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
      try view.mouseMoved(with: moved(screen, toX: 2))
      screen.window.beginSheet(sheet, completionHandler: nil)
      defer { screen.window.endSheet(sheet) }
      try await wait(SidebarPeek.revealDelay, screen)
      #expect(!peeking(screen))
      try view.mouseMoved(with: moved(screen, toX: 2))
      try await wait(SidebarPeek.revealDelay, screen)
      #expect(!peeking(screen))
    }

    @Test("A pinned sidebar has no peek or tracker, and pinning ends a peek")
    func pinning() async throws {
      let host = Host()
      let screen = try await revealed(host)
      defer { screen.close() }
      #expect(peeking(screen))
      host.isCollapsed = false
      screen.settle(0.4)
      #expect(!peeking(screen))
      #expect(tracker(screen) == nil)
      host.isCollapsed = true
      screen.settle(0.4)
      #expect(!peeking(screen))
    }
  }

  @MainActor
  private func titledShell(_ view: NSView, width: CGFloat, height: CGFloat = 700)
    -> OffscreenWindow<NSView>
  {
    let screen = OffscreenWindow(view, width: width, height: height)
    let frame = screen.window.frame
    screen.window.contentView = nil
    screen.window.styleMask = [.titled, .resizable, .fullSizeContentView]
    screen.window.setFrame(frame, display: false)
    screen.window.contentView = screen.host
    screen.settle(0.5)
    return screen
  }

  @MainActor
  private struct ShellHarness {
    let spy: SidebarSpy
    var tabs: (state: TabsState, actions: TabActions)?
    var toggle: SidebarToggle?
    var width: LayoutWidth = .regular
    var trailingItems: Int?

    func makeView() -> NSView {
      var context = NativeViewContext()
      context.sidebarToggle = toggle
      context.layoutWidth = width
      let shell = AppShell(
        sidebar: spy.state,
        selection: NativeValue(get: { spy.selection }, set: { spy.selection = $0 }),
        searchText: NativeValue(get: { spy.search }, set: { spy.search = $0 }),
        actions: spy.actions,
        tabs: tabs, detail: detail)
      return shell.makeView(in: context)
    }

    private func detail(_ destination: SidebarDestination?, _ context: NativeViewContext) -> NSView
    {
      context.titlebarTrailingItems?(trailingItems)
      return NSTextField(labelWithString: "detail of \(destination.map { "\($0)" } ?? "nothing")")
    }
  }

  @Suite("Adaptive: the window's shell", .serialized)
  @MainActor
  struct AdaptiveShellTests {
    private func shell(_ harness: ShellHarness, width: CGFloat = 1_100) -> OffscreenWindow<NSView> {
      OffscreenWindow(harness.makeView(), width: width, height: 700)
    }

    private func item(_ screen: OffscreenWindow<NSView>) -> [NSSplitViewItem] {
      let split = screen.allViews.lazy.compactMap { $0 as? NSSplitView }.first
      return (split?.delegate as? NSSplitViewController)?.splitViewItems ?? []
    }

    private func titled(_ harness: ShellHarness, width: CGFloat = 1_100) -> OffscreenWindow<NSView>
    {
      titledShell(harness.makeView(), width: width)
    }

    private func tabs() -> (state: TabsState, actions: TabActions) {
      (TabsState(tabs: [TabFixture.tab("a")], selectedID: "a"), TabSpy().actions)
    }

    private func toolbarItems(_ screen: OffscreenWindow<NSView>) -> [NSToolbarItem] {
      screen.window.toolbar?.items ?? []
    }

    @Test("The sidebar and the selected destination's detail show side by side")
    func twoColumns() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      spy.selection = .session("beta")
      let screen = shell(ShellHarness(spy: spy))
      defer { screen.close() }
      #expect(try screen.shows("Beta"))
      #expect(try screen.shows("detail of session(\"beta\")"))
      #expect(item(screen).first?.isCollapsed == false)
    }

    @Test("The window's toggle hides the sidebar, and shows it again")
    func toggleHidesSidebar() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let toggle = SidebarToggle()
      let screen = shell(ShellHarness(spy: spy, toggle: toggle))
      defer { screen.close() }
      toggle()
      #expect(MainLoop.settle(until: { item(screen).first?.isCollapsed == true }))
      toggle()
      #expect(MainLoop.settle(until: { item(screen).first?.isCollapsed == false }))
    }

    @Test("The toolbar's sidebar button hides the sidebar, and shows it again")
    func toolbarButtonHidesSidebar() async throws {
      let screen = OffscreenWindow(
        ShellHarness(spy: SidebarSpy(SidebarFixture.state)).makeView(), width: 1_100, height: 700,
        styleMask: [.titled, .resizable, .fullSizeContentView])
      defer { screen.close() }
      let sidebar = try #require(item(screen).first)
      let button = {
        toolbarItems(screen).first { $0.itemIdentifier.rawValue == "workspace.sidebar" }
      }
      screen.window.setContentSize(CGSize(width: 1_100, height: 701))
      let isPlaced = await screen.waitUntil { button()?.isVisible == true }
      let view = try #require(
        isPlaced ? button()?.view : nil, "\(toolbarItems(screen).map(\.itemIdentifier.rawValue))")
      for isHidden in [true, false] {
        try screen.click(view)
        #expect(MainLoop.settle(until: { sidebar.isCollapsed == isHidden }, timeout: 1))
      }
    }

    @Test("A toggle with no shell does nothing, and toggling flips between shown and hidden")
    func toggleAlone() {
      SidebarToggle()()
      #expect(SidebarToggle.toggled(.detailOnly) == .all)
      #expect(SidebarToggle.toggled(.all) == .detailOnly)
      #expect(SidebarToggle.toggled(.doubleColumn) == .detailOnly)
    }

    @Test("With tabs, the strip and its New Tab controls sit in the titlebar")
    func tabsInTitlebar() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = titled(ShellHarness(spy: spy, tabs: tabs(), trailingItems: 2))
      defer { screen.close() }
      let items = toolbarItems(screen)
      #expect(
        items.map(\.itemIdentifier.rawValue).filter { $0.hasPrefix("workspace.") }
          == ["workspace.sidebar", "workspace.separator", "workspace.tabs", "workspace.controls"])
      #expect(items.first { $0.itemIdentifier.rawValue == "workspace.tabs" }?.view != nil)
      #expect(items.first { $0.itemIdentifier.rawValue == "workspace.controls" }?.view != nil)
      #expect(try screen.shows("detail of nothing"))
    }

    @Test("A compact window puts a Tabs button in the bar instead of the strip")
    func compactTabs() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = titled(ShellHarness(spy: spy, tabs: tabs(), width: .compact), width: 500)
      defer { screen.close() }
      let ids = toolbarItems(screen).map(\.itemIdentifier.rawValue)
      #expect(ids.contains("workspace.controls"))
      #expect(!ids.contains("workspace.tabs"))
      #expect(try screen.shows("detail of nothing"))
    }

    @Test("Without tabs the bar keeps its sidebar toggle and omits tab controls")
    func noTabs() {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = titled(ShellHarness(spy: spy))
      defer { screen.close() }
      let ids = toolbarItems(screen).map(\.itemIdentifier.rawValue)
      #expect(ids.contains("workspace.sidebar"))
      #expect(!ids.contains("workspace.tabs") && !ids.contains("workspace.controls"))
    }

    @Test("A collapsed sidebar peeks when the pointer rests on the window's edge")
    func peeksWhenCollapsed() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let toggle = SidebarToggle()
      let screen = shell(ShellHarness(spy: spy, toggle: toggle))
      defer { screen.close() }
      toggle()
      screen.settle(0.3)
      let tracker = try #require(
        screen.allViews.first { $0 is LeadingEdgePointerTracker })
      let edge = try #require(
        NSEvent.mouseEvent(
          with: .mouseMoved, location: CGPoint(x: 2, y: 100), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
      let sidebarRows = { try screen.shownText().filter { $0 == "Beta" }.count }
      let rowsBefore = try sidebarRows()
      tracker.mouseMoved(with: edge)
      #expect(try await screen.waitUntil { try sidebarRows() > rowsBefore })
      screen.settle(0.3)
      let peekMarker = screen.allViews.contains {
        $0.accessibilityIdentifier() == "sidebar-peek" && !$0.isHidden
          && $0.frame.width == AppShellMetrics.sidebarIdealWidth
      }
      #expect(peekMarker)
    }

    @Test("Launch arguments choose how the sidebar starts")
    func launchState() throws {
      let defaults = try #require(UserDefaults(suiteName: "adaptive-launch-state"))
      defer { defaults.removePersistentDomain(forName: "adaptive-launch-state") }
      #expect(SidebarLaunchState.read(defaults) == nil)
      defaults.set("peek", forKey: SidebarLaunchState.defaultsKey)
      #expect(SidebarLaunchState.read(defaults) == .peek)
      defaults.set("collapsed", forKey: SidebarLaunchState.defaultsKey)
      #expect(SidebarLaunchState.read(defaults) == .collapsed)
      defaults.set("other", forKey: SidebarLaunchState.defaultsKey)
      #expect(SidebarLaunchState.read(defaults) == nil)
    }
  }

  private final class WidthLog: NSView {
    var widths: [CGFloat] = []

    override func setFrameSize(_ newSize: NSSize) {
      if newSize.width != frame.width { widths.append(newSize.width) }
      super.setFrameSize(newSize)
    }
  }

  @Suite("Sidebar slide", .serialized)
  @MainActor
  struct SidebarSlideTests {
    private static let width: CGFloat = 1_000
    private static let sidebar: CGFloat = 248

    private final class Split {
      let window: NSWindow
      let controller = NSSplitViewController()
      let sidebarItem: NSSplitViewItem
      let column = WidthLog()
      let slide: SidebarSlide

      init(mode: SidebarSlideMode) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let sidebarController = NSViewController()
        sidebarController.view = NSView(
          frame: CGRect(x: 0, y: 0, width: SidebarSlideTests.sidebar, height: 600))
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
        let columnController = NSViewController()
        columnController.view = column
        let columnItem = NSSplitViewItem(viewController: columnController)
        columnItem.automaticallyAdjustsSafeAreaInsets = false
        controller.addSplitViewItem(sidebarItem)
        controller.addSplitViewItem(columnItem)
        let frame = CGRect(x: -20_000, y: -20_000, width: SidebarSlideTests.width, height: 600)
        window = NSWindow(
          contentRect: frame, styleMask: [.titled, .resizable, .fullSizeContentView],
          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setFrame(frame, display: false)
        window.orderFrontRegardless()
        slide = SidebarSlide(controller, mode: mode)
        MainLoop.run(for: 0.2)
      }

      func close() {
        slide.finish()
        window.orderOut(nil)
        window.contentViewController = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      }

      var columnFrame: NSRect { column.convert(column.bounds, to: nil) }

      func toggle() {
        controller.toggleSidebar(nil)
      }

      var columnMove: CABasicAnimation? {
        column.layer?.animation(forKey: SidebarSlide.animationKey) as? CABasicAnimation
      }

      var transition: CATransition? {
        controller.splitView.layer?.animation(forKey: kCATransition) as? CATransition
      }
    }

    @Test("The toolbar changes the attached sidebar once in its own window")
    func nativeToolbarRequest() {
      let split = Split(mode: .prerendered)
      defer { split.close() }
      let columns = ShellColumns(.all)
      columns.sidebar = split.sidebarItem
      #expect(!columns.applySidebarRequest(.automatic, in: split.window))
      #expect(!columns.applySidebarRequest(.detailOnly, in: nil))
      for visibility in [SidebarVisibility.detailOnly, .all] {
        #expect(columns.applySidebarRequest(visibility, in: split.window))
        #expect(split.sidebarItem.isCollapsed == (visibility == .detailOnly))
        #expect(!columns.applySidebarRequest(visibility, in: split.window))
        MainLoop.run(for: SidebarSlide.duration + 0.05)
      }
    }

    @Test("Hiding lays the column out once at its new width, and moves it there from its middle")
    func hideLaysOutOnce() throws {
      let split = Split(mode: .prerendered)
      defer { split.close() }
      let before = split.column.widths.count
      let start = split.columnFrame
      #expect(SidebarSlide.collapsesAtOnce(split.sidebarItem))

      split.toggle()
      MainLoop.run(for: 0.05)
      #expect(split.sidebarItem.isCollapsed)
      #expect(split.column.widths.count == before + 1)
      #expect(abs(split.column.frame.width - Self.width) < 1)
      #expect(split.slide.isSliding)
      let move = try #require(split.columnMove)
      let from = try #require(move.fromValue as? CGFloat)
      #expect(abs(from - (start.midX - split.columnFrame.midX)) < 1)
      #expect(from > 0)
      #expect(split.transition?.type == .fade)

      MainLoop.run(for: SidebarSlide.duration + 0.5)
      #expect(!split.slide.isSliding)
      #expect(split.columnMove == nil)
      #expect(split.transition == nil)
      #expect(split.column.widths.count == before + 1)
    }

    @Test("Showing lays the column out once, and slides the sidebar in from the window's edge")
    func showLaysOutOnce() throws {
      let split = Split(mode: .prerendered)
      defer { split.close() }
      split.toggle()
      MainLoop.run(for: SidebarSlide.duration + 0.5)
      let before = split.column.widths.count
      let start = split.columnFrame

      split.toggle()
      MainLoop.run(for: 0.05)
      #expect(!split.sidebarItem.isCollapsed)
      #expect(split.column.widths.count == before + 1)
      let move = try #require(split.columnMove)
      let from = try #require(move.fromValue as? CGFloat)
      #expect(abs(from - (start.midX - split.columnFrame.midX)) < 1)
      #expect(from < 0)
      let sidebar = split.sidebarItem.viewController.view
      let sidebarMove = try #require(
        sidebar.layer?.animation(forKey: SidebarSlide.animationKey) as? CABasicAnimation)
      let sidebarEnd = sidebar.convert(sidebar.bounds, to: nil).maxX
      #expect(abs(try #require(sidebarMove.fromValue as? CGFloat) + sidebarEnd) < 1)
      #expect(split.transition?.type == .fade)

      MainLoop.run(for: SidebarSlide.duration + 0.5)
      #expect(!split.slide.isSliding)
      #expect(split.transition == nil)
    }

    @Test("Without pictures the collapse still takes one layout, and nothing moves")
    func instantLaysOutOnce() {
      let split = Split(mode: .instant)
      defer { split.close() }
      let before = split.column.widths.count
      split.toggle()
      MainLoop.run(for: 0.05)
      #expect(split.sidebarItem.isCollapsed)
      #expect(split.column.widths.count == before + 1)
      #expect(!split.slide.isSliding)
      #expect(split.columnMove == nil)
    }

    @Test("The launch argument picks how the sidebar slides")
    func modeSetting() throws {
      let defaults = try #require(UserDefaults(suiteName: "SidebarSlideTests"))
      defer { defaults.removePersistentDomain(forName: "SidebarSlideTests") }
      #expect(SidebarSlideMode.read(defaults) == .prerendered)
      defaults.set("animated", forKey: "omnigent:sidebar-slide")
      #expect(SidebarSlideMode.read(defaults) == .animated)
      defaults.set("instant", forKey: "omnigent:sidebar-slide")
      #expect(SidebarSlideMode.read(defaults) == .instant)
    }
  }
#endif
