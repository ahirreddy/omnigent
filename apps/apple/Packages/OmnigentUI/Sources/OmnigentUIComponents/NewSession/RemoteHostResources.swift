import Foundation
import SwiftUI

extension RemoteHostInventory {
  /// One live resource gauge. CPU is a percentage. Other values are bytes.
  nonisolated public struct Resource: Identifiable, Sendable {
    /// The displayed resource label.
    public let id: String
    let used: Double
    let total: Double

    /// Creates a resource reading.
    public init(name: String, used: Double, total: Double) {
      id = name
      self.used = used
      self.total = total
    }

    var display: String {
      if id == "CPU" { return (used / 100).formatted(.percent.precision(.fractionLength(0))) }
      return "\(bytes(used)) / \(bytes(total))"
    }

    private func bytes(_ count: Double) -> String {
      Int64(clamping: UInt64(min(max(count, 0), Double(Int64.max)))).formatted(
        .byteCount(style: .memory))
    }
  }
}

struct RemoteHostResources: View {
  let name: String
  let read: @Sendable (String) async throws -> [RemoteHostInventory.Resource]
  @State private var expanded = false
  @State private var values: [RemoteHostInventory.Resource] = []
  @State private var error: String?

  var body: some View {
    DisclosureGroup("Resources", isExpanded: $expanded) {
      VStack(alignment: .leading, spacing: 4) {
        if let error { Text(error).foregroundStyle(.secondary) }
        if values.isEmpty && error == nil { ProgressView().controlSize(.small) }
        ForEach(values) { resource in
          LabeledContent(resource.id, value: resource.display)
          if resource.total > 0 {
            ProgressView(value: min(max(resource.used / resource.total, 0), 1))
          }
        }
      }
      .font(.caption)
    }
    .task(id: expanded) {
      guard expanded else { return }
      while !Task.isCancelled {
        do {
          let result = try await read(name)
          guard !Task.isCancelled else { return }
          values = result
          error = nil
        } catch {
          guard !Task.isCancelled else { return }
          self.error = error.localizedDescription
        }
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
      }
    }
  }
}
