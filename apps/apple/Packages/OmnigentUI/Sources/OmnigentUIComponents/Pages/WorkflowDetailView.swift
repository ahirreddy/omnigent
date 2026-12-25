public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
    let page = WorkflowDetailSurface(frame: .zero)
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
    let title = NativeStack.column(
      alignment: .start,
      [
        context.pageHeading(state.name).named("workflow-detail-title"),
        state.isDraft ? inspectorBadge("Draft", in: context).named("workflow-detail-draft") : nil,
        state.sharedBy.map {
          context.formDetail("Shared by \($0)").named("workflow-detail-owner")
        },
      ])
    let strip = NativeStack.row()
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
    let compact = context.layoutWidth == .compact
    let owner = !state.isReadOnly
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
      ? [edit, clone, create, shareAction, deletion]
      : [edit, deletion, shareAction, clone, create]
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
  private let page = WorkflowDetailPage()
  private let chat = NativeSlot()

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
    private let divider = NativeRule(.vertical)
    private let expansion = NativeObservation()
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
  private let back = NativeSlot()
  private let heading = NativeSlot()
  private let error = NativeSlot()
  private let descriptionField = WorkflowDescriptionSection(frame: .zero)
  private let plan = WorkflowPlan(frame: .zero)
  private let automations = NativeSlot()
  private let runs = WorkflowRunSectionContent(frame: .zero)
  private let divider = contentDivider()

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
        NativeStack.column(
          spacing: Theme.Spacing.extraSmall, rows.map { automationRow($0, actions: actions) }
        ).named("workflow-automations")
      }
    return NativeStack.column([context.formHeading("Automations"), body])
  }

  private func automationRow(
    _ row: WorkflowAutomationRowState, actions: WorkflowDetailActions
  ) -> NativeView {
    let name = NativeStack.row([
      context.text(row.name, lines: 1),
      row.isPaused ? inspectorBadge("Paused", in: context) : nil,
    ])
    let schedule = NativeStack.row(
      spacing: 0,
      [
        context.formDetail(row.schedule),
        row.lastRun != nil ? context.formDetail(" · ") : nil,
        row.lastRun.map {
          context.formDetail($0, color: row.lastRunFailed ? .systemRed : .secondaryText)
        },
      ])
    let line = NativeStack.iconRow(
      contentIcon("clock"), fixed: 20,
      NativeStack.column(spacing: Theme.Spacing.tiny, [name, schedule]),
      insets: .init(Theme.Spacing.small))
    return context.pressable(
      line, label: "\(row.name), \(row.schedule)", id: "workflow-automation-\(row.id)"
    ) { actions.openAutomation?(row.id) }
  }
}

private final class WorkflowPlan: NativeSlot {
  private let status = NativeSlot()
  private let graph = NativeSlot()
  private var stepsView: NativeView?

  func show(_ source: WorkflowDetailView, in context: NativeViewContext) {
    if content == nil { content = NativeStack.column([status, graph]) }
    let state = source.state
    let title = NativeStack.column(
      spacing: Theme.Spacing.tiny,
      [
        context.formHeading("Plan"),
        state.hasUnsavedPlan || !state.isDraft
          ? context.formDetail(state.hasUnsavedPlan ? "Unsaved changes" : "Saved plan")
            .named("workflow-plan-status") : nil,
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
    status.content = NativeStack.column([
      bar,
      state.planError.map {
        context.text("Couldn’t save the plan. \($0)", style: .callout, color: .systemRed)
          .named("workflow-plan-error")
      },
      proposalBanner,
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
      let card = NativeStack.column(
        insets: .init(Theme.Spacing.section), alignment: .center,
        [
          contentIcon("flowchart", size: 34), context.formHeading("No plan yet"),
          context.text(text, style: .callout, color: .secondaryText), create,
        ])
      card.backdrop = AutomationStyle.card(in: context)
      graph.content = card.named("workflow-no-plan")
    }
  }
}

final class WorkflowDescriptionSection: NativeSlot {
  private var expanded = false
  private var editing: WorkflowDescriptionEditor?
  private var input: WorkflowDetailView?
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
    let heading = NativeStack.row(
      spacing: Theme.Spacing.extraSmall,
      [title, !state.isReadOnly && input.actions.saveDescription != nil ? editBtn : nil])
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
    content = NativeStack.column([heading, detail])
  }

  private func choice(_ title: String, text: String, proposed: Bool, chosen: Bool) -> NativeView {
    let name = NativeStack.spread(
      context.formDetail(title),
      [
        contentIcon(
          chosen ? "checkmark.circle.fill" : "circle",
          color: chosen ? context.controlAccent : .secondaryText)
      ])
    let card = NativeStack.column(
      spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.medium),
      [name, context.text(text, style: .callout)])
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
  private let error = NativeSlot()
  private let saving = NativeValue.local(false)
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
    content = NativeStack.column([context.formHeading("Description"), editor, error, buttons()])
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
    return NativeStack.row([save, cancel, spinner])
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
