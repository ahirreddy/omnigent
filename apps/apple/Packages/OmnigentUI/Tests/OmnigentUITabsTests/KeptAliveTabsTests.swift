#if os(macOS)
  import AppKit
  import Foundation
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  protocol TabControlFixture {
    func makeView(in context: NativeViewContext) -> NativeView
    func update(_ view: NativeView, in context: NativeViewContext)
  }

  extension TabStrip: TabControlFixture {}
  extension TabStripControls: TabControlFixture {}
  extension TabOverviewPresentation: TabControlFixture {}
  extension PaneArrangerButton: TabControlFixture {}
  extension TabSplitView: TabControlFixture {}
  extension KeptAliveTabs: TabControlFixture {}
  extension TerminalSplitView: TabControlFixture {}

  @MainActor
  final class ObservedTabControl: NativeSlot {
    private let observation = NativeObservation()

    init<Model: TabControlFixture>(
      in context: NativeViewContext = .init(), model: @escaping () -> Model
    ) {
      super.init(frame: .zero)
      observation.observe { [weak self] in
        guard let self else { return }
        let next = model()
        if let content {
          next.update(content, in: context)
        } else {
          content = next.makeView(in: context)
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  extension OffscreenWindow {
    func hasHiddenTab(_ name: String) -> Bool {
      allViews.contains {
        guard let label = $0 as? NSTextField else { return false }
        return label.stringValue == "\(name) hidden" && label.isHiddenOrHasHiddenAncestor
      }
    }
  }

  @MainActor
  @Suite("Kept-alive tabs")
  struct KeptAliveTabsTests {
    private struct Tab: Identifiable {
      let id: String
    }

    private final class Sizes {
      var views: [String: NSView] = [:]
      var byID: [String: CGSize] {
        views.compactMapValues { view in unsafe view.superview?.frame.size }
      }
    }

    private func tabs(_ ids: [String], shown: String = "shown", sizes: Sizes) -> KeptAliveTabs<Tab>
    {
      KeptAliveTabs(ids.map(Tab.init(id:)), shownID: shown) { tab in
        let view = NSView()
        sizes.views[tab.id] = view
        return view
      }
    }

    private func layOut(_ view: NSView, at size: CGSize) {
      view.frame = CGRect(origin: .zero, size: size)
      view.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    @Test(arguments: [false, true])
    func onlyStandaloneTabsHostTheConversationToolbar(windowHostsChrome: Bool) {
      _ = NSApplication.shared
      var toolbarOwners: [Bool] = []
      let tabs = KeptAliveTabs([Tab(id: "shown")], shownID: "shown") { _, context in
        toolbarOwners.append(context.hostsConversationToolbar)
        return NSView()
      }
      var context = NativeViewContext()
      context.hostsSessionChrome = windowHostsChrome
      let view = tabs.makeView(in: context)
      layOut(view, at: CGSize(width: 800, height: 600))

      #expect(toolbarOwners.last == !windowHostsChrome)
    }

    @Test(arguments: [
      UnmeasuredMinimum.column, CGSize(width: 800, height: UnmeasuredMinimum.column.height),
    ])
    func tabsAreBuiltOnceTheColumnHasItsSize(placeholder: CGSize) {
      _ = NSApplication.shared
      let sizes = Sizes()
      let column = CGSize(width: 800, height: 600)
      let view = tabs(["hidden", "shown"], sizes: sizes).makeView()
      layOut(view, at: placeholder)
      #expect(sizes.byID.isEmpty)
      layOut(view, at: column)

      #expect(sizes.byID["shown"] == column)
      #expect(sizes.byID["hidden"] == column)
    }

    private func held(isHidden: Bool, sizes: Sizes) -> KeptAliveTabs<Tab> {
      tabs(["held", "other"], shown: isHidden ? "other" : "held", sizes: sizes)
    }

    @Test func heldContentKeepsItsShownSizeWhileHiddenAndTakesTheColumnsWhenShown() {
      _ = NSApplication.shared
      let sizes = Sizes()
      let shown = CGSize(width: 800, height: 600)
      let resized = CGSize(width: 700, height: 500)
      let view = held(isHidden: false, sizes: sizes).makeView()
      layOut(view, at: shown)
      #expect(sizes.views["held"]?.frame.size == shown)
      layOut(view, at: UnmeasuredMinimum.column)
      #expect(sizes.views["held"]?.frame.size == UnmeasuredMinimum.column)

      held(isHidden: true, sizes: sizes).update(view, in: .init())
      layOut(view, at: resized)
      #expect(sizes.views["held"]?.frame.size == shown)

      held(isHidden: false, sizes: sizes).update(view, in: .init())
      layOut(view, at: resized)
      #expect(sizes.views["held"]?.frame.size == resized)
    }

    private final class WidthClasses {
      var byID: [String: LayoutWidth] = [:]
      var renders: [String: Int] = [:]
    }

    private func tabs(shown: String, classes: WidthClasses) -> KeptAliveTabs<Tab> {
      func record(_ tab: Tab, _ context: NativeViewContext) {
        classes.byID[tab.id] = context.layoutWidth
        classes.renders[tab.id, default: 0] += 1
      }
      return KeptAliveTabs(
        ["a", "b"].map(Tab.init(id:)), shownID: shown,
        updateContent: { _, tab, context in record(tab, context) },
        content: { tab, context in
          record(tab, context)
          return NSView()
        })
    }

    @Test func aHiddenTabKeepsItsWidthClassAndTakesTheColumnsWhenShown() {
      _ = NSApplication.shared
      let classes = WidthClasses()
      let regular = CGSize(width: 800, height: 600)
      let compact = CGSize(width: 500, height: 600)
      let view = tabs(shown: "a", classes: classes).makeView()
      layOut(view, at: regular)
      tabs(shown: "b", classes: classes).update(view, in: .init())
      layOut(view, at: regular)
      #expect(classes.byID == ["a": .regular, "b": .regular])

      classes.renders = [:]
      var context = NativeViewContext()
      context.layoutWidth = .compact
      tabs(shown: "b", classes: classes).update(view, in: context)
      layOut(view, at: compact)
      #expect(classes.byID == ["a": .regular, "b": .compact])
      #expect(classes.renders == ["b": 1])

      tabs(shown: "a", classes: classes).update(view, in: context)
      layOut(view, at: compact)
      #expect(classes.byID == ["a": .compact, "b": .compact])
    }
  }

  @MainActor
  @Suite("Kept-alive tabs in a split")
  struct KeptAliveTabsPaneTests {
    private struct Tab: Identifiable {
      let id: String
    }

    private final class Seen {
      var views: [String: NSView] = [:]
      var frames: [String: CGRect] {
        views.compactMapValues { view in unsafe view.superview?.frame }
      }
      var isActive: [String: Bool] = [:]
      var isHidden: [String: Bool] = [:]
      var builds: [String: Int] = [:]
    }

    private func record(_ seen: Seen, _ tab: Tab, _ context: NativeViewContext) {
      seen.isActive[tab.id] = context.isActiveTabPane
      seen.isHidden[tab.id] = context.isTabContentHidden
    }

    private func makeProbe(_ seen: Seen, _ tab: Tab, _ context: NativeViewContext) -> NSView {
      record(seen, tab, context)
      seen.builds[tab.id, default: 0] += 1
      let view = NSView()
      seen.views[tab.id] = view
      return view
    }

    private func tabs(
      _ places: KeyValuePairs<String, KeptTabPlace>, fraction: Double = 0.4, hinge: CGRect? = nil,
      seen: Seen
    ) -> KeptAliveTabs<Tab> {
      let byID = Dictionary(uniqueKeysWithValues: places.map { ($0.key, $0.value) })
      return KeptAliveTabs(
        places.map { Tab(id: $0.key) }, fraction: fraction, hinge: hinge,
        place: { byID[$0.id] ?? .hidden },
        updateContent: { _, tab, context in record(seen, tab, context) },
        content: { makeProbe(seen, $0, $1) })
    }

    private func layOut(_ view: NSView, at size: CGSize) {
      view.frame = CGRect(origin: .zero, size: size)
      view.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private let column = CGSize(width: 1_001, height: 600)
    private var bounds: CGRect { CGRect(origin: .zero, size: column) }

    @Test("Each pane's tab takes its pane; a hidden tab keeps the column; one pane is active")
    func panes() {
      _ = NSApplication.shared
      let seen = Seen()
      let view = tabs(
        [
          "left": .pane(.leading, isFocused: true), "right": .pane(.trailing, isFocused: false),
          "behind": .hidden,
        ], seen: seen
      ).makeView()
      layOut(view, at: column)

      let panes = TabSplitLayout(width: column.width, fraction: 0.4)
      #expect(seen.frames["left"] == panes.frame(of: .leading, in: bounds))
      #expect(seen.frames["right"] == panes.frame(of: .trailing, in: bounds))
      #expect(seen.frames["behind"] == bounds)
      #expect(seen.isActive == ["left": true, "right": false, "behind": false])
      #expect(seen.isHidden == ["left": false, "right": false, "behind": true])
    }

    @Test("Moving a visible tab across axes preserves its live view and focus")
    func mixedLayout() throws {
      _ = NSApplication.shared
      let seen = Seen()
      let items = ["left", "top", "bottom", "parked"].map { Tab(id: $0) }
      let tree = PaneLayout<String>.pane("left").splitting("left", with: "top", axis: .columns)
        .splitting("top", with: "bottom", axis: .rows)
      func workspace(_ layout: PaneLayout<String>, focus: String) -> TabSplitView<Tab> {
        TabSplitView(
          items, shownID: focus, split: nil, layout: layout, actions: TabActions(),
          updateContent: { _, tab, context in record(seen, tab, context) },
          content: { makeProbe(seen, $0, $1) })
      }
      let size = CGSize(width: 1000, height: 600)
      let view = workspace(tree, focus: "bottom").makeView()
      layOut(view, at: size)
      #expect(seen.frames["bottom"] == CGRect(x: 500, y: 300, width: 500, height: 300))
      #expect(seen.isActive["bottom"] == true)
      #expect(seen.isHidden["parked"] == true)
      let remainder = try #require(tree.removing("left"))
      let moved = remainder.splitting("top", with: "left", axis: .rows, before: true)
      workspace(moved, focus: "left").update(view, in: .init())
      layOut(view, at: size)
      #expect(seen.frames["left"] == CGRect(x: 0, y: 0, width: 1000, height: 150))
      #expect(seen.isActive["left"] == true)
      #expect(seen.isActive["bottom"] == false)
      #expect(seen.isHidden["parked"] == true)
      #expect(seen.builds == ["left": 1, "top": 1, "bottom": 1, "parked": 1])
    }

    @Test("Splitting, moving focus, unsplitting and showing another tab build no tab again")
    func sameViews() {
      _ = NSApplication.shared
      let seen = Seen()
      let view = tabs(["one": .whole, "two": .hidden, "three": .hidden], seen: seen).makeView()
      layOut(view, at: column)
      #expect(seen.frames["one"] == bounds)

      let panes = TabSplitLayout(width: column.width, fraction: 0.4)
      tabs(
        [
          "one": .pane(.leading, isFocused: true), "two": .pane(.trailing, isFocused: false),
          "three": .hidden,
        ], seen: seen
      ).update(view, in: .init())
      layOut(view, at: column)
      #expect(seen.frames["one"] == panes.frame(of: .leading, in: bounds))
      #expect(seen.frames["two"] == panes.frame(of: .trailing, in: bounds))
      #expect(seen.isHidden == ["one": false, "two": false, "three": true])

      tabs(
        [
          "one": .pane(.leading, isFocused: false), "two": .pane(.trailing, isFocused: true),
          "three": .hidden,
        ], seen: seen
      ).update(view, in: .init())
      layOut(view, at: column)
      #expect(seen.isActive == ["one": false, "two": true, "three": false])

      tabs(["one": .hidden, "two": .whole, "three": .hidden], seen: seen).update(view, in: .init())
      layOut(view, at: column)
      #expect(seen.frames["two"] == bounds)
      #expect(seen.isHidden == ["one": true, "two": false, "three": true])

      tabs(["one": .hidden, "two": .hidden, "three": .whole], seen: seen).update(view, in: .init())
      layOut(view, at: column)
      #expect(seen.isActive == ["one": false, "two": false, "three": true])
      #expect(seen.builds == ["one": 1, "two": 1, "three": 1])
    }

    @Test("Moving the divider places the panes again and leaves a hidden tab as it was")
    func layoutCalls() {
      _ = NSApplication.shared
      let seen = Seen()
      let split: KeyValuePairs<String, KeptTabPlace> = [
        "one": .pane(.leading, isFocused: true), "two": .pane(.trailing, isFocused: false),
        "three": .hidden,
      ]
      let view = tabs(split, seen: seen).makeView()
      layOut(view, at: column)
      let calls = LayoutTally.recording {
        tabs(split, fraction: 0.5, seen: seen).update(view, in: .init())
        layOut(view, at: column)
      }
      #expect(calls["kept tabs place", default: 0] >= 1)
      #expect(seen.frames["one"]?.width == 500)
      #expect(seen.frames["three"] == bounds)
    }
  }

  private struct SwitchedTab: Identifiable {
    let id: String
  }

  @MainActor
  @Observable
  private final class TabSwitcher {
    var shown = "a"
    var label = "first"
  }

  @MainActor
  private final class TabRenders {
    var counts: [String: Int] = [:]
    var labels: [String: String] = [:]
    var pauses: [String: Int] = [:]
  }

  private let switchedItems = ["a", "b"].map(SwitchedTab.init(id:))

  @MainActor
  private func countedTabs(_ switcher: TabSwitcher, _ renders: TabRenders) -> NSView {
    ObservedTabControl {
      let label = switcher.label
      @MainActor func render(_ tab: SwitchedTab) -> String {
        renders.counts[tab.id, default: 0] += 1
        renders.labels[tab.id] = label
        return label
      }
      return KeptAliveTabs(
        switchedItems, shownID: switcher.shown,
        updateContent: { view, tab, context in
          guard !context.isTabContentHidden else {
            renders.pauses[tab.id, default: 0] += 1
            return
          }
          (view as? NSTextField)?.stringValue = render(tab)
        }, content: { tab, _ in NSTextField(labelWithString: render(tab)) })
    }
  }

  @MainActor
  private func hostedTabs(_ switcher: TabSwitcher, views: [String: NSView]) -> NSView {
    ObservedTabControl {
      KeptAliveTabs(switchedItems, shownID: switcher.shown) { tab, _ in
        let stack = NativeStack(.vertical, views: [NSTextField(labelWithString: "Tab \(tab.id)")])
        if let view = views[tab.id] { stack.append(view, share: 1) }
        stack.append(NSTextField(string: ""))
        return stack
      }
    }
  }

  @MainActor
  private struct ConversationTab: Identifiable {
    let id: String
    let rows: [Row]
    let showsInspector = NativeValue.local(false)
    let mode = NativeValue.local(SessionViewMode.chat)
    let fork = NativeValue<ForkViewState?>.local(nil)
    let draft = ComposerDraft(.local(""))

    func screen() -> ConversationScreen {
      ConversationScreen(
        state: ConversationViewState(header: TranscriptFixture.header, rows: rows),
        composer: ComposerViewState(), draft: draft,
        showsInspector: showsInspector, mode: mode, fork: fork,
        actions: ConversationActions(), composerActions: ComposerActions(send: {}),
        liveRows: LiveTranscriptRows { (rows: rows, revision: UInt64(rows.count)) },
        terminal: { _ in NSView() })
    }
  }

  @MainActor
  private final class ConversationTabs: NativeLayoutView {
    private let tabs: [ConversationTab]
    private let context: NativeViewContext
    private var surface: NSView?
    var shown = "a" { didSet { refresh() } }
    var width: CGFloat? { didSet { requestLayout() } }

    init(tabs: [ConversationTab], in context: NativeViewContext = .init()) {
      self.context = context
      self.tabs = tabs
      super.init(frame: .zero)
      refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func arrange(in rect: CGRect) {
      surface?.place(
        in: CGRect(x: rect.minX, y: rect.minY, width: width ?? rect.width, height: rect.height))
    }

    private func refresh() {
      let model = KeptAliveTabs(
        tabs, shownID: shown,
        updateContent: { view, tab, context in
          tab.screen().update(view, in: context)
        }, content: { tab, context in tab.screen().makeView(in: context) })
      if let surface {
        model.update(surface, in: context)
      } else {
        let view = model.makeView(in: context)
        surface = view
        addSubview(view)
      }
    }
  }

  @MainActor
  @Suite("Switching between kept tabs", .serialized)
  struct KeptAliveTabsSwitchTests {
    init() {
      SystemSideEffects.reset()
    }

    private func ancestors(of view: NSView) -> [ObjectIdentifier] {
      var found: [ObjectIdentifier] = []
      var current = unsafe view.superview
      while let parent = current {
        found.append(ObjectIdentifier(parent))
        current = unsafe parent.superview
      }
      return found
    }

    @Test("A switch leaves every AppKit view of both tabs where it was")
    func switchingMovesNoAppKitView() async {
      let switcher = TabSwitcher()
      let views = ["a": NSView(), "b": NSView()]
      let window = OffscreenWindow(hostedTabs(switcher, views: views))
      defer { window.close() }
      await window.settleTasks()
      let before = window.allViews
      let placed = views.mapValues(ancestors(of:))
      #expect(placed.values.allSatisfy { !$0.isEmpty })

      switcher.shown = "b"
      await window.settleTasks()

      let after = window.allViews
      #expect(Set(after.map(ObjectIdentifier.init)) == Set(before.map(ObjectIdentifier.init)))
      #expect(views.mapValues(ancestors(of:)) == placed)
    }

    @Test("The tab that hides takes no new values; the one that shows takes the latest")
    func switchingRendersOnlyTheShownTab() async {
      let switcher = TabSwitcher()
      let renders = TabRenders()
      let window = OffscreenWindow(countedTabs(switcher, renders))
      defer { window.close() }
      await window.settleTasks()
      #expect(renders.counts == ["a": 1, "b": 1])

      switcher.label = "second"
      switcher.shown = "b"
      await window.settleTasks()
      #expect(renders.counts == ["a": 1, "b": 2])
      #expect(renders.labels == ["a": "first", "b": "second"])

      switcher.label = "third"
      await window.settleTasks()
      #expect(renders.counts == ["a": 1, "b": 3])

      switcher.shown = "a"
      await window.settleTasks()
      #expect(renders.counts == ["a": 2, "b": 3])
      #expect(renders.pauses == ["a": 1, "b": 1])
      #expect(renders.labels["a"] == "third")
    }

    private func hiddenScrollAndTextViews(_ window: OffscreenWindow<NSView>) -> [NSView] {
      return window.allViews.filter { view in
        (view is NSScrollView || view is NSTextView) && view.isHiddenOrHasHiddenAncestor
      }
    }

    @Test("A resize behind another tab moves nothing in the hidden conversation until it shows")
    func resizingLeavesTheHiddenConversation() async throws {
      let tabs = ConversationTabs(tabs: [
        ConversationTab(id: "a", rows: TranscriptFixture.turns(6)),
        ConversationTab(id: "b", rows: TranscriptFixture.turns(40)),
      ])
      let window = transcriptScreen(tabs, width: 900, height: 600)
      defer { window.close() }
      try await letTasksRun(window, milliseconds: 300)
      for shown in ["b", "a"] {
        tabs.shown = shown
        try await letTasksRun(window, milliseconds: 300)
      }
      let hidden = hiddenScrollAndTextViews(window)
      let transcript = try #require(
        hidden.compactMap { $0 as? NSScrollView }.max { $0.frame.height < $1.frame.height })
      let sizes = hidden.map(\.frame.size)
      #expect(transcript.frame.width == 900)

      for narrower in [860, 820] as [CGFloat] {
        tabs.width = narrower
        window.settle(0.1)
      }
      #expect(hidden.map(\.frame.size) == sizes)

      let recorder = try CommittedFrames(window, transcript: transcript)
      let frames = recorder.recording {
        tabs.shown = "b"
        commitFrames(for: 0.5)
      }
      #expect(frames.map(\.viewport.width) == [820])
      let last = try #require(frames.last)
      #expect(last.lines.last?.text == recorder.settled.lines.last?.text)
      #expect(transcript.frame.width == 820)
    }
  }

  private struct KeptTab: Identifiable {
    let id: String
  }

  @MainActor
  @Observable
  private final class ShownTabs {
    var shownID = "one"
    var split: TabSplitState?
  }

  @MainActor
  private final class TabBuilds {
    var counts: [String: Int] = [:]
  }

  @Suite("Tabs: the split view over kept tabs", .serialized)
  @MainActor
  struct TabsSplitKeptTests {
    private func window(
      _ shown: ShownTabs, _ builds: TabBuilds, width: CGFloat = 900
    ) -> OffscreenWindow<NSView> {
      var context = NativeViewContext()
      context.tabDragTracker = TabDragTracker()
      func report(_ tab: KeptTab, _ context: NativeViewContext) -> String {
        let status =
          context.isTabContentHidden ? "hidden" : context.isActiveTabPane ? "active" : "idle"
        return "\(tab.id) \(status)"
      }
      let content = ObservedTabControl(in: context) {
        TabSplitView(
          ["one", "two", "three"].map(KeptTab.init(id:)), shownID: shown.shownID,
          split: shown.split, actions: TabActions(),
          updateContent: { view, tab, context in
            (view as? NSTextField)?.stringValue = report(tab, context)
          },
          content: { tab, context in
            builds.counts[tab.id, default: 0] += 1
            return NSTextField(labelWithString: report(tab, context))
          })
      }
      return OffscreenWindow(content, width: width, height: 400)
    }

    @Test("Without a split the shown tab is active and the rest stay built out of sight")
    func single() throws {
      let builds = TabBuilds()
      let screen = window(ShownTabs(), builds)
      defer { screen.close() }
      #expect(try screen.shows("one active"))
      #expect(screen.hasHiddenTab("two"))
      #expect(screen.hasHiddenTab("three"))
      #expect(builds.counts == ["one": 1, "two": 1, "three": 1])
    }

    @Test("Splitting, focusing the other pane, unsplitting and switching build no tab again")
    func keepsTabsBuilt() async throws {
      let shown = ShownTabs()
      let builds = TabBuilds()
      let screen = window(shown, builds)
      defer { screen.close() }

      shown.split = TabSplitState(leadingID: "one", trailingID: "two", focused: .leading)
      await screen.settleTasks()
      #expect(try screen.shows("one active"))
      #expect(try screen.shows("two idle"))
      #expect(screen.hasHiddenTab("three"))

      shown.split = TabSplitState(leadingID: "one", trailingID: "two", focused: .trailing)
      shown.shownID = "two"
      await screen.settleTasks()
      #expect(try screen.shows("one idle"))
      #expect(try screen.shows("two active"))

      shown.split = nil
      await screen.settleTasks()
      #expect(screen.hasHiddenTab("one"))
      #expect(try screen.shows("two active"))

      shown.shownID = "three"
      await screen.settleTasks()
      #expect(screen.hasHiddenTab("two"))
      #expect(try screen.shows("three active"))
      #expect(builds.counts == ["one": 1, "two": 1, "three": 1])
    }

    @Test("Too narrow for both panes, the focused pane's tab shows and the other stays built")
    func narrow() throws {
      let shown = ShownTabs()
      shown.shownID = "two"
      shown.split = TabSplitState(leadingID: "one", trailingID: "two", focused: .trailing)
      let builds = TabBuilds()
      let screen = window(shown, builds, width: 500)
      defer { screen.close() }
      #expect(try screen.shows("two active"))
      #expect(screen.hasHiddenTab("one"))
      #expect(builds.counts == ["one": 1, "two": 1, "three": 1])
    }
  }
#endif
