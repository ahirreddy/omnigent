#if os(iOS)
  import CoreGraphics
  import OmnigentViewTesting
  import QuartzCore
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Observable
  private final class StripState {
    var tabs: TabsState

    init(count: Int) {
      let items = (0..<count).map { TabFixture.tab("item-\($0)", .terminal, isPinned: $0 < 2) }
      tabs = TabsState(tabs: items, selectedID: "item-2")
    }
  }

  @MainActor
  @Suite("Scrolling touch tab strip", .serialized)
  struct MobileTabStripTests {
    @Test("Many tabs reuse visible cells and reveal a new selection", arguments: [393, 1024])
    func revealsSelection(width: Int) async throws {
      let model = StripState(count: 160)
      let spy = TabSpy()
      let screen = try InProcessWindow(
        view: strip(model: model, actions: spy.actions), width: CGFloat(width),
        horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let lists = screen.views(MobileTabStripList.self)
      let pinned = try #require(lists.first { !$0.isScrollEnabled })
      let scrolling = try #require(lists.first { $0.isScrollEnabled })
      #expect(pinned.numberOfItems(inSection: 0) == 2)
      #expect(scrolling.numberOfItems(inSection: 0) == 158)
      #expect((1...12).contains(scrolling.visibleCells.count))
      #expect(scrolling.indexPathsForVisibleItems.contains(IndexPath(item: 0, section: 0)))

      let fade = try #require(scrolling.layer.mask as? CAGradientLayer)
      #expect((fade.colors as? [CGColor])?.first?.alpha == 1)
      #expect((fade.colors as? [CGColor])?.last?.alpha == 0)
      model.tabs.selectedID = "item-159"
      let last = IndexPath(item: 157, section: 0)
      await screen.settle()
      let cell = try #require(scrolling.cellForItem(at: last))
      #expect(scrolling.indexPathsForVisibleItems.contains(last))
      #expect(cell.bounds.width == TabMetrics.selectedWidth)
      #expect(scrolling.layer.mask === fade)
      #expect((fade.colors as? [CGColor])?.first?.alpha == 0)
      #expect((fade.colors as? [CGColor])?.last?.alpha == 1)
      #expect(pinned.contentOffset.x == 0)
      #expect(scrolling.visibleCells.count < 12)

      try await screen.activate(TabCloseButton.identifier("item-159"))
      #expect(spy.calls == ["close item-159"])
      try await screen.activate("tab-terminal-item-158")
      #expect(spy.calls.last == "select item-158")

      scrolling.setContentOffset(.zero, animated: false)
      model.tabs.tabs[159].status = .needsYou
      await screen.settle()
      #expect(scrolling.contentOffset.x == 0)
      #expect(screen.views(MobileTabStripList.self).contains { $0 === scrolling })
    }

    @Test("Pinning and unpinning retain the scrolling collection and its drag scope")
    func pinnedRail() async throws {
      let model = StripState(count: 10)
      let screen = try InProcessWindow(
        view: strip(model: model, actions: TabActions()), width: 480,
        horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let container = try #require(screen.views(MobileTabStripSectionView.self).first)
      let lists = screen.views(MobileTabStripList.self)
      let pinned = try #require(lists.first { !$0.isScrollEnabled })
      let scrolling = try #require(lists.first { $0.isScrollEnabled })
      let initial = scrolling.frame
      let scope = try #require(scrolling.group?.scope)
      #expect(pinned.frame.maxX < initial.minX && pinned.group?.scope == scope)
      model.tabs.tabs[0].isPinned = false
      model.tabs.tabs[1].isPinned = false
      await screen.settle()
      #expect(screen.views(MobileTabStripList.self).count == 1)
      #expect(scrolling.superview === container && scrolling.frame.width > initial.width)
      #expect(scrolling.group?.scope == scope && scrolling.numberOfItems(inSection: 0) == 10)
      model.tabs.tabs[2].isPinned = true
      await screen.settle()
      let restored = try #require(
        screen.views(MobileTabStripList.self).first { !$0.isScrollEnabled })
      #expect(restored.group?.scope == scope && restored.frame.width == TabMetrics.pinnedWidth)
      #expect(scrolling.superview === container && scrolling.numberOfItems(inSection: 0) == 9)
    }

    @Test("Resizing an existing strip recomputes the visible tab widths")
    func resize() async throws {
      let model = StripState(count: 6)
      let screen = try InProcessWindow(
        view: strip(model: model, actions: TabActions()), width: 1024,
        horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let list = try #require(screen.views(MobileTabStripList.self).first { $0.isScrollEnabled })
      let first = IndexPath(item: 0, section: 0)
      let initial = try #require(list.cellForItem(at: first)).bounds.width
      screen.window.frame.size.width = 450
      await screen.settle()
      let resized = try #require(list.cellForItem(at: first))
      #expect(resized.bounds.width < initial)
      #expect(resized.bounds.width == TabMetrics.selectedWidth)
      #expect(resized.contentView.bounds.width == resized.bounds.width)
    }

    @Test("The native tab keeps selection, mode, close and reordering as separate actions")
    func nativeControls() async throws {
      let model = StripState(count: 12)
      model.tabs.tabs[0].agentControl = .active
      model.tabs.tabs[2].viewMode = .chat
      model.tabs.tabs[3].paneNumber = 2
      model.tabs.tabs[3].status = .unread
      model.tabs.tabs[3].isPlayingAudio = true
      let spy = TabSpy()
      let screen = try InProcessWindow(
        view: strip(model: model, actions: spy.actions), width: 1024,
        horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let list = try #require(screen.views(MobileTabStripList.self).first { $0.isScrollEnabled })
      let background = IndexPath(item: 1, section: 0)
      let cell = try #require(list.cellForItem(at: background) as? MobileTabStripCell)
      #expect(cell.contentConfiguration == nil)
      #expect(
        try screen.element("tab-terminal-item-0").accessibilityLabel?.contains(
          "Agent is controlling") == true)
      let face = try #require(screen.element("tab-terminal-item-3") as? UIButton)
      #expect(face.accessibilityValue?.contains("Shown") == true)
      #expect(face.accessibilityValue?.contains("Unread") == true)
      #expect(face.accessibilityValue?.contains("Playing audio") == true)
      #expect(!screen.identifiers.contains("tab-close-item-3"))
      try await checkLateControls(in: list, cell: cell, screen: screen, model: model)
      try await screen.activate("tab-view-mode-terminal")
      try await screen.activate("tab-terminal-item-3")
      let pin = try #require(face.accessibilityCustomActions?.first { $0.name == "Pin Tab" })
      let invoke = try #require(pin.actionHandler)
      #expect(invoke(pin))
      #expect(
        spy.calls == ["close item-3", "view item-2 terminal", "select item-3", "pin item-3 true"])
      let scope = try #require(list.group?.scope)
      let local = TabReorderDrag(scope: scope, tab: "item-2").dragItem()
      #expect(list.acceptedDrop([local], at: background)?.target == "item-3")
      #expect(
        list.acceptedDrop([TabReorderDrag(scope: UUID(), tab: "item-2").dragItem()], at: background)
          == nil)
      #expect(
        list.acceptedDrop([TabReorderDrag(scope: scope, tab: "item-0").dragItem()], at: background)
          == nil)
    }

    private func checkLateControls(
      in list: MobileTabStripList, cell: MobileTabStripCell, screen: InProcessWindow,
      model: StripState
    ) async throws {
      #expect(
        !cell.contentView.subviews.contains { $0.accessibilityIdentifier == "tab-close-item-3" })
      cell.setHovered(true)
      let close = try #require(screen.element("tab-close-item-3") as? UIButton)
      try await screen.activate("tab-close-item-3")
      cell.setHovered(false)
      #expect(close.isHidden)
      cell.setHovered(true)
      #expect(try screen.element("tab-close-item-3") === close)
      cell.setHovered(false)
      let plain = try #require(list.cellForItem(at: IndexPath(item: 2, section: 0)))
      #expect(plain.contentView.subviews.compactMap { $0 as? MobileTabStripMarks }.isEmpty)
      model.tabs.tabs[4].status = .running
      await screen.settle()
      let status = try #require(
        plain.contentView.subviews.compactMap { $0 as? MobileTabStripMarks }.first)
      #expect(!status.isHidden)
      model.tabs.tabs[4].status = .none
      await screen.settle()
      #expect(status.isHidden)
    }

    @Test("RTL tab controls mirror the pinned marks and actions follow a recycled cell")
    func mirroredFaces() async throws {
      let model = StripState(count: 160)
      model.tabs.tabs[2].viewMode = .chat
      let spy = TabSpy()
      let screen = try InProcessWindow(
        view: strip(model: model, actions: spy.actions, rtl: true),
        width: 1024, horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let lists = screen.views(MobileTabStripList.self)
      let pinned = try #require(lists.first { !$0.isScrollEnabled })
      let list = try #require(lists.first { $0.isScrollEnabled })
      #expect(list.frame.maxX < pinned.frame.minX)
      let icon = try #require(
        (pinned.cellForItem(at: IndexPath(item: 0, section: 0)) as? MobileTabStripCell)?.contentView
          .subviews.compactMap { $0 as? MobileTabIcon }.first)
      #expect(icon.subviews.count == 1)
      model.tabs.tabs[0].status = .needsYou
      model.tabs.tabs[0].profileColor = .purple
      model.tabs.tabs[0].agentControl = .active
      await screen.settle()
      let dots = icon.subviews.filter { !($0 is UIImageView) }.sorted {
        $0.frame.midY < $1.frame.midY
      }
      let badge = try #require(
        icon.subviews.compactMap { $0 as? UIImageView }.first { $0.layer.cornerRadius > 0 })
      try #require(dots.count == 2)
      #expect(dots.allSatisfy { !$0.isHidden && $0.frame.midX < icon.bounds.midX })
      #expect(!badge.isHidden && badge.image != nil && badge.frame.midX > icon.bounds.midX)
      let close = try #require(screen.element("tab-close-item-2") as? UIButton)
      let mode = try #require(screen.element("tab-view-mode-chat") as? UIButton)
      #expect(
        close.convert(close.bounds, to: screen.window).midX
          < mode.convert(mode.bounds, to: screen.window).midX)
      model.tabs.tabs[0].status = .none
      model.tabs.tabs[0].agentControl = nil
      model.tabs.tabs[0].profileColor = nil
      await screen.settle()
      #expect(dots.allSatisfy(\.isHidden) && badge.isHidden)
      try await checkReusedAction(in: list, screen: screen, spy: spy)
    }

    private func checkReusedAction(
      in list: MobileTabStripList, screen: InProcessWindow, spy: TabSpy
    ) async throws {
      var original: [ObjectIdentifier: (String, UIAccessibilityCustomAction)] = [:]
      for cell in list.visibleCells {
        guard let face = cell.accessibilityElements?.first as? UIButton,
          let id = face.accessibilityIdentifier,
          let action = face.accessibilityCustomActions?.first(where: { $0.name == "Pin Tab" })
        else { continue }
        original[ObjectIdentifier(cell)] = (id, action)
      }
      try #require(!original.isEmpty)
      for index in [22, 45, 80, 110] {
        list.scrollToItem(
          at: IndexPath(item: index, section: 0), at: .centeredHorizontally, animated: false)
        await screen.settle()
        for cell in list.visibleCells {
          guard let held = original[ObjectIdentifier(cell)],
            let face = cell.accessibilityElements?.first as? UIButton,
            let id = face.accessibilityIdentifier, id != held.0
          else { continue }
          let stale = try #require(held.1.actionHandler)
          #expect(!stale(held.1))
          #expect(face.accessibilityActivate())
          #expect(spy.calls == ["select " + id.replacingOccurrences(of: "tab-terminal-", with: "")])
          return
        }
      }
      Issue.record("The collection did not recycle one of the original visible tabs")
    }

    private func strip(model: StripState, actions: TabActions, rtl: Bool = false) -> UIView {
      var context = NativeViewContext()
      context.layoutDirection = rtl ? .rightToLeft : .leftToRight
      return ObservedTabControl(in: context) {
        TabStrip(state: model.tabs, actions: actions, includesControls: false)
      }
    }
  }
#endif
