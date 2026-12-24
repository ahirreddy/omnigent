import CoreGraphics
import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
#elseif os(iOS)
  import UIKit
#endif

@Suite("Tab split view")
struct TabSplitTests {
  @Test("Drop previews use the nearest edge of the pane under the pointer")
  func tileEdges() throws {
    let tree = PaneLayout<String>.pane("left").splitting("left", with: "upper", axis: .columns)
      .splitting("upper", with: "lower", axis: .rows)
    let size = CGSize(width: 800, height: 600)
    for (point, edge) in [
      (CGPoint(x: 405, y: 450), TabPaneEdge.left),
      (CGPoint(x: 795, y: 450), .right), (CGPoint(x: 600, y: 305), .above),
      (CGPoint(x: 600, y: 595), .below),
    ] {
      let target = try #require(TabTileDrop.find(in: tree, size: size, at: point))
      #expect(target.id == "lower")
      #expect(target.edge == edge)
      #expect(target.preview.contains(point))
      #expect(!target.isCenter)
    }
    #expect(TabTileDrop.find(in: tree, size: size, at: CGPoint(x: -1, y: 0)) == nil)
    let swap = try #require(TabTileDrop.find(in: tree, size: size, at: CGPoint(x: 600, y: 450)))
    #expect(swap.id == "lower" && swap.isCenter)
  }

  @Test("Layout presets preserve every pane in order and divide space evenly")
  func arrangePresets() {
    for count in 1...10 {
      let tree = (1..<count).reduce(PaneLayout<Int>.pane(0)) {
        $0.splitting($1 - 1, with: $1, axis: .rows)
      }
      for preset in PaneArrangement.allCases {
        let arranged = tree.arranged(preset)
        #expect(arranged.isValid && arranged.keys == Array(0..<count))
        let frames = arranged.geometry(in: CGRect(x: 0, y: 0, width: 600, height: 600)).panes
        if preset == .columns {
          #expect(frames.allSatisfy { abs($0.frame.width * CGFloat(count) - 600) < 0.001 })
        }
        if preset == .rows {
          #expect(frames.allSatisfy { abs($0.frame.height * CGFloat(count) - 600) < 0.001 })
        }
        if preset == .grid && count == 4 {
          #expect(frames.allSatisfy { $0.frame.size == CGSize(width: 300, height: 300) })
        }
      }
    }
  }

  @Test("Panes share width within minimums, compute frames and clamp divider drags")
  func paneLayoutAndDivider() {
    let even = TabSplitLayout(width: 1_001, fraction: 0.5)
    #expect(even.leading == 500 && even.trailing == 500 && even.gap == TabSplitMetrics.divider)
    let narrowLeft = TabSplitLayout(width: 1_001, fraction: 0.2)
    #expect(narrowLeft.leading == TabSplitState.minimumPaneWidth)
    #expect(!TabSplitState.fits(width: 600) && TabSplitState.fits(width: 641))

    let layout = TabSplitLayout(width: 1_001, fraction: 0.4)
    let bounds = CGRect(x: 20, y: 10, width: 1_001, height: 600)
    #expect(layout.frame(of: .leading, in: bounds) == CGRect(x: 20, y: 10, width: 400, height: 600))
    #expect(
      layout.frame(of: .trailing, in: bounds) == CGRect(x: 421, y: 10, width: 600, height: 600))
    #expect(layout.pane(at: 399.5) == .leading)
    #expect(layout.pane(at: 400.5) == nil)
    #expect(layout.pane(at: 401) == .trailing)

    #expect(TabSplitLayout.fraction(at: 500, width: 1_000) == 0.5)
    #expect(TabSplitLayout.fraction(at: 10, width: 1_000) == 0.32)
    #expect(TabSplitLayout.fraction(at: 990, width: 1_000) == 0.68)
    #expect(TabSplitState.clamp(.nan) == 0.5)
    #expect(TabSplitState(leadingID: "a", trailingID: "b", fraction: 2).fraction == 0.8)
  }

  @Test("Unsplit edges and split other-pane regions resolve drop targets")
  func dropTargets() {
    let tracker = TabDragTracker()
    tracker.contentFrame = CGRect(x: 100, y: 100, width: 1_000, height: 600)
    tracker.update(id: "a", pane: nil, location: CGPoint(x: 150, y: 300))
    #expect(tracker.target == .leading)
    tracker.update(id: "a", pane: nil, location: CGPoint(x: 600, y: 300))
    #expect(tracker.target == nil)
    tracker.update(id: "a", pane: nil, location: CGPoint(x: 1_050, y: 300))
    #expect(tracker.target == .trailing)

    tracker.isSplit = true
    tracker.dividerX = 400
    tracker.update(id: "a", pane: .leading, location: CGPoint(x: 410, y: 300))
    #expect(tracker.target == .trailing)
    tracker.update(id: "a", pane: .trailing, location: CGPoint(x: 410, y: 300))
    #expect(tracker.target == nil)
    tracker.update(id: "a", pane: .trailing, location: CGPoint(x: 390, y: 300))
    #expect(tracker.target == .leading)
    tracker.update(id: "a", pane: .trailing, location: nil, section: .leading)
    #expect(tracker.target == .leading)
    tracker.end()
    #expect(tracker.draggedID == nil && tracker.target == nil)
  }

  @Test("Group leaders, drop payloads, split strip partitioning and numbered panes")
  func tabStateRules() {
    #expect(TabDropPayload.tabID(in: TabDropPayload.text(for: "a1")) == "a1")
    #expect(TabDropPayload.tabID(in: "a1") == nil)

    var chat = TabItemState(id: "chat", kind: .chat, title: "Session")
    chat.groupID = "s1"
    chat.leadsGroup = true
    var shell = TabItemState(id: "zsh", kind: .terminal, title: "zsh")
    shell.groupID = "s1"
    #expect(!TabStrip.canSwap(shell, with: chat, forward: false))
    #expect(TabStrip.canSwap(chat, with: shell, forward: true))

    var left = TabItemState(id: "a", kind: .chat, title: "A")
    left.pane = .leading
    left.paneNumber = 1
    var right = TabItemState(id: "b", kind: .browser, title: "B", subtitle: "Docs")
    right.pane = .trailing
    right.paneNumber = 2
    var state = TabsState(
      tabs: [right, left], selectedID: "a",
      paneLayout: .split(axis: .rows, ratio: 0.5, first: .pane("a"), second: .pane("b")))
    #expect(state.numberedPanes.map(\.id) == ["a", "b"])
    #expect(TabOverviewSheet.detail(right) == "Pane 2 · Docs")
    state.split = TabSplitState(leadingID: "a", trailingID: "b")
    #expect(state.tabs(in: .leading).map(\.id) == ["a"])
    #expect(state.tabs(in: .trailing).map(\.id) == ["b"])
    #expect(state.numberedPanes.isEmpty)
  }
}

@Suite("Split pane hit testing")
struct PaneFocusTests {
  @Test("A direct tile hit matches the drawn pane, including shared and outside edges")
  func paneHit() {
    let tree = PaneLayout.pane("left").splitting("left", with: "top", axis: .columns)
      .splitting("top", with: "bottom", axis: .rows)
    let bounds = CGRect(x: 17, y: 35, width: 809, height: 611)
    let panes = tree.geometry(in: bounds).panes
    for pane in panes {
      for horizontal in [pane.frame.minX - 1, pane.frame.minX, pane.frame.midX, pane.frame.maxX] {
        for vertical in [pane.frame.minY - 1, pane.frame.minY, pane.frame.midY, pane.frame.maxY] {
          let point = CGPoint(x: horizontal, y: vertical)
          #expect(tree.pane(at: point, in: bounds) == panes.first { $0.frame.contains(point) })
        }
      }
    }
    #expect(tree.pane(at: .zero, in: .zero) == nil)
  }

  #if os(iOS)
    @MainActor
    @Test("The pane tap lets controls, drags and native text selection keep their touches")
    func cooperativeTap() {
      let tap = PaneTapRecognizer()
      #expect(!tap.cancelsTouchesInView && !tap.delaysTouchesBegan && !tap.delaysTouchesEnded)
      #expect(tap.numberOfTouchesRequired == 1 && tap.numberOfTapsRequired == 1)
      for other in [UIPanGestureRecognizer(), UILongPressGestureRecognizer()]
        as [UIGestureRecognizer]
      {
        #expect(
          tap.delegate?.gestureRecognizer?(tap, shouldRecognizeSimultaneouslyWith: other) == true)
      }
    }
  #endif
}

@Suite("Native pane arrangement preview")
@MainActor
struct PaneArrangementPreviewTests {
  private struct Move: Equatable {
    let source: String
    let target: String
    let edge: TabPaneEdge?
  }

  @Test("Rearranging panes retains their controls and uses the current drop commands")
  func retainedTargets() throws {
    let tree = PaneLayout<String>.pane("a").splitting("a", with: "b", axis: .columns)
    let view = PanePreviewView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
    var selected: [String] = []
    var moves: [Move] = []
    func show(_ layout: PaneLayout<String>, focus: String, revision: String) {
      view.show(
        PaneArrangementPreview(
          layout: layout, focused: focus, title: { "\($0) \(revision)" },
          select: { selected.append("\($0) \(revision)") },
          move: { moves.append(Move(source: $0, target: $1, edge: $2)) }),
        in: NativeViewContext())
    }
    show(tree, focus: "a", revision: "old")
    let original = try #require(view.buttons["b"])
    show(tree.arranged(.rows), focus: "b", revision: "new")
    #expect(view.buttons["b"] === original)
    #if os(macOS)
      #expect(original.accessibilityPerformPress())
      original.isEnabled = false
      #expect(!original.accessibilityPerformPress())
      original.isEnabled = true
    #else
      view.activate("b")
    #endif
    #expect(selected == ["b new"])
    view.drag("a", to: CGPoint(x: 200, y: 150), commit: false)
    #expect(moves.isEmpty)
    #expect(view.highlightedRegion == CGRect(x: 0, y: 100, width: 400, height: 100))
    view.drag("a", to: CGPoint(x: 200, y: 150), commit: true)
    view.drag("a", to: CGPoint(x: 5, y: 150), commit: true)
    #expect(view.highlightedRegion == nil)
    #expect(
      moves == [
        Move(source: "a", target: "b", edge: nil), Move(source: "a", target: "b", edge: .left),
      ])
    show(.pane("b"), focus: "b", revision: "single")
    #expect(view.buttons.count == 1)
    #expect(view.buttons["b"] === original)
  }
}

#if os(macOS)
  extension OffscreenWindow {
    fileprivate func showsLauncherText(_ text: String) -> Bool {
      allViews.contains {
        guard let label = $0 as? NSTextField, !label.isHiddenOrHasHiddenAncestor else {
          return false
        }
        return label.stringValue.contains(text)
      }
    }

    fileprivate var launcherFrames: [CGRect] {
      controlFrames(including: { ($0 as? NSButton)?.isEnabled == true })
    }

    fileprivate func clickLauncher(at index: Int) throws {
      let frames = launcherFrames
      let frame = try #require(frames.indices.contains(index) ? frames[index] : nil)
      try pressLauncher(centerOf: frame)
    }

    fileprivate func pressLauncher(centerOf frame: CGRect) throws {
      let center = CGPoint(x: frame.midX, y: frame.midY)
      let hit = unsafe host.hitTest(host.convert(center, to: host.superview))
      let button = try #require(hit as? NSButton)
      button.performClick(nil)
      settle()
    }

    fileprivate func namedLauncher(_ id: String) throws -> NSButton {
      try withAccessibilityTree { try #require(try accessibilityElement(id) as? NSButton) }
    }
  }

  @Suite("Tabs: the new tab page", .serialized)
  @MainActor
  struct TabsNewTabPageTests {
    private func page(
      _ state: NewTabPageState, _ actions: NewTabPageActions, defaults: UserDefaults? = nil
    ) throws -> OffscreenWindow<NSView> {
      var context = NativeViewContext()
      context.settingsDefaults = try defaults ?? TabFixture.scratchDefaults()
      let view = NewTabPage(state: state, actions: actions).makeView(in: context)
      return OffscreenWindow(view, width: 800, height: 700)
    }

    private func terminalControls(_ screen: OffscreenWindow<NSView>) throws
      -> (name: NSPopUpButton, card: CGRect)
    {
      let name = try #require(screen.allViews.compactMap { $0 as? NSPopUpButton }.first)
      let frame = name.convert(name.bounds, to: screen.host)
      let center = CGPoint(x: frame.midX, y: frame.midY)
      let card = try #require(
        screen.launcherFrames.first { $0.contains(center) && $0.width > frame.width * 2 })
      return (name, card)
    }

    @Test("Every launcher opens in the page's session; missing actions show empty state")
    func launchers() throws {
      let spy = TabSpy()
      let state = NewTabPageState(sessionTitle: "Fix the build", canOpenBrowser: true)
      var actions = spy.newTabActions
      actions.openPullRequests = { spy.calls.append("pull requests") }
      let screen = try page(state, actions)
      defer { screen.close() }
      #expect(screen.showsLauncherText("Opens in Fix the build"))
      #expect(screen.launcherFrames.count == 5)
      for index in 0..<5 { try screen.clickLauncher(at: index) }
      #expect(
        spy.calls == ["side chat", "terminal -", "pull requests", "browser", "remote default"])

      let empty = try page(NewTabPageState(canOpenBrowser: true), NewTabPageActions())
      defer { empty.close() }
      #expect(empty.showsLauncherText("Nothing in this session opens in a tab."))
      #expect(empty.launcherFrames.isEmpty)
    }

    @Test("Declared terminals, preferred terminal choice and empty terminal declarations")
    func terminals() throws {
      let emptySpy = TabSpy()
      let noTerm = try page(NewTabPageState(terminals: .declared([])), emptySpy.newTabActions)
      defer { noTerm.close() }
      #expect(noTerm.showsLauncherText("This session's agent declares no terminals"))
      #expect(noTerm.launcherFrames.count == 2)

      let spy = TabSpy()
      let defaults = try TabFixture.scratchDefaults()
      let state = NewTabPageState(terminals: .declared(["zsh", "bash"]))
      let screen = try page(state, spy.newTabActions, defaults: defaults)
      defer { screen.close() }
      let (name, card) = try terminalControls(screen)
      #expect(name.titleOfSelectedItem == "zsh")
      try screen.pressLauncher(centerOf: card)
      let menu = try #require(name.menu)
      try screen.choose("bash", in: menu)
      #expect(defaults.string(forKey: PreferredTerminal.key) == "bash")
      try screen.pressLauncher(centerOf: card)
      #expect(spy.calls == ["terminal zsh", "terminal bash"])

      let again = try page(state, spy.newTabActions, defaults: defaults)
      defer { again.close() }
      #expect(try terminalControls(again).name.titleOfSelectedItem == "bash")
    }

    @Test("Remote Browser streams immediately, offers profiles and recovers from issues")
    func remoteBrowser() throws {
      let spy = TabSpy()
      let several = try page(
        NewTabPageState(remoteBrowserProfiles: ["work", "default", "home"]), spy.newTabActions)
      defer { several.close() }
      try several.namedLauncher("newtab-remote-browser").performClick(nil)
      let profile = try several.namedLauncher("newtab-remote-browser-profiles")
      let menu = try #require(profile.menu)
      #expect(menu.titles == ["work", "home"])
      try several.choose("home", in: menu)
      #expect(spy.calls == ["remote default", "remote home"])

      var recovered = 0
      var actions = NewTabPageActions()
      actions.recoverRemoteBrowser = { recovered += 1 }
      let issueScreen = try page(NewTabPageState(remoteBrowserIssue: .offline), actions)
      defer { issueScreen.close() }
      #expect(issueScreen.showsLauncherText(RemoteBrowserLaunchIssue.offline.detail))
      try issueScreen.namedLauncher("newtab-remote-browser").performClick(nil)
      #expect(recovered == 1)
    }

    @Test("The focused launcher activates from the keyboard")
    func keyboard() throws {
      let spy = TabSpy()
      let screen = try page(NewTabPageState(), spy.newTabActions)
      defer { screen.close() }
      let terminal = try screen.namedLauncher("newtab-terminal")
      #expect(screen.window.makeFirstResponder(terminal))
      try screen.press(keyCode: 49, characters: " ")
      #expect(spy.calls == ["terminal -"])
    }
  }

  private func paneLabel(_ pane: TabPane, _ context: NativeViewContext) -> NSView {
    let status = context.isTabContentHidden ? "hidden" : context.isActiveTabPane ? "active" : "idle"
    return NSTextField(labelWithString: "\(pane.label) \(status)")
  }

  @Suite("Tabs: the split view", .serialized)
  @MainActor
  struct TabsSplitViewTests {
    private let split = TabSplitState(leadingID: "one", trailingID: "two", focused: .leading)

    private func view(
      _ split: TabSplitState?, _ actions: TabActions, tracker: TabDragTracker = TabDragTracker(),
      width: CGFloat = 900
    ) -> OffscreenWindow<NSView> {
      var context = NativeViewContext()
      context.tabDragTracker = tracker
      let content = TabSplitView(split: split, actions: actions, content: paneLabel)
      return OffscreenWindow(content.makeView(in: context), width: width, height: 400)
    }

    private func sendThroughApp(
      _ screen: OffscreenWindow<NSView>, at point: CGPoint, isRightButton: Bool = false
    ) throws {
      let location = screen.host.convert(point, to: nil)
      let types: [NSEvent.EventType] =
        isRightButton ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
      for type in types {
        let event = try #require(
          NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: screen.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
            pressure: 1))
        if event.window == nil && screen.window.windowNumber <= 0 {
          if type == .leftMouseDown || type == .rightMouseDown {
            for monitor in screen.allViews.compactMap({ $0 as? PaneClickMonitor }) {
              monitor.handleMouseDown(at: location, in: screen.window)
            }
          }
        } else {
          NSApp.sendEvent(event)
        }
      }
      screen.settle(0.02)
    }

    @Test("Unsplit, split and narrow fallback manage active, idle and hidden panes")
    func panesVisibility() throws {
      let single = view(nil, TabSpy().actions)
      defer { single.close() }
      #expect(try single.shows("Left active"))
      #expect(try !single.shows("Right"))

      let tracker = TabDragTracker()
      let both = view(split, TabSpy().actions, tracker: tracker)
      defer { both.close() }
      #expect(try both.shows("Left active"))
      #expect(try both.shows("Right idle"))
      #expect(tracker.isSplit && abs((tracker.dividerX ?? 0) - 450) < 2)

      let narrowTracker = TabDragTracker()
      narrowTracker.dividerX = 300
      let focused = TabSplitState(leadingID: "one", trailingID: "two", focused: .trailing)
      let narrow = view(focused, TabSpy().actions, tracker: narrowTracker, width: 500)
      defer { narrow.close() }
      #expect(try narrow.shows("Right active"))
      #expect(narrow.hasHiddenTab("Left"))
      #expect(!narrowTracker.isSplit && narrowTracker.dividerX == nil)
    }

    @Test("Left or right click in the other pane focuses it; focused pane and divider do not")
    func clickFocuses() throws {
      let spy = TabSpy()
      let screen = view(split, spy.actions)
      defer { screen.close() }
      try sendThroughApp(screen, at: CGPoint(x: 200, y: 200))
      try sendThroughApp(screen, at: CGPoint(x: 200, y: 200), isRightButton: true)
      try sendThroughApp(screen, at: CGPoint(x: 450.5, y: 200))
      #expect(spy.calls.isEmpty)
      try sendThroughApp(screen, at: CGPoint(x: 700, y: 200))
      try sendThroughApp(screen, at: CGPoint(x: 700, y: 200), isRightButton: true)
      #expect(spy.calls == ["focus trailing", "focus trailing"])
    }

    @Test("Tab drags over content edges or the other pane show drop previews")
    func dropPreviews() throws {
      let unsplitTracker = TabDragTracker()
      let unsplit = view(nil, TabSpy().actions, tracker: unsplitTracker)
      defer { unsplit.close() }
      let frame = unsplitTracker.contentFrame
      unsplitTracker.update(
        id: "one", pane: nil, location: CGPoint(x: frame.minX + 20, y: frame.midY))
      unsplit.settle(0.02)
      #expect(try unsplit.shows("Left Pane"))
      unsplitTracker.update(
        id: "one", pane: nil, location: CGPoint(x: frame.maxX - 20, y: frame.midY))
      unsplit.settle(0.02)
      #expect(try unsplit.shows("Right Pane"))

      let splitTracker = TabDragTracker()
      let splitScreen = view(split, TabSpy().actions, tracker: splitTracker)
      defer { splitScreen.close() }
      let divider = try #require(splitTracker.dividerX)
      let splitFrame = splitTracker.contentFrame
      splitTracker.update(
        id: "one", pane: .leading, location: CGPoint(x: divider - 10, y: splitFrame.midY))
      splitScreen.settle(0.02)
      #expect(try !splitScreen.shows("Right Pane"))
      splitTracker.update(
        id: "one", pane: .leading, location: CGPoint(x: divider + 10, y: splitFrame.midY))
      splitScreen.settle(0.02)
      #expect(try splitScreen.shows("Right Pane"))
    }
  }

  @Suite("Tabs: side chat pages", .serialized)
  @MainActor
  struct TabsSideChatTests {
    private func page(_ phase: SideChatTabState.Phase, opened: @escaping @MainActor () -> Void)
      -> OffscreenWindow<NSView>
    {
      let view = SideChatTabView(
        state: SideChatTabState(phase: phase, sessionTitle: "Parent"), openConversation: opened
      )
      return OffscreenWindow(view.makeView(), width: 600, height: 400)
    }

    private func pending(
      isStarting: Bool = false, failure: String? = nil, asked: String? = nil,
      isLate: Bool = false, calls: @escaping @MainActor (String) -> Void
    ) -> OffscreenWindow<NSView> {
      let draft = NativeValue<String>.local("")
      let view = PendingSideChatView(
        draft: draft, parent: CreatingSession(id: "p", title: "Parent"), isStarting: isStarting,
        failure: failure, asked: asked, isLate: isLate, send: { calls("send \(draft.value)") },
        dismissFailure: { calls("dismiss") }, openParent: { calls("open \($0)") })
      return OffscreenWindow(view.makeView(), width: 600, height: 500)
    }

    @Test("Loaded, loading, unanswered and unavailable side chats display state and link back")
    func phases() throws {
      let loading = page(.loading) {}
      defer { loading.close() }
      #expect(try loading.shows("Loading the side chat\u{2026}"))

      var opened = 0
      let unavailable = page(.unavailable) { opened += 1 }
      defer { unavailable.close() }
      #expect(try unavailable.shows("Side Chat Unavailable"))
      try unavailable.clickControl(at: 0)

      let loaded = page(.loaded(question: "Why?", answer: "Because.")) { opened += 1 }
      defer { loaded.close() }
      #expect(try loaded.shows("From Parent"))
      #expect(try loaded.shows("Why?"))
      #expect(try loaded.shows("Because."))
      try loaded.clickControl(at: 0)
      #expect(opened == 2)

      let unanswered = page(.loaded(question: "Why?", answer: nil)) {}
      defer { unanswered.close() }
      #expect(try unanswered.shows("No answer yet."))
    }

    @Test("Pending side chat sends on Return, opens parent and blocks duplicate sends while starting")
    func pendingFlow() throws {
      var calls: [String] = []
      let screen = pending { calls.append($0) }
      defer { screen.close() }
      #expect(try screen.shows(SideChatCopy.title))
      let parent = try screen.withAccessibilityTree {
        try screen.accessibilityFrame("sidechat-open-parent")
      }
      try screen.click(CGPoint(x: parent.midX, y: parent.midY))
      try screen.click(try #require(screen.allViews.compactMap { $0 as? NSTextView }.first))
      try screen.type("hello")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(calls == ["open p", "send hello"])

      var startingCalls: [String] = []
      let starting = pending(isStarting: true, asked: "Why is it slow?") {
        startingCalls.append($0)
      }
      defer { starting.close() }
      #expect(try starting.shows("Why is it slow?"))
      #expect(try starting.shows("Starting the side chat\u{2026}"))
      try starting.click(try #require(starting.allViews.compactMap { $0 as? NSTextView }.first))
      try starting.type("again")
      try starting.press(keyCode: 36, characters: "\r")
      #expect(startingCalls.isEmpty)

      let late = pending(isStarting: true, asked: "Why?", isLate: true) { _ in }
      defer { late.close() }
      #expect(try late.shows(SideChatCopy.stillStarting))

      let failed = pending(failure: "No server") { _ in }
      defer { failed.close() }
      #expect(try failed.shows("No server"))
    }
  }
#endif
