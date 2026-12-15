import CoreGraphics
import Foundation

/// Grip placement and input use the same top-left coordinate space as the workspace panes.
enum WorkspaceDividerLayout: Equatable {
  case classic(Double, hinge: CGRect? = nil)
  case tiled(PaneLayout<String>)
  case terminal(TerminalSplitLayout)

  func grips(in area: CGRect) -> [WorkspaceDividerGeometry] {
    switch self {
    case .classic(let fraction, let hinge):
      let divider = PaneDivider(path: [], axis: .columns, ratio: fraction, area: area)
      return [
        .init(
          divider: divider,
          style: .classic(TabSplitLayout(width: area.width, fraction: fraction, hinge: hinge)))
      ]
    case .tiled(let tree):
      return tree.geometry(in: area).dividers.map { .init(divider: $0, style: .tiled) }
    case .terminal(let tree):
      return tree.geometry(in: area).dividers.map { .init(divider: $0, style: .terminal) }
    }
  }
}

struct WorkspaceDividerGeometry: Equatable {
  let divider: PaneDivider
  enum Style: Equatable {
    case classic(TabSplitLayout)
    case tiled
    case terminal
  }

  let style: Style

  private var classic: TabSplitLayout? {
    if case .classic(let layout) = style { return layout }
    return nil
  }

  var isClassic: Bool { classic != nil }
  var isLocked: Bool { classic?.isAtHinge == true }
  var identifier: String {
    switch style {
    case .classic: "tab-split-divider"
    case .tiled: "tab-tiles-divider"
    case .terminal: "terminal-split-divider"
    }
  }
  var label: String {
    switch style {
    case .classic: String(localized: "Split divider")
    case .tiled: String(localized: "Resize tab panes")
    case .terminal: String(localized: "Resize terminal panes")
    }
  }
  var value: String {
    let percent = divider.ratio * 100
    return "\(Int(isClassic ? percent : percent.rounded())) percent"
  }

  var frame: CGRect {
    let area = divider.area
    let center = classic.map { area.minX + $0.leading + $0.gap / 2 } ?? divider.offset
    let width = isLocked ? TabSplitMetrics.divider : TabSplitMetrics.handle
    return divider.axis == .columns
      ? CGRect(x: center - width / 2, y: area.minY, width: width, height: area.height)
      : CGRect(x: area.minX, y: center - width / 2, width: area.width, height: width)
  }

  func ratio(at point: CGPoint) -> Double {
    isClassic
      ? TabSplitLayout.fraction(at: point.x - divider.area.minX, width: divider.area.width)
      : divider.ratio(at: point)
  }

  func adjusted(_ direction: AdjustmentStep) -> Double {
    let ratio = TabSplitLayout.adjusted(
      divider.ratio, direction: direction, width: isClassic ? divider.area.width : nil)
    return isClassic ? ratio : TerminalSplitLayout.clamped(ratio)
  }
}

/// A tap leaves the panes alone. Only a tracking sequence that published a preview may commit.
struct WorkspaceDividerDrag {
  let start: CGPoint
  private(set) var lastRatio: Double?

  mutating func move(to point: CGPoint, in grip: WorkspaceDividerGeometry) -> Double? {
    guard !grip.isLocked,
      lastRatio != nil || hypot(point.x - start.x, point.y - start.y) >= 1
    else { return nil }
    let ratio = grip.ratio(at: point)
    guard ratio != lastRatio else { return nil }
    lastRatio = ratio
    return ratio
  }

  func finish(at point: CGPoint, in grip: WorkspaceDividerGeometry) -> Double? {
    guard lastRatio != nil, !grip.isLocked else { return nil }
    return grip.ratio(at: point)
  }
}
