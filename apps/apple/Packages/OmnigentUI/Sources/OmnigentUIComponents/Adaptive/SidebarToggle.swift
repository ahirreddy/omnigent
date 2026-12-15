import Foundation
public import OmnigentPlatform

nonisolated enum SidebarVisibility: Equatable { case automatic, detailOnly, doubleColumn, all }

/// Shows or hides a window's sidebar from outside ``AppShell`` (the palette's Toggle Sidebar and
/// its Option-Command-[ alias), where iPad has no responder-chain action for it. The shell fills
/// in ``toggle`` on each update. Keep one per window.
@MainActor
public final class SidebarToggle {
  var toggle: (@MainActor () -> Void)?

  /// Creates an empty toggle.
  public init() {}

  /// Shows the sidebar when hidden, and hides it otherwise.
  public func callAsFunction() { toggle?() }

  /// The visibility after a toggle: a hidden sidebar shows, a shown one hides.
  /// - Parameter visibility: The current visibility.
  /// - Returns: The new visibility.
  nonisolated static func toggled(_ visibility: SidebarVisibility)
    -> SidebarVisibility
  {
    visibility == .detailOnly ? .all : .detailOnly
  }
}

extension NativeViewContext {
  /// The window's sidebar toggle, for ``AppShell`` to drive; `nil` where nothing toggles it.
  public var sidebarToggle: SidebarToggle? {
    get { self[SidebarToggleOption.self] }
    set { self[SidebarToggleOption.self] = newValue }
  }

  private enum SidebarToggleOption: NativeContextKey {
    static let defaultValue: SidebarToggle? = nil
  }
}
