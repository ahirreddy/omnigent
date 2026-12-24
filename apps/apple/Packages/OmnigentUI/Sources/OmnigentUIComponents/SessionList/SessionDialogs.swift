import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

// MARK: - SessionRenamePrompt

extension NativeViewContext {
  /// Presents the title editor in the originating window. Return accepts a valid title.
  @discardableResult
  public func sessionRenamePrompt(
    _ renaming: NativeValue<SessionSummary?>, text: NativeValue<String>,
    rename: (@MainActor (SessionSummary, String) -> Void)?
  ) -> Bool {
    guard let session = renaming.value else { return false }
    let finish: @MainActor (Bool) -> Void = { accepted in
      guard renaming.value?.id == session.id else { return }
      renaming.value = nil
      if accepted, let value = Self.sessionTitle(text.value) { rename?(session, value) }
    }
    return showTitleEditor(text, finish: finish)
  }

  #if os(macOS)
    private func showTitleEditor(
      _ text: NativeValue<String>, finish: @escaping @MainActor (Bool) -> Void
    )
      -> Bool
    {
      let title = "Rename Session"
      guard let window = unsafe presentationAnchor?.window, window.attachedSheet == nil else {
        return false
      }
      let alert = NSAlert()
      alert.messageText = title
      let accept = alert.addButton(withTitle: "Rename")
      accept.isEnabled = Self.sessionTitle(text.value) != nil
      alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      let edit = NativeValue(
        get: { text.value },
        set: { [weak accept] value in
          text.value = value
          accept?.isEnabled = Self.sessionTitle(value) != nil
        })
      let editor = ContentField("Title", text: edit, in: self)
      editor.frame = CGRect(x: 0, y: 0, width: 300, height: editor.intrinsicContentSize.height)
      editor.onSubmit = { [weak accept] in accept?.performClick(nil) }
      alert.accessoryView = editor
      alert.window.initialFirstResponder = editor.field
      alert.beginSheetModal(for: window) { finish($0 == .alertFirstButtonReturn) }
      if window.attachedSheet === alert.window {
        editor.focus()
        editor.field.selectText(nil)
      }
      return true
    }
  #else
    private func showTitleEditor(
      _ text: NativeValue<String>, finish: @escaping @MainActor (Bool) -> Void
    )
      -> Bool
    {
      let title = "Rename Session"
      guard let anchor = presentationAnchor, let window = anchor.window,
        let owner = anchor.containingController ?? window.rootViewController,
        owner.presentedViewController == nil
      else { return false }
      let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
      let accept = UIAlertAction(title: "Rename", style: .default) { _ in finish(true) }
      accept.isEnabled = Self.sessionTitle(text.value) != nil
      alert.addTextField { [weak accept] field in
        field.placeholder = "Title"
        field.text = text.value
        field.addAction(
          UIAction { [weak field, weak accept] _ in
            guard let field, field.markedTextRange == nil else { return }
            text.value = field.text ?? ""
            accept?.isEnabled = Self.sessionTitle(text.value) != nil
          }, for: .editingChanged)
      }
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in finish(false) })
      alert.addAction(accept)
      alert.preferredAction = accept
      owner.present(alert, animated: true) { [weak alert] in
        alert?.textFields?.first?.selectAll(nil)
      }
      return true
    }
  #endif

  private static func sessionTitle(_ text: String) -> String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return !value.isEmpty && value.count <= SessionDialogs.maxTitleLength ? value : nil
  }
}

// MARK: - ArchiveWorktreePrompt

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

// MARK: - DeleteSessionsSheet

/// The web's delete confirmation for sessions with worktrees: a table of each session's local
/// git branch with a checkbox to delete it too (opt-in, since it cannot be undone), and an
/// All checkbox for several.
struct DeleteSessionsSheet {
  /// The sessions to delete.
  let sessions: [SessionSummary]
  /// Each session's worktree branch, by session id; sessions without one are not listed.
  let branches: [String: String]
  /// Deletes, with the ids whose branch to delete.
  let delete: @MainActor (_ branchIDs: Set<String>) -> Void
  let cancel: @MainActor () -> Void
  /// That automations running from some of these sessions are deleted too.
  var automationNotice: String?

  private var withBranch: [SessionSummary] { sessions.filter { branches[$0.id] != nil } }

  private var title: String {
    guard sessions.count == 1 else { return "Delete \(sessions.count) sessions?" }
    return automationNotice == nil ? "Delete this session?" : "Delete session and automation?"
  }

  /// The web's warning that deleting sessions an automation runs from deletes the automations:
  /// `count` of the `total` sessions run one; `nil` when none does.
  static func automationNotice(count: Int, total: Int) -> String? {
    switch count {
    case 0: nil
    case _ where total == 1:
      "This session runs an automation. Deleting it also deletes the automation."
    case 1: "1 of these sessions runs an automation. Deleting it also deletes the automation."
    default:
      "\(count) of these sessions run automations. Deleting them also deletes the automations."
    }
  }

  @discardableResult
  func present(in context: NativeViewContext) -> Bool {
    let height = min(540, 290 + 52 * withBranch.count + (automationNotice == nil ? 0 : 52))
    let selection = Selection()
    return context.presentSheet(
      title, size: CGSize(width: 460, height: height),
      showsDone: false, onDismiss: { if !selection.answered { cancel() } },
      content: { sheet in
        makeView(in: sheet, selection: selection, dismiss: sheet.dismiss)
      }) != nil
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    makeView(in: context, selection: Selection(), dismiss: {})
  }

  @Observable fileprivate final class Selection {
    var chosen: Set<String> = []
    var answered = false
  }

  private func makeView(
    in context: NativeViewContext, selection: Selection,
    dismiss: @escaping @MainActor () -> Void
  ) -> NativeView {
    let root = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: ContentInsets(Theme.Spacing.large))
    root.identify("delete-sessions-sheet")
    let body = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    body.append(contentLabel(title, font: context.font(.headline)))
    let subject = sessions.count == 1 ? "session and all its" : "sessions and all their"
    body.append(
      contentLabel(
        "This permanently deletes the \(subject) history. This cannot be undone.",
        font: context.font(.body), color: .secondaryText))
    if let automationNotice {
      let warning = contentCaption(
        automationNotice, symbol: "exclamationmark.triangle.fill",
        in: context)
      warning.identify("delete-sessions-automation-notice")
      body.append(warning)
    }
    if !withBranch.isEmpty { body.append(branchTable(selection, in: context)) }
    root.append(NativeScrollPane(content: body), share: 1)
    let cancelButton = SidebarDialog.button("Cancel", role: .cancel, in: context) {
      selection.answered = true
      dismiss()
      cancel()
    }
    let confirm = SidebarDialog.button(
      "Delete", role: .destructive,
      id: "delete-sessions-confirm", in: context
    ) {
      selection.answered = true
      dismiss()
      delete(selection.chosen)
    }
    root.append(SidebarDialog.footer([cancelButton, confirm]))
    return root
  }

  private func branchTable(_ selection: Selection, in context: NativeViewContext) -> NativeView {
    let list = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: ContentInsets(Theme.Spacing.medium))
    list.append(
      contentLabel(
        "Optionally delete the local git branches of these worktree sessions. This is irreversible.",
        font: context.font(.callout), color: .secondaryText))
    let sessions = withBranch
    if sessions.count > 1 {
      let ids = Set(sessions.map(\.id))
      let all = NativeValue(
        get: { selection.chosen == ids },
        set: { selection.chosen = $0 ? ids : [] })
      list.append(SidebarOption("All branches", value: all, id: "delete-branches-all", in: context))
    }
    for session in sessions {
      guard let branch = branches[session.id] else { continue }
      let value = NativeValue(
        get: { selection.chosen.contains(session.id) },
        set: { enabled in
          if enabled {
            selection.chosen.insert(session.id)
          } else {
            selection.chosen.remove(session.id)
          }
        })
      let row = NativeStack(.vertical, spacing: 2)
      row.append(
        SidebarOption(
          branch, value: value, id: "delete-branch-checkbox",
          label: "Delete branch " + branch, font: Theme.codeFont, in: context))
      row.append(
        contentLabel(
          session.title, font: context.font(.caption1),
          color: .secondaryText, lines: 2))
      list.append(row)
    }
    return list
  }
}

// MARK: - SidebarDialogControls

/// The same option is a checkbox on Mac and a labeled switch on touch screens.
final class SidebarOption: NativeSlot {
  private let observation = NativeObservation()

  init(
    _ title: String, value: NativeValue<Bool>, id: String, label: String? = nil,
    font: NativeFont? = nil, in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    #if os(macOS)
      let button = ContentAction(title, in: context) { value.value.toggle() }
      button.setButtonType(.switch)
      button.font = font ?? context.font(.body)
      button.setAccessibilityLabel(label ?? title)
      button.identify(id)
      content = button
      observation.bind {
        value.value
      } update: { [weak button] in
        button?.state = $0 ? .on : .off
      }
    #else
      let toggle = UISwitch()
      toggle.accessibilityLabel = label ?? title
      toggle.isEnabled = context.isEnabled
      toggle.identify(id)
      toggle.addAction(
        UIAction { [weak toggle] _ in
          if let toggle { value.value = toggle.isOn }
        }, for: .valueChanged)
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      let caption = contentLabel(title, font: font ?? context.font(.body))
      caption.isAccessibilityElement = false
      row.append(caption, share: 1)
      row.append(toggle)
      content = row
      observation.bind {
        value.value
      } update: { [weak toggle] in
        toggle?.isOn = $0
      }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

enum SidebarDialog {
  enum Role { case cancel, accept, destructive }

  static func button(
    _ title: String, role: Role, id: String? = nil,
    in context: NativeViewContext, action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let button = ContentAction(title, in: context, action: action)
    button.identify(id)
    #if os(macOS)
      button.isBordered = true
      button.bezelStyle = .push
      button.hasDestructiveAction = role == .destructive
      button.keyEquivalent = role == .cancel ? "\u{1b}" : "\r"
    #else
      if role == .destructive { button.tintColor = .systemRed }
    #endif
    return button
  }

  static func footer(_ actions: [ContentAction]) -> NativeStack {
    let footer = NativeStack(.horizontal, spacing: Theme.Spacing.medium)
    footer.appendSpace()
    for action in actions { footer.append(action) }
    return footer
  }
}

// MARK: - ProjectDeleteRunningPrompt

/// A project delete waiting on a confirmation: some of its sessions' agents are working, and
/// archiving them stops them.
nonisolated public struct ProjectDeleteRunningRequest: Hashable, Sendable, Identifiable {
  /// The project.
  public var project: SessionProject
  /// Its sessions whose agents are working.
  public var runningCount: Int

  /// The project, as the dialog's identity.
  public var id: String { project.id }

  /// Creates a request.
  public init(project: SessionProject, runningCount: Int) {
    self.project = project
    self.runningCount = runningCount
  }

  /// The dialog's message, as the web words it.
  public var message: String {
    runningCount == 1
      ? "1 session in \(project.name) has an agent still working. Deleting the project archives "
        + "it, which stops its agent."
      : "\(runningCount) sessions in \(project.name) have agents still working. Deleting the "
        + "project archives them, which stops their agents."
  }
}

extension NativeViewContext {
  /// Asks again before deleting a project whose agents are working.
  @discardableResult
  public func projectDeleteRunningPrompt(
    _ request: NativeValue<ProjectDeleteRunningRequest?>,
    delete: @escaping @MainActor (SessionProject) -> Void
  ) -> Bool {
    guard let pending = request.value else { return false }
    return confirm(
      "Delete project?", message: pending.message, accept: "Delete Anyway",
      identifier: "project-delete-anyway", destructive: true, onCancel: { request.value = nil },
      action: {
        request.value = nil
        delete(pending.project)
      })
  }
}
