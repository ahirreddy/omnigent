import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct AnsweredDecisionRow {
  let row: Row
  let activity: Activity

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    stack.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    stack.append(makeHeader(in: context))
    for detail in activity.details {
      if detail.id == "plan" {
        stack.append(
          contentDisclosure(
            detail.title, expanded: RowDisclosure(context).binding("answer-plan-\(row.id)"),
            in: context
          ) {
            MarkdownView(detail.text).makeView(in: context)
          })
      } else {
        stack.append(
          contentLabel(detail.title, font: context.font(.caption1), color: .secondaryText))
        if detail.id.hasPrefix("question-") {
          stack.append(SubmittedAnswerText(values: [detail.text]).makeView(in: context))
        } else {
          stack.append(contentLabel(detail.text, font: context.font(.callout), selectable: true))
        }
      }
    }
    return stack.named("answered-decision-\(row.id)")
  }

  func makeHeader(in context: NativeViewContext) -> NativeStack {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    line.append(contentIcon(activity.status == "declined" ? "xmark.circle" : "checkmark.circle"))
    line.append(
      contentLabel(activity.title, font: context.font(.callout, weight: .semibold)), share: 1)
    let harness = HarnessAppearance(harness: row.agent)
    if harness.identifier != "fallback" {
      line.append(contentLabel(harness.label, font: context.font(.caption1), color: .secondaryText))
    }
    return line
  }
}
