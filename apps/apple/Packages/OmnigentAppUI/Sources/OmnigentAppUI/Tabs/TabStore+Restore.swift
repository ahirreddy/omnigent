import Foundation
import OmnigentUIComponents

extension TabStore {
  func load(_ snapshot: TabWindowSnapshot) {
    var seen = Set<String>()
    let unique = snapshot.tabs.filter { seen.insert($0.id).inserted }
    // A primary chat is never reopened: it leaves only with its session.
    dismissedSideChats = snapshot.dismissedSideChats
    closed = Array(snapshot.closed.filter { !$0.content.isPrimaryChat }.suffix(Self.closedLimit))
    split = nil
    layout = nil
    #if os(iOS)
      if let previews {
        let restored = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0.content) })
        for old in tabs where restored[old.id] != old.content { previews.forget(old.id) }
      }
    #endif
    tabs = unique
    if let saved = snapshot.split {
      let trailing = Set(saved.trailingIDs).intersection(seen)
      // A split whose pane lost every tab (it did not decode) restores as one pane.
      if !trailing.isEmpty, trailing.count < unique.count {
        split = Split(
          trailing: trailing, focused: saved.focused, otherSelectedID: saved.otherSelectedID,
          fraction: TabSplitState.clamp(saved.fraction))
      }
    }
    tabs = arranged(unique)
    selectedID = seen.contains(snapshot.selectedID ?? "") ? snapshot.selectedID : nil
    materialized = []
    if let split {
      // The selection must be in the focused pane and the other tab in the other one.
      if selectedID.flatMap(pane(of:)) != split.focused {
        selectedID = firstID(in: split.focused)
      }
      if let other = split.otherSelectedID, pane(of: other) == split.focused.other {
        self.split?.otherSelectedID = other
      } else {
        // Read first: finding the tab reads `split`, which this assignment holds for writing.
        let first = firstID(in: split.focused.other)
        self.split?.otherSelectedID = first
      }
      if let other = self.split?.otherSelectedID { materialized.insert(other) }
    }
    restoreLayout(snapshot.layout, validIDs: seen)
    if selectedID == nil { selectedID = tabs.first?.id }
    if let selectedID { materialized.insert(selectedID) }
  }

  private func restoreLayout(_ saved: PaneLayout<String>?, validIDs: Set<String>) {
    guard var tree = saved, tree.isValid else { return }
    for key in tree.keys where !validIDs.contains(key) {
      guard let remaining = tree.removing(key) else { return }
      tree = remaining
    }
    guard case .split = tree else { return }
    layout = tree
    split = nil
    if !tree.keys.contains(selectedID ?? "") { selectedID = tree.keys.first }
    materialized.formUnion(tree.keys)
  }
}
