#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The overview in a window, with its tab operations and dismissals recorded.
  @MainActor
  private struct Overview {
    let spy = TabSpy()
    let dismissals = NativeValue.local(0)
    let screen: InProcessWindow

    init(_ state: TabsState, tablet: Bool = false) async throws {
      let dismissals = dismissals
      let controller = MobileTabOverviewController()
      controller.show(
        .init(state: state, actions: spy.actions, dismiss: { dismissals.value += 1 }),
        environment: NativeViewContext())
      screen = try InProcessWindow(
        controller: controller, width: tablet ? 1024 : 393, height: tablet ? 768 : 852,
        horizontalSizeClass: tablet ? .regular : .compact)
      await screen.settle(.milliseconds(500))
    }

    func collection() throws -> MobileTabGridController {
      try #require(
        screen.views(UICollectionView.self).compactMap { $0.delegate as? MobileTabGridController }
          .first)
    }

    func dismissed() async -> Bool {
      for _ in 0..<40 where dismissals.value < 1 {
        await screen.settle(.milliseconds(50))
      }
      return dismissals.value == 1
    }

    /// Hostless windows don't dispatch keyboard input. Deliver the edit to the field's registered target.
    func search(_ query: String) async throws -> UISearchTextField {
      let field = try #require(screen.views(UISearchTextField.self).first)
      #expect(field.accessibilityIdentifier == "tab-overview-search")
      let target = try #require(field.delegate as? SearchField.Coordinator)
      let selector = #selector(SearchField.Coordinator.edited(_:))
      let registered = field.actions(forTarget: target, forControlEvent: .editingChanged) ?? []
      try #require(registered.contains(NSStringFromSelector(selector)))
      field.text = query
      target.edited(field)
      await screen.settle()
      return field
    }
  }

  @MainActor
  @Suite("The tab overview grid on iPhone and iPad", .serialized)
  struct TabGridOverviewTests {
    private func tabs(_ count: Int) -> TabsState {
      let names = ["one", "two", "three", "four", "five", "six"].prefix(count)
      return TabsState(tabs: names.map { TabFixture.tab($0) }, selectedID: "one")
    }

    @Test(
      "The first layout opens on the selected tab and resizing keeps the reading position",
      arguments: [60, 119])
    func initialCardPosition(index: Int) async throws {
      let tabs = (0..<120).map { TabFixture.tab("tab-\($0)") }
      let selected = tabs[index]
      let state = TabsState(tabs: tabs, selectedID: selected.id)
      let parent = UIViewController()
      let screen = try InProcessWindow(
        controller: parent, width: 930, height: 780, horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let grid = MobileTabGridController(collectionViewLayout: MobileTabGridLayout())
      grid.update(
        MobileTabGrid(
          state: state, matches: tabs, actions: TabActions(), open: { _ in },
          move: { _, _ in false }), environment: NativeViewContext())
      parent.addChild(grid)
      let list = try #require(grid.collectionView)
      list.frame = parent.view.bounds
      parent.view.addSubview(list)
      grid.didMove(toParent: parent)
      defer {
        grid.willMove(toParent: nil)
        list.removeFromSuperview()
        grid.removeFromParent()
      }
      list.setNeedsLayout()
      list.layoutIfNeeded()

      let selectedPath = try #require(grid.source.indexPath(for: selected.id))
      #expect(list.indexPathsForVisibleItems.contains(selectedPath))
      list.scrollToItem(at: IndexPath(item: 0, section: 0), at: .top, animated: false)
      list.frame.size.width = 780
      list.setNeedsLayout()
      list.layoutIfNeeded()
      #expect(list.indexPathsForVisibleItems.contains(IndexPath(item: 0, section: 0)))
      #expect(!list.indexPathsForVisibleItems.contains(selectedPath))
    }

    @Test("the bar under the cards counts the tabs and offers New Tab and Done")
    func bar() async throws {
      let overview = try await Overview(TabFixture.pair)
      defer { overview.screen.close() }
      let shown = overview.screen.identifiers
      for identifier in ["tab-overview-sheet", "tab-overview-new", "tab-overview-done"] {
        #expect(shown.contains(identifier), "\(identifier) is missing")
      }
      #expect(overview.screen.labels.contains("2 Tabs"))
      #expect(overview.spy.calls.isEmpty)
      #expect(overview.dismissals.value < 1)

      let tablet = try await Overview(tabs(5), tablet: true)
      defer { tablet.screen.close() }
      #expect(tablet.screen.labels.contains("5 Tabs"))
    }

    @Test("Typing in the grid search narrows the cards and Done keeps a filtered-out active tab")
    func search() async throws {
      let overview = try await Overview(tabs(3))
      defer { overview.screen.close() }
      _ = try await overview.search("three")
      #expect(overview.screen.labels.contains("1 of 3 Tabs"))
      _ = try await overview.search("absent")
      #expect(overview.screen.labels.contains("0 of 3 Tabs"))
      try await overview.screen.activate("tab-overview-done")
      #expect(await overview.dismissed())
      #expect(overview.spy.calls.isEmpty)
    }

    @Test("Return in a filtered grid opens the first matching tab")
    func submitSearch() async throws {
      let overview = try await Overview(tabs(3))
      defer { overview.screen.close() }
      let field = try await overview.search("three")
      #expect(field.delegate?.textFieldShouldReturn?(field) == true)
      #expect(await overview.dismissed())
      #expect(overview.spy.calls == ["select three"])
    }

    @Test(
      "Native cards open, close, and move tabs without activating their neighbors",
      arguments: [false, true])
    func nativeCards(tablet: Bool) async throws {
      var state = tabs(4)
      state.tabs[0].isClosable = false
      state.tabs[0].paneNumber = 1
      let overview = try await Overview(state, tablet: tablet)
      defer { overview.screen.close() }
      let grid = try overview.collection()
      let first = try #require(
        grid.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? MobileTabGridCell)
      let second = try #require(
        grid.collectionView.cellForItem(at: IndexPath(item: 1, section: 0)) as? MobileTabGridCell)
      let main = try #require(first.accessibilityElements?.first as? UIButton)
      #expect(main.accessibilityIdentifier == "tab-overview-row-one")
      #expect(main.accessibilityLabel?.contains("Pane 1") == true)
      #expect(main.accessibilityTraits.contains(.selected))
      #expect(first.closeButton.isHidden)
      #expect(second.closeButton.bounds.size == CGSize(width: 44, height: 44))
      let moves = try #require(main.accessibilityCustomActions)
      #expect(!moves.contains { $0.name == "Close Tab" || $0.name == "Move Earlier" })
      let later = try #require(moves.first { $0.name == "Move Later" })
      #expect(later.actionHandler?(later) == true)
      second.closeButton.sendActions(for: .primaryActionTriggered)
      #expect(overview.spy.calls == ["move one 1", "close two"])
      #expect(overview.dismissals.value == 0)
      #expect(
        first.bounds.width
          == MobileTabGridLayout.width(in: grid.collectionView))
      let secondMain = try #require(second.accessibilityElements?.first as? UIButton)
      #expect(secondMain.accessibilityActivate())
      #expect(await overview.dismissed())
      #expect(overview.spy.calls.last == "select two")
    }

    @Test("Search reuses the collection and its menu retains the full strip's move indices")
    func nativeFilteredActions() async throws {
      var state = tabs(4)
      state.tabs[0].title = "Match one"
      state.tabs[3].title = "Match four"
      let overview = try await Overview(state)
      defer { overview.screen.close() }
      let grid = try overview.collection()
      #expect(grid.collectionView.allowsFocus && !grid.collectionView.selectionFollowsFocus)
      _ = try await overview.search("match")
      #expect(try overview.collection() === grid)
      #expect(grid.source.snapshot().itemIdentifiers == ["one", "four"])
      let move = try #require(
        grid.accessibleCommands(for: "one").first { $0.title == "Move Later" })
      move.run()
      #expect(overview.spy.calls == ["move one 3"])
      #expect(grid.menu(for: "two") == nil)
      let menu = try #require(grid.menu(for: "four"))
      let commands = menu.children.compactMap { $0 as? UIMenu }.flatMap(\.children)
      #expect(commands.contains { $0.title == "Pin Tab" })
      #expect(
        (commands.first { $0.title == "Close Tabs to the Right" } as? UIAction)?.attributes
          .contains(.disabled)
          == true)
      grid.collectionView(
        grid.collectionView, performPrimaryActionForItemAt: IndexPath(item: 1, section: 0))
      #expect(await overview.dismissed())
      #expect(overview.spy.calls.last == "select four")
    }

    @Test("Reordering accepts one tab from the same strip or overview")
    func dragScope() {
      let scope = UUID()
      let drag = TabReorderDrag(scope: scope, tab: "two")
      #expect(TabReorderDrag.source(in: [drag], scope: scope) == "two")
      #expect(TabReorderDrag.source(in: [drag], scope: UUID()) == nil)
      #expect(TabReorderDrag.source(in: [], scope: scope) == nil)
      #expect(TabReorderDrag.source(in: [drag, drag], scope: scope) == nil)
    }

    @Test("Moving a card forwards the full strip index without selecting or dismissing")
    func move() {
      let spy = TabSpy()
      let grid = TabGridOverview(state: tabs(3), actions: spy.actions) {
        Issue.record("Move dismissed the grid")
      }
      #expect(grid.move("three", onto: "one"))
      #expect(!grid.move("closed", onto: "one"))
      #expect(!grid.move("two", onto: "two"))
      #expect(spy.calls == ["move three 0"])
    }

    @Test("Done goes back to the shown tab without selecting it again, once its zoom ends")
    func done() async throws {
      var state = TabFixture.pair
      state.tabs.append(TabFixture.tab("kept", isClosable: false))
      let overview = try await Overview(state)
      defer { overview.screen.close() }
      #expect(overview.screen.labels.contains("3 Tabs"))
      try await overview.screen.activate("tab-overview-done")
      // While it closes, further presses do nothing.
      try await overview.screen.activate("tab-overview-done")
      #expect(await overview.dismissed())
      #expect(overview.spy.calls.isEmpty)
    }

    @Test("with no tab left to show, Done closes the overview at once")
    func doneWithNoTabs() async throws {
      let overview = try await Overview(TabsState(tabs: [], selectedID: nil))
      defer { overview.screen.close() }
      #expect(overview.screen.labels.contains("0 Tabs"))
      try await overview.screen.activate("tab-overview-done")
      #expect(overview.dismissals.value == 1)
      #expect(overview.spy.calls.isEmpty)
    }

    @Test("a shown tab that is gone from the list leaves Done to close the overview")
    func doneWithAStaleSelection() async throws {
      let overview = try await Overview(
        TabsState(tabs: [TabFixture.tab("one")], selectedID: "closed-elsewhere"))
      defer { overview.screen.close() }
      try await overview.screen.activate("tab-overview-done")
      #expect(overview.dismissals.value == 1)
      #expect(overview.spy.calls.isEmpty)
    }

    @Test("New Tab opens one and closes the overview, with or without a tab to reopen")
    func newTab() async throws {
      let overview = try await Overview(TabsState(tabs: [TabFixture.tab("one")], selectedID: "one"))
      defer { overview.screen.close() }
      #expect(overview.screen.labels.contains("1 Tab"))
      try await overview.screen.activate("tab-overview-new")
      #expect(overview.spy.calls == ["new tab"])
      #expect(overview.dismissals.value == 1)

      var state = TabFixture.pair
      state.recentlyClosed = [TabFixture.tab("gone")]
      let again = try await Overview(state)
      defer { again.screen.close() }
      try await again.screen.activate("tab-overview-new")
      #expect(again.spy.calls == ["new tab"])
      #expect(again.dismissals.value == 1)
    }
  }

  extension TabGridOverviewTests {
    @Test(
      "A filtered grid retains its field and updates live tab actions at both widths",
      arguments: [false, true])
    func liveFilteredGrid(tablet: Bool) async throws {
      var state = tabs(3)
      state.recentlyClosed = [TabFixture.tab("closed")]
      let overview = try await Overview(state, tablet: tablet)
      defer { overview.screen.close() }
      let grid = try overview.collection()
      let field = try await overview.search("absent")
      try #require(field.becomeFirstResponder())
      let start = try #require(field.position(from: field.beginningOfDocument, offset: 3))
      field.selectedTextRange = field.textRange(from: start, to: field.endOfDocument)
      field.setMarkedText("ent", selectedRange: NSRange(location: 2, length: 0))
      try #require(field.markedTextRange != nil)
      #expect(grid.source.snapshot().numberOfItems == 0)
      #expect(overview.screen.views(UIContentUnavailableView.self).count == 1)
      let button = try #require(
        overview.screen.views(UIButton.self).first {
          $0.accessibilityIdentifier == "tab-overview-new"
        })
      let reopen = try #require(button.menu?.children.first as? UIAction)
      #expect(reopen.title == "Reopen Closed Tab" && !button.showsMenuAsPrimaryAction)
      let controller = try #require(overview.screen.controller as? MobileTabOverviewController)
      let next = TabSpy()
      state.tabs[1].title = "Absent earlier"
      controller.show(
        TabGridOverview(state: state, actions: next.actions) { overview.dismissals.value += 1 },
        environment: NativeViewContext())
      await overview.screen.settle()
      #expect(
        overview.screen.views(UISearchTextField.self).first === field && field.isFirstResponder)
      let marked = try #require(field.markedTextRange)
      #expect(field.text(in: marked) == "ent")
      #expect(
        field.text == "absent" && overview.screen.views(UIContentUnavailableView.self).isEmpty)
      #expect(grid.source.snapshot().itemIdentifiers == ["two"])
      #expect(overview.screen.labels.contains("1 of 3 Tabs"))
      let list = try #require(grid.collectionView)
      let frame = list.convert(list.bounds, to: overview.screen.window)
      let fieldFrame = field.convert(field.bounds, to: overview.screen.window)
      let buttonFrame = button.convert(button.bounds, to: overview.screen.window)
      #expect(fieldFrame.maxY <= frame.minY && frame.maxY <= buttonFrame.minY + 1)
      button.sendAction(reopen)
      #expect(
        next.calls == ["reopen"] && overview.spy.calls.isEmpty && overview.dismissals.value == 1)
    }

    @Test("The strip overview switches panes and uses the latest actions when reopened")
    func stripOverviewMenu() async throws {
      let original = TabSpy()
      var state = TabsState(
        tabs: [TabFixture.tab("left", pane: .leading), TabFixture.tab("right", pane: .trailing)],
        selectedID: "right", split: TabSplitState(leadingID: "left", trailingID: "right"))
      state.recentlyClosed = (0..<10).map { TabFixture.tab("closed-\($0)") }
      func menu(_ actions: TabActions, _ spy: TabSpy) -> TabOverviewMenu {
        TabOverviewMenu(state: state, actions: actions) { spy.calls.append("overview") }
      }
      let host = menu(original.actions, original).makeView()
      let stack = NativeStack(.vertical, alignment: .center)
      stack.append(host)
      stack.appendSpace()
      let window = try InProcessWindow(
        view: stack, width: 1024, height: 780, horizontalSizeClass: .regular)
      defer { window.close() }
      let button = try #require(window.views(MobileTabOverviewMenu.Button.self).first)
      #expect(button.accessibilityIdentifier == "tab-overview")
      #expect(button.accessibilityLabel == "Tab overview, 2 tabs")
      #expect(
        button.bounds.size == CGSize(width: TabMetrics.touchTarget, height: TabMetrics.touchTarget))
      #expect(
        button.showsMenuAsPrimaryAction && button.menu?.children.first is UIDeferredMenuElement)
      let groups = button.sections()
      try #require(groups.count == 3)
      let open = groups[0].children.compactMap { $0 as? UIAction }
      #expect(open.map(\.title) == state.tabs.map(\.displayTitle))
      #expect(open.map(\.state) == [.off, .on])
      let commands = groups[1].children.compactMap { $0 as? UIAction }
      #expect(commands.map(\.title) == ["Show All Tabs", "Reopen Closed Tab"])
      #expect(groups[2].title == "Recently Closed" && groups[2].children.count == 8)
      let recent = try #require(groups[2].children.last as? UIAction)
      #expect(recent.accessibilityIdentifier == "reopen-tab-closed-7")
      let latest = TabSpy()
      state.selectedID = "left"
      state.tabs.append(TabFixture.tab("third"))
      host.apply(menu(latest.actions, latest), in: .init())
      await window.settle()
      #expect(window.views(MobileTabOverviewMenu.Button.self).first === button)
      #expect(button.accessibilityLabel == "Tab overview, 3 tabs")
      let selection = button.sections().first?.children.compactMap { ($0 as? UIAction)?.state }
      #expect(selection == [.on, .off, .off])
      for action in [try #require(open.first)] + commands + [recent] { button.sendAction(action) }
      #expect(original.calls.isEmpty)
      #expect(latest.calls == ["select left", "overview", "reopen", "reopen closed-7"])

      host.apply(menu(latest.basicActions, latest), in: .init())
      await window.settle()
      try verifyRestricted(button.sections())
      button.sendAction(recent)
      #expect(latest.calls.count == 4)
    }
    private func verifyRestricted(_ restricted: [UIMenu]) throws {
      try #require(restricted.count == 3)
      #expect(restricted[1].children.map(\.title) == ["Show All Tabs"])
      #expect(
        restricted[2].children.allSatisfy {
          ($0 as? UIAction)?.attributes.contains(.disabled) == true
        })
    }
  }

#endif
