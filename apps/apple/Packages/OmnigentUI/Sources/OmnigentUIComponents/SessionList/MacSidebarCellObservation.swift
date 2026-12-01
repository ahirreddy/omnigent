#if os(macOS)
  import Foundation
  import Observation

  /// Register live reads after SwiftUI's table update, or immediately before AppKit draws the cell.
  @MainActor final class MacSidebarCellObservation {
    private var pending: (() -> Void)?
    private var queued = false
    private var revision = 0
    private var worker: Task<Void, Never>?

    deinit { worker?.cancel() }

    func cancel() {
      revision &+= 1
      pending = nil
      worker?.cancel()
      worker = nil
    }

    func observe<Value: Sendable>(
      _ read: @escaping @MainActor @Sendable () -> Value,
      apply: @escaping @MainActor (Value) -> Void
    ) {
      cancel()
      let revision = revision
      pending = { [weak self] in
        let task = Task.immediate { @MainActor [weak self] in
          for await value in Observations(read) {
            guard !Task.isCancelled, self?.revision == revision else { return }
            apply(value)
          }
        }
        if self?.revision == revision { self?.worker = task } else { task.cancel() }
      }
      guard !queued else { return }
      queued = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          self?.queued = false
          self?.startIfNeeded()
        }
      }
    }

    func startIfNeeded() {
      let start = pending
      pending = nil
      start?()
    }
  }
#endif
