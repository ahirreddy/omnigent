public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The automation, launch configuration and run history.
public struct AutomationDetailView {
  fileprivate let state: AutomationDetailState
  fileprivate let actions: AutomationDetailActions

  /// Pairs an automation snapshot with its available actions.
  public init(state: AutomationDetailState, actions: AutomationDetailActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the automation detail page.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = AutomationDetails(frame: .zero)
    update(page, in: context)
    return page
  }

  /// Refreshes the displayed automation and its command palette actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let page = view as? AutomationDetails else { return }
    page.show(self, in: context)
    context.pagePaletteActions(on: page) { [weak page] in
      guard let page else { return [] }
      return page.input?.paletteActions(in: page.context) ?? []
    }
  }

  fileprivate func paletteActions(in context: NativeViewContext) -> [PagePaletteAction] {
    let toggle: (@MainActor () -> Void)?
    if let set = actions.setPaused { toggle = { set(!state.isPaused) } } else { toggle = nil }
    let delete: (@MainActor () -> Void)?
    if actions.delete != nil { delete = { confirmDelete(in: context) } } else { delete = nil }
    return AutomationPaletteActions(
      id: state.id, name: state.name, paused: state.isPaused, trigger: state.isTrigger,
      editable: !state.isReadOnly && !state.isBusy, shareable: state.canShare,
      shareReason: state.shareDisabledReason, edit: actions.edit, runNow: actions.runNow,
      togglePaused: toggle, share: actions.share, delete: delete
    ).commands
  }

  private func confirmDelete(in context: NativeViewContext) {
    guard let delete = actions.delete, !state.isReadOnly, !state.isBusy else { return }
    context.confirm(
      "Delete this automation?",
      message: "“\(state.name)” stops running. Sessions it started stay.",
      accept: "Delete", destructive: true, action: delete)
  }

  fileprivate func heading(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: Theme.Spacing.medium)
    if let back = actions.back {
      let link = ContentAction("Automations", symbol: "chevron.backward", in: context, action: back)
      link.explain("Back to Automations")
      column.append(NativeStack(.horizontal, views: [link.named("automation-detail-back")]))
    }
    let name = NativeStack(
      spacing: Theme.Spacing.extraSmall,
      views: [
        context.pageHeading(state.name).named("automation-detail-title")
      ])
    if let owner = state.sharedBy {
      name.append(context.formDetail("Shared by \(owner)").named("automation-detail-owner"))
    }
    let buttons = buttons(in: context)
    if context.layoutWidth == .compact {
      column.append(name)
      column.append(buttons)
    } else {
      column.append(ContentPair(name, buttons, minimumLeading: 170))
    }
    let status = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let toggle = actions.setPaused {
      status.append(AutomationSwitch(state: state, in: context, setPaused: toggle))
    }
    let badge = inspectorBadge(
      state.isPaused ? "Paused" : "Active",
      tint: state.isPaused ? .secondary : .success, in: context)
    status.append(badge.named("automation-detail-state"))
    let schedule = contentLabel(
      state.scheduleText, font: context.font(.callout), color: .secondaryText)
    status.append(schedule.named("automation-detail-schedule"), share: 1)
    column.append(status)
    return column
  }

  private func buttons(in context: NativeViewContext) -> NativeView {
    let bar = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let enabled = context.isEnabled && !state.isBusy && !state.isReadOnly
    if state.isReadOnly
      || state.canShare && (state.shareDisabledReason != nil || actions.share != nil)
    {
      let reason = state.isReadOnly ? OwnerOnlyReason.share : state.shareDisabledReason
      let share = ContentAction(
        "Share automation", symbol: "square.and.arrow.up", iconOnly: true, in: context
      ) { actions.share?() }
      share.isEnabled = context.isEnabled && reason == nil && actions.share != nil
      share.explain(reason ?? "Share automation")
      bar.append(share.pageButton().named("automation-detail-share"))
    }
    if let edit = actions.edit {
      let button = ContentAction(
        "Edit automation", symbol: "pencil", iconOnly: true, in: context, action: edit)
      button.isEnabled = enabled
      if state.isReadOnly { button.explain(OwnerOnlyReason.edit) }
      bar.append(button.pageButton().named("automation-detail-edit"))
    }
    if actions.delete != nil {
      let button = ContentAction("Delete automation", symbol: "trash", iconOnly: true, in: context)
      { confirmDelete(in: context) }
      button.isEnabled = enabled
      if state.isReadOnly { button.explain(OwnerOnlyReason.delete) }
      bar.append(button.pageButton().named("automation-detail-delete"))
    }
    if let run = actions.runNow, !state.isTrigger {
      if state.isBusy { bar.append(inspectorSpinner()) }
      let button = ContentAction(
        state.isBusy ? "In progress" : "Run now", symbol: state.isBusy ? nil : "play.fill",
        in: context, action: run)
      button.isEnabled = enabled
      if state.isReadOnly { button.explain(OwnerOnlyReason.runNow) }
      bar.append(button.pageButton(primary: true).named("automation-detail-run-now"))
    }
    return bar
  }

  fileprivate func origin(_ title: String, in context: NativeViewContext) -> NativeView {
    let section = NativeStack(
      spacing: Theme.Spacing.small, views: [context.formHeading("Starts from")])
    if let id = state.startsFromSessionID, let open = actions.openSession {
      let link = ContentAction(title, in: context) { open(id) }
      section.append(NativeStack(.horizontal, views: [link.named("automation-detail-starts-from")]))
      section.append(context.formDetail("Each run starts with a copy of this session’s history."))
    } else {
      section.append(context.formDetail(title).named("automation-detail-starts-from"))
    }
    return section
  }

  fileprivate func configuration(in context: NativeViewContext) -> NativeView {
    let grid = context.pageGrid(
      state.configuration, columns: 2, spacing: Theme.Spacing.large
    ) { field in
      let item = NativeStack(
        spacing: Theme.Spacing.tiny,
        views: [
          context.formDetail(field.label), reviewText(field.value, font: context.font(.body)),
        ])
      item.describeContent("\(field.label), \(field.value)")
      return item.named("automation-detail-config-\(field.label)")
    }
    if let note = state.configurationNote { grid.append(context.formDetail(note)) }
    return grid
  }
}

private final class AutomationDetails: AdaptivePage {
  private(set) var input: AutomationDetailView?
  private let page = PageColumn(spacing: Theme.Spacing.extraLarge)
  private let expanded = NativeValue.local(false)
  private let rows = RequestCardList<AutomationRunContent>(frame: .zero)
  private let divider = contentDivider()
  private let history = NativeStack(spacing: Theme.Spacing.small)

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(NativeScrollPane(content: page))
    rows.identify("automation-detail-runs")
  }

  func show(_ input: AutomationDetailView, in context: NativeViewContext) {
    if self.input?.state.id != input.state.id { expanded.value = false }
    self.input = input
    show(in: context)
  }

  override func render() {
    guard let input else { return }
    let state = input.state
    page.applyGutter(in: context)
    page.fields.backdrop = ThemeBackdrop(.canvas, in: context)
    var views = [input.heading(in: context)]
    if let message = state.actionError {
      views.append(
        AutomationErrorBanner(
          message: message, actionTitle: "Dismiss", action: input.actions.dismissError
        )
        .makeView(in: context))
    }
    if let title = state.startsFrom { views.append(input.origin(title, in: context)) }
    let text = state.prompt.isEmpty && state.startsFrom != nil ? "None" : state.prompt
    views.append(
      NativeStack(
        spacing: Theme.Spacing.small,
        views: [
          context.formHeading(state.promptTitle),
          reviewText(text, font: context.font(.body)).named("automation-detail-prompt"),
        ]))
    views.append(
      contentDisclosure(
        "Configuration", identifier: "automation-detail-configuration",
        expanded: expanded, in: context
      ) { [context] in input.configuration(in: context) })
    views.append(divider)
    showRuns(input)
    views.append(history)
    page.fields.setViews(views)
  }

  private func showRuns(_ input: AutomationDetailView) {
    let state = input.state
    var views = [context.formHeading("Runs")]
    if state.showsSessionCostNote {
      views.append(
        context.formDetail(
          "Session cost is each session’s current recorded total. Runs sharing a session show the same total. Separate sub-agent sessions are excluded."
        ))
    }
    if state.isLoadingRuns {
      views.append(
        AutomationLoadingRow(title: "Loading runs…", verticalPadding: Theme.Spacing.extraLarge)
          .makeView(in: context))
    } else if let error = state.runsError {
      let notice = AutomationErrorBanner(
        message: "Couldn’t load run history.", detail: error,
        actionTitle: "Retry", action: input.actions.retry
      ).makeView(in: context)
      views.append(notice.named("automation-detail-runs-error"))
    } else if state.runs.isEmpty {
      views.append(context.formDetail("No runs yet.").named("automation-detail-runs-empty"))
    } else {
      rows.show(
        state.runs, make: { AutomationRunContent(frame: .zero) },
        update: { view, run in
          let actions = input.actions
          let open: (@MainActor () -> Void)?
          if let id = run.sessionID, let navigate = actions.openSession {
            open = { navigate(id) }
          } else {
            open = nil
          }
          let model = AutomationRunRowView(
            run: run, open: open, openPullRequest: actions.openPullRequest,
            taskActions: actions.runTasks)
          view.show(model, in: context)
        })
      views.append(rows)
    }
    history.setViews(views)
  }
}

private final class AutomationSwitch: NativeSlot {
  #if os(macOS)
    private let toggle = NSSwitch()
  #else
    private let toggle = UISwitch()
  #endif
  private let setPaused: @MainActor (Bool) -> Void

  init(
    state: AutomationDetailState, in context: NativeViewContext,
    setPaused: @escaping @MainActor (Bool) -> Void
  ) {
    self.setPaused = setPaused
    super.init(frame: .zero)
    toggle.describeContent(state.isPaused ? "Resume automation" : "Pause automation")
    toggle.identify("automation-detail-active")
    toggle.isEnabled = context.isEnabled && !state.isReadOnly && !state.isBusy
    if state.isReadOnly {
      toggle.explain(state.isPaused ? OwnerOnlyReason.resume : OwnerOnlyReason.pause)
    }
    #if os(macOS)
      toggle.state = state.isPaused ? .off : .on
      toggle.controlSize = .small
      toggle.target = self
      toggle.action = #selector(changed)
    #else
      toggle.isOn = !state.isPaused
      toggle.addTarget(self, action: #selector(changed), for: .valueChanged)
    #endif
    content = toggle
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func changed() {
    #if os(macOS)
      setPaused(toggle.state != .on)
    #else
      setPaused(!toggle.isOn)
    #endif
  }
}
