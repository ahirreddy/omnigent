import Foundation
public import OmnigentPlatform

/// One session the recent-sessions switcher offers.
nonisolated public struct RecentSessionRow: Hashable, Sendable, Identifiable {
  /// The session.
  public var id: String
  /// Its title.
  public var title: String
  /// Its agent: "Claude Code", "Codex".
  public var agent: String

  /// Creates a row.
  public init(id: String, title: String, agent: String) {
    self.id = id
    self.title = title
    self.agent = agent
  }
}

/// The switcher Control-Tab holds open (web `RecentSessionsSwitcher`): the most recently active
/// sessions, one selected; releasing Control opens it.
nonisolated public struct RecentSessionsSwitcherState: Hashable, Sendable {
  /// The sessions, most recently active first.
  public var rows: [RecentSessionRow]
  /// The selected row.
  public var selected: Int

  /// The number of recently active sessions offered by the standard Control-Tab switcher.
  public static let limit = 5

  /// The maximum number of visits persisted per account.
  public static let historyLimit = 50

  /// The switcher as Control-Tab (`offset` 1) or Control-Shift-Tab (`-1`) opens it: the row after
  /// the open session, or before it, wrapping; the first, or the last, when the open session
  /// isn't listed. `nil` with no rows.
  /// - Parameters:
  ///   - rows: The sessions.
  ///   - active: The open session.
  ///   - offset: The direction.
  public init?(rows: [RecentSessionRow], active: String?, offset: Int) {
    guard !rows.isEmpty else { return nil }
    self.rows = rows
    if let index = rows.firstIndex(where: { $0.id == active }) {
      selected = Self.wrapped(index + offset, count: rows.count)
    } else {
      selected = offset < 0 ? rows.count - 1 : 0
    }
  }

  /// Moves the selection by `offset`, wrapping.
  public mutating func step(by offset: Int) {
    guard !rows.isEmpty else { return }
    selected = Self.wrapped(selected + offset, count: rows.count)
  }

  /// Preserves the frozen order while removing sessions that became unreachable.
  public mutating func keepAvailable(direction: Int, _ available: (String) -> Bool) {
    guard !rows.isEmpty else { return }
    var index = rows.indices.contains(selected) ? selected : 0
    var next: String?
    for _ in rows.indices {
      if available(rows[index].id) {
        next = rows[index].id
        break
      }
      index = Self.wrapped(index + direction, count: rows.count)
    }
    rows.removeAll { !available($0.id) }
    selected = rows.firstIndex { $0.id == next } ?? 0
  }

  /// The selected session.
  public var selectedID: String? { rows.indices.contains(selected) ? rows[selected].id : nil }

  private static func wrapped(_ index: Int, count: Int) -> Int {
    ((index % count) + count) % count
  }
}

/// What Control-Tab does in the key window: opens the recent-sessions switcher, or moves its
/// selection by the given offset.
public struct RecentSessionsAction {
  /// Opens the switcher or moves its selection: `1` down, `-1` up.
  public let step: @MainActor (Int) -> Void

  /// Offers the picker's actions from QuickPick when other sessions are reachable.
  public var canChoose: @MainActor () -> Bool = { false }
  /// Opens the picker until the user clicks or presses Return.
  public var choose: (@MainActor () -> Void)?
  /// Offers stepping directly through the sidebar's current rows.
  public var canStepSidebar: @MainActor () -> Bool = { false }
  /// Advances through the displayed order without opening the switcher.
  public var stepSidebar: (@MainActor (Int) -> Void)?

  func open(holdingDirection: Int?) {
    if let direction = holdingDirection { step(direction) } else { choose?() }
  }

  /// Creates the action.
  /// - Parameter step: Opens the switcher or moves its selection.
  public init(_ step: @escaping @MainActor (Int) -> Void) {
    self.step = step
  }
}

extension NativeViewContext {
  /// Switches from the current window’s palette to its recent sessions.
  public var paletteRecentSessions: RecentSessionsAction? {
    get { self[PaletteRecentSessionsOption.self] }
    set { self[PaletteRecentSessionsOption.self] = newValue }
  }

  private enum PaletteRecentSessionsOption: NativeContextKey {
    static let defaultValue: RecentSessionsAction? = nil
  }
}

extension NativeViewContext {
  /// The key window's recent-sessions switcher (the Mac's Control-Tab).
  public var recentSessions: RecentSessionsAction? {
    get { self[RecentSessionsOption.self] }
    set { self[RecentSessionsOption.self] = newValue }
  }

  private enum RecentSessionsOption: NativeContextKey {
    static let defaultValue: RecentSessionsAction? = nil
  }
}

/// The recent-sessions switcher's panel: a heading, the sessions with their agents, and how to
/// use it, drawn as a floating Mac panel near the top of the window.
public struct RecentSessionsSwitcherView {
  let state: RecentSessionsSwitcherState
  let select: @MainActor (Int) -> Void
  let commit: @MainActor () -> Void

  /// Creates the panel.
  /// - Parameters:
  ///   - state: The sessions and the selection.
  ///   - select: Selects a row, as hovering does.
  ///   - commit: Opens the selected session, as a click does.
  public init(
    state: RecentSessionsSwitcherState, select: @escaping @MainActor (Int) -> Void,
    commit: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.select = select
    self.commit = commit
  }

  static let heading: LocalizedStringResource = "Recent Sessions"
  static let help: LocalizedStringResource =
    "Press Tab to cycle · Release Control to switch · Esc to cancel"

  /// Builds the native switcher for a window.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    #if os(macOS)
      return MacRecentSessionsPanel(source: self).makeView(in: context)
    #else
      return MobileRecentSessionsPanel(self)
    #endif
  }

  /// Updates selection without losing list position or keyboard focus.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? BoundControl<MacRecentSessionsPanel>)?.apply(
        MacRecentSessionsPanel(source: self), in: context)
    #else
      (view as? MobileRecentSessionsPanel)?.display(self)
    #endif
  }

  var listHeight: CGFloat { min(CGFloat(state.rows.count) * 34, 250) }
}
