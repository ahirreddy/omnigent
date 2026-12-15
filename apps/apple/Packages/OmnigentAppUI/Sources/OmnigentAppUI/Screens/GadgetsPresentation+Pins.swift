import Foundation
import OmnigentCoreFFI
import OmnigentUIComponents

extension GadgetsPresentation {
  private struct RepeatedPage: LocalizedError {
    var errorDescription: String? {
      String(localized: "The server returned a repeated page of pinned gadgets.")
    }
  }

  static func pinnedGadgets(_ core: ClientCore) async throws -> [GadgetPin] {
    var pins: [GadgetPin] = []
    var cursor: String?
    var seen: Set<String> = []
    var ids: Set<String> = []
    repeat {
      let page = try await core.gadgetDirectory(directory: .pinned, after: cursor)
      try Task.checkCancellation()
      for entry in page.entries where ids.insert(entry.id).inserted {
        pins.append(GadgetPin(id: entry.id, name: entry.name))
      }
      cursor = page.nextCursor
      if let cursor, !seen.insert(cursor).inserted { throw RepeatedPage() }
    } while cursor != nil
    return pins
  }
}
