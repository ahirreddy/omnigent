public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The first-visit guide to Automations (the web's `AutomationsIntro`): a few steps, each with
/// a small illustration, that the user pages through or dismisses.
public struct AutomationsIntro {
  /// One step of the guide.
  nonisolated public struct Step: Hashable, Sendable, Identifiable {
    /// Stable id.
    public var id: String
    /// The step's title.
    public var title: String
    /// What it does.
    public var detail: String
    /// The illustration's first card.
    public var caption: String
    /// The illustration's last card, when it has one.
    public var result: String?
    /// The illustration's SF Symbol.
    public var systemImage: String
    /// The illustration's checklist instead of cards, when set.
    public var checklist: [String] = []
  }

  fileprivate let steps: [Step]
  fileprivate let appName: String
  fileprivate let dismiss: @MainActor () -> Void
  /// Creates the guide.
  /// - Parameters:
  ///   - steps: The steps, from ``steps(sessionModes:sandboxes:)``.
  ///   - appName: The product name.
  ///   - dismiss: Close the guide for good.
  public init(steps: [Step], appName: String = "Omnigent", dismiss: @escaping @MainActor () -> Void)
  {
    self.steps = steps
    self.appName = appName
    self.dismiss = dismiss
  }

  /// The steps the server supports: continuing one session needs `sessionModes`.
  /// - Parameters:
  ///   - sessionModes: Automations can continue one session across runs.
  ///   - sandboxes: The server offers managed sandboxes.
  ///   - triggers: The Jira, Slack and GitHub trigger templates are offered.
  /// - Returns: The steps, in order.
  public static func steps(sessionModes: Bool, sandboxes: Bool, triggers: Bool = false) -> [Step] {
    var steps = [
      Step(
        id: "schedule", title: "Run on a schedule",
        detail:
          "Set a recurring time for your agent to investigate issues, review code, or prepare a report.",
        caption: "Every weekday \u{00B7} 9:00 AM", result: "Your results, ready to review",
        systemImage: "clock")
    ]
    if triggers {
      steps.append(
        Step(
          id: "watch", title: "Watch for new work",
          detail:
            "Use Jira, Slack, GitHub, Linear, or PagerDuty templates to check periodically and start sessions for matching items. Your agent needs access to the service.",
          caption: "Jira \u{00B7} Slack \u{00B7} GitHub \u{00B7} Linear \u{00B7} PagerDuty",
          result: "Start work on matching items",
          systemImage: "magnifyingglass"))
    }
    if sessionModes {
      steps.append(
        Step(
          id: "context", title: "Keep context between runs",
          detail:
            "Start fresh each run, or continue one session so your agent can build on its earlier work.",
          caption: "Continue one session", result: "Build on what you learned",
          systemImage: "arrow.2.squarepath"))
    }
    steps.append(
      Step(
        id: "configure", title: "Make it yours",
        detail: sandboxes
          ? "Choose your agent and a connected computer or available sandbox. Customize model and permission settings where supported."
          : "Choose your agent and connected computer. Keep the server and computer running, and customize model and permission settings where supported.",
        caption: "Your agent \u{00B7} Your instructions", systemImage: "slider.horizontal.3",
        checklist: [
          "Your agent", sandboxes ? "Computer or sandbox" : "Connected computer",
          "Your instructions",
        ]))
    return steps
  }

  /// Creates the first-visit guide and its navigation controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let guide = AutomationGuide(frame: .zero)
    update(guide, in: context)
    return guide
  }

  /// Refreshes the displayed guide and its navigation actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let guide = view as? AutomationGuide else { return }
    guide.source = self
    guide.show(in: context)
  }
}

private final class AutomationGuide: AdaptivePage {
  typealias Step = AutomationsIntro.Step
  var source: AutomationsIntro?
  private let body = NativeSlot()
  private var index = 0
  private var showsExamples = false
  override var narrowBelow: CGFloat { 720 }

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("automations-intro")
    addSubview(body)
  }

  override func render() {
    guard let source else { return }
    index = max(0, min(index, source.steps.count - 1))
    if showsExamples {
      let examples = AutomationExamplesView(
        back: { [weak self] in
          self?.showsExamples = false
          self?.render()
        }, done: source.dismiss)
      body.content = examples.makeView(in: context)
      return
    }
    let compact = context.layoutWidth == .compact
    let steps = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.extraLarge))
    steps.append(context.pageHeading("Introducing Automations"))
    steps.append(
      contentLabel(
        "Put recurring work on autopilot with \(source.appName).",
        font: context.font(.body), color: .secondaryText))
    let menu = NativeStack(spacing: Theme.Spacing.extraSmall)
    for (offset, step) in source.steps.enumerated() {
      menu.append(row(step, offset: offset, compact: compact))
    }
    steps.append(menu)
    let split = NativeStack(.horizontal, alignment: .fill)
    let column = NativeStack()
    column.append(NativeScrollPane(content: steps), share: 1)
    column.append(buttons(source))
    split.append(column, share: compact ? 1 : 0.525)
    if !source.steps.isEmpty {
      let example = illustration(source.steps[index], compact: compact, source: source)
      if compact {
        steps.append(example)
      } else {
        split.append(NativeScrollPane(content: example, centersShortContent: true), share: 0.475)
      }
    }
    body.content = split
  }

  private func row(_ step: Step, offset: Int, compact: Bool) -> NativeView {
    let selected = offset == index
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium),
      alignment: .start)
    if selected {
      line.backdrop = ThemeBackdrop(
        .card(tint: .selection), in: context, radius: Theme.Radius.large)
    }
    let number = contentLabel(
      "\(offset + 1)", font: context.font(.caption1, weight: .medium),
      color: selected ? context.controlAccent : .secondaryText)
    #if os(macOS)
      number.alignment = .center
    #else
      number.textAlignment = .center
    #endif
    let badge = NativeStack(insets: .init(5), views: [number])
    badge.backdrop = ThemeBackdrop(.card(stroke: .border), in: context, radius: 13)
    line.append(SizedContent(badge, width: 26, height: 26))
    let text = NativeStack(
      spacing: Theme.Spacing.tiny,
      views: [
        contentLabel(step.title, font: context.font(.callout, weight: .medium))
      ])
    if selected || !compact {
      text.append(contentLabel(step.detail, font: context.font(.callout), color: .secondaryText))
    }
    line.append(text, share: 1)
    let action = PressableContent(
      line, label: "\(offset + 1), \(step.title), \(step.detail)", in: context
    ) { [weak self] in
      self?.index = offset
      self?.render()
    }
    action.button.identify("automations-intro-step-\(step.id)")
    #if os(macOS)
      action.button.setAccessibilitySelected(selected)
    #else
      if selected { action.button.accessibilityTraits.insert(.selected) }
    #endif
    return action
  }

  private func buttons(_ source: AutomationsIntro) -> NativeView {
    let examples = ContentAction("See Examples", symbol: "lightbulb", in: context) { [weak self] in
      self?.showsExamples = true
      self?.render()
    }
    let later = ContentAction("Maybe later", in: context, action: source.dismiss).pageButton()
    let last = index >= source.steps.count - 1
    let next = InspectorFormSheet.action(
      last ? "Done" : "Next", id: "automations-intro-next",
      primary: true, in: context
    ) { [weak self] in
      if last {
        source.dismiss()
      } else {
        self?.index += 1
        self?.render()
      }
    }
    let bar = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      views: [later.named("automations-intro-dismiss"), next])
    let actions = ContentPair(
      examples.named("automations-intro-examples"), bar,
      minimumLeading: examples.intrinsicContentSize.width)
    return NativeStack(insets: .init(Theme.Spacing.large), views: [actions])
  }

  private func illustration(_ step: Step, compact: Bool, source: AutomationsIntro) -> NativeView {
    let panel = NativeStack(
      spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large), alignment: .center)
    panel.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: 16)
    if compact {
      panel.append(card(step.caption, symbol: step.systemImage))
    } else if step.checklist.isEmpty {
      panel.append(
        card(step.id == "context" ? "Earlier work" : step.caption, symbol: step.systemImage))
      panel.append(contentIcon("arrow.down"))
      panel.append(card(step.id == "context" ? step.caption : source.appName, symbol: "sparkles"))
      if let result = step.result {
        panel.append(contentIcon("arrow.down"))
        panel.append(card(result, symbol: "text.bubble"))
      }
    } else {
      panel.append(checklist(step))
    }
    panel.append(context.formDetail("\(index + 1) of \(source.steps.count) · \(step.title)"))
    #if os(macOS)
      panel.setAccessibilityElement(false)
      panel.setAccessibilityChildren([])
    #else
      panel.accessibilityElementsHidden = true
    #endif
    return panel
  }

  private func card(_ text: String, symbol: String) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium))
    line.append(contentIcon(symbol, color: context.controlAccent))
    line.append(contentLabel(text, font: context.font(.callout, weight: .medium)), share: 1)
    line.backdrop = AutomationStyle.card(in: context)
    return line
  }

  private func checklist(_ step: Step) -> NativeView {
    let list = context.formSection(views: [
      contentCaption("Your automation", symbol: step.systemImage, in: context)
    ])
    for item in step.checklist {
      list.append(contentDivider())
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      line.append(contentLabel(item, font: context.font(.callout), color: .secondaryText), share: 1)
      line.append(contentIcon("checkmark", color: context.controlAccent))
      list.append(line)
    }
    return SizedContent(list, width: 288)
  }
}
