import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Automations, shared automations, and integration templates.
public struct AutomationsView {
  fileprivate let state: AutomationsViewState
  fileprivate let actions: AutomationsActions
  private let initialTab: AutomationsTab

  /// Configures the automations list, available actions, and initial tab.
  public init(
    state: AutomationsViewState, actions: AutomationsActions, initialTab: AutomationsTab = .yours
  ) {
    (self.state, self.actions, self.initialTab) = (state, actions, initialTab)
  }

  /// Builds the page on the requested tab.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = AutomationsPage(initialTab: initialTab)
    update(page, in: context)
    return page
  }

  /// Updates the automations and actions while retaining the selected tab.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let page = view as? AutomationsPage else { return }
    page.input = self
    page.show(in: context)
    context.pagePaletteActions(on: page) { [weak page] in page?.paletteActions ?? [] }
  }

  fileprivate var tabs: [AutomationsTab] {
    AutomationsTab.allCases.filter { $0 != .shared || state.shared != nil }
  }

  fileprivate func header(in context: NativeViewContext) -> NativeView {
    let bar = NativeStack.row(
      spacing: Theme.Spacing.extraSmall,
      [
        context.pageHeading("Automations"),
        actions.showIntro.map {
          context.button(
            "About automations", symbol: "info.circle", iconOnly: true,
            id: "automations-intro-button", action: $0)
        },
      ])
    bar.appendSpace()
    if let create = actions.create {
      bar.append(
        context.button(
          "New", symbol: "plus", style: .primary, id: "automations-new", action: create))
    }
    return bar
  }

  fileprivate func gallery(in context: NativeViewContext) -> NativeView {
    context.pageGrid(state.templates, columns: 2) { card in
      let line = NativeStack.iconRow(
        contentIcon(card.systemImage, size: 22, color: AutomationStyle.brandColor(card.id)),
        fixed: 36,
        NativeStack.column(
          spacing: Theme.Spacing.extraSmall,
          [
            context.text(card.title, style: .headline),
            context.text(card.description, style: .callout, color: .secondaryText),
            context.formDetail(card.requirement),
          ]),
        insets: .init(Theme.Spacing.medium))
      return context.pressable(
        PageCard(line, in: context), label: card.title, id: "automations-trigger-\(card.id)",
        enabled: actions.createTrigger != nil, help: "\(card.description) \(card.requirement)"
      ) { actions.createTrigger?(card.id) }
    }.named("automations-templates")
  }

  fileprivate func rows(for row: AutomationRow, in context: NativeViewContext)
    -> AutomationCardActions
  {
    let id = row.id
    var callbacks = AutomationCardActions(
      edit: bindAction(id, to: actions.edit),
      runNow: !row.isTrigger ? bindAction(id, to: actions.runNow) : nil,
      share: row.canShare ? bindAction(id, to: actions.share) : nil,
      clone: bindAction(id, to: actions.clone), offersClone: actions.clone != nil,
      openLastRun: bindAction(row.lastRunSessionID, to: actions.openSession),
      open: bindAction(id, to: actions.openDetail))
    if let pause = actions.setPaused { callbacks.togglePaused = { pause(id, !row.isPaused) } }
    if let delete = actions.delete {
      callbacks.delete = {
        AutomationStyle.confirmDelete(name: row.name, in: context) { delete(id) }
      }
    }
    return callbacks
  }
}

private final class AutomationsPage: ScrollPage {
  var input: AutomationsView?
  private let header = NativeSlot()
  private let tabs = NativeSlot()
  private let controls = NativeStack.column(spacing: Theme.Spacing.medium)
  private let searchBox = NativeSlot()
  private let list = NativeSlot()
  private let more = NativeSlot()
  private let suggested = NativeSlot()
  private let tab: NativeValue<AutomationsTab>
  private let filter = NativeValue.local(AutomationsFilter.all)
  private let order = NativeValue.local(AutomationsSort.nextRun)
  private let search = NativeValue.local("")

  init(initialTab: AutomationsTab) {
    tab = .local(initialTab)
    super.init(spacing: Theme.Spacing.large)
    page.fields.set([header, tabs, controls, list, more, suggested])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func renderContent() {
    guard let input else { return }
    if !input.tabs.contains(tab.value) { tab.value = .yours }
    header.content = input.header(in: context)
    tabs.content = NativeStack.row([
      context.segmentedPicker(
        "Automation views", options: input.tabs, label: \.title, selection: tab,
        id: "automations-tabs"
      ) { [weak self] chosen in
        self?.render()
        if chosen == .shared { self?.input?.actions.loadShared?() }
      }
    ])
    more.display(nil)
    suggested.content = nil
    let state = input.state
    controls.isHidden = tab.value == .templates
    switch tab.value {
    case .templates:
      list.content =
        state.templates.isEmpty
        ? context.formDetail(state.templatesUnavailable).named("automations-templates-unavailable")
        : input.gallery(in: context)
    case .shared:
      if let shared = state.shared {
        showControls(input, hasAny: shared.hasAny)
        showShared(shared, input: input)
      }
    case .yours:
      showControls(input, hasAny: state.hasAny)
      showYours(input)
    }
    updateSuggested()
    invalidateMeasurement()
  }

  private func showControls(_ input: AutomationsView, hasAny: Bool) {
    searchBox.mount(
      SearchField(
        "Search automations", text: search.onChange { [weak self] _ in self?.applyFilter() },
        identifier: "automations-search"), in: context)
    let filterRow: NativeView?
    if hasAny {
      let picker = context.segmentedPicker(
        "Filter automations", options: AutomationsFilter.allCases, label: \.title,
        selection: filter, id: "automations-filter"
      ) { [weak self] _ in self?.applyFilter() }
      if input.actions.sort != nil {
        let sort = context.formChoice(
          "Sort By", selection: order.onChange { [weak self] in self?.input?.actions.sort?($0) },
          options: AutomationsSort.allCases.map { ($0, $0.title) }, identifier: "automations-sort")
        sort.explain("Sort automations")
        filterRow = ContentPair(picker, sort, minimumLeading: picker.contentSizeThatFits().width)
      } else {
        filterRow = NativeStack.row([picker])
      }
    } else {
      filterRow = nil
    }
    controls.set([
      searchBox, filterRow,
      input.state.actionError.map {
        context.dismissibleError($0, dismiss: input.actions.dismissError)
      },
    ])
  }

  private func applyFilter() {
    input?.actions.filter?(filter.value, search.value)
    updateSuggested()
  }

  private func updateSuggested() {
    let show =
      tab.value == .yours && filter.value == .all
      && search.value.trimmingCharacters(in: .whitespaces).isEmpty
    suggested.isHidden = !show || suggested.content == nil
    page.fields.invalidateMeasurement()
  }

  private func showYours(_ input: AutomationsView) {
    let state = input.state
    if let error = state.loadError {
      list.content = context.errorBanner(
        "Couldn’t load automations.", detail: error, actionTitle: "Retry",
        id: "automations-load-error", action: input.actions.retry)
    } else if state.isLoading {
      list.content = context.loadingRow("Loading automations…")
    } else {
      if state.rows.isEmpty {
        let empty =
          state.hasAny
          ? inspectorEmpty("No automations found", symbol: "magnifyingglass", in: context)
          : inspectorCentered(
            contentIcon("clock", size: 34), context.formHeading("No automations yet"),
            context.formDetail(
              "Create an automation to run an agent session automatically on a recurring schedule.")
          )
        list.content = empty.named("automations-empty")
      } else {
        showRows(state.rows, input: input, identifier: "automations-list")
      }
      if !state.templates.isEmpty {
        suggested.content = NativeStack.column(
          spacing: Theme.Spacing.medium,
          [contentDivider(), context.formHeading("Suggested"), input.gallery(in: context)]
        ).named("automations-suggested")
      }
    }
  }

  private func showShared(_ shared: SharedAutomationsState, input: AutomationsView) {
    if let error = shared.loadError {
      list.content = context.errorBanner(
        "Couldn’t load automations shared with you.", detail: error, actionTitle: "Retry",
        action: input.actions.loadShared)
    } else if shared.isLoading || (!shared.hasAny && shared.hasMore) {
      list.content = context.loadingRow("Loading automations…")
    } else if shared.rows.isEmpty {
      let title = shared.hasAny ? "No automations found" : "No automations are shared with you yet"
      list.content = inspectorCentered(context.formDetail(title)).named("automations-shared-empty")
    } else {
      showRows(shared.rows, input: input, identifier: "automations-shared-list")
    }
    if shared.loadError == nil, shared.hasAny, shared.hasMore,
      let load = input.actions.loadMoreShared
    {
      more.display(
        context.loadMoreButton(
          "Show more", loading: shared.isLoadingMore, id: "automations-shared-more", centered: true,
          spinner: true, action: load))
    }
  }

  private func showRows(_ rows: [AutomationRow], input: AutomationsView, identifier: String) {
    list.mount(
      AutomationCardRegion(rows: rows) { [context] in input.rows(for: $0, in: context) },
      in: context)
    list.content?.identify(identifier)
  }

  fileprivate var paletteActions: [PagePaletteAction] {
    guard let input else { return [] }
    let state = input.state
    var commands: [PagePaletteAction] = []
    if let create = input.actions.create {
      commands.append(
        PagePaletteAction(
          "new", "New automation…", symbol: "plus", detail: "Automations", run: create))
    }
    if tab.value != .templates, tab.value == .yours ? state.hasAny : state.shared?.hasAny == true {
      commands += AutomationsFilter.allCases.map { choice in
        PagePaletteAction(
          "filter-\(choice.id)", "Automations filter: \(choice.title)",
          symbol: "line.3.horizontal.decrease",
          detail: choice == filter.value ? "Current filter" : "Automations"
        ) { [weak self] in
          guard let self, filter.value != choice else { return }
          filter.value = choice
          applyFilter()
        }
      }
    }
    guard tab.value == .yours, state.loadError == nil, !state.isLoading else { return commands }
    for row in state.rows {
      let callbacks = input.rows(for: row, in: context)
      commands +=
        AutomationPaletteActions(
          id: row.id, name: row.name, paused: row.isPaused, trigger: row.isTrigger,
          editable: !row.isReadOnly && !row.isBusy, shareable: row.canShare,
          shareReason: row.shareDisabledReason, edit: callbacks.edit, runNow: callbacks.runNow,
          togglePaused: callbacks.togglePaused, share: callbacks.share, clone: callbacks.clone
        ).commands
    }
    return commands
  }
}

/// First-visit walkthrough introducing Automations and its capabilities.
public struct AutomationsIntro {
  /// One step of the guide.
  nonisolated public struct Step: Hashable, Sendable, Identifiable {
    /// Stable identifier.
    public var id: String
    /// Step title.
    public var title: String
    /// Step explanation.
    public var detail: String
    /// Illustration lead card text.
    public var caption: String
    /// Optional illustration result card text.
    public var result: String?
    /// Illustration SF Symbol name.
    public var systemImage: String
    /// Checklist items rendered instead of cards when non-empty.
    public var checklist: [String] = []
  }

  fileprivate let steps: [Step]
  fileprivate let appName: String
  fileprivate let dismiss: @MainActor () -> Void

  /// Creates the first-visit guide with ordered steps and dismissal handler.
  public init(steps: [Step], appName: String = "Omnigent", dismiss: @escaping @MainActor () -> Void)
  {
    (self.steps, self.appName, self.dismiss) = (steps, appName, dismiss)
  }

  /// Returns the steps supported by the server's capabilities.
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
          result: "Start work on matching items", systemImage: "magnifyingglass"))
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
      body.content = examplesView(done: source.dismiss)
      return
    }
    let compact = context.layoutWidth == .compact
    let steps = NativeStack.column(
      spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.extraLarge),
      [
        context.pageHeading("Introducing Automations"),
        context.text(
          "Put recurring work on autopilot with \(source.appName).", color: .secondaryText),
        NativeStack.column(
          spacing: Theme.Spacing.extraSmall,
          source.steps.enumerated().map { row($0.element, offset: $0.offset, compact: compact) }),
      ])
    let split = NativeStack.row(spacing: 0, alignment: .fill)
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
    let number = NativeLabel(
      "\(offset + 1)", font: context.font(.caption1, weight: .medium), secondary: !selected,
      lines: 1)
    if selected { number.textColor = context.controlAccent }
    number.align(.center)
    let badge = NativeStack(insets: .init(5), views: [number])
    badge.backdrop = ThemeBackdrop(.card(stroke: .border), in: context, radius: 13)
    let text = NativeStack.column(
      spacing: Theme.Spacing.tiny,
      [
        context.text(step.title, style: .callout, weight: .medium),
        selected || !compact
          ? context.text(step.detail, style: .callout, color: .secondaryText) : nil,
      ])
    let line = NativeStack.iconRow(
      SizedContent(badge, width: 26, height: 26), text, insets: .init(Theme.Spacing.medium))
    if selected {
      line.backdrop = ThemeBackdrop(
        .card(tint: .selection), in: context, radius: Theme.Radius.large)
    }
    let action = context.pressable(
      line, label: "\(offset + 1), \(step.title), \(step.detail)",
      id: "automations-intro-step-\(step.id)"
    ) { [weak self] in
      self?.index = offset
      self?.render()
    }
    action.button.configureAccessibility(selected: selected)
    return action
  }

  private func buttons(_ source: AutomationsIntro) -> NativeView {
    let examples = context.button(
      "See Examples", symbol: "lightbulb", id: "automations-intro-examples"
    ) { [weak self] in
      self?.showsExamples = true
      self?.render()
    }
    let last = index >= source.steps.count - 1
    let bar = NativeStack.row([
      context.button(
        "Maybe later", style: .secondary, id: "automations-intro-dismiss", action: source.dismiss),
      InspectorFormSheet.action(
        last ? "Done" : "Next", id: "automations-intro-next", primary: true, in: context
      ) { [weak self] in
        if last {
          source.dismiss()
        } else {
          self?.index += 1
          self?.render()
        }
      },
    ])
    return NativeStack(
      insets: .init(Theme.Spacing.large),
      views: [ContentPair(examples, bar, minimumLeading: examples.intrinsicContentSize.width)])
  }

  private func illustration(_ step: Step, compact: Bool, source: AutomationsIntro) -> NativeView {
    var items: [NativeView?] = []
    if compact {
      items = [card(step.caption, symbol: step.systemImage)]
    } else if step.checklist.isEmpty {
      items = [
        card(step.id == "context" ? "Earlier work" : step.caption, symbol: step.systemImage),
        contentIcon("arrow.down"),
        card(step.id == "context" ? step.caption : source.appName, symbol: "sparkles"),
      ]
      if let result = step.result {
        items += [contentIcon("arrow.down"), card(result, symbol: "text.bubble")]
      }
    } else {
      let list = context.cardSection([
        contentCaption("Your automation", symbol: step.systemImage, in: context)
      ])
      for item in step.checklist {
        list.append(contentDivider())
        list.append(
          NativeStack.spread(
            context.text(item, style: .callout, color: .secondaryText),
            [contentIcon("checkmark", color: context.controlAccent)]))
      }
      items = [SizedContent(list, width: 288)]
    }
    items.append(context.formDetail("\(index + 1) of \(source.steps.count) · \(step.title)"))
    let panel = NativeStack.column(
      spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large), alignment: .center, items)
    panel.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: 16)
    panel.hideFromAccessibility()
    return panel
  }

  private func card(_ text: String, symbol: String) -> NativeView {
    let line = NativeStack.iconRow(
      contentIcon(symbol, color: context.controlAccent),
      context.text(text, style: .callout, weight: .medium),
      insets: .init(Theme.Spacing.medium), alignment: .center)
    line.backdrop = AutomationStyle.card(in: context)
    return line
  }

  private func examplesView(done: @escaping @MainActor () -> Void) -> NativeView {
    let stack = NativeStack.column(
      spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.extraLarge),
      [
        context.pageHeading("Example Automations"),
        context.text("Practical examples of what you can automate.", color: .secondaryText),
      ])
    let grid = context.pageGrid(AutomationExample.all, columns: 3) { example in
      let name = NativeStack.iconRow(
        contentIcon(example.systemImage, color: context.controlAccent),
        context.formHeading(example.title), spacing: Theme.Spacing.small, alignment: .center)
      let promptBox = NativeStack(
        insets: .init(Theme.Spacing.small),
        views: [reviewText(example.prompt, font: context.font(.callout))])
      promptBox.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: 8)
      let body = NativeStack.column(
        insets: .init(Theme.Spacing.medium),
        [
          name, context.text(example.summary, style: .callout, color: .secondaryText),
          contentCaption(example.schedule, symbol: "clock", in: context),
          context.text("Prompt", style: .caption1, weight: .semibold, color: .secondaryText),
          promptBox, context.formDetail("Needs \(example.needs)."),
        ])
      body.backdrop = AutomationStyle.card(in: context)
      return body.named("automations-example-\(example.id)")
    }
    stack.append(NativeScrollPane(content: grid), share: 1)
    let bar = NativeStack.row(
      spacing: 0,
      [
        context.button("Back", style: .secondary, id: "automations-examples-back") { [weak self] in
          self?.showsExamples = false
          self?.render()
        }
      ])
    bar.appendSpace()
    bar.append(
      InspectorFormSheet.action(
        "Done", id: "automations-examples-done", primary: true, in: context, perform: done))
    stack.append(bar)
    return stack.named("automations-examples")
  }
}

private struct AutomationExample: Hashable, Identifiable {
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
