import SwiftUI

extension RemoteHostInventory {
  /// A previously assigned local port for a remote service.
  nonisolated public struct PortMapping: Identifiable, Sendable {
    /// Remote service port.
    public let id: UInt16
    let local: UInt16

    /// Creates a saved port mapping.
    public init(local: UInt16, remote: UInt16) {
      id = remote
      self.local = local
    }
  }
}

struct RemoteHostPortHistory: View {
  let name: String
  let load: @Sendable (String) async throws -> [RemoteHostInventory.PortMapping]
  let forward: (UInt16, UInt16) -> Void
  @State private var expanded = false
  @State private var values: [RemoteHostInventory.PortMapping] = []
  @State private var loaded = false
  @State private var error: String?
  @State private var query = ""
  @State private var limit = 8

  var body: some View {
    DisclosureGroup("Port History", isExpanded: $expanded) {
      if let error {
        Text(error).foregroundStyle(.secondary)
      } else if loaded {
        if values.isEmpty {
          Text("No saved port mappings.")
        } else {
          TextField("Filter by port", text: $query).onChange(of: query) { limit = 8 }
          let matches = values.filter {
            query.isEmpty || String($0.local).contains(query) || String($0.id).contains(query)
          }
          if matches.isEmpty { Text("No matching ports.") }
          ForEach(matches.prefix(limit)) { item in
            HStack {
              Text("Local \(String(item.local)) → remote \(String(item.id))")
              Spacer()
              Button("Forward") { forward(item.local, item.id) }.buttonStyle(.borderless)
            }
          }
          if matches.count > limit { Button("Show more") { limit += 16 }.buttonStyle(.borderless) }
        }
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .font(.caption)
    .task(id: expanded) {
      guard expanded else { return }
      error = nil
      do {
        let mappings = try await load(name)
        if !Task.isCancelled {
          values = mappings
          loaded = true
        }
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }
}
