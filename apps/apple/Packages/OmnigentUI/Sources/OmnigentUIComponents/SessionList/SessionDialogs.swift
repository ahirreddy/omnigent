import Foundation
import OmnigentPlatform

/// The sidebar's session prompts: Rename, and the Delete, bulk Delete, Leave and Stop
/// confirmations.
struct SessionDialogs {
  @NativeValue var renaming: SessionSummary?
  @NativeValue var renameText: String
  @NativeValue var confirmingDelete: SessionSummary?
  @NativeValue var confirmingBulkDelete: [SessionSummary]
  @NativeValue var confirmingLeave: SessionSummary?
  @NativeValue var confirmingStop: SessionSummary?
  /// Per-session facts: whether Stop also stops a runner, and the worktree branch a delete
  /// can clean up.
  let rowInfo: [String: SessionRowInfo]
  let actions: SessionListActions
  /// Runs after a bulk delete is confirmed.
  let deletedMany: () -> Void

  /// The server's limit.
  static let maxTitleLength = 120

  @discardableResult
  func present(in context: NativeViewContext) -> Bool {
    if renaming != nil {
      return context.sessionRenamePrompt($renaming, text: $renameText, rename: actions.rename)
    }
    if let session = confirmingLeave {
      return context.confirm(
        "Leave this session?", message: "You lose access until someone shares it with you again.",
        accept: "Leave", destructive: true, onCancel: { confirmingLeave = nil },
        action: {
          confirmingLeave = nil
          actions.leave?(session)
        })
    }
    if let session = confirmingDelete {
      return delete([session], bulk: false, in: context)
    }
    if !confirmingBulkDelete.isEmpty {
      return delete(confirmingBulkDelete, bulk: true, in: context)
    }
    return StopSessionConfirmation(
      confirming: $confirmingStop,
      runsOnHost: { rowInfo[$0.id]?.runsOnHost == true }, stop: actions.stop
    ).present(in: context)
  }

  private func delete(_ sessions: [SessionSummary], bulk: Bool, in context: NativeViewContext)
    -> Bool
  {
    let notice = automationNotice(sessions)
    let dismiss: @MainActor () -> Void = {
      if bulk { confirmingBulkDelete = [] } else { confirmingDelete = nil }
    }
    if let action = actions.deleteWithBranch,
      sessions.contains(where: { rowInfo[$0.id]?.branch != nil })
    {
      return DeleteSessionsSheet(
        sessions: sessions, branches: rowInfo.compactMapValues(\.branch),
        delete: { selected in
          dismiss()
          for session in sessions { action(session, selected.contains(session.id)) }
          if bulk { deletedMany() }
        }, cancel: dismiss, automationNotice: notice
      ).present(in: context)
    }
    let title =
      bulk ? bulkTitle : notice == nil ? "Delete this session?" : "Delete session and automation?"
    let message =
      bulk
      ? "This permanently deletes the sessions and their history."
      : "This permanently deletes the session and its history."
    return context.confirm(
      title, message: [message, notice].compactMap(\.self).joined(separator: " "),
      accept: "Delete", destructive: true, onCancel: dismiss
    ) {
      dismiss()
      for session in sessions { actions.delete?(session) }
      if bulk { deletedMany() }
    }
  }

  private func automationNotice(_ sessions: [SessionSummary]) -> String? {
    guard actions.deletesSourceAutomations else { return nil }
    return DeleteSessionsSheet.automationNotice(
      count: sessions.filter { $0.automationSourceID != nil }.count, total: sessions.count)
  }

  /// The web's branch cleanup applies when the host can delete branches and one has a branch.
  private var bulkTitle: String {
    confirmingBulkDelete.count == 1
      ? "Delete 1 session?" : "Delete \(confirmingBulkDelete.count) sessions?"
  }
}

/// The web's "Stop session?" confirmation, for the row menu and the session menu.
struct StopSessionConfirmation {
  @NativeValue var confirming: SessionSummary?
  let runsOnHost: (SessionSummary) -> Bool
  let stop: (@MainActor (SessionSummary) -> Void)?

  @discardableResult
  func present(in context: NativeViewContext) -> Bool {
    guard let session = confirming else { return false }
    return context.confirm(
      "Stop session?", message: Self.message(session, runsOnHost: runsOnHost(session)),
      accept: "Stop session", identifier: "stop-session-confirm", destructive: true,
      onCancel: { confirming = nil },
      action: {
        confirming = nil
        stop?(session)
      })
  }

  static func message(_ session: SessionSummary, runsOnHost: Bool) -> String {
    let runner = runsOnHost ? " and stops its runner, including side chats running on it" : ""
    return
      "This terminates the running session for \u{201C}\(session.title)\u{201D}\(runner). Conversation histories are kept."
  }
}
