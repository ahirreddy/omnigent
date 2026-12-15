import Foundation
public import OmnigentPlatform

/// The one status a tab shows next to its title, most urgent first.
nonisolated public enum TabStatus: Hashable, Sendable {
  /// Nothing to show.
  case none
  /// Pending decisions the user can answer.
  case needsYou
  /// The last turn failed, or the page could not load.
  case failed
  /// A turn is running.
  case running
  /// A page is loading.
  case loading
  /// A terminal is producing output.
  case terminalActivity
  /// Activity the user has not seen.
  case unread
  /// The terminal's program exited.
  case exited

  /// A short label for tooltips and accessibility; `nil` for ``none``.
  public var label: String? {
    switch self {
    case .none: nil
    case .needsYou: "Needs you"
    case .failed: "Failed"
    case .running: "Running"
    case .loading: "Loading"
    case .terminalActivity: "Active"
    case .unread: "Unread"
    case .exited: "Exited"
    }
  }

  /// Work is in progress: a turn runs, a page loads or a terminal prints. A tab whose work
  /// settles while it is out of view becomes unread.
  public var isBusy: Bool {
    switch self {
    case .running, .loading, .terminalActivity: true
    case .none, .needsYou, .failed, .unread, .exited: false
    }
  }
}

/// Reads a tab's live status line for its tooltip (for example `Waiting for you · 2 requests`).
/// The tab reads it in its own body, so only the tab redraws when the line changes, not the
/// window that builds the strip's state.
public struct TabStatusDetails: Equatable {
  private let owner: ObjectIdentifier
  private let read: @MainActor (String) -> String?

  /// Creates the reader.
  /// - Parameters:
  ///   - owner: The object the reader reads from; readers with the same owner are equal.
  ///   - read: The status line of the tab with this id, or `nil` for the status's own label.
  public init(owner: AnyObject, read: @escaping @MainActor (String) -> String?) {
    self.owner = ObjectIdentifier(owner)
    self.read = read
  }

  /// The status line of a tab.
  /// - Parameter tabID: The tab.
  /// - Returns: The line, or `nil` when the tab has none.
  @MainActor public func detail(of tabID: String) -> String? { read(tabID) }

  /// Equal when they read from the same owner.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.owner == rhs.owner }
}

extension NativeViewContext {
  /// Reads the selected tab's status line for the strip's tooltip; `nil` uses
  /// ``TabItemState/statusDetail``.
  public var tabStatusDetails: TabStatusDetails? {
    get { self[TabStatusDetailsOption.self] }
    set { self[TabStatusDetailsOption.self] = newValue }
  }

  private enum TabStatusDetailsOption: NativeContextKey {
    static let defaultValue: TabStatusDetails? = nil
  }
}
