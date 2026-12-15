public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The plan, automations and runs, with an optional planning chat.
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
    self.state = state
    self.actions = actions
    self.planner = planner
    self.plannerExpanded = plannerExpanded
  }

  /// Builds the workflow page and its planning area.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = WorkflowDetailSurface(frame: .zero)
    update(page, in: context)
    return page
  }

  /// Updates the workflow and the currently attached planner.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? WorkflowDetailSurface)?.show(self, in: context)
  }
}

private final class WorkflowDetailSurface: NativeLayoutView {
  private let page = WorkflowDetailPage(frame: .zero)
  private let chat = NativeSlot()
  #if os(macOS)
    private let divider = contentDivider(vertical: true)
    private let expansion = NativeObservation()
    private var expanded = false
  #else
    private var sheet: NativeSheet?
    private var context = NativeViewContext()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(page)
    chat.identify("workflow-planner")
    #if os(macOS)
      addSubview(divider)
      addSubview(chat)
    #else
      attachmentDidChange = { [weak self] attached in
        if attached { self?.presentChat() }
      }
    #endif
  }

  func show(_ source: WorkflowDetailView, in context: NativeViewContext) {
    page.input = source
    page.show(in: context)
    chat.content = source.planner
    #if os(macOS)
      let value = source.plannerExpanded
      expansion.bind {
        value.value
      } update: { [weak self] expanded in
        self?.expanded = expanded
        self?.requestLayout()
      }
      requestLayout()
    #else
      self.context = context
      presentChat()
    #endif
  }

  #if os(macOS)
    override func arrange(in rect: CGRect) {
      let active = chat.content != nil
      page.isHidden = active && expanded
      divider.isHidden = !active || expanded
      chat.isHidden = !active
      guard active && !expanded else {
        (active ? chat : page).place(in: rect)
        return
      }
      let width = min(rect.width * 0.65, min(560, max(380, floor(rect.width * 0.42))))
      let rtl = isLayoutRightToLeft
      let split = rect.divided(atDistance: width, from: rtl ? .minXEdge : .maxXEdge)
      let content = split.remainder.divided(atDistance: 1, from: rtl ? .minXEdge : .maxXEdge)
      chat.place(in: split.slice)
      divider.place(in: content.slice)
      page.place(in: content.remainder)
    }
  #else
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
          self.sheet = nil
          if self.chat.content != nil { self.page.input?.actions.closePlanner?() }
        }, content: { _ in chat })
    }
  #endif
}

private final class WorkflowDetailPage: AdaptivePage {
  var input: WorkflowDetailView?
  override var narrowBelow: CGFloat { 740 }
  private let page = PageColumn(spacing: Theme.Spacing.extraLarge)
  private let back = NativeSlot()
  private let heading = NativeSlot()
  private let error = NativeSlot()
  private let descriptionField = WorkflowDescriptionSection(frame: .zero)
  private let plan = WorkflowPlan(frame: .zero)
  private let automations = NativeSlot()
  private let runs = NativeSlot()
  private let divider = contentDivider()

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(NativeScrollPane(content: page))
    for part in [back, heading, error, descriptionField, plan, automations, divider, runs] {
      page.fields.append(part)
    }
  }

  override func render() {
    guard let input else { return }
    let state = input.state
    page.applyGutter(in: context)
    page.fields.backdrop = ThemeBackdrop(.canvas, in: context)
    back.content = input.actions.back.map { navigate in
      let button = ContentAction(
        "Workflows", symbol: "chevron.backward", in: context, action: navigate)
      button.explain("Back to Workflows")
      return NativeStack(.horizontal, views: [button.named("workflow-detail-back")])
    }
    back.isHidden = back.content == nil
    heading.content = input.header(in: context)
    error.content = state.actionError.map {
      AutomationErrorBanner(message: $0, actionTitle: "Dismiss", action: input.actions.dismissError)
        .makeView(in: context)
    }
    error.isHidden = error.content == nil
    descriptionField.show(input, in: context)
    plan.show(input, in: context)
    automations.content = state.automations.map { automationRows($0, actions: input.actions) }
    automations.isHidden = state.automations == nil
    divider.isHidden = state.runs == nil
    if let section = state.runs {
      let model = WorkflowRunsSection(
        runs: section, hasMore: state.hasMoreRuns,
        isLoadingMore: state.isLoadingMoreRuns, actions: input.actions)
      if let view = runs.content {
        model.update(view, in: context)
      } else {
        runs.content = model.makeView(in: context)
      }
    } else {
      runs.content = nil
    }
    runs.isHidden = runs.content == nil
    invalidateMeasurement()
  }

  private func automationRows(
    _ section: WorkflowSectionLoad<WorkflowAutomationRowState>,
    actions: WorkflowDetailActions
  ) -> NativeView {
    let body = NativeStack(
      spacing: Theme.Spacing.small, views: [context.formHeading("Automations")])
    switch section {
    case .loading:
      body.append(
        AutomationLoadingRow(title: "Loading automations…", verticalPadding: Theme.Spacing.medium)
          .makeView(in: context))
    case .failed:
      body.append(
        context.formDetail("Couldn’t load automations.").named("workflow-automations-error"))
    case .loaded(let rows) where rows.isEmpty:
      body.append(context.formDetail("No automations yet.").named("workflow-automations-empty"))
    case .loaded(let rows):
      let list = NativeStack(spacing: Theme.Spacing.extraSmall)
      for row in rows {
        let action = WorkflowAutomationRow(row: row) { actions.openAutomation?(row.id) }
        list.append(action.makeView(in: context))
      }
      body.append(list.named("workflow-automations"))
    }
    return body
  }
}

private final class WorkflowPlan: NativeSlot {
  private let status = NativeSlot()
  private let graph = NativeSlot()
  private var stepsView: NativeView?

  func show(_ source: WorkflowDetailView, in context: NativeViewContext) {
    if content == nil {
      content = NativeStack(spacing: Theme.Spacing.small, views: [status, graph])
    }
    let state = source.state
    let body = NativeStack(spacing: Theme.Spacing.small, views: [header(source, in: context)])
    if let error = state.planError {
      body.append(
        contentLabel(
          "Couldn’t save the plan. \(error)", font: context.font(.callout),
          color: .systemRed
        ).named("workflow-plan-error"))
    }
    if let error = state.proposalError {
      let retry = AutomationErrorBanner(
        message: "Couldn’t load the latest proposal.",
        actionTitle: "Retry", action: source.actions.retryProposal
      ).makeView(in: context)
      retry.explain(error)
      body.append(retry)
    }
    status.content = body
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
      graph.content = emptyPlan(source, in: context)
    }
  }

  private func header(_ source: WorkflowDetailView, in context: NativeViewContext) -> NativeView {
    let state = source.state
    let bar = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let title = NativeStack(spacing: Theme.Spacing.tiny, views: [context.formHeading("Plan")])
    if state.hasUnsavedPlan || !state.isDraft {
      title.append(
        context.formDetail(state.hasUnsavedPlan ? "Unsaved changes" : "Saved plan")
          .named("workflow-plan-status"))
    }
    bar.append(title, share: 1)
    if state.hasUnsavedPlan, let save = source.actions.savePlan {
      if state.isSavingPlan { bar.append(inspectorSpinner()) }
      let button = ContentAction(
        "Save plan", symbol: "square.and.arrow.down", in: context, action: save)
      button.isEnabled = context.isEnabled && !state.isSavingPlan
      bar.append(button.pageButton(primary: true).named("workflow-save-plan"))
    }
    return bar
  }

  private func emptyPlan(_ source: WorkflowDetailView, in context: NativeViewContext) -> NativeView
  {
    let text =
      source.state.isReadOnly
      ? "Its owner hasn’t saved a plan yet."
      : "Describe the workflow to an agent.\nYour proposed steps will appear here."
    let card = NativeStack(
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.section),
      alignment: .center,
      views: [
        contentIcon("flowchart", size: 34), context.formHeading("No plan yet"),
        contentLabel(text, font: context.font(.callout), color: .secondaryText),
      ])
    card.backdrop = AutomationStyle.card(in: context)
    if !source.state.isReadOnly, source.planner == nil, let edit = source.actions.editPlan {
      card.append(
        ContentAction("Create plan", in: context, action: edit).pageButton().named(
          "workflow-create-plan"))
    }
    return card.named("workflow-no-plan")
  }
}
