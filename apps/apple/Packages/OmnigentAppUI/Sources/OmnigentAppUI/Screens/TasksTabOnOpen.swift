import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// Opening a session that has a plan or tasks shows its Tasks tab once they are known (web
/// `TasksTabOnOpen`). Only the opening does: a tab picked afterwards stays. An iPhone keeps the
/// chat in front, as the web leaves a phone's drawer closed.
final class TasksTabOnOpen {
  private var opened: String?
  private let ready = NativeObservation()

  func update(_ input: ConversationContainer, in context: NativeViewContext) {
    let store = input.conversation
    guard opened != store.sessionID else { return }
    ready.bind {
      TasksAdapter.tasksKnown(input.tasks, conversation: store)
    } update: { [weak self] known in
      guard let self, known, opened != store.sessionID else { return }
      opened = store.sessionID
      ready.cancel()
      #if os(iOS)
        guard context.layoutWidth != .compact else { return }
      #endif
      if TasksAdapter.hasTasks(input.tasks, conversation: store) { input.showTasks() }
    }
  }

  func stop() { ready.cancel() }
}

extension TasksAdapter {
  /// Whether the session's tasks are known: its snapshot is read, and its journal too where the
  /// server keeps one.
  static func tasksKnown(_ tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    guard conversation.header != nil else { return false }
    guard let journal = tasks?.journal else { return true }
    return journal != .idle && journal != .loading
  }

  /// The chat's one-line preview of the session's tasks, while it has some (web
  /// `hasTaskPreview`).
  static func preview(
    tasks: SessionTasksStore?, conversation: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?
  ) -> ChatTasksPreviewState? {
    guard tasks?.journal != .loading,
      let view = view(tasks: tasks, conversation: conversation, summary: summary),
      !view.rows.isEmpty
    else { return nil }
    return ChatTasksPreviewState(
      finished: Int(view.finished), total: view.rows.count, text: view.preview,
      planName: view.planName)
  }

  /// Whether the Tasks tab lists anything: a plan, journal tasks or the agent's own list.
  static func hasTasks(_ tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    guard case .shown(let ids) = listedTasks(tasks: tasks, conversation: conversation) else {
      return false
    }
    return !ids.isEmpty
  }
}
