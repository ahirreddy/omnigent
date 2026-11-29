public import SwiftUI

/// Opens the native gadget directory for a signed-in viewer.
public struct OpenGadgetsAction: Sendable {
  private let open: @MainActor @Sendable (String?) -> Void

  /// Creates the window's action.
  public init(_ open: @escaping @MainActor @Sendable (String?) -> Void) {
    self.open = open
  }

  /// Opens the library, or the gadgets linked to a session for this viewer.
  @MainActor public func callAsFunction(_ sessionID: String?) { open(sessionID) }
}

extension EnvironmentValues {
  /// The server offers gadgets in this window.
  @Entry public var openGadgets: OpenGadgetsAction?
}
