#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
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
    var width: CGFloat = 28
    override var intrinsicContentSize: NSSize { CGSize(width: width, height: 28) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow != nil { joined() }
    }
  }

  /// Trailing controls in the native toolbar, with widths differing from the initial estimate.
  private struct TrailingItemsHarness {
    let mounts: ItemMounts
    var trailing = 1
    var secondWidth: CGFloat = 28

    func window(width: CGFloat) async throws -> OffscreenWindow<NSView> {
      let shell = AppShell(
        sidebar: SidebarFixture.state, selection: .constant(nil), searchText: .constant(""),
        actions: SidebarActions(sessions: SessionListActions()),
        tabs: (TabsState(tabs: [TabFixture.tab("a")], selectedID: "a"), TabActions())
      ) { _, context in
        context.titlebarTrailingItems?(trailing)
        context.publishConversationToolbar?(
          ConversationToolbarItems(
            state: ConversationViewState(header: TranscriptFixture.header),
            extras: ConversationExtras(), offersTerminal: false, tabsInTitlebar: true,
            isRegular: true,
            mode: .constant(.chat), showsInspector: .constant(false), showsInfo: .constant(false),
            showShare: {}, titleMenu: { [] }))
        return NSTextField(labelWithString: "detail")
      }
      let screen = titledShell(shell.makeView(), width: width)
      await screen.settleTasks()
      let toolbar = try #require(screen.window.toolbar)
      for (id, width, name) in [
        ("workspace.controls", 28.0, "first"), ("workspace.actions", secondWidth, "second"),
      ] {
        let item = try #require(toolbar.items.first { $0.itemIdentifier.rawValue == id })
        let slot = try #require(item.view as? NativeSlot)
        let view = MountCountingView()
        view.width = width
        view.joined = { mounts.counts[name, default: 0] += 1 }
        slot.content = view
      }
      screen.window.setContentSize(CGSize(width: width, height: 701))
      await screen.settleTasks()
      return screen
    }
  }

  @Suite("The titlebar while the window resizes", .serialized)
  @MainActor
  struct AppShellResizeTests {
    @Test(
      "Moving a split workspace to a smaller display keeps both columns and the tabs in the window")
    func smallerDisplay() async throws {
      let split = TabSplitState(
        leadingID: "one", trailingID: "two", focused: .trailing, fraction: 0.57)
      let chat = NSView()
      let browser = NSView()
      var tabs = TabsState(tabs: [TabFixture.tab("one"), TabFixture.tab("two")], selectedID: "two")
      tabs.split = split
      let shell = AppShell(
        sidebar: SidebarFixture.state, selection: .constant(nil), searchText: .constant(""),
        actions: SidebarActions(sessions: SessionListActions()),
        tabs: (tabs, TabActions())
      ) { _, context in
        TabSplitView(split: split, actions: TabActions()) { side, _ in
          side == .leading ? chat : browser
        }.makeView(in: context)
      }
      let screen = titledShell(shell.makeView(), width: 2_560, height: 1_500)
      defer { screen.close() }
      let toolbar = try #require(screen.window.toolbar)
      let tabsItem = try #require(
        toolbar.items.first { $0.itemIdentifier.rawValue == "workspace.tabs" })
      for width in [1_728, 1_280, 2_560, 1_440] as [CGFloat] {
        screen.window.setContentSize(CGSize(width: width, height: (width * 0.61).rounded()))
        await screen.settleTasks()
        let left = chat.convert(chat.bounds, to: nil)
        let right = browser.convert(browser.bounds, to: nil)
        #expect(left.minX >= AppShellMetrics.sidebarMinWidth)
        #expect(abs(right.maxX - width) < 1)
        #expect(abs(left.maxX - right.minX) <= 1)
        #expect(abs(left.width - (left.width + right.width) * split.fraction) <= 1)
        #expect(tabsItem.isVisible)
      }
    }

    @Test("Growing the titlebar after a sidebar collapse keeps the trailing controls mounted")
    func sidebarKeepsTrailingItems() async throws {
      let mounts = ItemMounts()
      let screen = try await TrailingItemsHarness(mounts: mounts, trailing: 2).window(width: 1_440)
      defer { screen.close() }
      let toolbar = try #require(screen.window.toolbar)
      let strip = try #require(
        toolbar.items.first { $0.itemIdentifier.rawValue == "workspace.tabs" }?.view)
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
      await screen.settleTasks()
      #expect(strip.frame.width > originalWidth)
      #expect(mounts.counts == originalMounts)
      controller.toggleSidebar(nil)
      await screen.settleTasks()
      let restored = await screen.waitUntil(timeout: .seconds(1)) {
        strip.frame.width == originalWidth
      }
      #expect(restored)
      #expect(mounts.counts == originalMounts)
    }

    /// The toolbar lays out at the window's new width before the detail column is measured. A
    /// strip still at its old width then leaves the trailing items too little room on the way
    /// down and too much on the way up, and the toolbar folds a shown item or shows a folded
    /// one for that one pass.
    @Test(
      "A resize step folds no shown trailing item and shows no folded one",
      arguments: [28.0, 820.0])
    func resizeKeepsTrailingItems(secondWidth: CGFloat) async throws {
      let mounts = ItemMounts()
      let screen = try await TrailingItemsHarness(mounts: mounts, secondWidth: secondWidth).window(
        width: 1_100)
      defer { screen.close() }
      let toolbar = try #require(screen.window.toolbar)
      let shownAtRest = toolbar.items.map(\.isVisible)
      let fits = secondWidth == 28
      let actions = try #require(
        toolbar.items.first { $0.itemIdentifier.rawValue == "workspace.actions" })
      #expect(actions.isVisible == fits)
      #expect(
        toolbar.items.first { $0.itemIdentifier.rawValue == "workspace.controls" }?.isVisible
          == true)
      let mountsAtRest = mounts.counts
      let strip = try #require(
        toolbar.items.first { $0.itemIdentifier.rawValue == "workspace.tabs" }?.view)
      let widthAtRest = strip.frame.width

      for width in [1_040, 980, 920, 980, 1_040, 1_100] as [CGFloat] {
        screen.window.setContentSize(CGSize(width: width, height: 700))
        await screen.settleTasks()
        #expect(mounts.counts == mountsAtRest, "at \(width)")
        #expect(toolbar.items.map(\.isVisible) == shownAtRest, "at \(width)")
        #expect(
          strip.frame.width == (fits ? widthAtRest + width - 1_100 : TitlebarMetrics.minimumStrip),
          "at \(width)")
      }
    }
  }
#endif
