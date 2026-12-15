import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What a trigger's form says, worded as the web's `TriggerTemplateFields`.
struct AutomationTriggerCopy {
  let template: AutomationTriggerTemplate
  let trigger: AutomationTriggerDraft

  /// The web's `MAX_SESSIONS_PER_RUN` and `OMNIGENT_ATTRIBUTION`.
  static let attribution =
    "Up to 10 matches per run; remaining matches wait for the next run \u{00B7} Posts include \u{201C}Sent with Omnigent\u{201D}."

  var event: AutomationTriggerTemplate.Event? { template.eventDetails[trigger.event] }

  /// The fields the event offers.
  var fields: [AutomationTriggerTemplate.Field] {
    let hidden = event?.hiddenFields ?? []
    return template.fields.filter { !hidden.contains($0.id) }
  }

  /// The description's first sentence, shown beside the mark.
  var summary: String {
    let description = event?.description ?? ""
    guard let end = description.range(of: ". ") else { return description }
    return String(description[..<end.lowerBound]) + "."
  }

  /// The rest of the description, under the info button.
  var details: String {
    let description = event?.description ?? ""
    guard let end = description.range(of: ". ") else { return Self.attribution }
    return "\(description[end.upperBound...])\n\n\(Self.attribution)"
  }

  var scopeLabel: String { event?.scopeLabel ?? template.scopeLabel }

  var toolsWarning: String {
    let tools = template.toolsExample.isEmpty ? "access to the service" : template.toolsExample
    return
      "This only works if the agent has \(tools) where this task runs. Without one, each run stops and says so in its reply."
  }

  var sourceWarning: String {
    let action = event?.authorAction.isEmpty == false ? event?.authorAction ?? "" : "add an item"
    let links =
      trigger.linkBack && !template.serviceName.isEmpty
      ? " Links are posted with your \(template.serviceName) account." : ""
    return
      "Anyone who can \(action) may direct the agent using your tools and permissions. Only use trusted sources.\(links)"
  }

  var instructionsTooLong: Bool { trigger.instructions.utf16.count > template.maxInstructions }

  var tooLongMessage: String {
    let recipient =
      trigger.taskSession ? "message to the task session" : "session\u{2019}s first message"
    let hint = template.budgetHint.map { " \($0)" } ?? ""
    return
      "Keep instructions to \(template.maxInstructions.formatted()) characters or fewer so each \(recipient) has room for the item.\(hint)"
  }

  var instructionsLabel: String {
    trigger.taskSession ? "Instructions for the task session" : "Instructions for each session"
  }

  /// A row with no value, or a custom field with no name, can't render the prompt.
  var hasIncompleteCondition: Bool {
    trigger.conditions.contains { condition in
      let field = template.fields.first { $0.id == condition.field }
      let operation = field?.operations.first { $0.id == condition.operation }
      let needsValue = operation?.isValueless != true
      let needsName = field?.namePlaceholder != nil
      return (needsValue && condition.value.trimmingCharacters(in: .whitespaces).isEmpty)
        || (needsName && (condition.name ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
    }
  }

  var targetMissing: Bool {
    guard let target = event?.target, target.isRequired else { return false }
    return (trigger.target ?? "").trimmingCharacters(in: .whitespaces).isEmpty
  }
}

/// The trigger form's two panels, as the web's Trigger and Instructions tabs.
enum AutomationTriggerPanel: String, Hashable, CaseIterable, Identifiable {
  case trigger, instructions
  var id: Self { self }
}

/// What a trigger watches, as the first row of its form: the service's mark in its brand color,
/// the event's first sentence with the rest under an info button, and the tags saying what a run
/// needs (the service's MCP) and what to trust.
struct AutomationTriggerHeader {
  let copy: AutomationTriggerCopy
  let source: String
  var mcp: AutomationMcpOption?
  @NativeValue var usesMcp: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    let logo = contentIcon(
      copy.template.systemImage, size: 22, color: AutomationStyle.brandColor(source))
    let text = contentLabel(copy.summary, font: context.font(.body)).named(
      "automation-trigger-description")
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .start)
    line.append(text, share: 1)
    line.append(details(in: context))
    let warning = tag(
      "Untrusted source", symbol: "exclamationmark.triangle.fill",
      message: copy.sourceWarning, tint: .warning, in: context)
    let tags = FlowLayout(
      spacing: Theme.Spacing.small,
      views: [
        mcpTag(in: context), warning.named("automation-trigger-untrusted"),
      ])
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .start)
    header.append(logo, fixed: 32)
    header.append(NativeStack(spacing: Theme.Spacing.small, views: [line, tags]), share: 1)
    return header
  }

  private func details(in context: NativeViewContext) -> NativeView {
    let popover = PullRequestPopover()
    let button = ContentAction(
      "More trigger details", symbol: "info.circle", iconOnly: true, in: context
    ) {}
    button.explain(copy.details)
    button.invoke = { [weak button] in
      guard let button else { return }
      let info = contentLabel(copy.details, font: context.font(.callout))
      let stack = NativeStack(insets: .init(Theme.Spacing.medium), views: [info])
      let size = CGSize(width: 300, height: min(400, stack.contentSizeThatFits(width: 300).height))
      popover.present(
        NativeScrollPane(content: stack), size: size, from: button, compact: true, in: context)
    }
    return button.named("automation-trigger-details")
  }

  private func tag(
    _ label: String, symbol: String, message: String, tint: ThemeColor,
    in context: NativeViewContext
  ) -> NativeView {
    let pill = inspectorBadge(label, symbol: symbol, tint: tint, in: context)
    pill.explain(message)
    pill.describeContent("\(label): \(message)")
    return pill
  }

  private func mcpTag(in context: NativeViewContext) -> NativeView {
    guard let mcp else {
      return tag(
        "MCP required", symbol: "info.circle", message: copy.toolsWarning, tint: .secondary,
        in: context
      )
      .named("automation-trigger-tools")
    }
    if usesMcp {
      return tag(
        "Uses \(mcp.title) MCP", symbol: "checkmark.circle.fill",
        message: "Every run, and each session it starts, uses your \(mcp.title) MCP service.",
        tint: .success, in: context
      ).named("automation-trigger-mcp")
    }
    let button = ContentAction("Add \(mcp.title) MCP", symbol: "powerplug", in: context) {
      usesMcp = true
    }
    button.isEnabled = context.isEnabled && mcp.isConnected
    button.explain(
      mcp.isConnected
        ? "Runs only work if the agent can reach \(mcp.title). Add your \(mcp.title) MCP service, or give the agent its tools another way."
        : "Sign in to \(mcp.title) in Settings to add it.")
    return button.pageButton().named("automation-trigger-mcp")
  }
}
