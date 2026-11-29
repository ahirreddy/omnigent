public import SwiftUI

/// Opens the native gadget directory for a signed-in viewer.
public struct OpenGadgetsAction: Sendable {
  private let open: @MainActor @Sendable (String?) -> Void

  /// The window’s gadget entry and its pinned rows.
  public let sidebarRows: @MainActor @Sendable () -> AnyView

  /// Creates the window's action.
  public init(
    open: @escaping @MainActor @Sendable (String?) -> Void,
    sidebarRows: @escaping @MainActor @Sendable () -> AnyView
  ) {
    self.sidebarRows = sidebarRows
    self.open = open
  }

  /// Opens the library, or the gadgets linked to a session for this viewer.
  @MainActor public func callAsFunction(_ sessionID: String?) { open(sessionID) }
}

extension EnvironmentValues {
  /// The server offers gadgets in this window.
  @Entry public var openGadgets: OpenGadgetsAction?
}
