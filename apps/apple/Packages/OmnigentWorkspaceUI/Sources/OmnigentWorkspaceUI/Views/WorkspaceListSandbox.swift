public import SwiftUI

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

  @ViewBuilder var hint: some View {
    switch self {
    case .starting:
      ProgressView("Starting sandbox…").frame(maxWidth: .infinity, maxHeight: .infinity)
    case .asleep:
      ContentUnavailableView(
        "Sandbox Is Asleep", systemImage: "powersleep",
        description: Text("Send a message in the chat to wake the sandbox."))
    case .available: EmptyView()
    }
  }
}

/// A ready runner supersedes reads started before its sandbox launched.
struct WorkspaceListLoad: ViewModifier {
  let sandbox: WorkspaceListSandbox
  let load: @MainActor (Bool) async -> Void
  @State private var waiting = false

  func body(content: Content) -> some View {
    content.task(id: sandbox) {
      guard sandbox == .available else {
        waiting = true
        return
      }
      let resumed = waiting
      waiting = false
      await load(resumed)
    }
  }
}
