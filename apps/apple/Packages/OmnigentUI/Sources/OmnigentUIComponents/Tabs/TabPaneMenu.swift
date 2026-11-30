import SwiftUI

struct TabPaneMenu: View {
  let tab: TabItemState
  let actions: TabActions
  let numberedPanes: [TabItemState]

  var body: some View {
    if let splitPane = actions.splitPane {
      Button("Split Right", systemImage: "rectangle.split.2x1") { splitPane(tab.id, .columns) }
      Button("Split Down", systemImage: "rectangle.split.1x2") { splitPane(tab.id, .rows) }
    }
    if !numberedPanes.isEmpty, let show = actions.showTabInPane {
      Menu(tab.paneNumber == nil ? "Show in Pane" : "Swap with Pane") {
        ForEach(numberedPanes) { target in
          if target.id != tab.id, let number = target.paneNumber {
            Button("Pane \(number) · \(target.displayTitle)") { show(tab.id, target.id) }
          }
        }
      }
    }
    if let movePane = actions.movePane, let focused = actions.focusedTabID, focused != tab.id {
      Menu("Move Beside Focused Pane") {
        ForEach(TabPaneEdge.allCases, id: \.self) { edge in
          Button(edge.label) { movePane(tab.id, focused, edge) }
        }
      }
    }
  }
}

extension TabsState {
  /// Visible tabs in numbered pane order in a tiled workspace.
  var numberedPanes: [TabItemState] {
    guard split == nil, case .split = paneLayout else { return [] }
    return tabs.filter { $0.paneNumber != nil }
      .sorted { ($0.paneNumber ?? 0) < ($1.paneNumber ?? 0) }
  }
}
