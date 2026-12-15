import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

struct RemoteHostResources {
  let name: String
  let read: @Sendable (String) async throws -> [RemoteHostInventory.Resource]

  func makeView(in context: NativeViewContext) -> NativeView {
    contentDisclosure("Resources", expanded: .local(false), in: context) {
      ContentLoad(LoadingCaptionView(title: "Reading resources…")) { present in
        while !Task.isCancelled {
          do {
            let resources = try await read(name)
            guard !Task.isCancelled else { return }
            let stack = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
            for resource in resources {
              stack.append(
                ContentPair(context.formDetail(resource.id), context.formDetail(resource.display)))
              if resource.total > 0 {
                let fraction = min(max(resource.used / resource.total, 0), 1)
                #if os(macOS)
                  let progress = NSProgressIndicator()
                  progress.isIndeterminate = false
                  progress.minValue = 0
                  progress.maxValue = 1
                  progress.doubleValue = fraction
                #else
                  let progress = UIProgressView()
                  progress.progress = Float(fraction)
                #endif
                progress.describeContent(resource.id)
                stack.append(progress)
              }
            }
            present(stack)
          } catch {
            if !Task.isCancelled { present(context.formDetail(error.localizedDescription)) }
          }
          do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
      }
    }
  }
}
