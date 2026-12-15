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
