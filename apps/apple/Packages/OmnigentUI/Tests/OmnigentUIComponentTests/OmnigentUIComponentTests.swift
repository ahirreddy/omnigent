import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

private typealias SessionSummary = OmnigentUIComponents.SessionSummary
private typealias TPrefs = ThemePreferences
private typealias OTheme = OmnigentTheme
private typealias TPanes = TerminalSplitPanes
#if os(macOS)
  import AppKit
  import OmnigentViewTextReading
#elseif os(iOS)
  import UIKit
#endif
@Suite("Themes, adaptive layout & terminal split") @MainActor
struct ComponentCrossPlatformTests {
  @Test func themesStatusCustomAndTerminalSplit() throws {
    var env = ctx(\.omnigentTheme, .dracula).setting(\.colorScheme, .light)
    let light = ThemeColor.accent.resolve(in: env).components
    env.colorScheme = .dark
    let dark = ThemeColor.accent.resolve(in: env).components
    env.omnigentTheme = .omni
    let faded = ThemeColor.failure.opacity(0.5).opacity(0.5)
    var (translucent, unknownBase) = (CustomTheme.default, CustomTheme.default)
    (translucent.translucentSidebar, unknownBase.basePalette) = (true, "no-such-palette")
    let swapped = OTheme.omni.withSystemAccent()
    try withDefs("theme-persist") { store in
      let prefs = TPrefs(defaults: store)
      (prefs.mode, prefs.paletteID, prefs.terminal, prefs.custom.contrast) = (
        .dark, "dracula", .light, 80
      )
      let savedOK =
        store.string(forKey: TPrefs.modeKey) == "dark"
        && store.string(forKey: TPrefs.paletteKey) == "\"dracula\""
        && TPrefs(defaults: store).custom.contrast == 80
      for (key, badVal) in [
        (TPrefs.modeKey, "purple"), (TPrefs.customKey, "{"), (TPrefs.paletteKey, "not-json"),
      ] { store.set(badVal, forKey: key) }
      prefs.reload(from: store)
      let badCount = prefs.readErrors.count
      _ = (SettingsPortability.resetAppearance(store), prefs.reload(from: store))
      prefs.usesSystemAccent = true
      let accentSaved = TPrefs(defaults: store).usesSystemAccent
      store.set("yes", forKey: TPrefs.systemAccentKey)
      let badAccent = TPrefs(defaults: store)
      chk(
        light != dark, ThemeColor.accent.resolve(in: env).components != dark, faded.alpha == 0.25,
        OTheme.builtIn.map(\.id).contains("omni"), !OTheme.graphite.dark.canvasGlow,
        OTheme.named("missing") == .omni, AppearancePreference.dark.colorScheme == .dark,
        ThemeSettingsView.hex(OTheme.omni.light.accent) == "#df3c85",
        StatusPresentation.session(status: .idle, isReadOnly: false, failure: "x", pending: 1).label
          == "Needs you",
        StatusPresentation.session(status: .running, isReadOnly: false, failure: nil, pending: 0)
          .label == "Running",
        StatusPresentation.session(status: .idle, isReadOnly: true, failure: nil, pending: 0).label
          == "Read only", swapped.light.accent == OTheme.systemAccent,
        translucent.theme().light.sidebarTint == nil, unknownBase.theme().id == "custom", savedOK,
        badCount == 3, prefs.readErrors.isEmpty,
        try TPrefs.decodePalette(#""nord""#).get() == "nord",
        TPrefs.decodePalette("nord") == .failure(.malformed(key: TPrefs.paletteKey)), accentSaved,
        badAccent.readErrors == [.malformed(key: TPrefs.systemAccentKey)])
    }
    let right = try req(TerminalSplitState.splitting(nil, with: "zsh_1", axis: .columns))
    let down = try req(TerminalSplitState.splitting(right, with: "bash_2", axis: .rows))
    let closed = try req(down.removing(.shell("bash_2")))
    let geom = right.layout.geometry(in: box(0, 0, 400, 300))
    let store = try makeDefs("terminal-split")
    let panes = TPanes(sessionID: "conv_a", defaults: store)
    _ = (panes.split(with: "a", axis: .rows), panes.resize(at: [], to: 0.3))
    let persistOK = TPanes(sessionID: "conv_a", defaults: store).state == panes.state
    panes.remove(.shell("a"))
    let tracked = TPanes(sessionID: "conv_t", defaults: try makeDefs("ts-t"))
    for shell in ["a", "b"] { tracked.split(with: shell, axis: .columns) }
    tracked.follow(listedTerminalIDs: ["agent", "a"])
    let trackedOK = tracked.state?.layout.keys == [.agent, .shell("a")]
    tracked.prune(keeping: ["agent"])
    var (splits, closedPanes): ([(TerminalSplitAxis, String)], [TerminalPaneKey]) = ([], [])
    let controls = TerminalSplitControls(
      panes: tracked, shells: ["zsh"], isBusy: false, split: { splits.append(($0, $1)) },
      close: { closedPanes.append($0) })
    var (shown, split) = (SessionCommandActions(), SessionCommandActions())
    _ = (controls.addCommands(to: &shown, isShown: true), shown.splitTerminalDown?())
    tracked.split(with: "a", axis: .columns)
    controls.addCommands(to: &split, isShown: true)
    _ = (split.closeTerminalPane?(), split.nextTerminalPane?())
    chk(
      ShortWindowLayout.horizontalClass(horizontal: .regular, vertical: .compact) == .compact,
      ShortWindowLayout.horizontalClass(horizontal: .regular, vertical: .regular) == .regular,
      down.layout.keys == [.agent, .shell("zsh_1"), .shell("bash_2")],
      down.cycling(by: 1).focused == .agent, closed.removing(.shell("zsh_1")) == nil,
      TerminalSplitLayout.clamped(.nan) == 0.5, geom.panes.map(\.frame.width) == [200, 200],
      try req(geom.dividers.first).ratio(at: pos(300, 10)) == 0.75, persistOK,
      store.data(forKey: TPanes.keyPrefix + "conv_a") == nil, trackedOK, splits.map(\.0) == [.rows],
      closedPanes == [.shell("a")])
  }
}
#if os(macOS)
  @MainActor private func moveEvent(_ screen: Win, toX: CGFloat) throws -> NSEvent {
    try screen.mouseEvent(.mouseMoved, location: pos(toX, 100), count: 0, pressure: 0)
  }
  @Suite("Design system, theme settings & inner scroll views", .serialized) @MainActor
  struct DesignSystemAndScrollTests {
    private final class OuterScroller: NSView, RoutedScroller {
      var taken: [NSEvent.Phase] = []
      var isOutermost: Bool { true }
      func accepts(_ event: NSEvent) -> Bool { true }
      func scroll(for event: NSEvent) { taken.append(event.phase) }
      override func scrollWheel(with event: NSEvent) {
        ScrollGestureRouter.deliver(event, to: self)
      }
    }
    private final class RecordingInnerScrollView: InnerScrollView {
      var taken: [NSEvent.Phase] = []
      override func scroll(for event: NSEvent) {
        _ = (taken.append(event.phase), super.scroll(for: event))
      }
    }
    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
    private struct Nest {
      let window: NSWindow
      let outer = OuterScroller(frame: box(0, 0, 200, 300))
      let inner = RecordingInnerScrollView(frame: box(0, 100, 200, 100))
      init(content: CGSize) {
        (inner.hasVerticalScroller, inner.hasHorizontalScroller) = (
          content.height > 100, content.width > 200
        )
        inner.documentView = FlippedView(frame: CGRect(origin: .zero, size: content))
        outer.addSubview(inner)
        window = NSWindow(
          contentRect: box(-20_000, -20_000, 200, 300), styleMask: [.borderless],
          backing: .buffered, defer: true)
        (window.isReleasedWhenClosed, window.contentView) = (false, outer)
      }
      func close() { window.contentView = nil }
      func reset() { (outer.taken, inner.taken) = ([], []) }
      func send(_ steps: [(CGScrollPhase?, CGMomentumScrollPhase, Int32, Int32, Bool)]) throws {
        for (phase, mom, across, down, toOuter) in steps {
          let evt = try req(
            CGEvent(
              scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: down,
              wheel2: across, wheel3: 0))
          evt.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
          evt.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(mom.rawValue))
          let nsEvt = try req(NSEvent(cgEvent: evt))
          toOuter ? outer.scrollWheel(with: nsEvt) : inner.scrollWheel(with: nsEvt)
        }
      }
    }
    @Test func alertFocusBannersCopyThemeAndScroll() async throws {
      func copyHost(in env: Ctx) -> NSView {
        NativeStack(views: [
          ContentAction("Copy", in: env) {
            env.copyWithConfirmation("the text", confirmation: "Link copied")
          },
          contentMenu("More", iconOnly: false, in: env) {
            [
              ConfirmedCopyButton(
                title: "Copy path", systemImage: "doc", text: "/tmp/a", confirmation: "Path copied"
              ).entry(in: env)
            ]
          },
        ])
      }
      _ = (Side.reset(), Side.showAlertSheets())
      defer { Side.reset() }
      let (log, store) = (ActionLog(), try makeDefs("theme-settings"))
      let prefs = TPrefs(defaults: store)
      let withAction = Val<TransientBanner?>(.init(message: "Reply sent", actionTitle: "Open"))
      try await withSlot(width: 400, height: 300, resetSideEffects: false) { screen in
        let title = nval("Old title")
        let session = NativeValue<SessionSummary?>.local(.init(id: "chosen", title: title.value))
        try #require(Ctx(view: screen.host).sessionRenamePrompt(session, text: title, rename: nil))
        try await screen.drive(
          .evn {
            ($0.sheet?.firstResponder as? NSTextView).map {
              $0.string == "Old title" && $0.selectedRange() == rng(0, 9)
            } == true
          }, .type("New"), .exp(title.value == "New"), .endSht, .run { Side.reset() },
          .resz(400, 200),
          .show(
            NSView().transientBanner(withAction.binding, in: Ctx()) { log.add("run \($0.message)") }
          ), .has("Reply sent", "Open"), .ctl(0), log.got(["run Reply sent"]),
          .exp(withAction.value == nil), .show(Ctx().copyConfirmations(copyHost)), .ctl(0),
          .has("Link copied"), .exp(copiedText() == "the text"),
          .act {
            try $0.choose("Copy path", in: $0.openMenu(try req($0.controlFrames.last).center))
          }, .has("Path copied"), .exp(copiedText() == "/tmp/a"))
        for (height, want): (CGFloat, CGFloat) in [(30, 30), (500, 100)] {
          screen.show(
            NativeStack(views: [
              boundedScrollView(SizedContent(NSView(), height: height), maxHeight: 100)
            ]))
          let scroll = try screen.first(NSScrollView.self)
          chk(scroll.frame.height == want, height <= 100 || scroll is InnerScrollView)
        }
        let other = try req(OTheme.builtIn.last { $0.id != prefs.paletteID })
        screen.resize(800, 1_600)
        screen.show(
          settingsFormRoot(store: store, scheme: .dark, ThemeSettingsView(preferences: prefs)))
        let popUp = try screen.view(NSPopUpButton.self, id: "settings.theme")
        try await screen.drive(
          .seg(2), .pop(TerminalThemePreference.dark.title, TerminalThemePreference.auto.title),
          .act { try $0.choose(other.name, inPopUp: popUp) }, .wait, .has(other.blurb),
          .act { scr in
            let toggle = try scr.view(NSSwitch.self, id: "settings.translucent-sidebar")
            _ = (toggle.scrollToVisible(toggle.bounds), scr.settle(), try scr.click(toggle))
          },
          .exp(
            prefs.mode == AppearancePreference.allCases[2] && prefs.terminal == .dark
              && prefs.paletteID == "custom" && prefs.custom.translucentSidebar))
      }
      typealias Step = (CGScrollPhase?, CGMomentumScrollPhase, Int32, Int32, Bool)
      func step(
        _ phase: CGScrollPhase? = nil, _ mom: CGMomentumScrollPhase = .none, _ hor: Int32 = 0,
        _ ver: Int32 = 0, out: Bool = false
      ) -> Step { (phase, mom, hor, ver, out) }
      let (vertical, horiz) = (Nest(content: dim(200, 500)), Nest(content: dim(600, 100)))
      defer { _ = (vertical.close(), horiz.close()) }
      for (ver, outerCnt, innerCnt): (Int32, Int, Int) in [(20, 3, 0), (-20, 0, 3)] {
        _ = (
          vertical.reset(),
          try vertical.send([
            step(.began, .none, 0, ver), step(.changed, .none, 0, -ver), step(.ended),
          ])
        )
        chk(vertical.outer.taken.count == outerCnt, vertical.inner.taken.count == innerCnt)
      }
      for (steps, innerCnt, outerCnt): ([Step], Int, Int) in [
        ([step(.began, .none, -20), step(.changed, .none, -20, 30), step(.ended)], 3, 0),
        ([step(.began, .none, 0, 20), step(.changed, .none, -30), step(.ended)], 0, 3),
        ([step(.began, .none, 0, 20, out: true), step(.changed, .none, -30), step(.ended)], 0, 3),
      ] {
        _ = (horiz.reset(), try horiz.send(steps))
        chk(horiz.inner.taken.count == innerCnt, horiz.outer.taken.count == outerCnt)
      }
      let slot = LiveSlot(CGFloat(100)) { width, _ in
        NativeStack(views: [
          SidewaysScrollView(content: SizedContent(NSView(), width: width, height: 40))
        ])
      }
      try withWindow(slot, width: 300, height: 200) { screen in
        let initiallyNone = screen.views(NSScrollView.self).isEmpty
        slot.show(600, on: screen)
        chk(initiallyNone, try screen.first(InnerScrollView.self).documentView?.frame.width == 600)
      }
    }
  }
  @Suite("Adaptive shell, peek & sidebar slide", .serialized) @MainActor
  struct AdaptiveShellAndSlideTests {
    private struct ShellHarness {
      let spy = SidebarSpy(SidebarFixture.state)
      var tabs: (state: TabsState, actions: TabActions)?
      var toggle: SidebarToggle?
      var width: LayoutWidth = .regular
      var trailingItems: Int?
      func makeView() -> NSView {
        AppShell(
          sidebar: spy.state,
          selection: NativeValue(get: { spy.selection }, set: { spy.selection = $0 }),
          searchText: NativeValue(get: { spy.search }, set: { spy.search = $0 }),
          actions: spy.actions, tabs: tabs
        ) { dest, detailCtx in
          detailCtx.titlebarTrailingItems?(trailingItems)
          return lbl("detail of \(dest.map { "\($0)" } ?? "nothing")")
        }.makeView(in: ctx(\.sidebarToggle, toggle).setting(\.layoutWidth, width))
      }
    }
    private func splitItems(_ screen: Win) -> [NSSplitViewItem] {
      (screen.views(NSSplitView.self).first?.delegate as? NSSplitViewController)?.splitViewItems
        ?? []
    }
    @Test func shellPeekToggleToolbarsAndSlide() async throws {
      try withDefs("adaptive-launch") { defaults in
        chk(
          SidebarLaunchState.read(defaults) == nil,
          ([("peek", .peek), ("collapsed", .collapsed), ("other", nil)]
            as [(String, SidebarLaunchState?)]).allSatisfy {
              defaults.set($0.0, forKey: SidebarLaunchState.defaultsKey)
              return SidebarLaunchState.read(defaults) == $0.1
            },
          [("animated", SidebarSlideMode.animated), ("instant", .instant)].allSatisfy {
            defaults.set($0.0, forKey: "omnigent:sidebar-slide")
            return SidebarSlideMode.read(defaults) == $0.1
          })
      }
      let toggle = SidebarToggle()
      let mainHarness = ShellHarness(toggle: toggle)
      mainHarness.spy.selection = .session("beta")
      let titled: NSWindow.StyleMask = [.titled, .resizable, .fullSizeContentView]
      try await withSlot(width: 800, height: 300, styleMask: titled) { screen in
        for (size, want): (CGFloat, LayoutWidth) in [(800, .regular), (400, .compact)] {
          let columns = WorkspaceColumns(columns: ShellColumns(.detailOnly))
          _ = (columns.prepare(in: Ctx()), screen.resize(size, 300), screen.show(columns))
          chk(columns.detailContext(Ctx()).layoutWidth == want)
        }
        _ = (screen.resize(1_100, 700), screen.show(mainHarness.makeView()))
        try screen.expectShows("Beta", "detail of session(\"beta\")")
        for hidden in [true, false, true] {
          _ = (toggle(), chk(settled { splitItems(screen).first?.isCollapsed == hidden }))
        }
        let tracker = try req(screen.allViews.first { $0 is LeadingEdgePointerTracker })
        tracker.mouseEntered(with: try moveEvent(screen, toX: 2))
        let revealed = await screen.waitUntil {
          screen.drawnViews.contains { $0.axID == "sidebar-peek" }
        }
        tracker.mouseExited(with: try moveEvent(screen, toX: 0))
        let hiddenPeek = await screen.waitUntil {
          !screen.drawnViews.contains { $0.axID == "sidebar-peek" }
        }
        let sheet = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        screen.window.beginSheet(sheet, completionHandler: nil)
        defer { screen.window.endSheet(sheet) }
        try tracker.mouseMoved(with: moveEvent(screen, toX: 2))
        try await Task.sleep(for: SidebarPeek.revealDelay + .milliseconds(30))
        let blocked = !screen.drawnViews.contains { $0.axID == "sidebar-peek" }
        screen.window.endSheet(sheet)
        let tabs = (TabsState(tabs: [TabFixture.tab("a")], selectedID: "a"), TabSpy().actions)
        for (shell, width, expectedIDs, hiddenIDs): (ShellHarness, CGFloat, [String], [String]) in [
          (
            ShellHarness(tabs: tabs, trailingItems: 2), 1_100,
            ["workspace.sidebar", "workspace.tabs", "workspace.controls"], []
          ),
          (
            ShellHarness(tabs: tabs, width: .compact), 500, ["workspace.controls"],
            ["workspace.tabs"]
          ),
        ] {
          _ = (screen.resize(width, 700), screen.show(shell.makeView()), screen.settle(0.4))
          let ids = (screen.window.toolbar?.items ?? []).map(\.itemIdentifier.rawValue)
          chk(expectedIDs.allSatisfy(ids.contains), hiddenIDs.allSatisfy { !ids.contains($0) })
        }
        chk(revealed, hiddenPeek, blocked)
      }
      for mode in [SidebarSlideMode.prerendered, .instant] {
        NSApplication.shared.setActivationPolicy(.accessory)
        let (controller, sideVC, colVC) = (
          NSSplitViewController(), NSViewController(), NSViewController()
        )
        (sideVC.view, colVC.view) = (NSView(frame: box(0, 0, 248, 600)), NSView())
        let sideItem = NSSplitViewItem(sidebarWithViewController: sideVC)
        controller.addSplitViewItem(sideItem)
        controller.addSplitViewItem(NSSplitViewItem(viewController: colVC))
        let win = NSWindow(
          contentRect: box(-20_000, -20_000, 1_000, 600),
          styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        (win.isReleasedWhenClosed, win.contentViewController) = (false, controller)
        win.orderFrontRegardless()
        let slide = SidebarSlide(controller, mode: mode)
        defer {
          _ = (slide.finish(), win.orderOut(nil))
          win.contentViewController = nil
        }
        _ = (MainLoop.run(for: 0.15), controller.toggleSidebar(nil), MainLoop.run(for: 0.05))
        chk(sideItem.isCollapsed, slide.isSliding == (mode == .prerendered))
        if mode == .prerendered {
          let columns = ShellColumns(.all)
          columns.sidebar = sideItem
          MainLoop.run(for: SidebarSlide.duration + 0.3)
          chk(!slide.isSliding, columns.applySidebarRequest(.all, in: win), !sideItem.isCollapsed)
        }
      }
    }
  }
#elseif os(iOS)
  @Suite("Bounded iOS scroll views", .serialized) @MainActor struct TouchInnerScrollViewTests {
    @Test(arguments: [30, 500]) func boundedHeight(contentHeight: Int) async throws {
      let height = CGFloat(contentHeight)
      let content = boundedScrollView(SizedContent(UIView(), height: height), maxHeight: 100)
      let measured = content.contentSizeThatFits(width: 200).height
      let window = try InProcessWindow(view: UIView(), width: 320, height: 640)
      defer { window.close() }
      window.controller.view.addSubview(content)
      content.frame = box(0, 100, 200, measured)
      await window.settle()
      let scroll = try req(window.views(UIScrollView.self).first)
      scroll.scrollRectToVisible(box(0, height - 1, 1, 1), animated: false)
      chk(measured == min(100, height), scroll.bounds.height == min(100, height))
      chk(scroll.contentSize.height == height, abs(scroll.bounds.maxY - height) < 1)
    }
  }
#endif
