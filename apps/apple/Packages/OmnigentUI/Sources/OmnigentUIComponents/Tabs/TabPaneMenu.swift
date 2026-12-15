import Foundation

extension TabsState {
  /// Visible tabs in numbered pane order in a tiled workspace.
  var numberedPanes: [TabItemState] {
    guard split == nil, case .split = paneLayout else { return [] }
    return tabs.filter { $0.paneNumber != nil }
      .sorted { ($0.paneNumber ?? 0) < ($1.paneNumber ?? 0) }
  }
}
