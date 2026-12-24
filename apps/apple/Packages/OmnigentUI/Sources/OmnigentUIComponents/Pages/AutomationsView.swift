import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Automations, shared automations and integration templates.
public struct AutomationsView {
  fileprivate let state: AutomationsViewState
  fileprivate let actions: AutomationsActions
  private let initialTab: AutomationsTab

  /// Configures the automations list, available actions and initial tab.
  public init(
    state: AutomationsViewState, actions: AutomationsActions, initialTab: AutomationsTab = .yours
  ) {
    self.state = state
    self.actions = actions
    self.initialTab = initialTab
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
    let bar = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall, views: [context.pageHeading("Automations")])
    if let intro = actions.showIntro {
      let button = ContentAction(
        "About automations", symbol: "info.circle", iconOnly: true, in: context, action: intro)
      bar.append(button.named("automations-intro-button"))
    }
    bar.appendSpace()
    if let create = actions.create {
      let button = ContentAction("New", symbol: "plus", in: context, action: create)
      bar.append(button.pageButton(primary: true).named("automations-new"))
    }
    return bar
  }

  fileprivate func gallery(in context: NativeViewContext) -> NativeView {
    context.pageGrid(state.templates, columns: 2) { card in
      AutomationTemplateCardView(card: card).makeView(in: context, create: actions.createTrigger)
    }.named("automations-templates")
  }

  fileprivate func rows(for row: AutomationRow, in context: NativeViewContext)
    -> AutomationRowView.Actions
  {
    var callbacks = AutomationRowView.Actions()
    let id = row.id
    if let edit = actions.edit { callbacks.edit = { edit(id) } }
    if let pause = actions.setPaused { callbacks.togglePaused = { pause(id, !row.isPaused) } }
    if let run = actions.runNow, !row.isTrigger { callbacks.runNow = { run(id) } }
    if let delete = actions.delete {
      callbacks.delete = {
        context.confirm(
          "Delete this automation?",
          message: "“\(row.name)” stops running. Sessions it started stay.",
          accept: "Delete", destructive: true
        ) { delete(id) }
      }
    }
    if let share = actions.share, row.canShare { callbacks.share = { share(id) } }
    if let clone = actions.clone {
      callbacks.offersClone = true
      callbacks.clone = { clone(id) }
    }
    if let session = row.lastRunSessionID, let open = actions.openSession {
      callbacks.openLastRun = { open(session) }
    }
    if let open = actions.openDetail { callbacks.open = { open(id) } }
    return callbacks
  }
}

private final class AutomationsPage: AdaptivePage {
  var input: AutomationsView?
  private let page = PageColumn(spacing: Theme.Spacing.large)
  private let header = NativeSlot()
  private let tabs = NativeSlot()
  private let controls = NativeStack(spacing: Theme.Spacing.medium)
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
    super.init(frame: .zero)
    addSubview(NativeScrollPane(content: page))
    for view in [header, tabs, controls, list, more, suggested] { page.fields.append(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func render() {
    guard let input else { return }
    if !input.tabs.contains(tab.value) { tab.value = .yours }
    page.applyGutter(in: context)
    page.fields.backdrop = ThemeBackdrop(.canvas, in: context)
    header.content = input.header(in: context)
    let choices = input.tabs
    let selected = NativeValue<Int>(
      get: { [tab] in choices.firstIndex(of: tab.value) ?? 0 },
      set: { [weak self] index in
        guard let self, choices.indices.contains(index), self.tab.value != choices[index] else {
          return
        }
        self.tab.value = choices[index]
        self.render()
        if choices[index] == .shared { self.input?.actions.loadShared?() }
      })
    let picker = ContentSegments(
      "Automation views", labels: choices.map(\.title), selection: selected, in: context)
    picker.content?.identify("automations-tabs")
    tabs.content = NativeStack(.horizontal, views: [picker])
    more.content = nil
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
    more.isHidden = more.content == nil
    updateSuggested()
    invalidateMeasurement()
  }

  private func showControls(_ input: AutomationsView, hasAny: Bool) {
    let query = NativeValue(
      get: { [search] in search.value },
      set: { [weak self] value in
        guard let self, self.search.value != value else { return }
        self.search.value = value
        self.applyFilter()
      })
    searchBox.mount(
      SearchField("Search automations", text: query, identifier: "automations-search"), in: context)
    var views: [NativeView] = [searchBox]
    if hasAny {
      let filters = AutomationsFilter.allCases
      let chosen = NativeValue<Int>(
        get: { [filter] in filters.firstIndex(of: filter.value) ?? 0 },
        set: { [weak self] index in
          if filters.indices.contains(index) { self?.select(filters[index]) }
        })
      let picker = ContentSegments(
        "Filter automations", labels: filters.map(\.title), selection: chosen, in: context)
      picker.content?.identify("automations-filter")
      if input.actions.sort != nil {
        let sorting = NativeValue(
          get: { [order] in order.value },
          set: { [weak self] value in
            guard let self, self.order.value != value else { return }
            self.order.value = value
            self.input?.actions.sort?(value)
          })
        let sort = context.formChoice(
          "Sort By", selection: sorting,
          options: AutomationsSort.allCases.map { ($0, $0.title) }, identifier: "automations-sort")
        sort.explain("Sort automations")
        views.append(ContentPair(picker, sort, minimumLeading: picker.contentSizeThatFits().width))
      } else {
        views.append(NativeStack(.horizontal, views: [picker]))
      }
    }
    if let message = input.state.actionError {
      views.append(
        AutomationErrorBanner(
          message: message, actionTitle: "Dismiss", action: input.actions.dismissError
        )
        .makeView(in: context))
    }
    controls.setViews(views)
  }

  private func select(_ choice: AutomationsFilter) {
    guard filter.value != choice else { return }
    filter.value = choice
    applyFilter()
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
      list.content = AutomationErrorBanner(
        message: "Couldn’t load automations.", detail: error,
        actionTitle: "Retry", action: input.actions.retry
      ).makeView(in: context).named("automations-load-error")
    } else if state.isLoading {
      list.content = AutomationLoadingRow(title: "Loading automations…").makeView(in: context)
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
        suggested.content = NativeStack(
          spacing: Theme.Spacing.medium,
          views: [contentDivider(), context.formHeading("Suggested"), input.gallery(in: context)]
        ).named("automations-suggested")
      }
    }
  }

  private func showShared(_ shared: SharedAutomationsState, input: AutomationsView) {
    if let error = shared.loadError {
      list.content = AutomationErrorBanner(
        message: "Couldn’t load automations shared with you.", detail: error,
        actionTitle: "Retry", action: input.actions.loadShared
      ).makeView(in: context)
    } else if shared.isLoading || (!shared.hasAny && shared.hasMore) {
      list.content = AutomationLoadingRow(title: "Loading automations…").makeView(in: context)
    } else if shared.rows.isEmpty {
      let title = shared.hasAny ? "No automations found" : "No automations are shared with you yet"
      list.content = inspectorCentered(context.formDetail(title)).named("automations-shared-empty")
    } else {
      showRows(shared.rows, input: input, identifier: "automations-shared-list")
    }
    if shared.loadError == nil, shared.hasAny, shared.hasMore,
      let load = input.actions.loadMoreShared
    {
      let button = ContentAction("Show more", in: context, action: load)
      button.isEnabled = context.isEnabled && !shared.isLoadingMore
      let bar = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      bar.appendSpace()
      if shared.isLoadingMore { bar.append(inspectorSpinner()) }
      bar.append(button.named("automations-shared-more"))
      bar.appendSpace()
      more.content = bar
    }
  }

  private func showRows(_ rows: [AutomationRow], input: AutomationsView, identifier: String) {
    let region = AutomationCardRegion(rows: rows) { [context] row in
      input.rows(for: row, in: context)
    }
    list.mount(region, in: context)
    list.content?.identify(identifier)
  }
}

extension AutomationsPage {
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
          self?.select(choice)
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

struct AutomationTemplateCardView {
  let card: AutomationTemplateCard

  func makeView(in context: NativeViewContext, create: (@MainActor (String) -> Void)?) -> NativeView
  {
    let text = NativeStack(
      spacing: Theme.Spacing.extraSmall,
      views: [
        contentLabel(card.title, font: context.font(.headline)),
        contentLabel(card.description, font: context.font(.callout), color: .secondaryText),
        context.formDetail(card.requirement),
      ])
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(Theme.Spacing.medium), alignment: .start)
    line.append(
      contentIcon(card.systemImage, size: 22, color: AutomationStyle.brandColor(card.id)), fixed: 36
    )
    line.append(text, share: 1)
    let target = PressableContent(PageCard(line, in: context), label: card.title, in: context) {
      create?(card.id)
    }
    target.button.isEnabled = context.isEnabled && create != nil
    target.button.explain("\(card.description) \(card.requirement)")
    target.button.identify("automations-trigger-\(card.id)")
    return target
  }
}

// MARK: - AutomationsIntro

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

// MARK: - AutomationExamples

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
