#if os(macOS)
  import AppKit
  import SwiftUI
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
      var byID: [String: CGSize] = [:]
    }

    private func tabs(_ ids: [String], shown: String = "shown", sizes: Sizes) -> some View {
      KeptAliveTabs(ids.map(Tab.init(id:)), shownID: shown) { tab in
        Color.clear.onGeometryChange(for: CGSize.self) {
          $0.size
        } action: { size in
          sizes.byID[tab.id] = size
        }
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
      let view = NSHostingView(rootView: tabs(["shown"], sizes: sizes))
      layOut(view, at: column)
      // Another session's tabs take over, one kept hidden ahead of the shown one, and the split
      // view lays the column out at its placeholder before its size again.
      view.rootView = tabs(["hidden", "shown"], sizes: sizes)
      layOut(view, at: placeholder)
      layOut(view, at: column)

      #expect(sizes.byID["shown"] == column)
      #expect(sizes.byID["hidden"] == column)
    }

    private struct ToolbarOwnerProbe: View {
      @Environment(\.hostsConversationToolbar) private var tabHostsToolbar
      let record: (Bool) -> Void

      var body: some View {
        Color.clear.onGeometryChange(for: Bool.self) { [tabHostsToolbar] _ in
          tabHostsToolbar
        } action: {
          record($0)
        }
      }
    }

    @Test(arguments: [false, true])
    func onlyStandaloneTabsHostTheConversationToolbar(windowHostsChrome: Bool) {
      _ = NSApplication.shared
      var toolbarOwners: [Bool] = []
      let tabs = KeptAliveTabs([Tab(id: "shown")], shownID: "shown") { _ in
        ToolbarOwnerProbe { toolbarOwners.append($0) }
      }
      let view = NSHostingView(
        rootView: Group {
          if windowHostsChrome { tabs.sessionChrome(nil) } else { tabs }
        })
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
      let view = NSHostingView(rootView: tabs(["hidden", "shown"], sizes: sizes))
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
      let view = NSHostingView(rootView: tabs(["hidden", "shown"], sizes: sizes))
      layOut(view, at: column)

      #expect(sizes.byID["shown"] == column)
      #expect(sizes.byID["hidden"] == column)
    }

    /// A new window's first passes can be smaller than any size the window keeps.
    @Test func aTabMountedHiddenFollowsTheColumnUntilItShows() {
      _ = NSApplication.shared
      let sizes = Sizes()
      let view = NSHostingView(rootView: tabs(["hidden", "shown"], sizes: sizes))
      layOut(view, at: CGSize(width: 600, height: 252))
      layOut(view, at: CGSize(width: 768, height: 716))

      #expect(sizes.byID["hidden"] == CGSize(width: 768, height: 716))
    }

    /// A tab shown during a new window's first passes, then hidden as the window grows.
    @Test func aHiddenTabFollowsTheColumn() {
      _ = NSApplication.shared
      let sizes = Sizes()
      let view = NSHostingView(rootView: tabs(["a", "b"], shown: "a", sizes: sizes))
      layOut(view, at: CGSize(width: 600, height: 304))
      view.rootView = tabs(["a", "b"], shown: "b", sizes: sizes)
      layOut(view, at: CGSize(width: 588, height: 665))

      #expect(sizes.byID["b"] == CGSize(width: 588, height: 665))
      #expect(sizes.byID["a"] == CGSize(width: 588, height: 665))
    }

    /// Content that holds its size while its tab is hidden, as a conversation beside its right
    /// panel does.
    private func held(isHidden: Bool, sizes: Sizes) -> some View {
      Color.clear.onGeometryChange(for: CGSize.self) {
        $0.size
      } action: { size in
        sizes.byID["held"] = size
      }
      .holdsSizeWhileTabHidden()
      .environment(\.isTabContentHidden, isHidden)
    }

    /// The tab's own size still follows the column, so nothing around the content waits for it.
    @Test func heldContentKeepsItsShownSizeWhileHiddenAndTakesTheColumnsWhenShown() {
      _ = NSApplication.shared
      let sizes = Sizes()
      let shown = CGSize(width: 800, height: 600)
      let resized = CGSize(width: 700, height: 500)
      let view = NSHostingView(rootView: held(isHidden: false, sizes: sizes))
      layOut(view, at: shown)
      #expect(sizes.byID["held"] == shown)
      // A pass at the split view's placeholder is not a size to keep.
      layOut(view, at: UnmeasuredMinimum.column)
      #expect(sizes.byID["held"] == UnmeasuredMinimum.column)

      view.rootView = held(isHidden: true, sizes: sizes)
      layOut(view, at: resized)
      #expect(sizes.byID["held"] == shown)

      view.rootView = held(isHidden: false, sizes: sizes)
      layOut(view, at: resized)
      #expect(sizes.byID["held"] == resized)
    }

    /// The width class each tab's content reads, and how often it rendered.
    private final class WidthClasses {
      var byID: [String: LayoutWidth] = [:]
      var renders: [String: Int] = [:]
    }

    private struct WidthClassReader: View {
      let id: String
      let classes: WidthClasses
      @Environment(\.layoutWidth) private var layoutWidth

      var body: some View {
        classes.byID[id] = layoutWidth
        classes.renders[id, default: 0] += 1
        return Color.clear
      }
    }

    private func tabs(shown: String, classes: WidthClasses) -> some View {
      KeptAliveTabs(["a", "b"].map(Tab.init(id:)), shownID: shown) { tab in
        WidthClassReader(id: tab.id, classes: classes)
      }
      .adaptiveLayoutWidth()
    }

    /// The window crosses the compact width while one tab is kept behind the other.
    @Test func aHiddenTabKeepsItsWidthClassAndTakesTheColumnsWhenShown() {
      _ = NSApplication.shared
      let classes = WidthClasses()
      let regular = CGSize(width: 800, height: 600)
      let compact = CGSize(width: 500, height: 600)
      let view = NSHostingView(rootView: tabs(shown: "a", classes: classes))
      layOut(view, at: regular)
      view.rootView = tabs(shown: "b", classes: classes)
      layOut(view, at: regular)
      #expect(classes.byID == ["a": .regular, "b": .regular])

      classes.renders = [:]
      layOut(view, at: compact)
      #expect(classes.byID == ["a": .regular, "b": .compact])
      #expect(classes.renders == ["b": 1])

      view.rootView = tabs(shown: "a", classes: classes)
      layOut(view, at: compact)
      #expect(classes.byID == ["a": .compact, "b": .compact])
    }

    /// A tab opened behind another has no width class of its own to keep.
    @Test func aTabThatNeverShowedFollowsTheColumnsWidthClass() {
      _ = NSApplication.shared
      let classes = WidthClasses()
      let view = NSHostingView(rootView: tabs(shown: "a", classes: classes))
      layOut(view, at: CGSize(width: 800, height: 600))
      layOut(view, at: CGSize(width: 500, height: 600))

      #expect(classes.byID == ["a": .compact, "b": .compact])
    }

    /// A tab opened behind another has no size of its own to keep.
    @Test func heldContentThatNeverShowedFollowsTheColumn() {
      _ = NSApplication.shared
      let sizes = Sizes()
      let view = NSHostingView(rootView: held(isHidden: true, sizes: sizes))
      layOut(view, at: CGSize(width: 600, height: 400))
      layOut(view, at: CGSize(width: 500, height: 300))

      #expect(sizes.byID["held"] == CGSize(width: 500, height: 300))
    }
  }
#endif
