import Foundation
import OmnigentUIComponents

extension TabStore {
  func load(_ snapshot: TabWindowSnapshot) {
    var seen = Set<String>()
    let unique = snapshot.tabs.filter { seen.insert($0.id).inserted }
    // A primary chat is never reopened: it leaves only with its session.
    dismissedSideChats = snapshot.dismissedSideChats
    closed = Array(snapshot.closed.filter { !$0.content.isPrimaryChat }.suffix(Self.closedLimit))
    #if os(iOS)
      if let previews {
        let restored = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0.content) })
        for old in tabs where restored[old.id] != old.content { previews.forget(old.id) }
      }
    #endif
    tabs = unique
    materialized = []
    let previousMode =
      snapshot.alternatePanes.map { !$0.tiling }
      ?? (snapshot.layout != nil || (snapshot.split == nil && tilingEnabled))
    let primary = SavedTabPanes(snapshot, tiling: previousMode)
    if previousMode == tilingEnabled {
      alternatePanes = snapshot.alternatePanes
      restorePanes(primary)
    } else {
      alternatePanes = primary
      restorePanes(snapshot.alternatePanes ?? primary.forMode(tilingEnabled))
    }
  }

  func restorePanes(_ panes: SavedTabPanes) {
    split = nil
    layout = nil
    let seen = Set(tabs.map(\.id))
    if let saved = panes.split {
      let trailing = Set(saved.trailingIDs).intersection(seen)
      // A split whose pane lost every tab (it did not decode) restores as one pane.
      if !trailing.isEmpty, trailing.count < tabs.count {
        split = Split(
          trailing: trailing, focused: saved.focused, otherSelectedID: saved.otherSelectedID,
          fraction: TabSplitState.clamp(saved.fraction))
      }
    }
    tabs = arranged(tabs)
    selectedID = seen.contains(panes.selectedID ?? "") ? panes.selectedID : nil
    if split == nil, selectedID == nil, let other = panes.split?.otherSelectedID,
      seen.contains(other)
    {
      selectedID = other
    }
    if let split {
      // The selection must be in the focused pane and the other tab in the other one.
      if selectedID.flatMap(pane(of:)) != split.focused {
        selectedID = firstID(in: split.focused)
      }
      if let other = split.otherSelectedID, seen.contains(other),
        pane(of: other) == split.focused.other
      {
        self.split?.otherSelectedID = other
      } else {
        // Read first: finding the tab reads `split`, which this assignment holds for writing.
        let first = firstID(in: split.focused.other)
        self.split?.otherSelectedID = first
      }
      if let other = self.split?.otherSelectedID { materialized.insert(other) }
    }
    if tilingEnabled { restoreLayout(panes.layout, validIDs: seen) }
    if selectedID == nil { selectedID = tabs.first?.id }
    if let selectedID { materialized.insert(selectedID) }
  }

  private func restoreLayout(_ saved: PaneLayout<String>?, validIDs: Set<String>) {
    guard var tree = saved, tree.isValid else { return }
    for key in tree.keys where !validIDs.contains(key) {
      guard let remaining = tree.removing(key) else { return }
      tree = remaining
    }
    if case .pane(let survivor) = tree {
      selectedID = survivor
      return
    }
    layout = tree
    split = nil
    if !tree.keys.contains(selectedID ?? "") { selectedID = tree.keys.first }
    materialized.formUnion(tree.keys)
  }
}

/// A mode's focused tab and pane assignments, stored independently of tab membership.
nonisolated struct SavedTabPanes: Codable, Hashable, Sendable {
  var tiling: Bool
  var selectedID: String?
  var split: TabSplitSnapshot?
  var layout: PaneLayout<String>?

  init(_ snapshot: TabWindowSnapshot, tiling: Bool) {
    self.tiling = tiling
    selectedID = snapshot.selectedID
    split = snapshot.split
    layout = snapshot.layout
  }

  /// On the first switch, use the two branches of a tiled layout as left and right tab groups.
  func forMode(_ enabled: Bool) -> Self {
    var next = self
    next.tiling = enabled
    guard !enabled else { return next }
    next.layout = nil
    if layout?.isValid == true, case .split(let axis, let ratio, let left, let right) = layout {
      let onRight = selectedID.map(right.keys.contains) == true
      next.split = TabSplitSnapshot(
        trailingIDs: right.keys, focused: onRight ? .trailing : .leading,
        otherSelectedID: (onRight ? left : right).keys.first,
        fraction: axis == .columns ? ratio : 0.5)
    }
    return next
  }
}
