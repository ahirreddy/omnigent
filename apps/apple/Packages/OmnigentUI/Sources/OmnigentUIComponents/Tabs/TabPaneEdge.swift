import CoreGraphics
import Foundation

/// The edge where a tab is inserted relative to another pane.
nonisolated public enum TabPaneEdge: String, CaseIterable, Hashable, Sendable {
  case left, right, above, below

  /// Whether to divide into columns or rows.
  public var axis: TerminalSplitAxis {
    self == .left || self == .right ? .columns : .rows
  }

  /// Place the tab before its neighbor in reading order.
  public var isBefore: Bool { self == .left || self == .above }
  /// The edge name shown in the menu.
  public var label: String { rawValue.capitalized }
}

nonisolated struct TabTileDrop {
  var id: String
  var edge: TabPaneEdge
  var preview: CGRect
  var paneFrame: CGRect

  var isCenter: Bool
  var highlight: CGRect { isCenter ? paneFrame : preview }

  @MainActor func perform(_ source: String, actions: TabActions) -> Bool {
    guard source != id else { return false }
    if isCenter {
      guard let show = actions.showTabInPane else { return false }
      show(source, id)
    } else {
      guard let move = actions.movePane else { return false }
      move(source, id, edge)
    }
    return true
  }

  static func find(in layout: PaneLayout<String>, size: CGSize, at point: CGPoint) -> Self? {
    layout.pane(at: point, in: CGRect(origin: .zero, size: size)).map { target(in: $0, at: point) }
  }

  static func find(in panes: [PaneGeometry<String>.Pane], at point: CGPoint) -> Self? {
    panes.first(where: { $0.frame.contains(point) }).map { target(in: $0, at: point) }
  }

  private static func target(in pane: PaneGeometry<String>.Pane, at point: CGPoint) -> Self {
    let frame = pane.frame
    let horizontal = (point.x - frame.minX) / frame.width
    let vertical = (point.y - frame.minY) / frame.height
    let edge: TabPaneEdge
    if min(horizontal, 1 - horizontal) < min(vertical, 1 - vertical) {
      edge = horizontal < 0.5 ? .left : .right
    } else {
      edge = vertical < 0.5 ? .above : .below
    }
    let side: CGRectEdge
    switch edge {
    case .left: side = .minXEdge
    case .right: side = .maxXEdge
    case .above: side = .minYEdge
    case .below: side = .maxYEdge
    }
    let span = edge.axis == .columns ? frame.width : frame.height
    return Self(
      id: pane.key, edge: edge, preview: frame.divided(atDistance: span / 2, from: side).slice,
      paneFrame: frame,
      isCenter: frame.insetBy(dx: frame.width / 4, dy: frame.height / 4).contains(point))
  }
}
