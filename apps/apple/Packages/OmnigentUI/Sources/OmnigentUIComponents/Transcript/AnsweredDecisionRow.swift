import SwiftUI

/// A transcript receipt. Historical answers have no live request to resolve.
struct AnsweredDecisionRow: View {
  let row: Row
  let activity: Activity

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      HStack(spacing: Theme.Spacing.small) {
        Label(
          activity.title,
          systemImage: activity.status == "declined" ? "xmark.circle" : "checkmark.circle"
        )
        .font(.callout.weight(.semibold))
        let harness = HarnessAppearance(harness: row.agent)
        if harness.identifier != "fallback" {
          Text(verbatim: harness.label).font(.caption).foregroundStyle(.secondary)
        }
      }
      ForEach(activity.details) { detail in
        if detail.id == "plan" {
          DisclosureGroup(detail.title) {
            MarkdownView(detail.text).frame(maxWidth: .infinity, alignment: .leading)
          }
        } else {
          VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
            Text(verbatim: detail.title).font(.caption).foregroundStyle(.secondary)
            if detail.id.hasPrefix("question-") {
              SubmittedAnswerText(values: [detail.text])
            } else {
              Text(verbatim: detail.text).font(.callout)
            }
          }
          .textSelection(.enabled)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Theme.Spacing.medium)
    .cardSurface(cornerRadius: Theme.Radius.medium)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("answered-decision-\(row.id)")
  }
}
