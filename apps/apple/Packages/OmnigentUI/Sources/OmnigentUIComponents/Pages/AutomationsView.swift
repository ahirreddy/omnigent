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
  ) { (self.state, self.actions, self.initialTab) = (state, actions, initialTab) }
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
    let bar = hRow(
      Theme.Spacing.extraSmall,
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
        vCol(
          Theme.Spacing.extraSmall,
          [
            context.text(card.title, style: .headline),
            context.muted(card.description), context.formDetail(card.requirement),
          ]), insets: .init(Theme.Spacing.medium))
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
  private let (header, tabs, searchBox) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let (list, more, suggested) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let controls = vCol(Theme.Spacing.medium)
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
    tabs.content = hRow([
      context.segmentedPicker(
        "Automation views", options: input.tabs, label: \.title, selection: tab,
        id: "automations-tabs"
      ) {
        [weak self] chosen in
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
        filterRow = hRow([picker])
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
    let show = tab.value == .yours && filter.value == .all && search.value.trimmedSpaces.isEmpty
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
        suggested.content = vCol(
          Theme.Spacing.medium,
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
          "Show more", loading: shared.isLoadingMore, id: "automations-shared-more",
          centered: true, spinner: true, action: load))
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
  { (self.steps, self.appName, self.dismiss) = (steps, appName, dismiss) }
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
    let guide = AutomationGuide()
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
  private var (index, showsExamples) = (0, false)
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
    let steps = vCol(
      Theme.Spacing.medium, insets: .init(Theme.Spacing.extraLarge),
      [
        context.pageHeading("Introducing Automations"),
        context.muted("Put recurring work on autopilot with \(source.appName).", style: .body),
        vCol(
          Theme.Spacing.extraSmall,
          source.steps.enumerated().map { row($0.element, offset: $0.offset, compact: compact) }),
      ])
    let split = hRow(0, alignment: .fill)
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
    let text = vCol(
      Theme.Spacing.tiny,
      [
        context.text(step.title, style: .callout, weight: .medium),
        selected || !compact ? context.muted(step.detail) : nil,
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
    let bar = hRow([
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
            context.muted(item),
            [contentIcon("checkmark", color: context.controlAccent)]))
      }
      items = [SizedContent(list, width: 288)]
    }
    items.append(context.formDetail("\(index + 1) of \(source.steps.count) · \(step.title)"))
    let panel = vCol(
      Theme.Spacing.medium, insets: .init(Theme.Spacing.large), alignment: .center, items)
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
    let stack = vCol(
      Theme.Spacing.medium, insets: .init(Theme.Spacing.extraLarge),
      [
        context.pageHeading("Example Automations"),
        context.muted("Practical examples of what you can automate.", style: .body),
      ])
    let grid = context.pageGrid(AutomationExample.all, columns: 3) { example in
      let name = NativeStack.iconRow(
        contentIcon(example.systemImage, color: context.controlAccent),
        context.formHeading(example.title), spacing: Theme.Spacing.small, alignment: .center)
      let promptBox = NativeStack(
        insets: .init(Theme.Spacing.small),
        views: [reviewText(example.prompt, font: context.font(.callout))])
      promptBox.backdrop = ThemeBackdrop(.card(tint: .hover), in: context, radius: 8)
      let body = vCol(
        insets: .init(Theme.Spacing.medium),
        [
          name, context.muted(example.summary),
          contentCaption(example.schedule, symbol: "clock", in: context),
          context.text("Prompt", style: .caption1, weight: .semibold, color: .secondaryText),
          promptBox, context.formDetail("Needs \(example.needs)."),
        ])
      body.backdrop = AutomationStyle.card(in: context)
      return body.named("automations-example-\(example.id)")
    }
    stack.append(NativeScrollPane(content: grid), share: 1)
    let bar = hRow(
      0,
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
/// The plan, automations, and runs, with an optional planning chat.
public struct WorkflowDetailView {
  let state: WorkflowDetailState
  let actions: WorkflowDetailActions
  fileprivate let planner: NativeView?
  fileprivate let plannerExpanded: NativeValue<Bool>
  /// Pairs the workflow details with an optional planner and its expansion state.
  public init(
    state: WorkflowDetailState, actions: WorkflowDetailActions,
    plannerExpanded: NativeValue<Bool> = .constant(false), planner: NativeView?
  ) {
    (self.state, self.actions, self.planner, self.plannerExpanded) = (
      state, actions, planner, plannerExpanded
    )
  }
  /// Builds the workflow page and its planning area.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = WorkflowDetailSurface()
    update(page, in: context)
    return page
  }
  /// Updates the workflow and the currently attached planner.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? WorkflowDetailSurface)?.show(self, in: context)
  }
  private static func ownerOnly(_ verb: String) -> String {
    "Only the workflow’s owner can \(verb) it."
  }
  func header(in context: NativeViewContext) -> NativeView {
    let compact = context.layoutWidth == .compact
    let title = vCol(
      alignment: .start,
      [
        context.pageHeading(state.name).named("workflow-detail-title"),
        state.isDraft ? inspectorBadge("Draft", in: context).named("workflow-detail-draft") : nil,
        state.sharedBy.map { context.formDetail("Shared by \($0)").named("workflow-detail-owner") },
      ])
    let strip = hRow()
    let options = otherActions(in: context)
    if !compact {
      for option in options {
        if option.identifier == "workflow-detail-clone", state.isCloning {
          strip.append(NativeSpinner(size: .small))
        }
        let iconOnly =
          option.identifier != "workflow-detail-clone"
          && option.identifier != "workflow-detail-create-automation"
        strip.append(
          context.button(
            option.title, symbol: option.symbol, iconOnly: iconOnly, style: .secondary,
            help: option.help ?? option.title, id: option.identifier, enabled: option.enabled,
            action: option.run))
      }
    }
    if let run = actions.run {
      let runHelp =
        state.isDraft
        ? "Save a plan before running it."
        : (state.hasUnsavedPlan ? "Save the plan before running it." : "Run this workflow")
      strip.append(
        context.button(
          "Run", symbol: "play.fill", style: .primary, help: runHelp, id: "workflow-detail-run",
          enabled: state.canRun, action: run))
    }
    if compact {
      let menu = contentMenu("More", symbol: "ellipsis.circle", in: context) {
        var entries = options.map(TabMenuEntry.action)
        if entries.count > 1, options.last?.identifier == "workflow-detail-delete" {
          entries.insert(.divider, at: entries.count - 1)
        }
        return entries
      }
      strip.append(menu.named("workflow-detail-more"))
    }
    let bar = NativeStack(
      compact ? .vertical : .horizontal, spacing: Theme.Spacing.medium,
      alignment: compact ? .fill : .start)
    bar.append(title, share: compact ? 0 : 1)
    bar.append(strip)
    return bar
  }
  private func otherActions(in context: NativeViewContext) -> [TabMenuEntry.Item] {
    let (compact, owner) = (context.layoutWidth == .compact, !state.isReadOnly)
    let edit = actions.editPlan.map {
      TabMenuEntry.Item(
        title: "Edit plan with agent", symbol: "pencil", identifier: "workflow-detail-edit",
        help: owner ? nil : Self.ownerOnly("edit"), enabled: owner, run: $0)
    }
    let clone = actions.clone.map {
      TabMenuEntry.Item(
        title: "Clone", symbol: "doc.on.doc", identifier: "workflow-detail-clone",
        enabled: !state.isCloning, run: $0)
    }
    let create =
      state.offersAutomations && owner
      ? actions.createAutomation.map {
        TabMenuEntry.Item(
          title: "Create automation", symbol: "clock",
          identifier: "workflow-detail-create-automation", enabled: state.canRun, run: $0)
      } : nil
    let deletion = deleteAction(in: context)
    let ordered: [TabMenuEntry.Item?] =
      compact
      ? [edit, clone, create, shareAction, deletion] : [edit, deletion, shareAction, clone, create]
    return ordered.compactMap(\.self)
  }
  private var shareAction: TabMenuEntry.Item? {
    let reason: String?
    if state.isReadOnly {
      reason = Self.ownerOnly("share")
    } else {
      switch state.share {
      case .disabled(let why): reason = why
      case .enabled: reason = nil
      case nil: return nil
      }
    }
    let share = actions.share
    return .init(
      title: "Share workflow", symbol: "square.and.arrow.up", identifier: "workflow-detail-share",
      help: reason, enabled: reason == nil && share != nil
    ) { share?() }
  }
  private func deleteAction(in context: NativeViewContext) -> TabMenuEntry.Item? {
    guard let action = actions.delete else { return nil }
    let name = state.name
    return .init(
      title: "Delete workflow", symbol: "trash", identifier: "workflow-detail-delete",
      help: state.isReadOnly ? Self.ownerOnly("delete") : nil, enabled: !state.isReadOnly
    ) {
      context.confirm(
        "Delete workflow?", message: "“\(name)” will be deleted. This cannot be undone.",
        accept: "Delete workflow", destructive: true, action: action)
    }
  }
}
private final class WorkflowDetailSurface: NativeLayoutView {
  private let (page, chat) = (WorkflowDetailPage(), NativeSlot())
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(page)
    chat.identify("workflow-planner")
    configurePlatform()
  }
  func show(_ source: WorkflowDetailView, in context: NativeViewContext) {
    page.input = source
    page.show(in: context)
    chat.content = source.planner
    syncPlatform(source, in: context)
  }
  #if os(macOS)
    private let (divider, expansion) = (NativeRule(.vertical), NativeObservation())
    private var expanded = false
    private func configurePlatform() {
      addSubview(divider)
      addSubview(chat)
    }
    private func syncPlatform(_ source: WorkflowDetailView, in context: NativeViewContext) {
      let value = source.plannerExpanded
      expansion.bind(
        { value.value },
        update: { [weak self] in
          self?.expanded = $0
          self?.requestLayout()
        })
      requestLayout()
    }
    override func arrange(in rect: CGRect) {
      let active = chat.content != nil
      (page.isHidden, divider.isHidden, chat.isHidden) = (
        active && expanded, !active || expanded, !active
      )
      guard active && !expanded else {
        (active ? chat : page).place(in: rect)
        return
      }
      let width = min(rect.width * 0.65, min(560, max(380, floor(rect.width * 0.42))))
      let edge: CGRectEdge = isLayoutRightToLeft ? .minXEdge : .maxXEdge
      let split = rect.divided(atDistance: width, from: edge)
      let content = split.remainder.divided(atDistance: 1, from: edge)
      chat.place(in: split.slice)
      divider.place(in: content.slice)
      page.place(in: content.remainder)
    }
  #else
    private var sheet: NativeSheet?
    private var context = NativeViewContext()
    private func configurePlatform() {
      attachmentDidChange = { [weak self] attached in if attached { self?.presentChat() } }
    }
    private func syncPlatform(_ source: WorkflowDetailView, in context: NativeViewContext) {
      self.context = context
      presentChat()
    }
    private func presentChat() {
      guard chat.content != nil else {
        sheet?.dismiss()
        return
      }
      guard contentIsAttached, sheet == nil else { return }
      context.presentationAnchor = self
      sheet = context.presentSheet(
        "", showsDone: false,
        onDismiss: { [weak self] in
          guard let self else { return }
          sheet = nil
          if chat.content != nil { page.input?.actions.closePlanner?() }
        }, content: { _ in chat })
    }
  #endif
}
private final class WorkflowDetailPage: ScrollPage {
  var input: WorkflowDetailView?
  override var narrowBelow: CGFloat { 740 }
  private let (back, heading, error, automations) = (
    NativeSlot(), NativeSlot(), NativeSlot(), NativeSlot()
  )
  private let (descriptionField, plan) = (WorkflowDescriptionSection(), WorkflowPlan())
  private let (runs, divider) = (WorkflowRunSectionContent(), contentDivider())
  init() {
    super.init(spacing: Theme.Spacing.extraLarge)
    page.fields.set([back, heading, error, descriptionField, plan, automations, divider, runs])
  }
  override func renderContent() {
    guard let input else { return }
    let state = input.state
    back.display(
      input.actions.back.map {
        context.backRow("Workflows", id: "workflow-detail-back", action: $0)
      })
    heading.content = input.header(in: context)
    error.display(
      state.actionError.map { context.dismissibleError($0, dismiss: input.actions.dismissError) })
    descriptionField.show(input, in: context)
    plan.show(input, in: context)
    automations.display(state.automations.map { automationRows($0, actions: input.actions) })
    (divider.isHidden, runs.isHidden) = (state.runs == nil, state.runs == nil)
    if let section = state.runs {
      runs.show(
        runs: section, hasMore: state.hasMoreRuns, isLoadingMore: state.isLoadingMoreRuns,
        actions: input.actions, in: context)
    }
    invalidateMeasurement()
  }
  private func automationRows(
    _ section: WorkflowSectionLoad<WorkflowAutomationRowState>, actions: WorkflowDetailActions
  ) -> NativeView {
    let body: NativeView =
      switch section {
      case .loading:
        context.loadingRow("Loading automations…", verticalPadding: Theme.Spacing.medium)
      case .failed:
        context.formDetail("Couldn’t load automations.").named("workflow-automations-error")
      case .loaded(let rows) where rows.isEmpty:
        context.formDetail("No automations yet.").named("workflow-automations-empty")
      case .loaded(let rows):
        vCol(
          Theme.Spacing.extraSmall, rows.map { automationRow($0, actions: actions) }
        ).named("workflow-automations")
      }
    return vCol([context.formHeading("Automations"), body])
  }
  private func automationRow(_ row: WorkflowAutomationRowState, actions: WorkflowDetailActions)
    -> NativeView
  {
    let name = hRow([
      context.text(row.name, lines: 1), row.isPaused ? inspectorBadge("Paused", in: context) : nil,
    ])
    let schedule = hRow(
      0,
      [
        context.formDetail(row.schedule),
        row.lastRun != nil ? context.formDetail(" · ") : nil,
        row.lastRun.map {
          context.formDetail($0, color: row.lastRunFailed ? .systemRed : .secondaryText)
        },
      ])
    let line = NativeStack.iconRow(
      contentIcon("clock"), fixed: 20,
      vCol(Theme.Spacing.tiny, [name, schedule]), insets: .init(Theme.Spacing.small))
    return context.pressable(
      line, label: "\(row.name), \(row.schedule)", id: "workflow-automation-\(row.id)"
    ) { actions.openAutomation?(row.id) }
  }
}
private final class WorkflowPlan: NativeSlot {
  private let (status, graph) = (NativeSlot(), NativeSlot())
  private var stepsView: NativeView?
  func show(_ source: WorkflowDetailView, in context: NativeViewContext) {
    if content == nil { content = vCol([status, graph]) }
    let state = source.state
    let title = vCol(
      Theme.Spacing.tiny,
      [
        context.formHeading("Plan"),
        state.hasUnsavedPlan || !state.isDraft
          ? context.formDetail(state.hasUnsavedPlan ? "Unsaved changes" : "Saved plan").named(
            "workflow-plan-status") : nil,
      ])
    let saveBtn =
      state.hasUnsavedPlan
      ? source.actions.savePlan.map {
        context.button(
          "Save plan", symbol: "square.and.arrow.down", style: .primary, id: "workflow-save-plan",
          enabled: !state.isSavingPlan, action: $0)
      } : nil
    let bar = NativeStack.spread(
      title, [saveBtn != nil && state.isSavingPlan ? NativeSpinner(size: .small) : nil, saveBtn])
    let proposalBanner = state.proposalError.map { err -> NativeView in
      let retry = context.errorBanner(
        "Couldn’t load the latest proposal.", actionTitle: "Retry",
        action: source.actions.retryProposal)
      retry.explain(err)
      return retry
    }
    status.content = vCol([
      bar,
      state.planError.map {
        context.text("Couldn’t save the plan. \($0)", style: .callout, color: .systemRed).named(
          "workflow-plan-error")
      }, proposalBanner,
    ])
    if let model = state.graph, !model.steps.isEmpty {
      let steps = WorkflowStepsGraph(graph: model)
      if let view = stepsView {
        steps.update(view, in: context)
      } else {
        stepsView = steps.makeView(in: context)
      }
      graph.content = stepsView
    } else {
      stepsView = nil
      let text =
        state.isReadOnly
        ? "Its owner hasn’t saved a plan yet."
        : "Describe the workflow to an agent.\nYour proposed steps will appear here."
      let create =
        !state.isReadOnly && source.planner == nil
        ? source.actions.editPlan.map {
          context.button("Create plan", style: .secondary, id: "workflow-create-plan", action: $0)
        } : nil
      let card = vCol(
        insets: .init(Theme.Spacing.section), alignment: .center,
        [
          contentIcon("flowchart", size: 34), context.formHeading("No plan yet"),
          context.muted(text), create,
        ])
      card.backdrop = AutomationStyle.card(in: context)
      graph.content = card.named("workflow-no-plan")
    }
  }
}
private final class WorkflowDescriptionSection: NativeSlot {
  private var expanded = false
  private var (editing, input): (WorkflowDescriptionEditor?, WorkflowDetailView?) = (nil, nil)
  private var context = NativeViewContext()
  func show(_ source: WorkflowDetailView, in context: NativeViewContext) {
    if input?.state.id != source.state.id { (editing, expanded) = (nil, false) }
    (input, self.context) = (source, context)
    if let editing, !source.state.isReadOnly, let save = source.actions.saveDescription {
      editing.saveDescription = save
      return
    }
    editing = nil
    showSummary()
  }
  private func showSummary() {
    guard let input else { return }
    let state = input.state
    let long =
      state.description.count > 240
      || state.description.split(separator: "\n", omittingEmptySubsequences: false).count > 3
    let title: NativeView =
      state.proposedDescription == nil && long
      ? context.disclosureToggle(
        "Description", expanded: expanded, id: "workflow-detail-description-toggle"
      ) { [weak self] in
        self?.expanded.toggle()
        self?.showSummary()
      } : context.formHeading("Description")
    let editBtn = context.button(
      "Edit description", symbol: "pencil", iconOnly: true, id: "workflow-detail-edit-description"
    ) { [weak self] in self?.edit() }
    let heading = hRow(
      Theme.Spacing.extraSmall,
      [
        title, !state.isReadOnly && input.actions.saveDescription != nil ? editBtn : nil,
      ])
    let detail: NativeView
    if let proposal = state.proposedDescription {
      let compact = context.layoutWidth == .compact
      let cards = NativeStack(
        compact ? .vertical : .horizontal, spacing: Theme.Spacing.medium, alignment: .fill)
      cards.describeContent("Description")
      cards.append(
        choice(
          "Keep current", text: state.description, proposed: false,
          chosen: !state.usesProposedDescription), share: compact ? 0 : 1)
      cards.append(
        choice(
          "Use proposed", text: proposal, proposed: true, chosen: state.usesProposedDescription),
        share: compact ? 0 : 1)
      detail = cards
    } else {
      let text = reviewText(state.description, font: context.font(.body))
      text.setReviewMaxLines(expanded ? 0 : 3)
      detail = text.named("workflow-detail-description")
    }
    content = vCol([heading, detail])
  }
  private func choice(_ title: String, text: String, proposed: Bool, chosen: Bool) -> NativeView {
    let name = NativeStack.spread(
      context.formDetail(title),
      [
        contentIcon(
          chosen ? "checkmark.circle.fill" : "circle",
          color: chosen ? context.controlAccent : .secondaryText)
      ])
    let card = vCol(
      Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.medium),
      [
        name, context.text(text, style: .callout),
      ])
    card.backdrop = AutomationStyle.card(in: context, highlighted: chosen)
    let action = context.pressable(
      card, label: "\(title), \(text)",
      id: proposed ? "workflow-detail-use-proposed-description" : "workflow-detail-keep-description"
    ) { [weak self] in self?.input?.actions.chooseProposedDescription?(proposed) }
    action.button.configureAccessibility(selected: chosen)
    return action
  }
  private func edit() {
    guard let input, let save = input.actions.saveDescription else { return }
    let state = input.state
    let proposal = state.usesProposedDescription ? state.proposedDescription : nil
    let editor = WorkflowDescriptionEditor(proposal ?? state.description, save: save, in: context)
    editor.close = { [weak self] in
      self?.editing = nil
      self?.showSummary()
    }
    (editing, content) = (editor, editor)
  }
}
private final class WorkflowDescriptionEditor: NativeSlot {
  typealias Save = @MainActor (String) async -> String?
  var saveDescription: Save
  var close: (@MainActor () -> Void)?
  private let start: String
  private let draft: NativeValue<String>
  private let context: NativeViewContext
  private let editor: ContentField
  private let (error, saving) = (NativeSlot(), NativeValue.local(false))
  private let validation = NativeObservation()
  init(_ start: String, save: @escaping Save, in context: NativeViewContext) {
    let draft = NativeValue.local(start)
    (self.draft, self.start, self.context, saveDescription) = (draft, start, context, save)
    editor = context.textField(
      "Workflow description", text: draft.prefixing(NewWorkflowSheet.descriptionLimit),
      id: "workflow-description-editor", lines: 4...12, focus: true)
    super.init(frame: .zero)
    editor.keyPressed = { [weak self] key in
      guard key == .cancel else { return false }
      self?.cancel()
      return true
    }
    error.isHidden = true
    content = vCol([context.formHeading("Description"), editor, error, buttons()])
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  private func buttons() -> NativeView {
    let save = context.button("Save", style: .primary, id: "workflow-description-save") {
      [weak self] in self?.save()
    }
    let cancel = context.button("Cancel", style: .secondary, id: "workflow-description-cancel") {
      [weak self] in self?.cancel()
    }
    let spinner = NativeSpinner(size: .small, spinning: false)
    save.setCommandReturnShortcut()
    validation.observe { [weak self] in
      guard let self else { return }
      let enabled = !saving.value && context.isEnabled
      (cancel.isEnabled, save.isEnabled) = (enabled, enabled && !draft.value.trimmed.isEmpty)
      (spinner.isHidden, spinner.isSpinning) = (!saving.value, saving.value)
      editor.setEditable(enabled)
      invalidateMeasurement()
    }
    return hRow([save, cancel, spinner])
  }
  private func cancel() {
    guard !saving.value, let close else { return }
    if draft.value.trimmed == start.trimmed {
      close()
    } else {
      context.confirm(
        "Discard your description changes?", message: "", accept: "Discard Changes",
        destructive: true, action: close)
    }
  }
  private func save() {
    guard !saving.value, !draft.value.trimmed.isEmpty else { return }
    (saving.value, error.isHidden) = (true, true)
    let text = draft.value
    Task { [weak self, saveDescription] in
      let failure = await saveDescription(text)
      guard let self else { return }
      saving.value = false
      guard let failure else {
        close?()
        return
      }
      error.display(
        context.text(
          "Couldn’t save the description. \(failure)", style: .callout, color: .systemRed
        ).named("workflow-description-error"))
      editor.setEditable(true)
      editor.focus()
    }
  }
  #if os(iOS)
    override var keyCommands: [UIKeyCommand] {
      [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(saveFromKeyboard))]
    }
    @objc private func saveFromKeyboard() { save() }
  #endif
}
