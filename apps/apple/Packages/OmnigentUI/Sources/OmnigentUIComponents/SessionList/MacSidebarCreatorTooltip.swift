#if os(macOS)
  import Foundation

  /// Cancels a lookup when its sidebar cell changes sessions, leaves hover, or is recycled.
  @MainActor final class MacSidebarCreatorTooltip {
    let request: SessionCreatorLookup.Request
    private let task: Task<Void, Never>

    init(
      _ request: SessionCreatorLookup.Request, lookup: SessionCreatorLookup,
      receive: @escaping @MainActor (String?) -> Void
    ) {
      self.request = request
      task = Task {
        let title = await lookup.title(afterHover: request)
        guard !Task.isCancelled else { return }
        receive(title)
      }
    }

    deinit { task.cancel() }
  }
#endif
