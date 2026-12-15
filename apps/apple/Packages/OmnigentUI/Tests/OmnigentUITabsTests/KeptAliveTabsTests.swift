#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  /// Hidden tabs take the column's size. The split view lays its column out at a placeholder
  /// minimum while it sizes it; a hidden tab then must not freeze there, or at any other size than
  /// the column's, or its right panel's constraint passes never settle.
  @MainActor
  @Suite("Kept-alive tabs")
  struct KeptAliveTabsTests {
    private struct Tab: Identifiable {
      let id: String
    }

    /// The size each tab's content was laid out at.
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

    /// The placeholder pass can keep the column's width and take only the minimum height.
    @Test(arguments: [
      UnmeasuredMinimum.column, CGSize(width: 800, height: UnmeasuredMinimum.column.height),
    ])
    func aTabMountedDuringAPlaceholderPassTakesTheColumnsSize(placeholder: CGSize) {
      _ = NSApplication.shared
      let sizes = Sizes()
      let column = CGSize(width: 800, height: 600)
      let view = tabs(["shown"], sizes: sizes).makeView()
      layOut(view, at: column)
      // Another session's tabs take over, one kept hidden ahead of the shown one, and the split
      // view lays the column out at its placeholder before its size again.
      tabs(["hidden", "shown"], sizes: sizes).update(view, in: .init())
      layOut(view, at: placeholder)
      layOut(view, at: column)

      #expect(sizes.byID["shown"] == column)
      #expect(sizes.byID["hidden"] == column)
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

    /// A new window's column is at the placeholder first, where nothing has to be built twice.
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

    /// A column never laid out at the placeholder, however little taller than it.
    @Test(arguments: [
      CGSize(width: 800, height: 600),
      CGSize(width: 800, height: UnmeasuredMinimum.column.height + 1),
    ])
    func tabsAreBuiltInAColumnThatOpensAtItsSize(column: CGSize) {
      _ = NSApplication.shared
      let sizes = Sizes()
      let view = tabs(["hidden", "shown"], sizes: sizes).makeView()
      layOut(view, at: column)

      #expect(sizes.byID["shown"] == column)
      #expect(sizes.byID["hidden"] == column)
    }

    /// A new window's first passes can be smaller than any size the window keeps.
    @Test func aTabMountedHiddenFollowsTheColumnUntilItShows() {
      _ = NSApplication.shared
      let sizes = Sizes()
      let view = tabs(["hidden", "shown"], sizes: sizes).makeView()
      layOut(view, at: CGSize(width: 600, height: 252))
      layOut(view, at: CGSize(width: 768, height: 716))

      #expect(sizes.byID["hidden"] == CGSize(width: 768, height: 716))
    }

    /// A tab shown during a new window's first passes, then hidden as the window grows.
    @Test func aHiddenTabFollowsTheColumn() {
      _ = NSApplication.shared
      let sizes = Sizes()
      let view = tabs(["a", "b"], shown: "a", sizes: sizes).makeView()
      layOut(view, at: CGSize(width: 600, height: 304))
      tabs(["a", "b"], shown: "b", sizes: sizes).update(view, in: .init())
      layOut(view, at: CGSize(width: 588, height: 665))

      #expect(sizes.byID["b"] == CGSize(width: 588, height: 665))
      #expect(sizes.byID["a"] == CGSize(width: 588, height: 665))
    }

    /// Content that holds its size while its tab is hidden, as a conversation beside its right
    /// panel does.
    private func held(isHidden: Bool, sizes: Sizes) -> KeptAliveTabs<Tab> {
      tabs(["held", "other"], shown: isHidden ? "other" : "held", sizes: sizes)
    }

    /// The tab's own size still follows the column, so nothing around the content waits for it.
    @Test func heldContentKeepsItsShownSizeWhileHiddenAndTakesTheColumnsWhenShown() {
      _ = NSApplication.shared
      let sizes = Sizes()
      let shown = CGSize(width: 800, height: 600)
      let resized = CGSize(width: 700, height: 500)
      let view = held(isHidden: false, sizes: sizes).makeView()
      layOut(view, at: shown)
      #expect(sizes.views["held"]?.frame.size == shown)
      // A pass at the split view's placeholder is not a size to keep.
      layOut(view, at: UnmeasuredMinimum.column)
      #expect(sizes.views["held"]?.frame.size == UnmeasuredMinimum.column)

      held(isHidden: true, sizes: sizes).update(view, in: .init())
      layOut(view, at: resized)
      #expect(sizes.views["held"]?.frame.size == shown)

      held(isHidden: false, sizes: sizes).update(view, in: .init())
      layOut(view, at: resized)
      #expect(sizes.views["held"]?.frame.size == resized)
    }

    /// The width class each tab's content reads, and how often it rendered.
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

    /// The window crosses the compact width while one tab is kept behind the other.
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

    /// A tab opened behind another has no width class of its own to keep.
    @Test func aTabThatNeverShowedFollowsTheColumnsWidthClass() {
      _ = NSApplication.shared
      let classes = WidthClasses()
      let view = tabs(shown: "a", classes: classes).makeView()
      layOut(view, at: CGSize(width: 800, height: 600))
      var context = NativeViewContext()
      context.layoutWidth = .compact
      tabs(shown: "a", classes: classes).update(view, in: context)
      layOut(view, at: CGSize(width: 500, height: 600))

      #expect(classes.byID == ["a": .compact, "b": .compact])
    }

    /// A tab opened behind another has no size of its own to keep.
    @Test func heldContentThatNeverShowedFollowsTheColumn() {
      _ = NSApplication.shared
      let sizes = Sizes()
      let view = held(isHidden: true, sizes: sizes).makeView()
      layOut(view, at: CGSize(width: 600, height: 400))
      layOut(view, at: CGSize(width: 500, height: 300))

      #expect(sizes.views["held"]?.frame.size == CGSize(width: 500, height: 300))
    }
  }
#endif
