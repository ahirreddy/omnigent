public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What archiving does with the sessions' git worktrees, as the web's `useArchiveWorktreePrompt`:
/// remove them, keep them, or ask, from Settings › Git's "When archiving a worktree session".
nonisolated public enum ArchiveWorktreeDecision: Hashable, Sendable {
  /// Archive now, removing the worktrees of these sessions (none to archive only).
  case archive(deletingWorktrees: Set<String>)
  /// Ask first; these sessions have worktrees.
  case ask(worktreeSessionIDs: Set<String>)

  /// The decision for archiving sessions.
  /// - Parameters:
  ///   - worktreeSessionIDs: The sessions being archived that have a git worktree.
  ///   - cleanupSupported: The server can remove worktrees on archive.
  ///   - preference: The saved ``GitPreferences/deleteWorktreesOnArchiveKey`` value.
  /// - Returns: The decision.
  public static func resolve(
    worktreeSessionIDs: Set<String>, cleanupSupported: Bool, preference: String?
  ) -> Self {
    guard cleanupSupported, !worktreeSessionIDs.isEmpty else {
      return .archive(deletingWorktrees: [])
    }
    switch preference {
    case "true": return .archive(deletingWorktrees: worktreeSessionIDs)
    case "false": return .archive(deletingWorktrees: [])
    default: return .ask(worktreeSessionIDs: worktreeSessionIDs)
    }
  }
}

/// An archive waiting on the worktree question.
nonisolated public struct ArchiveWorktreeRequest: Hashable, Sendable, Identifiable {
  /// The sessions being archived.
  public var sessionIDs: [String]
  /// Those of them with a git worktree.
  public var worktreeSessionIDs: Set<String>

  /// The sessions, as the dialog's identity.
  public var id: [String] { sessionIDs }

  /// Creates a request.
  /// - Parameters:
  ///   - sessionIDs: The sessions being archived.
  ///   - worktreeSessionIDs: Those with a worktree.
  public init(sessionIDs: [String], worktreeSessionIDs: Set<String>) {
    self.sessionIDs = sessionIDs
    self.worktreeSessionIDs = worktreeSessionIDs
  }
}

/// An archive waiting on a confirmation: some of the sessions' agents are still working.
nonisolated public struct ArchiveRunningRequest: Hashable, Sendable, Identifiable {
  /// The sessions being archived.
  public var sessionIDs: [String]
  /// How many of them are working: running, waiting on an approval, or with background work.
  public var runningCount: Int

  /// The sessions, as the dialog's identity.
  public var id: [String] { sessionIDs }

  /// Creates a request.
  public init(sessionIDs: [String], runningCount: Int) {
    self.sessionIDs = sessionIDs
    self.runningCount = runningCount
  }

  /// The dialog's title, as the web words it.
  public var title: String {
    if sessionIDs.count == 1 { return "Archive running session?" }
    return runningCount == 1
      ? "Archive a running session?" : "Archive \(runningCount) running sessions?"
  }

  /// The dialog's message, as the web words it.
  public var message: String {
    if sessionIDs.count == 1 {
      return "This session's agent is still working. Archiving stops it. You can unarchive the "
        + "session later."
    }
    if runningCount == 1 {
      return "1 of the \(sessionIDs.count) sessions you're archiving has an agent still working. "
        + "Archiving stops it. You can unarchive sessions later."
    }
    return "\(runningCount) of the \(sessionIDs.count) sessions you're archiving have agents still "
      + "working. Archiving stops them. You can unarchive sessions later."
  }
}

extension NativeViewContext {
  /// Asks before archiving sessions whose agents are still working.
  @discardableResult
  public func archiveRunningPrompt(
    _ request: NativeValue<ArchiveRunningRequest?>,
    archive: @escaping @MainActor (ArchiveRunningRequest) -> Void
  ) -> Bool {
    guard let pending = request.value else { return false }
    return confirm(
      pending.title, message: pending.message, accept: "Archive",
      identifier: "archive-running-confirm", destructive: true, onCancel: { request.value = nil },
      action: {
        request.value = nil
        archive(pending)
      })
  }

  /// Asks whether archiving should remove worktrees and remember that preference.
  @discardableResult
  public func archiveWorktreePrompt(
    _ request: NativeValue<ArchiveWorktreeRequest?>,
    choose: @escaping @MainActor (ArchiveWorktreeRequest, _ delete: Bool, _ remember: Bool) -> Void
  ) -> Bool {
    guard let pending = request.value else { return false }
    let count = pending.worktreeSessionIDs.count
    let title = count > 1 ? "Also delete the worktrees?" : "Also delete the worktree?"
    let destructive = count > 1 ? "Delete Worktrees" : "Delete Worktree"
    let message =
      (count > 1
        ? "\(count) of the sessions you're archiving have a git worktree."
        : "This session has a git worktree.")
      + " Deleting removes the worktree folder, including uncommitted changes. The branch is"
      + " kept. You can change this in Settings › Git."
    let finish: @MainActor (Bool, Bool) -> Void = { delete, remember in
      guard request.value == pending else { return }
      request.value = nil
      choose(pending, delete, remember)
    }
    #if os(macOS)
      guard let window = unsafe presentationAnchor?.window, window.attachedSheet == nil else {
        return false
      }
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = message
      alert.showsSuppressionButton = true
      alert.suppressionButton?.title = "Remember my choice"
      let remove = alert.addButton(withTitle: destructive)
      remove.identify("archive-worktree-delete")
      remove.hasDestructiveAction = true
      remove.keyEquivalent = ""
      let keep = alert.addButton(withTitle: "Archive Only")
      keep.identify("archive-worktree-keep")
      keep.keyEquivalent = "\r"
      alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      alert.beginSheetModal(for: window) { reply in
        let remember = alert.suppressionButton?.state == .on
        switch reply {
        case .alertFirstButtonReturn: finish(true, remember)
        case .alertSecondButtonReturn: finish(false, remember)
        default: request.value = nil
        }
      }
      return true
    #else
      return ArchiveWorktreeOptions(title: title, message: message, destructive: destructive)
        .present(
          in: self, cancel: { if request.value == pending { request.value = nil } }, finish: finish)
    #endif
  }
}

#if os(iOS)
  private struct ArchiveWorktreeOptions {
    let title: String
    let message: String
    let destructive: String

    func present(
      in context: NativeViewContext, cancel: @escaping @MainActor () -> Void,
      finish: @escaping @MainActor (Bool, Bool) -> Void
    ) -> Bool {
      var remember = false
      return context.presentSheet(
        title, size: CGSize(width: 420, height: 380),
        showsDone: false, onDismiss: cancel
      ) { sheet in
        let body = NativeStack(.vertical, spacing: Theme.Spacing.medium, insets: ContentInsets(20))
        body.append(contentLabel(message, font: sheet.font(.body)))
        body.append(
          SidebarOption(
            "Remember my choice",
            value: NativeValue(get: { remember }, set: { remember = $0 }),
            id: "archive-worktree-remember", in: sheet))
        body.append(
          SidebarDialog.button(
            destructive, role: .destructive,
            id: "archive-worktree-delete", in: sheet
          ) {
            sheet.dismiss()
            finish(true, remember)
          })
        body.append(
          SidebarDialog.button(
            "Archive Only", role: .accept,
            id: "archive-worktree-keep", in: sheet
          ) {
            sheet.dismiss()
            finish(false, remember)
          })
        body.append(SidebarDialog.button("Cancel", role: .cancel, in: sheet, action: sheet.dismiss))
        return NativeScrollPane(content: body)
      } != nil
    }
  }
#endif
