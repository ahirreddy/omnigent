public import CoreGraphics

/// A recursive workspace layout keyed by the content of each pane.
nonisolated public indirect enum PaneLayout<Key: Hashable & Codable & Sendable>: Hashable, Codable,
  Sendable
{
  /// One pane.
  case pane(Key)
  /// Two subtrees; `ratio` is the first one's share of the area.
  case split(axis: TerminalSplitAxis, ratio: Double, first: Self, second: Self)

  /// Neither side of a split shrinks below a quarter of its parent.
  public static var minimumRatio: Double { 0.25 }
  /// Nor grows past three quarters.
  public static var maximumRatio: Double { 0.75 }

  /// `ratio` within the allowed range; a ratio that is not a number (a zero-size area) is 0.5.
  public static func clamped(_ ratio: Double) -> Double {
    guard ratio.isFinite else { return 0.5 }
    return min(maximumRatio, max(minimumRatio, ratio))
  }

  /// The panes in reading order: left to right, top to bottom.
  public var keys: [Key] {
    switch self {
    case .pane(let key): [key]
    case .split(_, _, let first, let second): first.keys + second.keys
    }
  }

  /// Position labels shared by the tab strip, pane headers and layout editor.
  public var paneNumbers: [Key: Int] {
    guard case .split = self else { return [:] }
    var numbers: [Key: Int] = [:]
    for (index, key) in keys.enumerated() { numbers[key] = index + 1 }
    return numbers
  }

  /// Splits `target` in two, with `newKey` right of or below it.
  public func splitting(
    _ target: Key, with newKey: Key, axis: TerminalSplitAxis, before: Bool = false
  ) -> Self {
    switch self {
    case .pane(let key):
      guard key == target else { return self }
      let added = Self.pane(newKey)
      return .split(
        axis: axis, ratio: 0.5, first: before ? added : self, second: before ? self : added)
    case .split(let splitAxis, let ratio, let first, let second):
      return .split(
        axis: splitAxis, ratio: ratio,
        first: first.splitting(target, with: newKey, axis: axis, before: before),
        second: second.splitting(target, with: newKey, axis: axis, before: before))
    }
  }

  /// Replaces a pane's content while preserving every divider.
  public func replacing(_ old: Key, with new: Key) -> Self {
    switch self {
    case .pane(let key): .pane(key == old ? new : key)
    case .split(let axis, let ratio, let first, let second):
      .split(
        axis: axis, ratio: ratio, first: first.replacing(old, with: new),
        second: second.replacing(old, with: new))
    }
  }

  /// Exchanges two panes without moving any divider.
  public func swapping(_ leading: Key, _ trailing: Key) -> Self {
    switch self {
    case .pane(let key):
      if key == leading { return .pane(trailing) }
      return .pane(key == trailing ? leading : key)
    case .split(let axis, let ratio, let first, let second):
      return .split(
        axis: axis, ratio: ratio, first: first.swapping(leading, trailing),
        second: second.swapping(leading, trailing))
    }
  }

  /// Drops `key`'s pane; its sibling takes the freed space. `nil` when nothing is left.
  public func removing(_ key: Key) -> Self? {
    switch self {
    case .pane(let pane):
      return pane == key ? nil : self
    case .split(let axis, let ratio, let first, let second):
      let keptFirst = first.removing(key)
      let keptSecond = second.removing(key)
      guard let keptFirst else { return keptSecond }
      guard let keptSecond else { return keptFirst }
      return .split(axis: axis, ratio: ratio, first: keptFirst, second: keptSecond)
    }
  }

  /// Sets the ratio of the split at `path` (child indexes from the root), clamped.
  public func resizing(at path: [Int], to ratio: Double) -> Self {
    guard case .split(let axis, let current, let first, let second) = self else { return self }
    guard let index = path.first else {
      return .split(axis: axis, ratio: Self.clamped(ratio), first: first, second: second)
    }
    let rest = Array(path.dropFirst())
    return .split(
      axis: axis, ratio: current,
      first: index == 0 ? first.resizing(at: rest, to: ratio) : first,
      second: index == 1 ? second.resizing(at: rest, to: ratio) : second)
  }

  /// Whether every split's ratio is in range and no pane appears twice.
  public var isValid: Bool {
    let keys = keys
    return Set(keys).count == keys.count && ratiosInRange
  }

  private var ratiosInRange: Bool {
    switch self {
    case .pane: true
    case .split(_, let ratio, let first, let second):
      ratio >= Self.minimumRatio && ratio <= Self.maximumRatio && first.ratiosInRange
        && second.ratiosInRange
    }
  }

  /// The pane under a point, following just its branch of the split.
  func pane(at point: CGPoint, in area: CGRect) -> PaneGeometry<Key>.Pane? {
    guard area.contains(point) else { return nil }
    switch self {
    case .pane(let key):
      return .init(key: key, frame: area)
    case .split(let axis, let ratio, let first, let second):
      let (firstArea, secondArea) = Self.childAreas(in: area, axis: axis, ratio: ratio)
      if firstArea.contains(point) { return first.pane(at: point, in: firstArea) }
      return second.pane(at: point, in: secondArea)
    }
  }

  private static func childAreas(in area: CGRect, axis: TerminalSplitAxis, ratio: Double)
    -> (CGRect, CGRect)
  {
    axis == .columns
      ? area.divided(atDistance: area.width * ratio, from: .minXEdge)
      : area.divided(atDistance: area.height * ratio, from: .minYEdge)
  }

  /// The panes' and dividers' rectangles in `area`.
  public func geometry(in area: CGRect) -> PaneGeometry<Key> {
    var geometry = PaneGeometry<Key>()
    place(in: area, path: [], into: &geometry)
    return geometry
  }

  private func place(in area: CGRect, path: [Int], into geometry: inout PaneGeometry<Key>) {
    switch self {
    case .pane(let key):
      geometry.panes.append(PaneGeometry<Key>.Pane(key: key, frame: area))
    case .split(let axis, let ratio, let first, let second):
      let (firstArea, secondArea) = Self.childAreas(in: area, axis: axis, ratio: ratio)
      geometry.dividers.append(
        PaneDivider(path: path, axis: axis, ratio: ratio, area: area))
      first.place(in: firstArea, path: path + [0], into: &geometry)
      second.place(in: secondArea, path: path + [1], into: &geometry)
    }
  }
}

/// Where a split tree puts its panes and dividers.
nonisolated public struct PaneGeometry<Key: Hashable & Sendable>: Hashable, Sendable {
  /// One pane's rectangle.
  public struct Pane: Hashable, Sendable {
    /// The pane.
    public var key: Key
    /// Its rectangle.
    public var frame: CGRect
  }

  /// The panes, in reading order.
  public var panes: [Pane] = []
  /// The dividers, outermost first.
  public var dividers: [PaneDivider] = []
}

/// The boundary of one split, which resizes it.
nonisolated public struct PaneDivider: Hashable, Sendable {
  /// Child indexes from the root to the split.
  public var path: [Int]
  /// Its axis: a `columns` divider is a vertical line.
  public var axis: TerminalSplitAxis
  /// The split's ratio.
  public var ratio: Double
  /// The area the split divides.
  public var area: CGRect

  /// Where the line sits along the axis.
  public var offset: CGFloat {
    axis == .columns ? area.minX + area.width * ratio : area.minY + area.height * ratio
  }

  /// The ratio a pointer at `location` asks for.
  public func ratio(at location: CGPoint) -> Double {
    let span = axis == .columns ? area.width : area.height
    guard span > 0 else { return ratio }
    let position = axis == .columns ? location.x - area.minX : location.y - area.minY
    return TerminalSplitLayout.clamped(position / span)
  }
}
