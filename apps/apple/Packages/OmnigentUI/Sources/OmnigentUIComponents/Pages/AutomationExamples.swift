import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// One example the Automations guide shows (the web's `EXAMPLES`).
struct AutomationExample: Hashable, Identifiable {
  let id: String
  let title: String
  let summary: String
  let systemImage: String
  let schedule: String
  let prompt: String
  let needs: String

  static let all = [
    Self(
      id: "product-questions", title: "Answer product questions",
      summary: "A Slack bot for your product question channel.", systemImage: "number",
      schedule: "Hourly",
      prompt:
        "Read the top-level messages posted in #product-questions in the last two hours. For each question with no reply yet, answer it in the thread from our product docs and release notes, and link your sources. If you aren't sure, say so and tag @product-oncall instead of guessing.",
      needs: "a Slack MCP server"),
    Self(
      id: "triage-pages", title: "Triage new pages",
      summary: "A first look at each PagerDuty incident for the on-call engineer.",
      systemImage: "light.beacon.max", schedule: "Hourly",
      prompt:
        "List the PagerDuty incidents on the Payments API service triggered in the last two hours. For each one without a note from you, read the alert, check recent deploys, error logs and dashboards, and add a note with the likely cause, the evidence and a suggested first step. Don't acknowledge, reassign or resolve incidents.",
      needs: "a PagerDuty MCP server and access to your logs and dashboards"),
    Self(
      id: "dependabot", title: "Merge Dependabot updates",
      summary: "A daily security sweep of dependency updates.", systemImage: "checkmark.shield",
      schedule: "Every day at 9:00 AM",
      prompt:
        "List the open pull requests in acme/web opened by dependabot[bot]. Merge each one that bumps a patch or minor version and passes every check. Leave the rest open with a comment saying why: a major version, a failing check or a merge conflict. Reply with what you merged and what needs a person.",
      needs: "the GitHub CLI or a GitHub MCP server allowed to merge"),
  ]
}

/// The guide's examples (web `ExamplesView`): what a few practical automations run and need.
/// Back returns to the steps; Done closes the guide.
struct AutomationExamplesView {
  let back: @MainActor () -> Void
  let done: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.extraLarge))
    stack.append(context.pageHeading("Example Automations"))
    stack.append(
      contentLabel(
        "Practical examples of what you can automate.",
        font: context.font(.body), color: .secondaryText))
    let grid = context.pageGrid(AutomationExample.all, columns: 3) { card($0, in: context) }
    stack.append(NativeScrollPane(content: grid), share: 1)
    let bar = NativeStack(.horizontal)
    bar.append(
      ContentAction("Back", in: context, action: back).pageButton().named(
        "automations-examples-back"))
    bar.appendSpace()
    bar.append(
      InspectorFormSheet.action(
        "Done", id: "automations-examples-done",
        primary: true, in: context, perform: done))
    stack.append(bar)
    return stack.named("automations-examples")
  }

  private func card(_ example: AutomationExample, in context: NativeViewContext) -> NativeView {
    let body = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    body.backdrop = AutomationStyle.card(in: context)
    let name = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    name.append(contentIcon(example.systemImage, color: context.controlAccent))
    name.append(context.formHeading(example.title), share: 1)
    body.append(name)
    body.append(contentLabel(example.summary, font: context.font(.callout), color: .secondaryText))
    body.append(contentCaption(example.schedule, symbol: "clock", in: context))
    body.append(
      contentLabel(
        "Prompt", font: context.font(.caption1, weight: .semibold), color: .secondaryText))
    let text = NativeStack(
      insets: .init(Theme.Spacing.small),
      views: [reviewText(example.prompt, font: context.font(.callout))])
    text.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: 8)
    body.append(text)
    body.append(context.formDetail("Needs \(example.needs)."))
    return body.named("automations-example-\(example.id)")
  }
}
