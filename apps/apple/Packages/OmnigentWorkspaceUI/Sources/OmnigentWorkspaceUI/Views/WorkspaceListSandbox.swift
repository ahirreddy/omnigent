/// Whether a managed sandbox can currently serve workspace lists.
public enum WorkspaceListSandbox: Sendable {
  /// Reads can proceed.
  case available
  /// Sending a message wakes the sandbox.
  case asleep
  /// The sandbox is connecting its runner.
  case starting

  func showsHint(loaded: Bool, failure: WorkspaceFailure?) -> Bool {
    self != .available && !loaded && (failure == nil || failure?.kind == .runnerOffline)
  }
}

/// Starts a single list read per appearance and supersedes reads from a previous runner.
final class WorkspaceListLoader {
  private weak var model: AnyObject?
  private var sandbox: WorkspaceListSandbox?
  private var task: Task<Void, Never>?

  func update(
    _ next: WorkspaceListSandbox, model: AnyObject, load: @escaping @MainActor (Bool) async -> Void
  ) {
    guard sandbox != next || self.model !== model else { return }
    let resumed = self.model === model && sandbox != nil && sandbox != .available
    task?.cancel()
    self.model = model
    sandbox = next
    if next == .available {
      task = Task {
        guard !Task.isCancelled else { return }
        await load(resumed)
      }
    }
  }

  func cancel() {
    sandbox = nil
    task?.cancel()
    task = nil
  }
}

extension WorkspaceStatus {
  func sandbox(_ state: WorkspaceListSandbox) {
    switch state {
    #if os(macOS)
      case .starting:
        show("Starting sandbox…", detail: "Files will load when it’s back online.", inline: true)
      case .asleep:
        show(
          "Sandbox is offline", symbol: "icloud.slash",
          detail: "Send a message in the chat to start it again.", inline: true)
    #else
      case .starting: loading("Starting sandbox…")
      case .asleep:
        show(
          "Sandbox Is Asleep", symbol: "powersleep",
          detail: "Send a message in the chat to wake the sandbox.")
    #endif
    case .available: break
    }
  }
}
