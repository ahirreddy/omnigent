import OmnigentCoreFFI
import SwiftUI

/// The server filters pins against current grants on every read.
struct GadgetShelfRows: View {
  let core: ClientCore?
  let revision: Int
  let open: (String?) -> Void
  @Environment(\.scenePhase) private var scenePhase
  @State private var rows: [GadgetEntry] = []
  @State private var error: String?
  @State private var retry = 0

  var body: some View {
    Button("Gadgets", systemImage: "rectangle.3.group") { open(nil) }
      .buttonStyle(.plain)
      .accessibilityIdentifier("sidebar-gadgets")
      .contextMenu {
        if let error { Text(error) }
        Button("Refresh Pinned Gadgets", systemImage: "arrow.clockwise") { retry += 1 }
      }
      .onChange(of: scenePhase) { if scenePhase == .active { retry += 1 } }
      .task(id: [revision, retry]) {
        guard let core else { return }
        await read(core)
      }
    ForEach(rows, id: \.id) { row in
      Button(row.name, systemImage: "pin") { open(row.id) }
        .buttonStyle(.plain).padding(.leading, 12)
        .accessibilityIdentifier("sidebar-gadget-" + row.id)
    }
  }

  private func read(_ core: ClientCore) async {
    var pins: [GadgetEntry] = []
    var cursor: String?
    var seen: Set<String> = []
    var ids: Set<String> = []
    do {
      repeat {
        let page = try await core.gadgetDirectory(directory: .pinned, after: cursor)
        guard !Task.isCancelled else { return }
        pins += page.entries.filter { ids.insert($0.id).inserted }
        cursor = page.nextCursor
        if let cursor, !seen.insert(cursor).inserted {
          error = "The server returned a repeated page of pinned gadgets."
          return
        }
      } while cursor != nil
      rows = pins
      error = nil
    } catch {
      guard !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
  }
}
