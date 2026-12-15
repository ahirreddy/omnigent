import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
#endif

/// Control-Tab's switcher picks as the web's does: the session after the open one, wrapping.
@Suite("Recent sessions switcher")
struct RecentSessionsSwitcherTests {
  private let rows = ["a", "b", "c"].map { RecentSessionRow(id: $0, title: $0, agent: "Codex") }

  @Test("Control-Tab starts after the open session and Shift before it, wrapping")
  func firstSelection() {
    #expect(RecentSessionsSwitcherState(rows: rows, active: "a", offset: 1)?.selectedID == "b")
    #expect(RecentSessionsSwitcherState(rows: rows, active: "c", offset: 1)?.selectedID == "a")
    #expect(RecentSessionsSwitcherState(rows: rows, active: "a", offset: -1)?.selectedID == "c")
  }

  @Test("Without the open session listed it starts at the first row, or the last with Shift")
  func notListed() {
    #expect(RecentSessionsSwitcherState(rows: rows, active: nil, offset: 1)?.selectedID == "a")
    #expect(RecentSessionsSwitcherState(rows: rows, active: "z", offset: -1)?.selectedID == "c")
    #expect(RecentSessionsSwitcherState(rows: [], active: "a", offset: 1) == nil)
  }

  @Test("Each Tab moves down and Shift-Tab up, wrapping at the ends")
  func steps() throws {
    var state = try #require(RecentSessionsSwitcherState(rows: rows, active: "a", offset: 1))
    state.step(by: 1)
    #expect(state.selectedID == "c")
    state.step(by: 1)
    #expect(state.selectedID == "a")
    state.step(by: -1)
    #expect(state.selectedID == "c")
  }
  @Test("Archiving the selected session moves to the next live session in the held direction")
  func changedList() throws {
    for direction in [-1, 1] {
      var state = try #require(RecentSessionsSwitcherState(rows: rows, active: "a", offset: 1))
      state.keepAvailable(direction: direction) { $0 != "b" }
      #expect(state.selectedID == (direction == 1 ? "c" : "a"))
      state.keepAvailable(direction: direction) { _ in false }
      #expect(state.selectedID == nil)
    }
  }

}

#if os(macOS)
  extension RecentSessionsSwitcherTests {
    @MainActor
    @Test(
      "The switcher fits its window and keeps its heading, session list and wrapped help visible")
    func panelLayout() throws {
      let state = try #require(RecentSessionsSwitcherState(rows: rows, active: "b", offset: 1))
      let switcher = RecentSessionsSwitcherView(state: state, select: { _ in }, commit: {})
      let host = OffscreenWindow(
        NativeStack(alignment: .center, views: [switcher.makeView()]), width: 560, height: 400)
      defer { host.close() }
      let panel = try #require(host.allViews.compactMap { $0 as? RecentSessionsPanel }.first)
      let heading = try #require(
        panel.subviews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityRole()?.rawValue == "AXHeading"
        })
      let help = try #require(
        panel.subviews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == String(localized: RecentSessionsSwitcherView.help)
        })
      let list = try #require(panel.subviews.compactMap { $0 as? NSScrollView }.first)
      #expect(panel.accessibilityIdentifier() == "recent-sessions-switcher")
      #expect(panel.frame.width == 480)
      #expect(list.frame.height == switcher.listHeight)
      let wideHelpHeight = help.frame.height
      host.window.setContentSize(NSSize(width: 180, height: 400))
      host.settle()
      #expect(panel.frame.width == 180)
      #expect(help.frame.height > wideHelpHeight)
      #expect(heading.frame.maxY <= list.frame.minY)
      #expect(list.frame.maxY <= help.frame.minY)
      #expect(panel.bounds.contains(help.frame))
      #expect(panel.bounds.contains(heading.frame))
    }

    @MainActor
    @Test(
      "A long QuickPick reveals the selection and keeps keyboard focus while cycling and wrapping")
    func nativeQuickPick() throws {
      var state = try #require(
        RecentSessionsSwitcherState(
          rows: (0..<80).map {
            RecentSessionRow(id: "row-\($0)", title: "Session \($0)", agent: "Codex")
          }, active: nil, offset: -1))
      let root = RecentSessionsSwitcherView(state: state, select: { _ in }, commit: {}).makeView()
      let host = OffscreenWindow(
        root,
        width: 500, height: 430)
      defer { host.close() }
      let table = try #require(host.allViews.compactMap { $0 as? NSTableView }.first)
      func selected() throws -> RecentSessionButton {
        let index = state.selected
        #expect(table.visibleRect.intersects(table.rect(ofRow: index)))
        let button = try #require(
          table.view(atColumn: 0, row: index, makeIfNecessary: false) as? RecentSessionButton)
        #expect(button.isAccessibilitySelected())
        #expect(button.accessibilityIdentifier() == "recent-session-\(state.rows[index].id)")
        return button
      }
      #expect(table.numberOfRows == 80)
      #expect(host.allViews.compactMap { $0 as? RecentSessionButton }.count < table.numberOfRows)
      let originalResponder = try #require(host.window.firstResponder)
      let last = try selected()
      #expect(last.accessibilityLabel() == "Session 79, Codex")
      state.step(by: 1)
      RecentSessionsSwitcherView(state: state, select: { _ in }, commit: {}).update(
        root, in: .init())
      host.settle()
      let first = try selected()
      #expect(first.accessibilityLabel() == "Session 0, Codex")
      #expect(host.window.firstResponder === originalResponder)
      state.rows[0].title = "Renamed session"
      RecentSessionsSwitcherView(state: state, select: { _ in }, commit: {}).update(
        root, in: .init())
      host.settle()
      #expect(try selected() === first)
      #expect(first.accessibilityLabel() == "Renamed session, Codex")
    }

    @MainActor
    @Test(
      "Hover selects without committing, and mouse and accessibility activate the current session after an archive"
    )
    func nativeActivation() throws {
      var state = try #require(RecentSessionsSwitcherState(rows: rows, active: nil, offset: 1))
      var selections: [String] = []
      var commits: [String] = []
      func view() -> RecentSessionsSwitcherView {
        RecentSessionsSwitcherView(
          state: state,
          select: { index in
            state.selected = index
            selections.append(state.rows[index].id)
          }, commit: { if let id = state.selectedID { commits.append(id) } })
      }
      let root = view().makeView()
      let host = OffscreenWindow(root, width: 420, height: 350)
      defer { host.close() }
      let button = try #require(
        host.allViews.compactMap { $0 as? RecentSessionButton }.first {
          $0.accessibilityIdentifier() == "recent-session-b"
        })
      let area = try #require(
        button.trackingAreas.first { $0.options.contains(.mouseEnteredAndExited) })
      #expect(area.owner === button)
      let enter = unsafe NSEvent.enterExitEvent(
        with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: host.window.windowNumber, context: nil, eventNumber: 1, trackingNumber: 0,
        userData: nil)
      button.mouseEntered(with: try #require(enter))
      #expect(selections.last == "b")
      #expect(commits.isEmpty)
      try host.click(button)
      #expect(commits == ["b"])
      state.keepAvailable(direction: 1) { $0 != "a" }
      view().update(root, in: .init())
      host.settle()
      let retained = try #require(
        host.allViews.compactMap { $0 as? RecentSessionButton }.first {
          $0.accessibilityIdentifier() == "recent-session-b"
        })
      #expect(retained.isAccessibilitySelected())
      #expect(retained.accessibilityPerformPress())
      #expect(commits == ["b", "b"])
    }
  }
#endif
