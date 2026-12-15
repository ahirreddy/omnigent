import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A failed turn's card, as the web's error block: the core's headline (the runner's title or
/// the failure code's sentence), the message, why it failed and the next step, then the actions
/// the failure allows (Retry or Resume, a fork for failures only a new session gets past, copying
/// the recovery command). Notices and spent budgets read neutral instead of as failures.
struct ErrorRowView {
  let row: Row
  let activity: Activity
  static func forkLabel(code: String?) -> String? {
    switch code {
    case "workspace_missing": "Continue in Another Directory\u{2026}"
    case "session_agent_missing", "codex_compaction_model_failed": "Fork Session\u{2026}"
    default: nil
    }
  }

  /// The workspace is gone: the fork continues in another directory.
  static func isWorkspaceMissing(_ activity: Activity) -> Bool {
    activity.detail("code") == "workspace_missing"
  }

  static func isNeutral(_ activity: Activity) -> Bool { activity.status == "info" }
  private var isNeutral: Bool { Self.isNeutral(activity) }
  private var tint: ThemeColor { isNeutral ? Theme.secondary : Theme.failure }
  /// The message under the headline, unless the headline already says it.
  static func message(for activity: Activity) -> String? {
    activity.summary.isEmpty || activity.summary == activity.title ? nil : activity.summary
  }
  /// The sections shown inline; the rest stay under Details.
  private static let inlineDetails: Set<String> = ["message", "cause", "remediation"]

  static func diagnostics(for activity: Activity) -> [DetailSection] {
    activity.details.filter { !inlineDetails.contains($0.id) }
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let box = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    box.backdrop = ThemeBackdrop(
      .card(tint: tint, stroke: tint.opacity(0.35)), in: context, radius: Theme.Radius.medium)
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
    line.append(
      contentIcon(
        isNeutral ? "info.circle.fill" : "exclamationmark.octagon.fill",
        color: tint.resolve(in: context)))
    let body = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
    body.append(contentLabel(activity.title, font: context.font(.callout, weight: .semibold)))
    if let message = Self.message(for: activity) {
      body.append(contentLabel(message, font: context.font(.callout), selectable: true))
    }
    if let cause = activity.detail("cause") {
      body.append(contentLabel(cause, font: context.font(.callout), color: .secondaryText))
    }
    if let remediation = activity.detail("remediation") {
      body.append(contentLabel(remediation, font: Theme.codeFont, selectable: true))
    }
    line.append(body, share: 1)
    line.append(
      contentCopy(row.text.isEmpty ? activity.summary : row.text, label: "Copy error", in: context))
    box.append(line)
    let actions = FlowLayout(spacing: Theme.Spacing.small)
    if let recovery = activity.recovery, let retry = context.conversationActions.retryFailedTurn {
      let button = ContentAction(recovery.title, in: context) { retry(row) }
      button.explain(recovery.help)
      actions.addSubview(button.named("error-retry-\(row.id)"))
    }
    let links = ErrorRecoveryLinks(row: row, activity: activity).makeView(in: context)
    if !links.subviews.isEmpty { actions.addSubview(links) }
    if let remediation = activity.detail("remediation") {
      actions.addSubview(
        contentCopy(remediation, label: "Copy Recovery Command", showsLabel: true, in: context)
          .named("error-copy-recovery-\(row.id)"))
    }
    if !actions.subviews.isEmpty { box.append(actions) }
    let diagnostics = Self.diagnostics(for: activity)
    if !diagnostics.isEmpty {
      box.append(
        contentDisclosure(
          "View Diagnostics", expanded: RowDisclosure(context).binding("error-\(row.id)"),
          in: context
        ) {
          DetailSectionsView(sections: diagnostics, rowID: row.id).makeView(in: context)
        })
    }
    box.describeContent("\(isNeutral ? "Notice" : "Error"): \(activity.title)")
    return box.named("error-\(row.id)")
  }
}
