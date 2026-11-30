import OmnigentCoreFFI

/// Concurrent views of a composer share each in-flight configuration GET for the same harness.
@MainActor
final class ConfigurationRead<Value: Sendable> {
  private var pending: (revision: Int, read: Task<Value, any Error>)?

  func value(revision: Int, load: @escaping @MainActor () async throws -> Value) async throws
    -> Value
  {
    if let pending, pending.revision == revision { return try await pending.read.value }
    let read = Task { try await load() }
    pending = (revision, read)
    defer { if pending?.read == read { pending = nil } }
    return try await read.value
  }
}

extension ComposerStore {
  private nonisolated struct ReadID: Equatable, Sendable {
    let store: ObjectIdentifier
    let revision: Int
  }

  /// Restarts a view's configuration reader when its session store or harness is replaced.
  public var configurationLoadID: some Equatable & Sendable {
    ReadID(store: ObjectIdentifier(self), revision: configurationRevision)
  }

  func currentConfigurationRead<Value: Sendable>(
    _ request: ConfigurationRead<Value>, revision: Int,
    load: @escaping @MainActor () async throws -> Value
  ) async throws -> Value? {
    var delay = Duration.milliseconds(100)
    while revision == configurationRevision {
      try Task.checkCancellation()
      do {
        return try await request.value(revision: revision, load: load)
      } catch CoreError.Session(.configuration, _, _, _, _) {
        // Both read endpoints report this only when newer session metadata overtakes their GET.
        try await Task.sleep(for: delay)
        delay = min(delay * 2, .seconds(2))
      }
    }
    return nil
  }
}
