#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  private struct KeptTab: Identifiable {
    let id: String
  }

  /// What the window shows, changed from the test.
  @MainActor
  @Observable
  private final class ShownTabs {
    var shownID = "one"
    var split: TabSplitState?
    /// The room the tabs' pages ask the titlebar to keep for their toolbar items.
    @ObservationIgnored var trailingItems: Int?
  }

  /// How often each tab's content was built.
  @MainActor
  private final class TabBuilds {
    var counts: [String: Int] = [:]
  }

  /// The window's tabs stay built through a split: a pane's tab is the tab that showed whole.
  @Suite("Tabs: the split view over kept tabs", .serialized)
  @MainActor
  struct TabsSplitKeptTests {
    private func window(
      _ shown: ShownTabs, _ builds: TabBuilds, width: CGFloat = 900
    ) -> OffscreenWindow<NSView> {
      var context = NativeViewContext()
      context.tabDragTracker = TabDragTracker()
      context.titlebarTrailingItems = { shown.trailingItems = $0 }
      let toolbarItems = ["one": 9, "three": 4]
      func report(_ tab: KeptTab, _ context: NativeViewContext) -> String {
        if let count = toolbarItems[tab.id] { context.titlebarTrailingItems?(count) }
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

    private func reserved(_ items: Int?, _ shown: ShownTabs, in screen: OffscreenWindow<NSView>)
      async -> Bool
    {
      await screen.waitUntil { shown.trailingItems == items }
    }

    @Test("The titlebar keeps room for the focused pane's toolbar items, not the other pane's")
    func focusedPaneReservesTheTitlebar() async throws {
      let shown = ShownTabs()
      let screen = window(shown, TabBuilds())
      defer { screen.close() }
      #expect(await reserved(9, shown, in: screen), "the shown tab's: \(shown.trailingItems ?? -1)")

      // A page with no toolbar items of its own, focused beside the chat: the chat shows none.
      shown.split = TabSplitState(leadingID: "one", trailingID: "two", focused: .trailing)
      shown.shownID = "two"
      #expect(await reserved(nil, shown, in: screen), "the chat's: \(shown.trailingItems ?? -1)")

      shown.split = TabSplitState(leadingID: "one", trailingID: "two", focused: .leading)
      shown.shownID = "one"
      #expect(
        await reserved(9, shown, in: screen), "back in the chat: \(shown.trailingItems ?? -1)")

      // Two pages with items: the focused one's, whichever side it is on.
      shown.split = TabSplitState(leadingID: "one", trailingID: "three", focused: .trailing)
      shown.shownID = "three"
      #expect(
        await reserved(4, shown, in: screen), "the right pane's: \(shown.trailingItems ?? -1)")
      shown.split = TabSplitState(leadingID: "one", trailingID: "three", focused: .leading)
      shown.shownID = "one"
      #expect(await reserved(9, shown, in: screen), "the left pane's: \(shown.trailingItems ?? -1)")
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
