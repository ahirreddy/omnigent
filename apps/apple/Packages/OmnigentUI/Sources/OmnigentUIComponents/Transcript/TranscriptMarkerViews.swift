import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a marker row says, shared by the chat and CLI styles.
nonisolated enum TranscriptMarker {
  /// The symbol a `[System: …]` notice shows for its kind (the web's `SystemMessageView`).
  static func noticeSymbol(_ kind: String?) -> String {
    switch kind {
    case "task_completed": "checkmark.circle"
    case "task_failed": "exclamationmark.circle"
    case "task_cancelled", "interrupted": "nosign"
    case "timer_fired": "bell"
    case "terminal_idle": "apple.terminal"
    default: "info.circle"
    }
  }

  static let noticeLineLimit = 24

  static func noticeKey(_ rowID: String) -> String { "notice-\(rowID)" }

  /// A notice's body, when it has one worth opening.
  static func noticeBody(_ activity: Activity) -> String? {
    guard let body = activity.detail("body"),
      !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    return body
  }

  /// The session a sub-agent marker opens.
  static func childSession(_ activity: Activity) -> String? {
    guard activity.kind == .subagentMarker else { return nil }
    return activity.detail("session")
  }

  /// A task marker that waits for the reader ("Waiting for you on …").
  static func waitsForReader(_ activity: Activity) -> Bool {
    activity.kind == .taskMarker && activity.status == "needs_input"
  }

  /// A plan line ("Made a plan: …"), which opens the Tasks tab.
  static func isPlanLine(_ activity: Activity) -> Bool {
    activity.kind == .taskMarker && activity.status == "plan"
  }

  /// The task a task marker is about.
  static func task(_ activity: Activity) -> String? {
    guard activity.kind == .taskMarker, !isPlanLine(activity) else { return nil }
    return activity.detail("task")
  }

  /// The CLI style's Show in Tasks for a plan line or a task the tab still lists.
  @MainActor
  static func tasksAction(_ activity: Activity, rowID: String, links: TaskMarkerLinks?)
    -> CLIAction?
  {
    guard let links else { return nil }
    let listed = links.listed()
    guard listed.isShown else { return nil }
    let task = Self.task(activity)
    guard isPlanLine(activity) || task.map(listed.contains) == true else { return nil }
    return CLIAction(
      title: "Show in Tasks", systemImage: "checklist",
      identifier: "task-marker-open-\(rowID)", perform: { links.open(task) })
  }

  /// Why a task marker links nowhere: its plan, or the agent's list, dropped the task.
  static func droppedNote(_ activity: Activity) -> String {
    let list = activity.detail("list") == "The agent's tasks" ? "task list" : "plan"
    let note = activity.detail("text").map { "\($0) \u{00B7} " } ?? ""
    return "\(note)No longer in the \(list)"
  }
}

/// A runtime `[System: …]` notice, as the web's `SystemMessageView` shows it: centered and
/// muted, its kind's symbol and "System: <label>", its body opening under it.
struct SystemNoticeRowView {
  let row: Row
  let activity: Activity

  func makeView(in context: NativeViewContext) -> NativeView {
    let body = TranscriptMarker.noticeBody(activity)
    let expanded = RowDisclosure(context).binding(TranscriptMarker.noticeKey(row.id))
    return ObservedContent {
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
      stack.append(
        ExpandableHeader(
          isExpanded: expanded, systemImage: TranscriptMarker.noticeSymbol(activity.status),
          title: activity.title, titleLead: "System:", isEnabled: body != nil,
          identifier: "system-notice-toggle-\(row.id)"
        ).makeView(in: context))
      if let body, expanded.value {
        let detail = NativeStack(
          .vertical, insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
        detail.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
        detail.append(
          contentLabel(
            body, font: context.font(.callout), color: .secondaryText,
            lines: TranscriptMarker.noticeLineLimit, selectable: true))
        stack.append(detail)
      }
      return stack.named("system-notice-\(row.id)")
    }
  }
}

struct ActivityMarkerRowView {
  let row: Row
  let activity: Activity

  func makeView(in context: NativeViewContext) -> NativeView {
    let links = context.taskMarkerLinks
    let actions = context.conversationActions
    return ObservedContent {
      let listed = links?.listed() ?? .hidden
      let color = TranscriptMarker.waitsForReader(activity) ? Theme.brandAccent : Theme.secondary
      let line = NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.extraSmall),
        alignment: .center)
      line.append(contentDivider(), share: 1)
      line.append(contentIcon(activity.kind.systemImage))
      if TranscriptMarker.isPlanLine(activity), listed.isShown {
        let button = ContentAction(activity.title, in: context) { links?.open(nil) }
        button.explain("Show the tasks")
        line.append(button.named("task-marker-open-\(row.id)"))
      } else {
        line.append(
          contentLabel(
            activity.title, font: context.font(.callout), color: color.resolve(in: context)))
        if let task = TranscriptMarker.task(activity), listed.isShown {
          if listed.contains(task) {
            let button = ContentAction(activity.summary, in: context) { links?.open(task) }
            button.explain("Show \(activity.summary) in Tasks")
            line.append(button.named("task-marker-open-\(row.id)"))
          } else {
            let text = contentLabel(activity.summary, font: context.font(.callout))
            text.explain(TranscriptMarker.droppedNote(activity))
            line.append(text)
          }
        } else if !activity.summary.isEmpty {
          if let session = TranscriptMarker.childSession(activity),
            let open = actions.openChild ?? actions.openSession
          {
            let button = ContentAction(activity.summary, in: context) { open(session) }
            button.explain("Open \(activity.summary)")
            line.append(button.named("subagent-marker-open-\(row.id)"))
          } else {
            line.append(contentLabel(activity.summary, font: context.font(.callout)))
          }
        }
      }
      line.append(contentDivider(), share: 1)
      line.describeContent(row.text)
      return line.named(
        activity.kind == .subagentMarker ? "subagent-marker-\(row.id)" : "task-marker-\(row.id)")
    }
  }
}
