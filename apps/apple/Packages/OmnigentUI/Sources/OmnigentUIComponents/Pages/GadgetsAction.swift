import Foundation
public import OmnigentPlatform

/// A viewer's shortcut to a pinned gadget.
nonisolated public struct GadgetPin: Hashable, Sendable, Identifiable {
  /// The identifier used to open the gadget.
  public let id: String
  /// Its sidebar title.
  public let name: String

  /// Creates a shortcut from a pinned directory entry.
  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// Opens the native gadget directory for a signed-in viewer.
public struct OpenGadgetsAction: Sendable {
  nonisolated struct ShelfID: Hashable, Sendable {
    let account: String
    let revision: Int
  }

  let shelfID: ShelfID
  let loadPins: @MainActor @Sendable () async throws -> [GadgetPin]
  let openPin: @MainActor @Sendable (String) -> Void
  let refresh: @MainActor @Sendable () -> Void
  private let open: @MainActor @Sendable (String?) -> Void

  /// A revision change refreshes the shelf while retaining this account's previous pins.
  public init(
    account: String, revision: Int,
    open: @escaping @MainActor @Sendable (String?) -> Void,
    openPin: @escaping @MainActor @Sendable (String) -> Void,
    refresh: @escaping @MainActor @Sendable () -> Void,
    loadPins: @escaping @MainActor @Sendable () async throws -> [GadgetPin]
  ) {
    shelfID = ShelfID(account: account, revision: revision)
    self.loadPins = loadPins
    self.openPin = openPin
    self.refresh = refresh
    self.open = open
  }

  /// Opens the library, or the gadgets linked to a session for this viewer.
  @MainActor public func callAsFunction(_ sessionID: String?) { open(sessionID) }
}

extension NativeViewContext {
  /// The server offers gadgets in this window.
  public var openGadgets: OpenGadgetsAction? {
    get { self[OpenGadgetsOption.self] }
    set { self[OpenGadgetsOption.self] = newValue }
  }

  private enum OpenGadgetsOption: NativeContextKey {
    static let defaultValue: OpenGadgetsAction? = nil
  }
}
