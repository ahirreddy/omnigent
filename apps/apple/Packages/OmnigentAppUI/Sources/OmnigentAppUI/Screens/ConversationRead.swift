/// Cancels a read when its owner or inputs change. Identical updates keep the current task.
final class ConversationRead<Key: Equatable> {
  private var key: Key?
  private var task: Task<Void, Never>?

  deinit { task?.cancel() }

  func update(_ next: Key?, read: @escaping @MainActor (Key) async -> Void) {
    guard key != next else { return }
    stop()
    guard let next else { return }
    key = next
    task = Task {
      guard !Task.isCancelled else { return }
      await read(next)
    }
  }

  func stop() {
    task?.cancel()
    task = nil
    key = nil
  }
}
