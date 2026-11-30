#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// How often the toolbar put each trailing item's view into the window.
  @MainActor
  private final class ItemMounts {
    var counts: [String: Int] = [:]
  }

  /// A view that counts each time it joins a window: the toolbar takes a folded item's view out
  /// and puts a shown one's in.
  private final class MountCountingView: NSView {
    var joined: () -> Void = {}

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow != nil { joined() }
    }
  }

  private struct MountCounter: NSViewRepresentable {
    let name: String
    let mounts: ItemMounts

    func makeNSView(context: Context) -> MountCountingView {
      let view = MountCountingView()
      view.joined = { [mounts, name] in mounts.counts[name, default: 0] += 1 }
      return view
    }

    func updateNSView(_ view: MountCountingView, context: Context) {}
  }

  /// A shell with two trailing controls whose actual widths can differ from the page's estimate.
  private struct TrailingItemsHarness: View {
    let mounts: ItemMounts
    var trailing = 1
    var secondWidth: CGFloat = 28

    var body: some View {
      AppShell(
        sidebar: SidebarFixture.state, selection: .constant(nil), searchText: .constant(""),
        actions: SidebarActions(sessions: SessionListActions()),
        tabs: (TabsState(tabs: [TabFixture.tab("a")], selectedID: "a"), TabActions())
      ) { _ in
        Text("detail")
          .preference(key: TitlebarTrailingItems.self, value: trailing)
          .toolbar {
            ForEach(["first", "second"], id: \.self) { name in
              ToolbarItem(placement: .primaryAction) {
                MountCounter(name: name, mounts: mounts)
                  .frame(width: name == "second" ? secondWidth : 28, height: 28)
              }
            }
          }
      }
    }
  }

  @Suite("The titlebar while the window resizes", .serialized)
  @MainActor
  struct AppShellResizeTests {
    func titledShell(_ view: some View, width: CGFloat) -> OffscreenWindow<AnyView> {
      let screen = OffscreenWindow(AnyView(view), width: width, height: 700)
      screen.window.contentView = nil
      screen.window.styleMask = [.titled, .resizable, .fullSizeContentView]
      screen.host.sceneBridgingOptions = [.toolbars, .title]
      screen.window.contentView = screen.host
      screen.settle(0.5)
      // The toolbar places its items in the first pass after the window has them. A taller
      // window leaves the strip as it is.
      screen.window.setContentSize(CGSize(width: width, height: 701))
      screen.settle(0.5)
      return screen
    }

    @Test("Growing the titlebar after a sidebar collapse keeps the trailing controls mounted")
    func sidebarKeepsTrailingItems() throws {
      let mounts = ItemMounts()
      let screen = titledShell(TrailingItemsHarness(mounts: mounts, trailing: 2), width: 1_440)
      defer { screen.close() }
      let toolbar = try #require(screen.window.toolbar)
      let strip = try #require(toolbar.items.first?.view)
      let originalWidth = strip.frame.width
      let originalMounts = mounts.counts
      #expect(originalMounts.keys.sorted() == ["first", "second"])
      func findSplit(_ view: NSView) -> NSSplitViewController? {
        if let split = view as? NSSplitView,
          let controller = split.delegate as? NSSplitViewController,
          controller.splitViewItems.contains(where: { $0.behavior == .sidebar })
        {
          return controller
        }
        return view.subviews.lazy.compactMap(findSplit).first
      }
      let controller = try #require(findSplit(screen.host))
      controller.toggleSidebar(nil)
      screen.settle(0.5)
      #expect(strip.frame.width > originalWidth)
      #expect(mounts.counts == originalMounts)
      controller.toggleSidebar(nil)
      screen.settle(0.5)
      #expect(strip.frame.width == originalWidth)
      #expect(mounts.counts == originalMounts)
    }

    /// The toolbar lays out at the window's new width before the detail column is measured. A
    /// strip still at its old width then leaves the trailing items too little room on the way
    /// down and too much on the way up, and the toolbar folds a shown item or shows a folded
    /// one for that one pass.
    @Test(
      "A resize step folds no shown trailing item and shows no folded one",
      arguments: [28.0, 820.0])
    func resizeKeepsTrailingItems(secondWidth: CGFloat) throws {
      let mounts = ItemMounts()
      let screen = titledShell(
        TrailingItemsHarness(mounts: mounts, secondWidth: secondWidth), width: 1_100)
      defer { screen.close() }
      let toolbar = try #require(screen.window.toolbar)
      let shownAtRest = toolbar.items.map(\.isVisible)
      let fits = secondWidth == 28
      #expect(shownAtRest == [true, true, true, true, fits])
      let mountsAtRest = mounts.counts
      let strip = try #require(toolbar.items.first?.view)
      let widthAtRest = strip.frame.width

      for width in [1_040, 980, 920, 980, 1_040, 1_100] as [CGFloat] {
        screen.window.setContentSize(CGSize(width: width, height: 700))
        screen.settle(0.3)
        #expect(mounts.counts == mountsAtRest, "at \(width)")
        #expect(toolbar.items.map(\.isVisible) == shownAtRest, "at \(width)")
        #expect(
          strip.frame.width == (fits ? widthAtRest + width - 1_100 : TitlebarMetrics.minimumStrip),
          "at \(width)")
      }
    }
  }
#endif
