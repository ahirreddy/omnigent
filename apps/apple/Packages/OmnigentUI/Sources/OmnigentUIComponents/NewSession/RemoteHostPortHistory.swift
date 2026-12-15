import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

struct RemoteHostPortHistory {
  let name: String
  let load: @Sendable (String) async throws -> [RemoteHostInventory.PortMapping]
  let forward: (UInt16, UInt16) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    contentDisclosure("Port History", expanded: .local(false), in: context) {
      ContentLoad(LoadingCaptionView(title: "Reading port history…")) { present in
        do {
          let values = try await load(name)
          guard !Task.isCancelled else { return }
          present(
            values.isEmpty
              ? context.formDetail("No saved port mappings.") : rows(values, in: context))
        } catch {
          if !Task.isCancelled { present(context.formDetail(error.localizedDescription)) }
        }
      }
    }
  }

  private func rows(_ values: [RemoteHostInventory.PortMapping], in context: NativeViewContext)
    -> NativeView
  {
    let query = NativeValue.local("")
    let limit = NativeValue.local(8)
    let search = ContentField(
      "Filter by port",
      text: NativeValue(
        get: { query.value },
        set: {
          query.value = $0
          limit.value = 8
        }), in: context)
    let results = ObservedContent {
      let term = query.value
      let matches = values.filter {
        term.isEmpty || String($0.local).contains(term) || String($0.id).contains(term)
      }
      if matches.isEmpty { return context.formDetail("No matching ports.") }
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
      for item in matches.prefix(limit.value) {
        let title = context.formDetail("Local \(item.local) → remote \(item.id)")
        stack.append(
          ContentPair(title, ContentAction("Forward", in: context) { forward(item.local, item.id) })
        )
      }
      if matches.count > limit.value {
        stack.append(ContentAction("Show more", in: context) { limit.value += 16 })
      }
      return stack
    }
    return NativeStack(.vertical, views: [search, results])
  }
}
