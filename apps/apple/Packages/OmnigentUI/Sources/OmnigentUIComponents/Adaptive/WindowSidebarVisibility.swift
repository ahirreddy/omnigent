public import Foundation
public import SwiftUI

/// A restored window keeps its own sidebar. Fresh windows inherit the last choice on this Mac.
@MainActor
public final class WindowSidebarVisibility {
  private static let key = "omnigent:workspace-sidebar-hidden"
  private let defaults: UserDefaults
  /// Whether this window opens with only its detail column visible.
  public private(set) var isHidden: Bool
  /// Tells the owning window to refresh its restoration data after a user change.
  public var didChange: (() -> Void)?

  /// Loads the most recent sidebar choice from the workspace preferences.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    isHidden = defaults.bool(forKey: Self.key)
  }

  /// Reads window restoration data without changing the default for new windows.
  public func restore(isHidden: Bool) {
    self.isHidden = isHidden
  }

  func remember(_ visibility: NavigationSplitViewVisibility) {
    guard visibility == .detailOnly || visibility == .all else { return }
    let hidden = visibility == .detailOnly
    guard hidden != isHidden else { return }
    isHidden = hidden
    defaults.set(hidden, forKey: Self.key)
    didChange?()
  }
}

extension EnvironmentValues {
  /// The desktop workspace's sidebar choice across content and window restoration.
  @Entry public var windowSidebarVisibility: WindowSidebarVisibility?
}

/// How the sidebar starts, for UI tests and screenshots: `-OmnigentSidebar collapsed` or
/// `-OmnigentSidebar peek` (collapsed, peeking until the pointer moves over the window).
enum SidebarLaunchState: String {
  case collapsed
  case peek

  static let defaultsKey = "OmnigentSidebar"
  static let current = read(.standard)

  /// How the launch arguments in `defaults` ask the sidebar to start.
  static func read(_ defaults: UserDefaults) -> Self? {
    defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:))
  }
}
