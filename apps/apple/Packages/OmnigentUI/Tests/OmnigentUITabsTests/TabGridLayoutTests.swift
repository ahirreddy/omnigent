import CoreGraphics
import Foundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

struct TabGridLayoutTests {
  @Test(
    "Two columns on iPhone and narrow iPad windows, three in iPad portrait, four in landscape",
    arguments: [
      (CGFloat(402), 2), (507, 2), (834, 3), (1032, 3), (1210, 4), (1376, 4), (2560, 4),
    ])
  func columns(width: CGFloat, expected: Int) {
    #expect(TabGridLayout.columns(width: width) == expected)
  }

  @Test("Cards share the row within the minimum and maximum width")
  func cardWidth() {
    // iPhone keeps its 177-point cards.
    #expect(TabGridLayout.cardWidth(width: 402) == 177)
    // A 13-inch iPad in landscape fills the row with four cards.
    let landscape = TabGridLayout.cardWidth(width: 1376)
    #expect(landscape * 4 + TabGridLayout.spacing * 5 == 1376)
    // A very wide window stops at the maximum and centers the grid.
    #expect(TabGridLayout.cardWidth(width: 2560) == TabGridLayout.maximumCardWidth)
    #expect(TabGridLayout.cardWidth(width: 0) == 0)
  }
}

@Suite("Tab overview search and moves")
@MainActor
struct TabGridOrderTests {
  @Test("Search combines fuzzy title, subtitle, and address matches in strip order")
  func matches() {
    var first = TabFixture.tab("first", .browser)
    first.title = "Résumé guide"
    first.link = URL(string: "https://example.com/design")
    var second = TabFixture.tab("second", .terminal)
    second.subtitle = "Docs/Design/Résumé"
    let state = TabsState(tabs: [first, TabFixture.tab("hidden"), second], selectedID: "hidden")
    #expect(state.overviewTabs(matching: "rsm design").map(\.id) == ["first", "second"])
    #expect(state.overviewTabs(matching: "\n ").count == 3)
    #expect(state.overviewTabs(matching: "absent").isEmpty)
    #expect(state.overviewMoveIndex(for: "first", onto: "second") == 2)
    #expect(state.overviewMoveIndex(for: "second", onto: "first") == 0)
    #expect(state.selectedID == "hidden")
    #if os(iOS)
      var index = TabOverviewSearchIndex()
      index.replaceTabs(state.tabs)
      for query in ["", "rsm design", "Résumé", "terminal", "missing"] {
        #expect(index.matches(query) == state.overviewTabs(matching: query))
      }
      first.title = "Renamed"
      index.replaceTabs([second, first])
      #expect(index.matches("rsm").map(\.id) == ["second"])
      #expect(index.matches("renamed").map(\.id) == ["first"])
    #endif
  }

  @Test(
    "A drop cannot cross pinned tabs, panes, or its primary chat even if a search hid the leader")
  func moveBounds() {
    var leader = TabFixture.tab("primary", isClosable: false)
    leader.groupID = "group"
    leader.leadsGroup = true
    var child = TabFixture.tab("child")
    child.groupID = "group"
    let state = TabsState(
      tabs: [
        TabFixture.tab("pinned", isPinned: true), TabFixture.tab("before"), leader, child,
        TabFixture.tab("other-pane", pane: .trailing),
      ], selectedID: child.id)
    for target in ["pinned", "before", leader.id, child.id, "other-pane", "closed"] {
      #expect(state.overviewMoveIndex(for: child.id, onto: target) == nil)
    }
    #expect(state.overviewMoveIndex(for: leader.id, onto: child.id) == nil)
    #expect(state.overviewMoveIndex(for: leader.id, onto: "before") == 1)
  }
}
