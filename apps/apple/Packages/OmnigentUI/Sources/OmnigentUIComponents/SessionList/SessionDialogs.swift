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
  @discardableResult func present(in ctx: NativeViewContext) -> Bool {
    if renaming != nil {
      return ctx.sessionRenamePrompt($renaming, text: $renameText, rename: actions.rename)
    }
    let leave = "You lose access until someone shares it with you again."
    if ctx.confirmItem($confirmingLeave, "Leave this session?", leave, "Leave", actions.leave) {
      return true
    }
    if let session = confirmingDelete { return delete([session], bulk: false, in: ctx) }
    if !confirmingBulkDelete.isEmpty { return delete(confirmingBulkDelete, bulk: true, in: ctx) }
    return ctx.confirmItem(
      $confirmingStop, { _ in "Stop session?" }, stopMessage, "Stop session",
      id: "stop-session-confirm", actions.stop)
  }
  private func stopMessage(_ session: SessionSummary) -> String {
    let run =
      rowInfo[session.id]?.runsOnHost == true
      ? " and stops its runner, including side chats running on it" : ""
    return
      "This terminates the running session for \u{201C}\(session.title)\u{201D}\(run). Conversation histories are kept."
  }
  private func delete(_ sessions: [SessionSummary], bulk: Bool, in ctx: NativeViewContext) -> Bool {
    let autoCount = sessions.filter { $0.automationSourceID != nil }.count
    let notice =
      actions.deletesSourceAutomations
      ? DeleteSessionsSheet.automationNotice(count: autoCount, total: sessions.count) : nil
    let dismiss: @MainActor () -> Void = {
      if bulk { confirmingBulkDelete = [] } else { confirmingDelete = nil }
    }
    if let act = actions.deleteWithBranch,
      sessions.contains(where: { rowInfo[$0.id]?.branch != nil })
    {
      return DeleteSessionsSheet(
        sessions: sessions, branches: rowInfo.compactMapValues(\.branch),
        delete: { chosen in
          dismiss()
          for row in sessions { act(row, chosen.contains(row.id)) }
          if bulk { deletedMany() }
        }, cancel: dismiss, automationNotice: notice
      ).present(in: ctx)
    }
    let count = confirmingBulkDelete.count
    let bulkTitle = count == 1 ? "Delete 1 session?" : "Delete \(count) sessions?"
    let oneTitle = notice == nil ? "Delete this session?" : "Delete session and automation?"
    let subj = bulk ? "sessions and their" : "session and its"
    let base = "This permanently deletes the \(subj) history."
    let body = [base, notice].compactMap(\.self).joined(separator: " ")
    return ctx.confirm(
      bulk ? bulkTitle : oneTitle, message: body, accept: "Delete", destructive: true,
      onCancel: dismiss,
      action: {
        dismiss()
        for row in sessions { actions.delete?(row) }
        if bulk { deletedMany() }
      })
  }
}
extension NativeViewContext {
  @discardableResult func confirmItem<Item>(
    _ binding: NativeValue<Item?>, _ title: (Item) -> String, _ message: (Item) -> String,
    _ accept: String, id: String? = nil, _ action: (@MainActor (Item) -> Void)?
  ) -> Bool {
    guard let item = binding.value else { return false }
    return confirm(
      title(item), message: message(item), accept: accept, identifier: id, destructive: true,
      onCancel: { binding.value = nil },
      action: {
        binding.value = nil
        action?(item)
      })
  }
  @discardableResult func confirmItem<Item>(
    _ binding: NativeValue<Item?>, _ title: String, _ message: String, _ accept: String,
    id: String? = nil, _ action: (@MainActor (Item) -> Void)?
  ) -> Bool { confirmItem(binding, { _ in title }, { _ in message }, accept, id: id, action) }
  func loc(_ key: String.LocalizationValue) -> String { String(localized: key, locale: locale) }
  func bodyLabel(_ text: String, secondary: Bool = false, lines: Int = 0) -> ContentLabel {
    contentLabel(
      text, font: font(.body), color: secondary ? .secondaryText : .primaryText, lines: lines)
  }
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
    let val = text.trimmed
    return !val.isEmpty && val.count <= SessionDialogs.maxTitleLength ? val : nil
  }
  /// Asks before archiving sessions whose agents are still working.
  @discardableResult public func archiveRunningPrompt(
    _ request: NativeValue<ArchiveRunningRequest?>,
    archive: @escaping @MainActor (ArchiveRunningRequest) -> Void
  ) -> Bool {
    confirmItem(request, \.title, \.message, "Archive", id: "archive-running-confirm", archive)
  }
  /// Asks whether archiving should remove worktrees and remember that preference.
  @discardableResult public func archiveWorktreePrompt(
    _ request: NativeValue<ArchiveWorktreeRequest?>,
    choose: @escaping @MainActor (ArchiveWorktreeRequest, _ delete: Bool, _ remember: Bool) -> Void
  ) -> Bool {
    guard let pending = request.value else { return false }
    let count = pending.worktreeSessionIDs.count
    let many = count > 1
    let lead =
      many
      ? "\(count) of the sessions you're archiving have a git worktree."
      : "This session has a git worktree."
    let tail =
      " Deleting removes the worktree folder, including uncommitted changes. The branch is kept. You can change this in Settings › Git."
    return presentArchiveWorktree(
      title: many ? "Also delete the worktrees?" : "Also delete the worktree?",
      message: lead + tail, destructive: many ? "Delete Worktrees" : "Delete Worktree",
      cancel: { if request.value == pending { request.value = nil } },
      finish: { del, rem in
        guard request.value == pending else { return }
        request.value = nil
        choose(pending, del, rem)
      })
  }
  /// Asks before deleting a project whose agents are still working.
  @discardableResult public func projectDeleteRunningPrompt(
    _ request: NativeValue<ProjectDeleteRunningRequest?>,
    delete: @escaping @MainActor (SessionProject) -> Void
  ) -> Bool {
    confirmItem(
      request, { _ in "Delete project?" }, \.message, "Delete Anyway", id: "project-delete-anyway",
      { delete($0.project) })
  }
  #if os(macOS)
    private func sheetAlert(_ title: String, _ msg: String = "") -> (NSWindow, NSAlert)? {
      guard let win = unsafe presentationAnchor?.window, win.attachedSheet == nil else {
        return nil
      }
      let alert = NSAlert()
      (alert.messageText, alert.informativeText) = (title, msg)
      return (win, alert)
    }
    private func showTitleEditor(
      _ text: NativeValue<String>, finish: @escaping @MainActor (Bool) -> Void
    ) -> Bool {
      guard let (win, alert) = sheetAlert("Rename Session") else { return false }
      let accept = alert.addButton(withTitle: "Rename")
      accept.isEnabled = Self.sessionTitle(text.value) != nil
      alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      let binding = NativeValue(
        { text.value },
        { [weak accept] val in
          text.value = val
          accept?.isEnabled = Self.sessionTitle(val) != nil
        })
      let editor = ContentField("Title", text: binding, in: self)
      editor.frame = CGRect(x: 0, y: 0, width: 300, height: editor.intrinsicContentSize.height)
      editor.onSubmit = { [weak accept] in accept?.performClick(nil) }
      (alert.accessoryView, alert.window.initialFirstResponder) = (editor, editor.field)
      alert.beginSheetModal(for: win) { finish($0 == .alertFirstButtonReturn) }
      if win.attachedSheet === alert.window {
        editor.focus()
        editor.field.selectText(nil)
      }
      return true
    }
    private func presentArchiveWorktree(
      title: String, message: String, destructive: String, cancel: @escaping @MainActor () -> Void,
      finish: @escaping @MainActor (Bool, Bool) -> Void
    ) -> Bool {
      guard let (win, alert) = sheetAlert(title, message) else { return false }
      alert.showsSuppressionButton = true
      alert.suppressionButton?.title = "Remember my choice"
      let remove = alert.addButton(withTitle: destructive)
      remove.identify("archive-worktree-delete")
      (remove.hasDestructiveAction, remove.keyEquivalent) = (true, "")
      let keep = alert.addButton(withTitle: "Archive Only")
      keep.identify("archive-worktree-keep")
      keep.keyEquivalent = "\r"
      alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
      alert.beginSheetModal(for: win) { reply in
        let rem = alert.suppressionButton?.state == .on
        switch reply {
        case .alertFirstButtonReturn: finish(true, rem)
        case .alertSecondButtonReturn: finish(false, rem)
        default: cancel()
        }
      }
      return true
    }
  #else
    private func showTitleEditor(
      _ text: NativeValue<String>, finish: @escaping @MainActor (Bool) -> Void
    ) -> Bool {
      guard let anchor = presentationAnchor, let win = anchor.window,
        let owner = anchor.containingController ?? win.rootViewController,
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
      title: String, message: String, destructive: String, cancel: @escaping @MainActor () -> Void,
      finish: @escaping @MainActor (Bool, Bool) -> Void
    ) -> Bool {
      var remember = false
      let sheet = presentSheet(
        title, size: CGSize(width: 420, height: 380), showsDone: false, onDismiss: cancel,
        content: { sheet in
          let val = NativeValue({ remember }, { remember = $0 })
          let opt = SidebarOption(
            "Remember my choice", value: val, id: "archive-worktree-remember", in: sheet)
          func done(_ del: Bool) {
            sheet.dismiss()
            finish(del, remember)
          }
          let delBtn = SidebarDialog.button(
            destructive, role: .destructive, id: "archive-worktree-delete", in: sheet
          ) { done(true) }
          let keepBtn = SidebarDialog.button(
            "Archive Only", role: .accept, id: "archive-worktree-keep", in: sheet
          ) { done(false) }
          let cancelBtn = SidebarDialog.button(
            "Cancel", role: .cancel, in: sheet, action: sheet.dismiss)
          let col = vCol(
            Space.medium, insets: ContentInsets(20),
            [
              sheet.bodyLabel(message), opt, delBtn, keepBtn, cancelBtn,
            ])
          return NativeScrollPane(content: col)
        })
      return sheet != nil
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
    let one = runningCount == 1
    let lead =
      one
      ? "1 of the \(sessionIDs.count) sessions you're archiving has an agent"
      : "\(runningCount) of the \(sessionIDs.count) sessions you're archiving have agents"
    return
      "\(lead) still working. Archiving stops \(one ? "it" : "them"). You can unarchive sessions later."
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
    let one = automationNotice == nil ? "Delete this session?" : "Delete session and automation?"
    return sessions.count == 1 ? one : "Delete \(sessions.count) sessions?"
  }
  static func automationNotice(count: Int, total: Int) -> String? {
    guard count > 0 else { return nil }
    if total == 1 {
      return "This session runs an automation. Deleting it also deletes the automation."
    }
    let one = count == 1
    return
      "\(count) of these sessions \(one ? "runs an automation" : "run automations"). Deleting \(one ? "it" : "them") also deletes the \(one ? "automation" : "automations")."
  }
  @discardableResult func present(in ctx: NativeViewContext) -> Bool {
    let height = min(540, 290 + 52 * withBranch.count + (automationNotice == nil ? 0 : 52))
    let sel = Selection()
    return ctx.presentSheet(
      title, size: CGSize(width: 460, height: height), showsDone: false,
      onDismiss: { if !sel.answered { cancel() } },
      content: { makeView(in: $0, selection: sel, dismiss: $0.dismiss) }) != nil
  }
  func makeView(in ctx: NativeViewContext) -> NativeView {
    makeView(in: ctx, selection: .init(), dismiss: {})
  }
  @Observable fileprivate final class Selection { var (chosen, answered) = (Set<String>(), false) }
  private func makeView(
    in ctx: NativeViewContext, selection: Selection, dismiss: @escaping @MainActor () -> Void
  ) -> NativeView {
    let root = vCol(Space.medium, insets: ContentInsets(Space.large), [])
    root.identify("delete-sessions-sheet")
    let subj = sessions.count == 1 ? "session and all its" : "sessions and all their"
    let warn = automationNotice.map {
      contentCaption($0, symbol: "exclamationmark.triangle.fill", in: ctx)
        .named("delete-sessions-automation-notice")
    }
    let body = "This permanently deletes the \(subj) history. This cannot be undone."
    let rows: [NativeView?] = [
      contentLabel(title, font: ctx.font(.headline)), ctx.bodyLabel(body, secondary: true), warn,
      withBranch.isEmpty ? nil : branchTable(selection, in: ctx),
    ]
    root.append(NativeScrollPane(content: vCol(Space.medium, rows)), share: 1)
    func finish(_ run: () -> Void) {
      selection.answered = true
      dismiss()
      run()
    }
    let cancelBtn = SidebarDialog.button("Cancel", role: .cancel, in: ctx) { finish(cancel) }
    let delBtn = SidebarDialog.button(
      "Delete", role: .destructive, id: "delete-sessions-confirm", in: ctx
    ) { finish { delete(selection.chosen) } }
    root.append(SidebarDialog.footer([cancelBtn, delBtn]))
    return root
  }
  private func branchTable(_ selection: Selection, in ctx: NativeViewContext) -> NativeView {
    let list = withBranch
    let note =
      "Optionally delete the local git branches of these worktree sessions. This is irreversible."
    var rows: [NativeView?] = [contentLabel(note, font: ctx.font(.callout), color: .secondaryText)]
    if list.count > 1 {
      let ids = Set(list.map(\.id))
      let all = NativeValue({ selection.chosen == ids }, { selection.chosen = $0 ? ids : [] })
      rows.append(SidebarOption("All branches", value: all, id: "delete-branches-all", in: ctx))
    }
    for row in list {
      guard let branch = branches[row.id] else { continue }
      let val = NativeValue(
        { selection.chosen.contains(row.id) }, { selection.chosen.set(row.id, $0) })
      let opt = SidebarOption(
        branch, value: val, id: "delete-branch-checkbox", label: "Delete branch " + branch,
        font: Theme.codeFont, in: ctx)
      let cap = contentLabel(row.title, font: ctx.font(.caption1), color: .secondaryText, lines: 2)
      rows.append(vCol(2, [opt, cap]))
    }
    return vCol(Space.small, insets: ContentInsets(Space.medium), rows)
  }
}
extension Set {
  mutating func set(_ member: Element, _ present: Bool) {
    if present { insert(member) } else { remove(member) }
  }
}
final class SidebarOption: NativeSlot {
  private let observation = NativeObservation()
  init(
    _ title: String, value: NativeValue<Bool>, id: String, label: String? = nil,
    font: NativeFont? = nil, in ctx: NativeViewContext
  ) {
    super.init(frame: .zero)
    #if os(macOS)
      let btn = ContentAction(title, in: ctx) { value.value.toggle() }
      btn.setButtonType(.switch)
      btn.font = font ?? ctx.font(.body)
      btn.configureAccessibility(id: id, label: label ?? title)
      content = btn
      observation.bind({ value.value }, update: { [weak btn] in btn?.state = $0 ? .on : .off })
    #else
      let toggle = NativeToggle(label: label ?? title, id: id) { value.value = $0 }
      toggle.isEnabled = ctx.isEnabled
      let caption = contentLabel(title, font: font ?? ctx.font(.body))
      caption.configureAccessibility(isElement: false)
      content = NativeStack.spread(caption, [toggle])
      observation.bind({ value.value }, update: { [weak toggle] in toggle?.isOn = $0 })
    #endif
  }
}
enum SidebarDialog {
  enum Role { case cancel, accept, destructive }
  static func button(
    _ title: String, role: Role, id: String? = nil, in ctx: NativeViewContext,
    action: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let btn = ContentAction(title, in: ctx, action: action)
    btn.identify(id)
    #if os(macOS)
      (btn.isBordered, btn.bezelStyle) = (true, .push)
      btn.hasDestructiveAction = role == .destructive
      btn.keyEquivalent = role == .cancel ? "\u{1b}" : "\r"
    #else
      if role == .destructive { btn.tintColor = .systemRed }
    #endif
    return btn
  }
  static func footer(_ actions: [ContentAction]) -> NativeStack {
    let footer = hRow(Space.medium)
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
    (self.found, self.query, self.isSearching) = (found, query, isSearching)
    (self.failed, self.hasMore) = (failed, hasMore)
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
  ) { (self.join, self.leave, self.more, self.dismiss) = (join, leave, more, dismiss) }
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
    (self.session, self.local, self.results) = (session, local, results)
    (self.actions, self.isShared, _query) = (actions, isShared, query)
  }
  static func destinations(
    for session: SessionSummary, local: [SessionSummary], results: NestSearchResults, query: String,
    isShared: (String) -> Bool
  ) -> [SessionSummary] {
    let text = query.trimmedSpaces
    let match = local.filter { text.isEmpty || label($0).localizedCaseInsensitiveContains(text) }
    let pool = match + (results.query == text ? results.found : [])
    return SidebarFamilies.nestDestinations(for: session, among: pool, isShared: isShared)
  }
  static func label(_ row: SessionSummary) -> String {
    row.family?.representativeTitle ?? row.title
  }
  var entries: [NestPickerEntry] {
    let dests = Self.destinations(
      for: session, local: local, results: results, query: query, isShared: isShared)
    var items = dests.map(NestPickerEntry.destination)
    if results.isSearching {
      items.append(.searching)
    } else if items.isEmpty, results.query == query.trimmedSpaces {
      items.append(.empty)
    }
    if results.hasMore || results.failed { items.append(.page(retry: results.failed)) }
    return items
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
    pane.observation.bind(
      { query },
      update: { [weak pane] _ in
        guard let pane else { return }
        let field = SearchField(
          "Search nests", text: $query, identifier: "nest-search", isFocused: pane.focus,
          escape: {
            actions.dismiss()
            return true
          }
        )
        pane.search.mount(field, in: context)
        pane.showEntries(entries, actions: actions, in: context)
      })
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
  var info: (title: String, isAction: Bool, accID: String?) {
    switch self {
    case .destination(let row): (NestPickerSheet.label(row), true, "nest-destination-\(row.id)")
    case .searching: ("Searching\u{2026}", false, nil)
    case .empty: ("No other nests", false, nil)
    case .page(let retry): (retry ? "Retry" : "Show More", true, "nest-search-more")
    }
  }
}
private final class NestPickerPane: NativeLayoutView {
  let (observation, search) = (NativeObservation(), NativeSlot())
  let list = NativeListView<Int, NestPickerEntry.ID>(
    style: .plain, scrolls: true,
    rowHeight: platformValue(mac: .fixed(28), ios: .automatic(estimated: 44)))
  let focus: NativeValue<Bool> = .local(platformValue(mac: true, ios: false))
  private let content = vCol(Space.medium, insets: .init(Space.large))
  private let (cancel, leave): (ContentAction, ContentAction)
  private var entriesByID: [NestPickerEntry.ID: NestPickerEntry] = [:]
  private var (actions, context): (NestPickerActions?, NativeViewContext) = (nil, .init())
  #if os(macOS)
    private var currentRowHeight: CGFloat = 28
  #endif
  init(context: NativeViewContext) {
    cancel = SidebarDialog.button("Cancel", role: .cancel, in: context) {}
    leave = ContentAction("Remove from Nest", in: context) {}
    super.init(frame: .zero)
    addSubview(content)
    configureAccessibility(id: "nest-picker", label: "Move to nest", role: .group)
    let (title, footer) = (contentLabel("Move to Nest", font: context.font(.headline)), hRow(0))
    #if os(macOS)
      content.append(title)
      footer.append(leave)
      footer.appendSpace()
      footer.append(cancel)
      list.scrollView?.borderType = .bezelBorder
      list.allowsInnerControlFocus = true
    #else
      let header = hRow(0)
      for view in [cancel, title] as [NativeView] {
        header.append(view)
        header.appendSpace()
      }
      content.append(header)
      footer.appendSpace()
      footer.append(leave)
      footer.appendSpace()
      list.tableView.accessibilityIdentifier = "nest-picker-list"
      (list.tableView.selectionFollowsFocus, list.activationPolicy) = (false, .singleClick)
      list.canSelect = { [weak self] in self?.entriesByID[$0]?.info.isAction == true }
      list.onActivate = { [weak self] id, _ in _ = self?.activate(id) }
    #endif
    (list.selectionMode, list.highlightStyle) = (.none, .none)
    (list.reuseID, list.makeRow) = ({ _ in "nest-entry" }, { _ in NestPickerRowView() })
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let row = view as? NestPickerRowView, let entry = entriesByID[id] else {
        return
      }
      row.show(entry, in: self.context) { [weak self] in self?.activate(id) ?? false }
    }
    content.append(search)
    content.append(list, share: 1)
    content.append(footer)
  }
  func update(_ actions: NestPickerActions, in ctx: NativeViewContext) {
    (cancel.invoke, leave.invoke) = (actions.dismiss, actions.leave ?? {})
    (cancel.isEnabled, leave.isHidden, leave.isEnabled) = (
      ctx.isEnabled, actions.leave == nil, ctx.isEnabled
    )
    content.invalidateMeasurement()
  }
  func showEntries(_ next: [NestPickerEntry], actions: NestPickerActions, in ctx: NativeViewContext)
  {
    (self.actions, context) = (actions, ctx)
    entriesByID = next.keyed(by: \.id)
    #if os(macOS)
      let height = max(28, ctx.font(.body).boundingRectForFont.height + 6)
      if currentRowHeight != height {
        (currentRowHeight, list.rowHeight) = (height, .fixed(height))
      }
    #endif
    list.isEnabled = ctx.isEnabled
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
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 420, height: limit.height ?? 450)
  }
}
private final class NestPickerRowView: NativeLayoutView {
  private let icon = NativeIcon(symbol: "square.on.square")
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let title = NativeLabel("", lines: 1)
  private let row: NativeStack
  private var (onActivate, isSearching): ((() -> Bool)?, Bool) = (nil, false)
  #if os(macOS)
    private let button = ContentAction("", in: .init()) {}
  #endif
  override init(frame: CGRect) {
    row = hRow(
      Space.small,
      insets: .init(horizontal: platformValue(mac: 6, ios: Space.large), vertical: 0),
      [spinner, icon])
    row.append(title, share: 1)
    super.init(frame: frame)
    spinner.configureAccessibility(isElement: false)
    row.setInteractionEnabled(false)
    addSubview(row)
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
  func show(_ entry: NestPickerEntry, in ctx: NativeViewContext, activate: @escaping () -> Bool) {
    let info = entry.info
    let isDest = if case .destination = entry { true } else { false }
    (onActivate, isSearching) = (info.isAction ? activate : nil, entry.id == .searching)
    let font = ctx.font(.body)
    (title.font, title.value) = (font, info.title)
    (spinner.isHidden, spinner.isSpinning) = (!isSearching, isSearching)
    #if os(macOS)
      (icon.isHidden, title.isHidden, button.isHidden) = (true, info.isAction, !info.isAction)
      (title.textColor, button.isEnabled, button.title) = (
        .secondaryLabel, ctx.isEnabled && info.isAction, info.title
      )
      (button.font, button.imagePosition) = (font, isDest ? .imageLeading : .noImage)
      button.contentTintColor = isDest ? .labelColor : ctx.controlAccent
      button.image = isDest ? .sym("square.on.square") : nil
      button.invoke = { _ = activate() }
      button.configureAccessibility(id: info.accID, label: info.title)
    #else
      icon.show(symbol: "square.on.square", pointSize: font.pointSize)
      let color: UIColor =
        entry.id == .page ? .tintColor : (info.isAction ? .label : .secondaryLabel)
      (icon.isHidden, title.isHidden, title.textColor) = (!isDest, false, color)
      let role: NativeAccessibilityRole = info.isAction ? .button : .staticText
      configureAccessibility(id: info.accID, label: info.title, role: role, isElement: true)
    #endif
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let tall = max(Theme.Control.target, ceil(title.intrinsicContentSize.height) + Space.medium)
    return CGSize(width: limit.width ?? 300, height: tall)
  }
  override func arrange(in rect: CGRect) {
    row.place(in: rect)
    #if os(macOS)
      button.place(in: rect.insetBy(dx: 6, dy: 0))
    #endif
  }
}
