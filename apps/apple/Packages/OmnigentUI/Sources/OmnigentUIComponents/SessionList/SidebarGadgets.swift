import Foundation

/// A failed refresh keeps the last successful pins for this viewer only.
struct SidebarGadgets {
  struct Snapshot: Equatable {
    var account: String?
    var pins: [GadgetPin] = []
    var failure: String?

    func forViewer(_ account: String) -> Self {
      self.account == account ? self : Self(account: account)
    }

    func refreshed(using action: OpenGadgetsAction) async -> Self {
      var next = forViewer(action.shelfID.account)
      do {
        next.pins = try await action.loadPins()
        next.failure = nil
      } catch {
        next.failure = error.localizedDescription
      }
      return next
    }
  }

  static var refreshTitle: String { String(localized: "Refresh Pinned Gadgets") }

  let action: OpenGadgetsAction
  let snapshot: Snapshot

  init(_ action: OpenGadgetsAction, snapshot: Snapshot) {
    self.action = action
    self.snapshot = snapshot.forViewer(action.shelfID.account)
  }
}
