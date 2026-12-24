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

// MARK: - WorkflowDetailHeader

extension WorkflowDetailView {
  func header(in context: NativeViewContext) -> NativeView {
    let compact = context.layoutWidth == .compact
    let bar = NativeStack(
      compact ? .vertical : .horizontal, spacing: Theme.Spacing.medium,
      alignment: compact ? .fill : .start)
    let title = NativeStack(
      spacing: Theme.Spacing.small, alignment: .start,
      views: [context.pageHeading(state.name).named("workflow-detail-title")])
    if state.isDraft {
      title.append(inspectorBadge("Draft", in: context).named("workflow-detail-draft"))
    }
    if let owner = state.sharedBy {
      title.append(context.formDetail("Shared by \(owner)").named("workflow-detail-owner"))
    }
    bar.append(title, share: compact ? 0 : 1)
    let strip = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let options = otherActions(in: context)
    if !compact {
      for option in options {
        if option.identifier == "workflow-detail-clone", state.isCloning {
          strip.append(inspectorSpinner())
        }
        let iconOnly =
          option.identifier != "workflow-detail-clone"
          && option.identifier != "workflow-detail-create-automation"
        let action = ContentAction(
          option.title, symbol: option.symbol, iconOnly: iconOnly, in: context, action: option.run)
        action.identify(option.identifier)
        action.isEnabled = context.isEnabled && option.enabled
        action.explain(option.help ?? option.title)
        strip.append(action.pageButton())
      }
    }
    if let run = actions.run {
      let action = ContentAction("Run", symbol: "play.fill", in: context, action: run)
      action.isEnabled = context.isEnabled && state.canRun
      action.explain(runHelp)
      strip.append(action.pageButton(primary: true).named("workflow-detail-run"))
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
    bar.append(strip)
    return bar
  }

  private var runHelp: String {
    if state.isDraft { return "Save a plan before running it." }
    if state.hasUnsavedPlan { return "Save the plan before running it." }
    return "Run this workflow"
  }

  private func otherActions(in context: NativeViewContext) -> [TabMenuEntry.Item] {
    var items: [TabMenuEntry.Item] = []
    let compact = context.layoutWidth == .compact
    let owner = !state.isReadOnly
    if let edit = actions.editPlan {
      items.append(
        .init(
          title: "Edit plan with agent", symbol: "pencil", identifier: "workflow-detail-edit",
          help: owner ? nil : WorkflowOwnerOnly.edit, enabled: owner, run: edit))
    }
    if !compact, let deletion = deleteAction(in: context) { items.append(deletion) }
    if !compact, let shareAction { items.append(shareAction) }
    if let clone = actions.clone {
      items.append(
        .init(
          title: "Clone", symbol: "doc.on.doc", identifier: "workflow-detail-clone",
          enabled: !state.isCloning, run: clone))
    }
    if let create = actions.createAutomation, state.offersAutomations, owner {
      items.append(
        .init(
          title: "Create automation", symbol: "clock",
          identifier: "workflow-detail-create-automation",
          enabled: state.canRun, run: create))
    }
    if compact, let shareAction { items.append(shareAction) }
    if compact, let deletion = deleteAction(in: context) { items.append(deletion) }
    return items
  }

  private var shareAction: TabMenuEntry.Item? {
    let reason: String?
    if state.isReadOnly {
      reason = WorkflowOwnerOnly.share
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
      help: state.isReadOnly ? WorkflowOwnerOnly.delete : nil, enabled: !state.isReadOnly
    ) {
      context.confirm(
        "Delete workflow?", message: "“\(name)” will be deleted. This cannot be undone.",
        accept: "Delete workflow", destructive: true, action: action)
    }
  }
}

enum WorkflowOwnerOnly {
  static let edit = "Only the workflow’s owner can edit it."
  static let share = "Only the workflow’s owner can share it."
  static let delete = "Only the workflow’s owner can delete it."
}

// MARK: - WorkflowDescriptionSection

/// An in-flight edit survives proposal and status updates to the same workflow.
final class WorkflowDescriptionSection: NativeSlot {
  private var expanded = false
  private var editing: WorkflowDescriptionEditor?
  private var input: WorkflowDetailView?
  private var context = NativeViewContext()

  func show(_ source: WorkflowDetailView, in context: NativeViewContext) {
    if input?.state.id != source.state.id {
      editing = nil
      expanded = false
    }
    input = source
    self.context = context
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
    let heading = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    if state.proposedDescription == nil, long {
      let toggle = ContentAction(
        "Description", symbol: expanded ? "chevron.down" : "chevron.forward", in: context
      ) { [weak self] in
        self?.expanded.toggle()
        self?.showSummary()
      }
      #if os(macOS)
        toggle.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
      #else
        toggle.accessibilityValue = expanded ? "Expanded" : "Collapsed"
      #endif
      heading.append(toggle.named("workflow-detail-description-toggle"))
    } else {
      heading.append(context.formHeading("Description"))
    }
    if !state.isReadOnly, input.actions.saveDescription != nil {
      let edit = ContentAction(
        "Edit description", symbol: "pencil", iconOnly: true, in: context
      ) { [weak self] in
        self?.edit()
      }
      heading.append(edit.named("workflow-detail-edit-description"))
    }
    let body = NativeStack(spacing: Theme.Spacing.small, views: [heading])
    if let proposal = state.proposedDescription {
      body.append(choices(state, proposed: proposal))
    } else {
      let text = reviewText(state.description, font: context.font(.body))
      #if os(macOS)
        (text as? NSTextField)?.maximumNumberOfLines = expanded ? 0 : 3
      #else
        (text as? UITextView)?.textContainer.maximumNumberOfLines = expanded ? 0 : 3
      #endif
      body.append(text.named("workflow-detail-description"))
    }
    content = body
  }

  private func choices(_ state: WorkflowDetailState, proposed: String) -> NativeView {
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
        "Use proposed", text: proposed, proposed: true,
        chosen: state.usesProposedDescription), share: compact ? 0 : 1)
    return cards
  }

  private func choice(_ title: String, text: String, proposed: Bool, chosen: Bool) -> NativeView {
    let name = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    name.append(context.formDetail(title), share: 1)
    name.append(
      contentIcon(
        chosen ? "checkmark.circle.fill" : "circle",
        color: chosen ? context.controlAccent : .secondaryText))
    let card = NativeStack(
      spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.medium),
      views: [name, contentLabel(text, font: context.font(.callout))])
    card.backdrop = AutomationStyle.card(in: context, highlighted: chosen)
    let action = PressableContent(card, label: "\(title), \(text)", in: context) { [weak self] in
      self?.input?.actions.chooseProposedDescription?(proposed)
    }
    #if os(macOS)
      action.button.setAccessibilitySelected(chosen)
    #else
      if chosen { action.button.accessibilityTraits.insert(.selected) }
    #endif
    action.button.identify(
      proposed ? "workflow-detail-use-proposed-description" : "workflow-detail-keep-description")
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
    editing = editor
    content = editor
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
    self.draft = draft
    self.start = start
    self.context = context
    self.saveDescription = save
    self.editor = ContentField(
      "Workflow description",
      text: .init(
        get: { draft.value },
        set: {
          draft.value = String($0.prefix(NewWorkflowSheet.descriptionLimit))
        }), lines: 4...12, in: context)
    super.init(frame: .zero)
    editor.identifyEditor("workflow-description-editor")
    editor.keyPressed = { [weak self] key in
      guard key == .cancel else { return false }
      self?.cancel()
      return true
    }
    editor.focusWhenShown()
    error.isHidden = true
    content = NativeStack(
      spacing: Theme.Spacing.small,
      views: [context.formHeading("Description"), editor, error, buttons()])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func buttons() -> NativeView {
    let save = ContentAction("Save", in: context) { [weak self] in self?.save() }.pageButton(
      primary: true)
    let cancel = ContentAction("Cancel", in: context) { [weak self] in self?.cancel() }.pageButton()
    let spinner = inspectorSpinner()
    #if os(macOS)
      save.keyEquivalent = "\r"
      save.keyEquivalentModifierMask = [.command]
    #endif
    validation.observe { [weak self] in
      guard let self else { return }
      let enabled = !self.saving.value && self.context.isEnabled
      cancel.isEnabled = enabled
      save.isEnabled = enabled && !self.trimmed.isEmpty
      spinner.isHidden = !self.saving.value
      self.editor.setEditable(enabled)
      self.invalidateMeasurement()
    }
    return NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      views: [
        save.named("workflow-description-save"), cancel.named("workflow-description-cancel"),
        spinner,
      ])
  }

  private var trimmed: String { draft.value.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func cancel() {
    guard !saving.value, let close else { return }
    if trimmed == start.trimmingCharacters(in: .whitespacesAndNewlines) {
      close()
    } else {
      context.confirm(
        "Discard your description changes?", message: "", accept: "Discard Changes",
        destructive: true, action: close)
    }
  }

  private func save() {
    guard !saving.value, !trimmed.isEmpty else { return }
    saving.value = true
    error.isHidden = true
    let text = draft.value
    Task { [weak self, saveDescription] in
      let failure = await saveDescription(text)
      guard let self else { return }
      self.saving.value = false
      guard let failure else {
        self.close?()
        return
      }
      self.error.content = contentLabel(
        "Couldn’t save the description. \(failure)",
        font: self.context.font(.callout), color: .systemRed
      ).named("workflow-description-error")
      self.error.isHidden = false
      self.editor.setEditable(true)
      self.editor.focus()
    }
  }

  #if os(iOS)
    override var keyCommands: [UIKeyCommand] {
      [UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(saveFromKeyboard))]
    }
    @objc private func saveFromKeyboard() { save() }
  #endif
}

struct WorkflowAutomationRow {
  let row: WorkflowAutomationRowState
  let open: @MainActor () -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let name = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    name.append(contentLabel(row.name, font: context.font(.body), lines: 1))
    if row.isPaused { name.append(inspectorBadge("Paused", in: context)) }
    let schedule = NativeStack(.horizontal, spacing: 0, views: [context.formDetail(row.schedule)])
    if let last = row.lastRun {
      schedule.append(context.formDetail(" · "))
      schedule.append(
        context.formDetail(last, color: row.lastRunFailed ? .systemRed : .secondaryText))
    }
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(Theme.Spacing.small), alignment: .start)
    line.append(contentIcon("clock"), fixed: 20)
    line.append(NativeStack(spacing: Theme.Spacing.tiny, views: [name, schedule]), share: 1)
    let action = PressableContent(
      line, label: "\(row.name), \(row.schedule)", in: context, action: open)
    action.button.identify("workflow-automation-\(row.id)")
    return action
  }
}
