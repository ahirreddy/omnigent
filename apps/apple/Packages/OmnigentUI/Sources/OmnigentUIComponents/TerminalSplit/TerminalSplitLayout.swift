/// How a split divides its area: side by side (Split Right) or stacked (Split Down).
nonisolated public enum TerminalSplitAxis: String, Hashable, Codable, Sendable {
  /// Side by side, the new pane on the right.
  case columns
  /// Stacked, the new pane below.
  case rows
}

/// What a pane of a split Terminal view shows.
nonisolated public enum TerminalPaneKey: Hashable, Codable, Sendable {
  /// The session's own terminal (the harness's TUI), whatever its terminal id is now.
  case agent
  /// A shell the user split off, by terminal id.
  case shell(String)

  /// The shell's terminal id; `nil` for the agent's pane.
  public var shellID: String? {
    if case .shell(let id) = self { return id }
    return nil
  }
}

/// The terminal uses the same split geometry as workspace tabs.
public typealias TerminalSplitLayout = PaneLayout<TerminalPaneKey>
/// Pane and divider positions for a terminal workspace.
public typealias TerminalSplitGeometry = PaneGeometry<TerminalPaneKey>

/// A session's split Terminal view: its tree and the pane the split actions target.
nonisolated public struct TerminalSplitState: Hashable, Codable, Sendable {
  /// The tree; always a split, as one pane is the unsplit view.
  public private(set) var layout: TerminalSplitLayout
  /// The pane the split and close actions target, and the keyboard's.
  public private(set) var focused: TerminalPaneKey

  /// A state, or `nil` for one that is not a valid split (restored as unsplit).
  /// - Parameters:
  ///   - layout: The tree.
  ///   - focused: The focused pane, which must be in the tree.
  public init?(layout: TerminalSplitLayout, focused: TerminalPaneKey) {
    guard case .split = layout, layout.isValid, layout.keys.contains(focused) else { return nil }
    self.layout = layout
    self.focused = focused
  }

  /// Splits `state`'s focused pane (the agent's in an unsplit view) with a new shell, which
  /// takes the focus.
  /// - Parameters:
  ///   - state: The current split; `nil` for the unsplit view.
  ///   - shellID: The new shell's terminal id.
  ///   - axis: Split Right or Split Down.
  /// - Returns: The new state; `state` itself when the shell is already a pane.
  public static func splitting(
    _ state: Self?, with shellID: String, axis: TerminalSplitAxis
  ) -> Self? {
    let layout = state?.layout ?? .pane(.agent)
    let newKey = TerminalPaneKey.shell(shellID)
    guard !layout.keys.contains(newKey) else { return state }
    let target = state?.focused ?? .agent
    return Self(layout: layout.splitting(target, with: newKey, axis: axis), focused: newKey)
  }

  /// Drops `key`'s pane: `nil` once one pane is left, the unsplit view.
  public func removing(_ key: TerminalPaneKey) -> Self? {
    guard let layout = layout.removing(key) else { return nil }
    let keys = layout.keys
    return Self(layout: layout, focused: keys.contains(focused) ? focused : keys[0])
  }

  /// The same split with the split at `path` resized.
  public func resizing(at path: [Int], to ratio: Double) -> Self {
    var resized = self
    resized.layout = layout.resizing(at: path, to: ratio)
    return resized
  }

  /// The same split with `key` focused, if it is a pane.
  public func focusing(_ key: TerminalPaneKey) -> Self {
    guard layout.keys.contains(key) else { return self }
    var focusedState = self
    focusedState.focused = key
    return focusedState
  }

  /// The next pane (`step` 1) or the previous one (-1) in reading order, wrapping.
  public func cycling(by step: Int) -> Self {
    let keys = layout.keys
    let index = keys.firstIndex(of: focused) ?? 0
    return focusing(keys[((index + step) % keys.count + keys.count) % keys.count])
  }

  /// Drops shell panes whose terminal is gone. A shell missing from `liveShellIDs` is dropped
  /// only when `isGone` says so, rather than not delivered yet.
  /// - Returns: The state; `nil` once one pane is left.
  public func reconciled(
    liveShellIDs: Set<String>, isGone: (String) -> Bool
  ) -> Self? {
    var state: Self? = self
    for case .shell(let id) in layout.keys where !liveShellIDs.contains(id) && isGone(id) {
      state = state?.removing(.shell(id))
    }
    return state
  }
}
