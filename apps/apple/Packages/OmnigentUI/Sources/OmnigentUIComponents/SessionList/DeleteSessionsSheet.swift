import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
