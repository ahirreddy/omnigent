#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  private struct SwitchedTab: Identifiable {
    let id: String
  }

  /// The shown tab and a value every tab's content takes, changed from the test.
  @MainActor
  @Observable
  private final class TabSwitcher {
    var shown = "a"
    var label = "first"
  }

  /// What each tab's content rendered: how often, and with which value last.
  @MainActor
  private final class TabRenders {
    var counts: [String: Int] = [:]
    var labels: [String: String] = [:]
    var pauses: [String: Int] = [:]
  }

  private let items = ["a", "b"].map(SwitchedTab.init(id:))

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
        items, shownID: switcher.shown,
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
      KeptAliveTabs(items, shownID: switcher.shown) { tab, _ in
        let stack = NativeStack(.vertical, views: [NSTextField(labelWithString: "Tab \(tab.id)")])
        if let view = views[tab.id] { stack.append(view, share: 1) }
        stack.append(NSTextField(string: ""))
        return stack
      }
    }
  }

  /// Each tab retains its own editor and inspector state while receiving new snapshots.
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

  /// Changes the visible tab synchronously so the entire update is inside the measured pass.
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

  /// What switching between two kept tabs costs: showing the views already built, not building,
  /// moving or re-rendering them.
  @MainActor
  @Suite("Switching between kept tabs", .serialized)
  struct KeptAliveTabsSwitchTests {
    init() {
      SystemSideEffects.reset()
    }

    /// The views above `view`, nearest first.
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
      #expect(placed.values.allSatisfy { !$0.isEmpty }, "both tabs' views are in the window")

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

      // The switch comes with new values for every tab, as the window's own re-render does.
      switcher.label = "second"
      switcher.shown = "b"
      await window.settleTasks()
      #expect(renders.counts == ["a": 1, "b": 2], "the tab that hides does not follow")
      #expect(renders.labels == ["a": "first", "b": "second"])

      switcher.label = "third"
      await window.settleTasks()
      #expect(renders.counts == ["a": 1, "b": 3], "a hidden tab does not follow the window")

      switcher.shown = "a"
      await window.settleTasks()
      #expect(renders.counts == ["a": 2, "b": 3])
      #expect(renders.pauses == ["a": 1, "b": 1])
      #expect(renders.labels["a"] == "third", "showing again takes what it missed")
    }

    /// The views a conversation scrolls and types in while its tab is hidden.
    private func hiddenScrollAndTextViews(_ window: OffscreenWindow<NSView>) -> [NSView] {
      return window.allViews.filter { view in
        (view is NSScrollView || view is NSTextView) && view.isHiddenOrHasHiddenAncestor
      }
    }

    /// A hidden conversation follows the pane only once it shows: until then a resize step
    /// lays out its scroll view, composer and rows for nobody.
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
      // The frame that shows it has it at the pane's width, on its last row.
      #expect(frames.map(\.viewport.width) == [820])
      let last = try #require(frames.last)
      #expect(last.lines.last?.text == recorder.settled.lines.last?.text)
      #expect(transcript.frame.width == 820)
    }

    #if DEBUG
      @Test("A switch renders the conversation that shows once and the one that hides not at all")
      func switchingDoesNotRenderTheHiddenConversation() async throws {
        let tabs = ConversationTabs(tabs: [
          ConversationTab(id: "a", rows: TranscriptFixture.turns(6)),
          ConversationTab(id: "b", rows: TranscriptFixture.turns(4)),
        ])
        let window = transcriptScreen(tabs, width: 900, height: 600)
        defer { window.close() }
        try await letTasksRun(window, milliseconds: 300)
        // Each conversation has shown once, so the measured switch is between settled tabs.
        for shown in ["b", "a"] {
          tabs.shown = shown
          try await letTasksRun(window, milliseconds: 300)
        }

        let renders = RenderTally.recording {
          tabs.shown = "b"
          window.settle()
        }
        #expect(renders["screen"] == 1)
        #expect(renders["transcript"] == 1)
        #expect(renders["rows"] == 1)
      }
    #endif
  }
#endif
