import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

struct SessionDialogs {
  @NativeValue var renaming: SessionSummary?
  @NativeValue var renameText: String
  @NativeValue var confirmingDelete: SessionSummary?
  @NativeValue var confirmingBulkDelete: [SessionSummary]
  @NativeValue var confirmingLeave: SessionSummary?
  @NativeValue var confirmingStop: SessionSummary?
  let rowInfo: [String: SessionRowInfo]
  let actions: SessionListActions
  let deletedMany: () -> Void
  static let maxTitleLength = 120

  @discardableResult func present(in context: NativeViewContext) -> Bool {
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
    if let session = confirmingDelete { return delete([session], bulk: false, in: context) }
    if !confirmingBulkDelete.isEmpty { return delete(confirmingBulkDelete, bulk: true, in: context) }
    return StopSessionConfirmation(
      confirming: $confirmingStop, runsOnHost: { rowInfo[$0.id]?.runsOnHost == true },
      stop: actions.stop
    ).present(in: context)
  }

  private func delete(_ sessions: [SessionSummary], bulk: Bool, in context: NativeViewContext)
    -> Bool
  {
    let notice =
      actions.deletesSourceAutomations
      ? DeleteSessionsSheet.automationNotice(
        count: sessions.filter { $0.automationSourceID != nil }.count, total: sessions.count) : nil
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
    let bulkTitle =
      confirmingBulkDelete.count == 1
      ? "Delete 1 session?" : "Delete \(confirmingBulkDelete.count) sessions?"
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
}

struct StopSessionConfirmation {
  @NativeValue var confirming: SessionSummary?
  let runsOnHost: (SessionSummary) -> Bool
  let stop: (@MainActor (SessionSummary) -> Void)?

  @discardableResult func present(in context: NativeViewContext) -> Bool {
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

extension NativeViewContext {
  /// Presents the session rename prompt in the originating window.
  @discardableResult public func sessionRenamePrompt(
    _ renaming: NativeValue<SessionSummary?>, text: NativeValue<String>,
    rename: (@MainActor (SessionSummary, String) -> Void)?
  ) -> Bool {
    guard let session = renaming.value else { return false }
    return showTitleEditor(text) { accepted in
      guard renaming.value?.id == session.id else { return }
      renaming.value = nil
      if accepted, let value = Self.sessionTitle(text.value) { rename?(session, value) }
    }
  }

  private static func sessionTitle(_ text: String) -> String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return !value.isEmpty && value.count <= SessionDialogs.maxTitleLength ? value : nil
  }

  /// Asks before archiving sessions whose agents are still working.
  @discardableResult public func archiveRunningPrompt(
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
  @discardableResult public func archiveWorktreePrompt(
    _ request: NativeValue<ArchiveWorktreeRequest?>,
    choose: @escaping @MainActor (ArchiveWorktreeRequest, _ delete: Bool, _ remember: Bool) -> Void
  ) -> Bool {
    guard let pending = request.value else { return false }
    let count = pending.worktreeSessionIDs.count
    let message =
      (count > 1
        ? "\(count) of the sessions you're archiving have a git worktree."
        : "This session has a git worktree.")
      + " Deleting removes the worktree folder, including uncommitted changes. The branch is kept. You can change this in Settings › Git."
    return presentArchiveWorktree(
      title: count > 1 ? "Also delete the worktrees?" : "Also delete the worktree?",
      message: message, destructive: count > 1 ? "Delete Worktrees" : "Delete Worktree",
      cancel: { if request.value == pending { request.value = nil } },
      finish: { delete, remember in
        guard request.value == pending else { return }
        request.value = nil
        choose(pending, delete, remember)
      })
  }

  /// Asks before deleting a project whose agents are still working.
  @discardableResult public func projectDeleteRunningPrompt(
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

  #if os(macOS)
    private func showTitleEditor(
      _ text: NativeValue<String>, finish: @escaping @MainActor (Bool) -> Void
    ) -> Bool {
      guard let window = unsafe presentationAnchor?.window, window.attachedSheet == nil else {
        return false
      }
      let alert = NSAlert()
      alert.messageText = "Rename Session"
      let accept = alert.addButton(withTitle: "Rename")
      accept.isEnabled = Self.sessionTitle(text.value) != nil
      alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      let editor = ContentField(
        "Title",
        text: NativeValue(
          get: { text.value },
          set: { [weak accept] in
            text.value = $0
            accept?.isEnabled = Self.sessionTitle($0) != nil
          }), in: self)
      editor.frame = CGRect(x: 0, y: 0, width: 300, height: editor.intrinsicContentSize.height)
      editor.onSubmit = { [weak accept] in accept?.performClick(nil) }
      (alert.accessoryView, alert.window.initialFirstResponder) = (editor, editor.field)
      alert.beginSheetModal(for: window) { finish($0 == .alertFirstButtonReturn) }
      if window.attachedSheet === alert.window {
        editor.focus()
        editor.field.selectText(nil)
      }
      return true
    }

    private func presentArchiveWorktree(
      title: String, message: String, destructive: String,
      cancel: @escaping @MainActor () -> Void, finish: @escaping @MainActor (Bool, Bool) -> Void
    ) -> Bool {
      guard let window = unsafe presentationAnchor?.window, window.attachedSheet == nil else {
        return false
      }
      let alert = NSAlert()
      (alert.messageText, alert.informativeText, alert.showsSuppressionButton) = (
        title, message, true
      )
      alert.suppressionButton?.title = "Remember my choice"
      let remove = alert.addButton(withTitle: destructive)
      remove.identify("archive-worktree-delete")
      (remove.hasDestructiveAction, remove.keyEquivalent) = (true, "")
      let keep = alert.addButton(withTitle: "Archive Only")
      keep.identify("archive-worktree-keep")
      keep.keyEquivalent = "\r"
      alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      alert.beginSheetModal(for: window) { reply in
        let remember = alert.suppressionButton?.state == .on
        switch reply {
        case .alertFirstButtonReturn: finish(true, remember)
        case .alertSecondButtonReturn: finish(false, remember)
        default: cancel()
        }
      }
      return true
    }
  #else
    private func showTitleEditor(
      _ text: NativeValue<String>, finish: @escaping @MainActor (Bool) -> Void
    ) -> Bool {
      guard let anchor = presentationAnchor, let window = anchor.window,
        let owner = anchor.containingController ?? window.rootViewController,
        owner.presentedViewController == nil
      else { return false }
      let alert = UIAlertController(title: "Rename Session", message: nil, preferredStyle: .alert)
      let accept = UIAlertAction(title: "Rename", style: .default) { _ in finish(true) }
      accept.isEnabled = Self.sessionTitle(text.value) != nil
      alert.addTextField { [weak accept] field in
        (field.placeholder, field.text) = ("Title", text.value)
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

    private func presentArchiveWorktree(
      title: String, message: String, destructive: String,
      cancel: @escaping @MainActor () -> Void, finish: @escaping @MainActor (Bool, Bool) -> Void
    ) -> Bool {
      var remember = false
      return presentSheet(
        title, size: CGSize(width: 420, height: 380), showsDone: false, onDismiss: cancel,
        content: { sheet in
          let body = NativeStack(
            .vertical, spacing: Theme.Spacing.medium, insets: ContentInsets(20))
          body.append(contentLabel(message, font: sheet.font(.body)))
          body.append(
            SidebarOption(
              "Remember my choice", value: NativeValue(get: { remember }, set: { remember = $0 }),
              id: "archive-worktree-remember", in: sheet))
          body.append(
            SidebarDialog.button(
              destructive, role: .destructive, id: "archive-worktree-delete", in: sheet
            ) {
              sheet.dismiss()
              finish(true, remember)
            })
          body.append(
            SidebarDialog.button(
              "Archive Only", role: .accept, id: "archive-worktree-keep", in: sheet
            ) {
              sheet.dismiss()
              finish(false, remember)
            })
          body.append(
            SidebarDialog.button("Cancel", role: .cancel, in: sheet, action: sheet.dismiss))
          return NativeScrollPane(content: body)
        }) != nil
    }
  #endif
}

/// Archive worktree cleanup decision derived from server support and user preference.
nonisolated public enum ArchiveWorktreeDecision: Hashable, Sendable {
  /// Archive now, removing worktrees for the specified session IDs.
  case archive(deletingWorktrees: Set<String>)
  /// Prompt the user before archiving the specified worktree sessions.
  case ask(worktreeSessionIDs: Set<String>)

  /// Resolves the worktree cleanup decision for a set of sessions.
  public static func resolve(
    worktreeSessionIDs: Set<String>, cleanupSupported: Bool, preference: String?
  ) -> Self {
    guard cleanupSupported, !worktreeSessionIDs.isEmpty else {
      return .archive(deletingWorktrees: [])
    }
    return switch preference {
    case "true": .archive(deletingWorktrees: worktreeSessionIDs)
    case "false": .archive(deletingWorktrees: [])
    default: .ask(worktreeSessionIDs: worktreeSessionIDs)
    }
  }
}

/// Pending archive waiting on worktree deletion confirmation.
nonisolated public struct ArchiveWorktreeRequest: Hashable, Sendable, Identifiable {
  /// Sessions being archived.
  public var sessionIDs: [String]
  /// Subset of sessions with a git worktree.
  public var worktreeSessionIDs: Set<String>
  /// Dialog identity derived from the session IDs.
  public var id: [String] { sessionIDs }
  /// Creates an archive worktree request.
  public init(sessionIDs: [String], worktreeSessionIDs: Set<String>) {
    (self.sessionIDs, self.worktreeSessionIDs) = (sessionIDs, worktreeSessionIDs)
  }
}

/// Pending archive waiting on confirmation while agents are still working.
nonisolated public struct ArchiveRunningRequest: Hashable, Sendable, Identifiable {
  /// Sessions being archived.
  public var sessionIDs: [String]
  /// Number of sessions whose agent is still working.
  public var runningCount: Int
  /// Dialog identity derived from the session IDs.
  public var id: [String] { sessionIDs }
  /// Creates an archive running request.
  public init(sessionIDs: [String], runningCount: Int) {
    (self.sessionIDs, self.runningCount) = (sessionIDs, runningCount)
  }
  /// Confirmation dialog title.
  public var title: String {
    if sessionIDs.count == 1 { return "Archive running session?" }
    return runningCount == 1
      ? "Archive a running session?" : "Archive \(runningCount) running sessions?"
  }
  /// Confirmation dialog message.
  public var message: String {
    if sessionIDs.count == 1 {
      return
        "This session's agent is still working. Archiving stops it. You can unarchive the session later."
    }
    return runningCount == 1
      ? "1 of the \(sessionIDs.count) sessions you're archiving has an agent still working. Archiving stops it. You can unarchive sessions later."
      : "\(runningCount) of the \(sessionIDs.count) sessions you're archiving have agents still working. Archiving stops them. You can unarchive sessions later."
  }
}

/// Pending project deletion waiting on confirmation while agents are still working.
nonisolated public struct ProjectDeleteRunningRequest: Hashable, Sendable, Identifiable {
  /// Project being deleted.
  public var project: SessionProject
  /// Number of sessions whose agent is still working.
  public var runningCount: Int
  /// Dialog identity derived from the project ID.
  public var id: String { project.id }
  /// Creates a project delete running request.
  public init(project: SessionProject, runningCount: Int) {
    (self.project, self.runningCount) = (project, runningCount)
  }
  /// Confirmation dialog message.
  public var message: String {
    runningCount == 1
      ? "1 session in \(project.name) has an agent still working. Deleting the project archives it, which stops its agent."
      : "\(runningCount) sessions in \(project.name) have agents still working. Deleting the project archives them, which stops their agents."
  }
}

struct DeleteSessionsSheet {
  let sessions: [SessionSummary]
  let branches: [String: String]
  let delete: @MainActor (_ branchIDs: Set<String>) -> Void
  let cancel: @MainActor () -> Void
  var automationNotice: String?

  private var withBranch: [SessionSummary] { sessions.filter { branches[$0.id] != nil } }
  private var title: String {
    sessions.count == 1
      ? (automationNotice == nil ? "Delete this session?" : "Delete session and automation?")
      : "Delete \(sessions.count) sessions?"
  }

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

  @discardableResult func present(in context: NativeViewContext) -> Bool {
    let height = min(540, 290 + 52 * withBranch.count + (automationNotice == nil ? 0 : 52))
    let selection = Selection()
    return context.presentSheet(
      title, size: CGSize(width: 460, height: height), showsDone: false,
      onDismiss: { if !selection.answered { cancel() } },
      content: { makeView(in: $0, selection: selection, dismiss: $0.dismiss) }) != nil
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    makeView(in: context, selection: Selection(), dismiss: {})
  }

  @Observable fileprivate final class Selection {
    var chosen: Set<String> = []
    var answered = false
  }

  private func makeView(
    in context: NativeViewContext, selection: Selection, dismiss: @escaping @MainActor () -> Void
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
        automationNotice, symbol: "exclamationmark.triangle.fill", in: context)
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
      "Delete", role: .destructive, id: "delete-sessions-confirm", in: context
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
      .vertical, spacing: Theme.Spacing.small, insets: ContentInsets(Theme.Spacing.medium))
    list.append(
      contentLabel(
        "Optionally delete the local git branches of these worktree sessions. This is irreversible.",
        font: context.font(.callout), color: .secondaryText))
    let sessions = withBranch
    if sessions.count > 1 {
      let ids = Set(sessions.map(\.id))
      list.append(
        SidebarOption(
          "All branches",
          value: NativeValue(
            get: { selection.chosen == ids }, set: { selection.chosen = $0 ? ids : [] }),
          id: "delete-branches-all", in: context))
    }
    for session in sessions {
      guard let branch = branches[session.id] else { continue }
      let value = NativeValue(
        get: { selection.chosen.contains(session.id) },
        set: {
          if $0 { selection.chosen.insert(session.id) } else { selection.chosen.remove(session.id) }
        })
      let row = NativeStack(.vertical, spacing: 2)
      row.append(
        SidebarOption(
          branch, value: value, id: "delete-branch-checkbox", label: "Delete branch " + branch,
          font: Theme.codeFont, in: context))
      row.append(
        contentLabel(session.title, font: context.font(.caption1), color: .secondaryText, lines: 2))
      list.append(row)
    }
    return list
  }
}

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
      button.configureAccessibility(id: id, label: label ?? title)
      content = button
      observation.bind { value.value } update: { [weak button] in button?.state = $0 ? .on : .off }
    #else
      let toggle = NativeToggle(label: label ?? title, id: id) { value.value = $0 }
      toggle.isEnabled = context.isEnabled
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      let caption = contentLabel(title, font: font ?? context.font(.body))
      caption.configureAccessibility(isElement: false)
      row.append(caption, share: 1)
      row.append(toggle)
      content = row
      observation.bind { value.value } update: { [weak toggle] in toggle?.isOn = $0 }
    #endif
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

enum SidebarDialog {
  enum Role { case cancel, accept, destructive }

  static func button(
    _ title: String, role: Role, id: String? = nil, in context: NativeViewContext,
    action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let button = ContentAction(title, in: context, action: action)
    button.identify(id)
    #if os(macOS)
      (button.isBordered, button.bezelStyle, button.hasDestructiveAction, button.keyEquivalent) = (
        true, .push, role == .destructive, role == .cancel ? "\u{1b}" : "\r"
      )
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

/// Server title search results for the Nests picker.
nonisolated public struct NestSearchResults: Hashable, Sendable {
  /// Owned sessions whose title matches ``query``.
  public var found: [SessionSummary]
  /// Search text answered by ``found``.
  public var query: String
  /// Whether a search page is currently loading.
  public var isSearching: Bool
  /// Whether the last search request failed.
  public var failed: Bool
  /// Whether more matches can be loaded.
  public var hasMore: Bool
  /// Creates nest search results.
  public init(
    found: [SessionSummary] = [], query: String = "", isSearching: Bool = false,
    failed: Bool = false, hasMore: Bool = false
  ) {
    (self.found, self.query, self.isSearching, self.failed, self.hasMore) = (
      found, query, isSearching, failed, hasMore
    )
  }
}

/// Actions offered by ``NestPickerSheet``.
public struct NestPickerActions {
  /// Moves the session into the chosen session's nest.
  public var join: @MainActor (SessionSummary) -> Void
  /// Removes the session from its nest, or `nil` when not nested.
  public var leave: (@MainActor () -> Void)?
  /// Loads the next page of matches or retries a failed page.
  public var more: @MainActor () -> Void
  /// Closes the picker.
  public var dismiss: @MainActor () -> Void
  /// Creates nest picker actions.
  public init(
    join: @escaping @MainActor (SessionSummary) -> Void, leave: (@MainActor () -> Void)?,
    more: @escaping @MainActor () -> Void, dismiss: @escaping @MainActor () -> Void
  ) {
    self.join = join
    self.leave = leave
    self.more = more
    self.dismiss = dismiss
  }
}

/// Moves a session into another nest, combining local nests with server search results.
public struct NestPickerSheet {
  private let session: SessionSummary
  private let local: [SessionSummary]
  private let isShared: (String) -> Bool
  private let results: NestSearchResults
  @NativeValue private var query: String
  private let actions: NestPickerActions

  /// Creates the nest picker sheet.
  public init(
    session: SessionSummary, local: [SessionSummary], isShared: @escaping (String) -> Bool,
    results: NestSearchResults, query: NativeValue<String>, actions: NestPickerActions
  ) {
    (self.session, self.local, self.results, self.actions) = (session, local, results, actions)
    self.isShared = isShared
    _query = query
  }

  static func destinations(
    for session: SessionSummary, local: [SessionSummary], results: NestSearchResults,
    query: String, isShared: (String) -> Bool
  ) -> [SessionSummary] {
    let text = query.trimmingCharacters(in: .whitespaces)
    let matching = local.filter { text.isEmpty || label($0).localizedCaseInsensitiveContains(text) }
    return SidebarFamilies.nestDestinations(
      for: session, among: matching + (results.query == text ? results.found : []),
      isShared: isShared)
  }

  static func label(_ row: SessionSummary) -> String {
    row.family?.representativeTitle ?? row.title
  }

  var entries: [NestPickerEntry] {
    var entries = Self.destinations(
      for: session, local: local, results: results, query: query, isShared: isShared
    ).map(NestPickerEntry.destination)
    if results.isSearching {
      entries.append(.searching)
    } else if entries.isEmpty, results.query == query.trimmingCharacters(in: .whitespaces) {
      entries.append(.empty)
    }
    if results.hasMore || results.failed { entries.append(.page(retry: results.failed)) }
    return entries
  }

  /// Creates the picker with a persistent search field and reusable native list.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let pane = NestPickerPane(context: context)
    update(pane, in: context)
    return pane
  }

  /// Refreshes results while preserving keyboard focus and scroll position.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let pane = view as? NestPickerPane else { return }
    pane.update(actions, in: context)
    pane.observation.bind { query } update: { [weak pane] _ in
      guard let pane else { return }
      pane.search.mount(
        SearchField(
          "Search nests", text: $query, identifier: "nest-search", isFocused: pane.focus,
          escape: {
            actions.dismiss()
            return true
          }), in: context)
      pane.list.show(entries, actions: actions, in: context)
    }
  }
}

private final class NestPickerPane: NativeLayoutView {
  let observation = NativeObservation()
  let search = NativeSlot(frame: .zero)
  let list = NestPickerListView(frame: .zero)
  let focus: NativeValue<Bool>
  private let content = NativeStack(
    spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
  private let cancel: ContentAction
  private let leave: ContentAction

  init(context: NativeViewContext) {
    (cancel, leave) = (
      SidebarDialog.button("Cancel", role: .cancel, in: context) {},
      ContentAction("Remove from Nest", in: context) {}
    )
    #if os(macOS)
      focus = NativeValue.local(true)
    #else
      focus = NativeValue.local(false)
    #endif
    super.init(frame: .zero)
    addSubview(content)
    configureAccessibility(id: "nest-picker", label: "Move to nest", role: .group)
    let (title, footer) = (
      contentLabel("Move to Nest", font: context.font(.headline)), NativeStack(.horizontal)
    )
    #if os(macOS)
      content.append(title)
      footer.append(leave)
      footer.appendSpace()
      footer.append(cancel)
    #else
      let header = NativeStack(.horizontal)
      header.append(cancel)
      header.appendSpace()
      header.append(title)
      header.appendSpace()
      content.append(header)
      footer.appendSpace()
      footer.append(leave)
      footer.appendSpace()
    #endif
    content.append(search)
    content.append(list, share: 1)
    content.append(footer)
  }

  func update(_ actions: NestPickerActions, in context: NativeViewContext) {
    cancel.invoke = actions.dismiss
    leave.invoke = actions.leave ?? {}
    (cancel.isEnabled, leave.isHidden, leave.isEnabled) = (
      context.isEnabled, actions.leave == nil, context.isEnabled
    )
    content.invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 420, height: limit.height ?? 450)
  }
}

enum NestPickerEntry: Identifiable {
  nonisolated enum ID: Hashable, Sendable {
    case family(String)
    case searching, empty, page
  }
  case destination(SessionSummary)
  case searching, empty
  case page(retry: Bool)

  var id: ID {
    switch self {
    case .destination(let row): .family(row.family?.id ?? row.id)
    case .searching: .searching
    case .empty: .empty
    case .page: .page
    }
  }
  var title: String {
    switch self {
    case .destination(let row): NestPickerSheet.label(row)
    case .searching: "Searching\u{2026}"
    case .empty: "No other nests"
    case .page(let retry): retry ? "Retry" : "Show More"
    }
  }
  var isAction: Bool {
    switch self {
    case .destination, .page: true
    case .searching, .empty: false
    }
  }
  var accessibilityID: String? {
    switch self {
    case .destination(let row): "nest-destination-\(row.id)"
    case .page: "nest-search-more"
    case .searching, .empty: nil
    }
  }
}

final class NestPickerListView: NativeSlot {
  let list: NativeListView<Int, NestPickerEntry.ID>
  private var entriesByID: [NestPickerEntry.ID: NestPickerEntry] = [:]
  private var actions: NestPickerActions?
  private var context = NativeViewContext()
  #if os(macOS)
    private var currentRowHeight: CGFloat = 28
  #endif

  override init(frame: CGRect) {
    #if os(macOS)
      let rowHeight: NativeListRowHeight<NestPickerEntry.ID> = .fixed(28)
    #else
      let rowHeight: NativeListRowHeight<NestPickerEntry.ID> = .automatic(estimated: 44)
    #endif
    list = NativeListView(style: .plain, scrolls: true, rowHeight: rowHeight)
    super.init(frame: frame)
    content = list
    (list.selectionMode, list.highlightStyle) = (.none, .none)
    list.reuseID = { _ in "nest-entry" }
    list.makeRow = { _ in NestPickerRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let row = view as? NestPickerRowView, let entry = entriesByID[id] else {
        return
      }
      row.show(entry, in: context) { [weak self] in self?.activate(id) ?? false }
    }
    #if os(macOS)
      list.scrollView?.borderType = .bezelBorder
      list.allowsInnerControlFocus = true
    #else
      (
        list.tableView.accessibilityIdentifier, list.tableView.selectionFollowsFocus,
        list.activationPolicy
      ) = ("nest-picker-list", false, .singleClick)
      list.canSelect = { [weak self] id in self?.entriesByID[id]?.isAction == true }
      list.onActivate = { [weak self] id, _ in _ = self?.activate(id) }
    #endif
  }

  func show(_ next: [NestPickerEntry], actions: NestPickerActions, in context: NativeViewContext) {
    (self.actions, self.context) = (actions, context)
    entriesByID = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    #if os(macOS)
      let height = max(28, context.font(.body).boundingRectForFont.height + 6)
      if currentRowHeight != height {
        currentRowHeight = height
        list.rowHeight = .fixed(height)
      }
    #endif
    list.isEnabled = context.isEnabled
    list.apply(rows: next.map(\.id))
  }

  @discardableResult private func activate(_ id: NestPickerEntry.ID) -> Bool {
    guard let actions, let entry = entriesByID[id] else { return false }
    switch entry {
    case .destination(let session): actions.join(session)
    case .page: actions.more()
    case .searching, .empty: return false
    }
    return true
  }
}

private final class NestPickerRowView: NativeLayoutView {
  private let icon = NativeIcon(symbol: "square.on.square")
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let title = NativeLabel("", lines: 1)
  private var onActivate: (() -> Bool)?
  private var isSearching = false
  #if os(macOS)
    private let button = ContentAction("", in: .init()) {}
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    spinner.configureAccessibility(isElement: false)
    for view in [icon, spinner, title] as [NativeView] { addSubview(view) }
    #if os(macOS)
      button.alignment = .natural
      button.cell?.lineBreakMode = .byTruncatingTail
      addSubview(button)
    #else
      icon.configureAccessibility(isElement: false)
      title.configureAccessibility(isElement: false)
      accessibilityActivateBlock = { [weak self] in self?.onActivate?() ?? false }
    #endif
  }

  func show(_ entry: NestPickerEntry, in context: NativeViewContext, activate: @escaping () -> Bool)
  {
    onActivate = entry.isAction ? activate : nil
    let isDestination = if case .destination = entry { true } else { false }
    isSearching = entry.id == .searching
    let font = context.font(.body)
    (title.font, title.value, spinner.isHidden, spinner.isSpinning) = (
      font, entry.title, !isSearching, isSearching
    )
    #if os(macOS)
      (
        icon.isHidden, title.isHidden, title.textColor, button.isHidden, button.isEnabled,
        button.title, button.font, button.imagePosition, button.contentTintColor
      ) = (
        true, entry.isAction, .secondaryLabel, !entry.isAction,
        context.isEnabled && entry.isAction, entry.title, font,
        isDestination ? .imageLeading : .noImage, isDestination ? .labelColor : context.controlAccent
      )
      button.configureAccessibility(id: entry.accessibilityID, label: entry.title)
      button.image =
        isDestination
        ? NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil) : nil
      button.invoke = { _ = activate() }
    #else
      icon.show(symbol: "square.on.square", pointSize: font.pointSize)
      (icon.isHidden, title.isHidden, title.textColor) = (
        !isDestination, false,
        entry.id == .page ? .tintColor : (entry.isAction ? .label : .secondaryLabel)
      )
      configureAccessibility(
        id: entry.accessibilityID, label: entry.title,
        role: entry.isAction ? .button : .staticText, isElement: true)
    #endif
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: limit.width ?? 300,
      height: max(
        Theme.Control.target, ceil(title.intrinsicContentSize.height) + Theme.Spacing.medium))
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let area = rect.insetBy(dx: 6, dy: 0)
      button.place(in: area)
    #else
      let area = rect.insetBy(dx: Theme.Spacing.large, dy: 0)
    #endif
    let rtl = isLayoutRightToLeft
    var leading: CGFloat = 0
    if isSearching {
      let side = spinner.intrinsicContentSize.width
      spinner.place(in: area.horizontalSlot(0, width: side, height: side, rtl: rtl))
      leading = side + Theme.Spacing.small
    } else if !icon.isHidden {
      let size = icon.intrinsicContentSize
      let (width, height) = (max(16, ceil(size.width)), max(16, ceil(size.height)))
      icon.place(in: area.horizontalSlot(0, width: width, height: height, rtl: rtl))
      leading = width + Theme.Spacing.small
    }
    let textArea = ContentInsets(leading: leading).inset(area, rtl: rtl)
    let height = ceil(title.intrinsicContentSize.height)
    title.place(
      x: textArea.minX, y: textArea.midY - height / 2, width: textArea.width, height: height)
  }
}
