public import CoreGraphics

/// A recursive workspace layout keyed by the content of each pane.
nonisolated public indirect enum PaneLayout<Key: Hashable & Codable & Sendable>: Hashable, Codable,
  Sendable
{
  /// One pane.
  case pane(Key)
  /// Two subtrees split by `ratio`.
  case split(axis: TerminalSplitAxis, ratio: Double, first: Self, second: Self)

  /// Minimum ratio for either side of a split.
  public static var minimumRatio: Double { 0.25 }
  /// Maximum ratio for either side of a split.
  public static var maximumRatio: Double { 0.75 }

  /// Clamps `ratio` into the allowed range, defaulting non-finite values to `0.5`.
  public static func clamped(_ ratio: Double) -> Double {
    ratio.isFinite ? min(maximumRatio, max(minimumRatio, ratio)) : 0.5
  }

  /// Panes in reading order.
  public var keys: [Key] {
    switch self {
    case .pane(let key): [key]
    case .split(_, _, let first, let second): first.keys + second.keys
    }
  }

  /// 1-based position labels when split, or empty for a single pane.
  public var paneNumbers: [Key: Int] {
    guard case .split = self else { return [:] }
    return Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($0.element, $0.offset + 1) })
  }

  /// Splits `target` in two with `newKey` along `axis`.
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

  /// Replaces a pane's content while preserving dividers.
  public func replacing(_ old: Key, with new: Key) -> Self {
    switch self {
    case .pane(let key): .pane(key == old ? new : key)
    case .split(let axis, let ratio, let first, let second):
      .split(
        axis: axis, ratio: ratio, first: first.replacing(old, with: new),
        second: second.replacing(old, with: new))
    }
  }

  /// Swaps two panes without moving dividers.
  public func swapping(_ leading: Key, _ trailing: Key) -> Self {
    switch self {
    case .pane(let key):
      .pane(key == leading ? trailing : (key == trailing ? leading : key))
    case .split(let axis, let ratio, let first, let second):
      .split(
        axis: axis, ratio: ratio, first: first.swapping(leading, trailing),
        second: second.swapping(leading, trailing))
    }
  }

  /// Drops `key`'s pane so its sibling takes the freed space.
  public func removing(_ key: Key) -> Self? {
    switch self {
    case .pane(let pane): return pane == key ? nil : self
    case .split(let axis, let ratio, let first, let second):
      let keptFirst = first.removing(key)
      let keptSecond = second.removing(key)
      guard let keptFirst else { return keptSecond }
      guard let keptSecond else { return keptFirst }
      return .split(axis: axis, ratio: ratio, first: keptFirst, second: keptSecond)
    }
  }

  /// Sets the clamped ratio of the split at `path`.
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

  /// Whether every split ratio is in range and all pane keys are unique.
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

  func pane(at point: CGPoint, in area: CGRect) -> PaneGeometry<Key>.Pane? {
    guard area.contains(point) else { return nil }
    switch self {
    case .pane(let key): return .init(key: key, frame: area)
    case .split(let axis, let ratio, let first, let second):
      let (firstArea, secondArea) = Self.childAreas(in: area, axis: axis, ratio: ratio)
      return firstArea.contains(point)
        ? first.pane(at: point, in: firstArea) : second.pane(at: point, in: secondArea)
    }
  }

  private static func childAreas(in area: CGRect, axis: TerminalSplitAxis, ratio: Double)
    -> (CGRect, CGRect)
  {
    axis == .columns
      ? area.divided(atDistance: area.width * ratio, from: .minXEdge)
      : area.divided(atDistance: area.height * ratio, from: .minYEdge)
  }

  /// Computes pane and divider rectangles within `area`.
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
      geometry.dividers.append(PaneDivider(path: path, axis: axis, ratio: ratio, area: area))
      first.place(in: firstArea, path: path + [0], into: &geometry)
      second.place(in: secondArea, path: path + [1], into: &geometry)
    }
  }
}

/// Resolved pane and divider rectangles for a split tree.
nonisolated public struct PaneGeometry<Key: Hashable & Sendable>: Hashable, Sendable {
  /// One pane's rectangle.
  public struct Pane: Hashable, Sendable {
    /// The pane key.
    public var key: Key
    /// The pane frame.
    public var frame: CGRect
  }

  /// Panes in reading order.
  public var panes: [Pane] = []
  /// Dividers, outermost first.
  public var dividers: [PaneDivider] = []
}

/// Interactive boundary dividing two split subtrees.
nonisolated public struct PaneDivider: Hashable, Sendable {
  /// Child indexes from the root to the split.
  public var path: [Int]
  /// Split orientation.
  public var axis: TerminalSplitAxis
  /// Current split ratio.
  public var ratio: Double
  /// Divided container rectangle.
  public var area: CGRect

  /// Coordinate of the divider line along its axis.
  public var offset: CGFloat {
    axis == .columns ? area.minX + area.width * ratio : area.minY + area.height * ratio
  }

  /// Computes the clamped ratio requested by `location`.
  public func ratio(at location: CGPoint) -> Double {
    let span = axis == .columns ? area.width : area.height
    guard span > 0 else { return ratio }
    let position = axis == .columns ? location.x - area.minX : location.y - area.minY
    return TerminalSplitLayout.clamped(position / span)
  }
}

/// Orientation of a split container.
nonisolated public enum TerminalSplitAxis: String, Hashable, Codable, Sendable {
  /// Side-by-side columns.
  case columns
  /// Top-to-bottom rows.
  case rows
}

/// Identifies a pane inside a split Terminal view.
nonisolated public enum TerminalPaneKey: Hashable, Codable, Sendable {
  /// The session's agent terminal pane.
  case agent
  /// A shell pane keyed by terminal ID.
  case shell(String)

  /// Shell terminal ID, or `nil` for the agent pane.
  public var shellID: String? {
    if case .shell(let id) = self { return id }
    return nil
  }
}

/// Split geometry specialized for terminal panes.
public typealias TerminalSplitLayout = PaneLayout<TerminalPaneKey>

/// A session's split Terminal tree and currently focused pane.
nonisolated public struct TerminalSplitState: Hashable, Codable, Sendable {
  /// Active split tree.
  public private(set) var layout: TerminalSplitLayout
  /// Currently focused pane key.
  public private(set) var focused: TerminalPaneKey

  /// Creates a validated split state, or `nil` if unsplit or invalid.
  public init?(layout: TerminalSplitLayout, focused: TerminalPaneKey) {
    guard case .split = layout, layout.isValid, layout.keys.contains(focused) else { return nil }
    self.layout = layout
    self.focused = focused
  }

  /// Splits the focused pane with `shellID` along `axis` and focuses the new shell.
  public static func splitting(
    _ state: Self?, with shellID: String, axis: TerminalSplitAxis
  ) -> Self? {
    let layout = state?.layout ?? .pane(.agent)
    let newKey = TerminalPaneKey.shell(shellID)
    guard !layout.keys.contains(newKey) else { return state }
    let target = state?.focused ?? .agent
    return Self(layout: layout.splitting(target, with: newKey, axis: axis), focused: newKey)
  }

  /// Removes `key`'s pane, returning `nil` when only one pane remains.
  public func removing(_ key: TerminalPaneKey) -> Self? {
    guard let layout = layout.removing(key) else { return nil }
    let keys = layout.keys
    return Self(layout: layout, focused: keys.contains(focused) ? focused : keys[0])
  }

  /// Returns a copy with the split at `path` resized to `ratio`.
  public func resizing(at path: [Int], to ratio: Double) -> Self {
    var resized = self
    resized.layout = layout.resizing(at: path, to: ratio)
    return resized
  }

  /// Returns a copy with `key` focused if present.
  public func focusing(_ key: TerminalPaneKey) -> Self {
    guard layout.keys.contains(key) else { return self }
    var focusedState = self
    focusedState.focused = key
    return focusedState
  }

  /// Cycles focus forward (`1`) or backward (`-1`) in reading order.
  public func cycling(by step: Int) -> Self {
    let keys = layout.keys
    let index = keys.firstIndex(of: focused) ?? 0
    return focusing(keys[((index + step) % keys.count + keys.count) % keys.count])
  }

  /// Drops shell panes reported gone, returning `nil` when unsplit.
  public func reconciled(liveShellIDs: Set<String>, isGone: (String) -> Bool) -> Self? {
    var state: Self? = self
    for case .shell(let id) in layout.keys where !liveShellIDs.contains(id) && isGone(id) {
      state = state?.removing(.shell(id))
    }
    return state
  }
}
