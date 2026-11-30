import CoreGraphics
public import OmnigentUIComponents

extension TabStore {
  /// The numbered panes, independent of the tab selected in an unsplit workspace.
  var splitLayout: PaneLayout<String>? {
    guard tilingEnabled else { return nil }
    if let layout { return layout }
    if let state = splitState, let left = state.leadingID, let right = state.trailingID {
      return .split(
        axis: .columns, ratio: PaneLayout<String>.clamped(state.fraction),
        first: .pane(left), second: .pane(right))
    }
    return nil
  }

  /// Promote the original two-pane view when the user starts tiling its tabs.
  var currentLayout: PaneLayout<String>? {
    tilingEnabled ? (splitLayout ?? selectedID.map { .pane($0) }) : nil
  }

  /// Apply an arrangement only while its panes still belong to this view.
  func arrangePanes(_ tree: PaneLayout<String>, focus: String) {
    guard tilingEnabled, tree.isValid, Set(tree.keys) == visibleIDs, visibleIDs.contains(focus)
    else { return }
    setLayout(tree, focus: focus)
  }

  /// Start an empty pane so the user can choose its content.
  public func splitPane(_ id: String, axis: TerminalSplitAxis) {
    guard tilingEnabled, tab(id) != nil else { return }
    select(id)
    guard let tree = currentLayout else { return }
    let partner = open(.newTab, select: false)
    setLayout(tree.splitting(id, with: partner.id, axis: axis), focus: partner.id)
  }

  /// Move an open tab to an edge of another pane, collapsing its old position.
  public func movePane(_ id: String, beside anchor: String, edge: TabPaneEdge) {
    guard id != anchor, tab(id) != nil, let tree = currentLayout,
      tree.keys.contains(anchor), let rest = tree.removing(id)
    else { return }
    setLayout(rest.splitting(anchor, with: id, axis: edge.axis, before: edge.isBefore), focus: id)
  }

  /// Drop a tab into a pane. Two visible tabs exchange places.
  func showTab(_ id: String, inPane target: String) {
    guard id != target, tab(id) != nil, let tree = currentLayout,
      tree.keys.contains(target)
    else { return }
    let next = tree.keys.contains(id) ? tree.swapping(id, target) : tree.replacing(target, with: id)
    setLayout(next, focus: id)
  }

  /// Remove a pane while keeping its tab open.
  func hidePane(_ id: String) {
    guard let tree = currentLayout, tree.keys.contains(id), let remaining = tree.removing(id)
    else { return }
    setLayout(remaining, focus: remaining.focus(retaining: selectedID ?? id, from: tree))
  }

  /// The adjacent visible tab in pane-number order, wrapping at either end.
  func adjacentPane(to id: String, toward direction: TabPane) -> String? {
    guard let keys = layout?.keys, let index = keys.firstIndex(of: id) else { return nil }
    let step = direction == .trailing ? 1 : -1
    return keys[(index + step + keys.count) % keys.count]
  }

  /// Close the visible tab, or just its pane when the session owns the tab.
  func requestClosePane(_ id: String) {
    guard let tree = currentLayout, tree.keys.count > 1, tree.keys.contains(id) else { return }
    if canClose(id) { requestClose(id) } else { hidePane(id) }
  }

  /// Save the divider ratio at a path in the split tree.
  public func resizePane(at path: [Int], to ratio: Double) {
    guard let layout else { return }
    self.layout = layout.resizing(at: path, to: ratio)
    changed()
  }

  private func setLayout(_ tree: PaneLayout<String>, focus: String) {
    joinTabGroups()
    layout = tree.keys.count > 1 ? tree : nil
    selectedID = focus
    materialized.formUnion(tree.keys)
    changed()
  }
}

extension PaneLayout where Key == String {
  /// Keep the focused pane, or focus the pane that expanded under its old center.
  func focus(retaining key: String, from previous: Self) -> String {
    if case .pane(let only) = self { return only }
    let survivors = keys
    if survivors.contains(key) { return key }
    let area = CGRect(x: 0, y: 0, width: 1, height: 1)
    guard let old = previous.geometry(in: area).panes.first(where: { $0.key == key }) else {
      return survivors[0]
    }
    let center = CGPoint(x: old.frame.midX, y: old.frame.midY)
    return geometry(in: area).panes.first { $0.frame.contains(center) }?.key ?? survivors[0]
  }
}
