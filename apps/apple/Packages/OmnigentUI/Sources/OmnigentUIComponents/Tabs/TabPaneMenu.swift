import SwiftUI

struct TabPaneMenu: View {
  let tab: TabItemState
  let actions: TabActions

  var body: some View {
    if let splitPane = actions.splitPane {
      Button("Split Right", systemImage: "rectangle.split.2x1") { splitPane(tab.id, .columns) }
      Button("Split Down", systemImage: "rectangle.split.1x2") { splitPane(tab.id, .rows) }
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
