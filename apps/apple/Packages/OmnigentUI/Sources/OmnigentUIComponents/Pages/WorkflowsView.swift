import CoreGraphics
import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Workflows owned by the caller and shared with them.
public struct WorkflowsView {
  fileprivate let state: WorkflowsViewState
  fileprivate let actions: WorkflowsActions
  /// Pairs the workflow list with its available actions.
  public init(state: WorkflowsViewState, actions: WorkflowsActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Builds the workflows page.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = WorkflowsPage()
    update(page, in: context)
    return page
  }
  /// Refreshes the displayed workflows and their actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let page = view as? WorkflowsPage else { return }
    page.input = self
    page.show(in: context)
  }
  fileprivate func header(in ctx: NativeViewContext) -> NativeView {
    let title = vCol(
      Theme.Spacing.extraSmall,
      [
        ctx.pageHeading("Workflows"),
        ctx.muted("Reusable step-by-step routines that agents can run for you."),
      ])
    let add = actions.create.map { create in
      ctx.button(
        "New workflow", symbol: "plus", iconOnly: ctx.layoutWidth == .compact,
        style: .primary, help: "New workflow", id: "workflows-new"
      ) {
        ctx.presentSheet("New workflow", showsDone: false) { sheet in
          NewWorkflowSheet(create: create, nameTaken: actions.nameTaken, close: sheet.dismiss)
            .makeView(in: sheet)
        }
      }
    }
    return NativeStack.spread(title, [add], spacing: Theme.Spacing.large, alignment: .start)
  }
  fileprivate func rowCard(_ row: WorkflowRowState, in ctx: NativeViewContext) -> NativeView {
    let id = row.id
    let lines = vCol(
      Theme.Spacing.tiny,
      [
        ctx.text(row.name, style: .headline, lines: 1),
        row.isDraft ? ctx.formDetail("Draft · No saved plan").named("workflow-draft-\(id)") : nil,
        row.sharedBy.map { ctx.formDetail("Shared by \($0)").named("workflow-owner-\(id)") },
        ctx.muted(row.description, lines: 2),
      ])
    let entries = rowMenuEntries(row)
    let menu = contentMenu("Actions for \(row.name)", symbol: "ellipsis.circle", in: ctx) {
      entries
    }
    menu.explain("Actions")
    menu.isEnabled = ctx.isEnabled && !row.isBusy
    let open = ctx.pressable(lines, label: "\(row.name), \(row.description)", id: "workflow-\(id)")
    { actions.open?(id) }
    let card = NativeStack.spread(
      open, [row.isBusy ? NativeSpinner(size: .small) : nil], spacing: Theme.Spacing.medium,
      insets: .init(
        top: Theme.Spacing.medium, leading: Theme.Spacing.large, bottom: Theme.Spacing.medium,
        trailing: Theme.Spacing.small))
    card.append(menu.named("workflow-menu-\(id)"), fixed: Theme.Control.target)
    return PageCard(card, in: ctx) { _ in row.isBusy ? [] : entries }
  }
  private func rowMenuEntries(_ row: WorkflowRowState) -> [TabMenuEntry] {
    let id = row.id
    var menu: [TabMenuEntry] = [
      actions.run.map { run in
        .item("Run", symbol: "play", id: "workflow-run", enabled: !row.isDraft) { run(id) }
      },
      state.offersAutomations && !row.isReadOnly
        ? actions.createAutomation.map { create in
          .item(
            "Create automation", symbol: "clock", id: "workflow-create-automation",
            enabled: !row.isDraft
          ) { create(id) }
        } : nil,
      actions.clone.map { clone in
        .item("Clone", symbol: "doc.on.doc", id: "workflow-clone", enabled: !state.isCloning) {
          clone(id)
        }
      },
    ].compactMap(\.self)
    if let delete = actions.delete, !row.isReadOnly {
      if !menu.isEmpty { menu.append(.divider) }
      menu.append(.item("Delete", symbol: "trash", id: "workflow-delete") { delete(id) })
    }
    return menu
  }
}
private final class WorkflowsPage: ScrollPage {
  var input: WorkflowsView?
  private let (header, searchField, error) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let (yours, shared) = (WorkflowList(), WorkflowList())
  private let search = NativeValue.local("")
  private var presented: WorkflowDeletePrompt?
  init() {
    super.init(spacing: Theme.Spacing.large)
    page.fields.set([header, searchField, error, yours, shared])
    attachmentDidChange = { [weak self] attached in if attached { self?.showConfirmation() } }
  }
  override func renderContent() {
    guard let input else { return }
    let state = input.state
    header.content = input.header(in: context)
    searchField.isHidden = !state.hasAnyWorkflow && search.value.isEmpty
    searchField.mount(
      SearchField(
        "Search workflows",
        text: search.onChange { [weak self] in self?.input?.actions.search?($0) },
        identifier: "workflows-search"), in: context)
    error.display(
      state.actionError.map { context.dismissibleError($0, dismiss: input.actions.dismissError) })
    yours.show(state.yours, shared: false, source: input, in: context)
    if let list = state.shared {
      shared.show(list, shared: true, source: input, in: context)
    } else {
      shared.isHidden = true
    }
    showConfirmation()
    invalidateMeasurement()
  }
  private func showConfirmation() {
    guard let input, let prompt = input.state.deletePrompt else {
      presented = nil
      return
    }
    guard contentIsAttached, presented != prompt else { return }
    let cancel: @MainActor () -> Void = { [weak self] in self?.input?.actions.cancelDelete?() }
    switch prompt {
    case .checking: presented = nil
    case .ready:
      let shown = context.confirm(
        prompt.automationsTitle ?? "Delete workflow?", message: prompt.message,
        accept: "Delete workflow", destructive: true, onCancel: cancel
      ) { [weak self] in
        if let self, self.input?.state.deletePrompt == prompt {
          self.input?.actions.confirmDelete?(prompt.id)
        }
      }
      if shown { presented = prompt }
    case .checkFailed:
      let shown = context.confirm(
        "Couldn’t check which automations use this workflow.", message: "", accept: "Retry",
        onCancel: cancel
      ) { [weak self] in self?.input?.actions.retryDeleteCheck?() }
      if shown { presented = prompt }
    }
  }
}
private final class WorkflowList: NativeSlot {
  private let rows = RequestCardList<NativeSlot>()
  func show(
    _ list: WorkflowListState, shared: Bool, source: WorkflowsView, in ctx: NativeViewContext
  ) {
    let actions = source.actions
    let body = vCol()
    if let error = list.loadError {
      let msg = shared ? "Couldn’t load the workflows shared with you." : "Couldn’t load workflows."
      body.append(
        ctx.errorBanner(
          msg, detail: error, actionTitle: "Retry",
          id: shared ? "workflows-shared-load-error" : "workflows-load-error",
          action: shared ? actions.retryShared : actions.retry))
    } else if list.isLoading && !shared {
      body.append(ctx.loadingRow("Loading workflows…"))
    } else if shared && list.rows.isEmpty && !list.hasMore {
      isHidden = true
      return
    } else {
      if shared {
        body.identify("workflows-shared")
        body.append(ctx.formHeading("Shared with you"))
      }
      if !list.rows.isEmpty {
        rows.identify(shared ? nil : "workflows-list")
        rows.show(list.rows, make: NativeSlot.init) { $0.content = source.rowCard($1, in: ctx) }
        body.append(rows)
      } else if !shared,
        source.state.shared.map({ $0.rows.isEmpty && !$0.isLoading && !$0.hasMore }) ?? true
      {
        let empty =
          source.state.hasAnyWorkflow
          ? inspectorEmpty("No workflows found", symbol: "magnifyingglass", in: ctx)
          : inspectorCentered(
            contentIcon("flowchart", size: 34), ctx.formHeading("No workflows yet"),
            ctx.muted("Create a workflow to get started."))
        body.append(empty.named("workflows-empty"))
      }
    }
    if list.hasMore, list.loadError == nil,
      let more = shared ? actions.loadMoreShared : actions.loadMore
    {
      body.append(
        ctx.loadMoreButton(
          shared ? "Load more shared workflows" : "Load more workflows",
          loading: list.isLoadingMore, id: shared ? nil : "workflows-more", action: more))
    }
    (content, isHidden) = (body, false)
  }
}
/// The planning chat beside a workflow's page.
public struct WorkflowPlannerPanel {
  private let title: String
  @NativeValue private var expanded: Bool
  private let openSession: (@MainActor () -> Void)?
  private let close: @MainActor () -> Void
  private let content: NativeView
  /// Configures the planning chat, its expansion binding, and session actions.
  public init(
    title: String, expanded: NativeValue<Bool>, openSession: (@MainActor () -> Void)?,
    close: @escaping @MainActor () -> Void, content: () -> NativeView
  ) {
    (self.title, _expanded, self.openSession, self.close) = (title, expanded, openSession, close)
    self.content = content()
  }
  /// Builds the planner header and chat container.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let panel = PlannerContent()
    update(panel, in: context)
    return panel
  }
  /// Updates the planner content, header controls, and expansion state.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let panel = view as? PlannerContent else { return }
    (panel.chat.content, panel.bar.content) = (content, header(in: context))
  }
  private func header(in ctx: NativeViewContext) -> NativeView {
    let expansion = $expanded
    let expand: NativeView? =
      platformValue(mac: true, ios: false)
      ? ObservedContent(
        { expansion.value },
        { open in
          ctx.button(
            open ? "Collapse planning chat" : "Expand planning chat",
            symbol: open
              ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            iconOnly: true, help: open ? "Collapse" : "Expand", id: "workflow-planner-expand"
          ) { expansion.value.toggle() }
        }) : nil
    let done = NativeButton(
      "Close planning chat", symbol: "xmark", role: .cancel, id: "workflow-planner-close",
      iconOnly: true, pressed: close)
    done.isEnabled = ctx.isEnabled
    done.setHelp("Close")
    return NativeStack.iconRow(
      contentIcon("bubble.left.and.text.bubble.right"), ctx.formHeading(title),
      trailing: [
        openSession.map {
          ctx.button(
            "Open planning session", symbol: "arrow.up.forward.app", iconOnly: true,
            help: "Open session", id: "workflow-planner-open-session", action: $0)
        }, expand, done,
      ], spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.large, vertical: Theme.Spacing.medium),
      alignment: .center)
  }
}
private final class PlannerContent: NativeSlot {
  let (bar, chat) = (NativeSlot(), NativeSlot())
  override init(frame: CGRect) {
    super.init(frame: frame)
    let stack = NativeStack(views: [bar, contentDivider()])
    stack.append(chat, share: 1)
    content = stack
  }
}
/// The planning chat prompt shown before a planning session starts.
public struct WorkflowPlannerStart {
  private let start: @MainActor () -> Void
  /// Specifies how to start a planning session.
  public init(start: @escaping @MainActor () -> Void) { self.start = start }
  /// Builds the prompt shown before a planning session starts.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let slot = NativeSlot()
    update(slot, in: context)
    return slot
  }
  /// Refreshes the prompt and the action that begins planning.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    let message = NativeLabel(
      "Describe what the workflow should do. The agent proposes its steps here, and Save plan keeps them.",
      font: context.font(.callout), secondary: true)
    message.align(.center)
    (view as? NativeSlot)?.content = inspectorCentered(
      contentIcon("bubble.left.and.text.bubble.right", size: 36),
      context.formHeading("Plan with an agent"), message,
      context.button("Start planning", style: .primary, id: "workflow-planner-start", action: start)
    )
  }
}
struct NewWorkflowSheet {
  static let nameLimit = 80
  static let descriptionLimit = 2_000
  let create: (@MainActor (NewWorkflowDraft) async -> String?)?
  let nameTaken: (@MainActor (String) -> Bool)?
  let close: @MainActor () -> Void
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let draft = NativeValue.local(NewWorkflowDraft())
    let saving = NativeValue.local(false)
    let error = NativeValue<String?>.local(nil)
    func taken() -> Bool {
      let name = draft.value.name.trimmed
      return !name.isEmpty && nameTaken?(name) == true
    }
    func canCreate() -> Bool {
      !draft.value.name.trimmed.isEmpty && !draft.value.description.trimmed.isEmpty && !taken()
        && !saving.value && create != nil
    }
    let panel = PageSheet(
      "New workflow", action: "Create draft", identifier: "new-workflow-create", in: ctx,
      cancel: close
    ) {
      guard canCreate(), let create else { return }
      (saving.value, error.value) = (true, nil)
      let request = draft.value
      Task {
        let failure = await create(request)
        saving.value = false
        if let failure { error.value = failure } else { close() }
      }
    }
    panel.fields.set([
      ctx.muted(
        "Create a draft, then shape its plan with an agent beside the workflow.", style: .body),
      ctx.textField(
        "Name this workflow", text: draft.name.prefixing(Self.nameLimit), id: "new-workflow-name",
        focus: true),
      ObservedContent {
        taken()
          ? ctx.formDetail(
            "You already have a workflow with this name.", color: Theme.warning.resolve(in: ctx)
          ).named("new-workflow-name-taken") : nil
      }, ctx.text("What should it do?", style: .headline),
      ctx.textField(
        "Run the test suite a few times, file an issue for each flaky test, and fix the clear ones",
        text: draft.description.prefixing(Self.descriptionLimit), id: "new-workflow-description",
        lines: 5...10),
      ObservedContent {
        error.value.map {
          contentCaption(
            $0, symbol: "exclamationmark.triangle.fill", in: ctx,
            color: Theme.failure.resolve(in: ctx)
          ).named("new-workflow-error")
        }
      },
    ])
    panel.validate { .init(enabled: canCreate(), busy: saving.value) }
    return panel.named("new-workflow-sheet")
  }
}
struct RunWorkflowSheet {
  let source: WorkflowRunSource
  let close: @MainActor () -> Void
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    RunWorkflowContent(self, in: ctx)
  }
}
private final class RunWorkflowContent: NativeSlot {
  private let source: WorkflowRunSource
  private let close: @MainActor () -> Void
  private let ctx: NativeViewContext
  private let (search, text, reviewPlanFirst) = (
    NativeValue.local(""), NativeValue.local(""), NativeValue.local(true)
  )
  private let (observation, results) = (NativeObservation(), NativeSlot())
  private var picking = false
  private var picked: WorkflowRowState?
  init(_ sheet: RunWorkflowSheet, in ctx: NativeViewContext) {
    (source, close, self.ctx) = (sheet.source, sheet.close, ctx)
    super.init(frame: .zero)
    identify("run-workflow-sheet")
    text.value = source.draft()
    attachmentDidChange = { [weak self] attached in
      guard attached else { return }
      self?.attachmentDidChange = nil
      self?.source.refresh()
    }
    observation.observe { [weak self] in self?.refreshChoices() }
  }
  private func refreshChoices() {
    let choices = source.choices(search.value)
    let showsPicker = choices.hasAny || choices.hasMore || !search.value.isEmpty
    if showsPicker {
      if !picking {
        let panel = PageSheet(
          "Run a workflow", action: platformValue(mac: "New workflow", ios: "New"),
          identifier: "run-workflow-describe", in: ctx, cancel: close,
          submit: { [weak self] in self?.choose(nil) })
        panel.fields.set([
          ctx.textField("Search workflows", text: search, id: "run-workflow-search"), results,
        ])
        content = panel
      }
      results.content = rows(choices)
    } else if picking || content == nil {
      content = details()
    }
    picking = showsPicker
  }
  private func rows(_ choices: RunWorkflowChoices) -> NativeView {
    let items: [NativeView?] =
      choices.rows.isEmpty
      ? [ctx.muted("No matching workflows", style: .body)]
      : choices.rows.map { row in
        let first = row.description.split(separator: "\n").first.map(String.init) ?? ""
        let about = row.sharedBy.map { "Shared by \($0) · \(first)" } ?? first
        let name = ctx.text(row.name, lines: 1)
        let desc = ctx.muted(about, style: .caption1, lines: 1)
        let line = hRow([contentIcon("flowchart")])
        if platformValue(mac: true, ios: false) {
          line.append(name, share: 1)
          line.append(desc, share: 1)
        } else {
          line.append(vCol(Theme.Spacing.tiny, [name, desc]), share: 1)
        }
        return ctx.pressable(
          line, label: "\(row.name), \(about)", id: "run-workflow-pick-\(row.id)"
        ) { [weak self] in self?.choose(row) }
      }
    let more =
      choices.hasMore
      ? source.loadMore.map {
        ctx.loadMoreButton("Load more workflows", loading: choices.isLoadingMore, action: $0)
      } : nil
    return vCol(Theme.Spacing.medium, items + [more])
  }
  private func choose(_ workflow: WorkflowRowState?) {
    observation.cancel()
    picked = workflow
    if workflow != nil {
      text.value = ""
    } else if !search.value.trimmedSpaces.isEmpty {
      text.value = search.value
    }
    (reviewPlanFirst.value, results.content, content) = (workflow == nil, nil, details())
  }
  private func details() -> NativeView {
    let panel = PageSheet(
      picked.map { "Run \($0.name)" } ?? "Run a workflow", action: "Run workflow",
      identifier: "run-workflow-run", in: ctx, cancel: close,
      submit: { [weak self] in self?.submit() })
    let about = ctx.muted(
      picked?.description
        ?? "The agent turns your description into a plan and works through it step by step. Follow along in the Tasks tab.",
      style: .body, lines: picked == nil ? 0 : 3)
    about.explain(picked?.description)
    panel.fields.set([
      about.named("run-workflow-about"),
      ctx.text(picked == nil ? "Description" : "Details", style: .headline),
      ctx.textField(
        picked == nil ? "Add retries to the uploader, with tests" : "Anything specific to this run",
        text: text, id: "run-workflow-text", lines: 5...10, focus: true),
      ContentToggle(
        "Review the plan before work starts", isOn: reviewPlanFirst,
        identifier: "run-workflow-review", in: ctx),
      ctx.formDetail("The agent shows you its plan and waits for your approval."),
      ObservedContent { [source, ctx] in source.blockedReason().map { ctx.formDetail($0) } },
    ])
    panel.validate { [weak self] in
      guard let self else { return .init(enabled: false) }
      let blocked = source.blockedReason()
      return .init(
        enabled: (picked != nil || !text.value.trimmed.isEmpty) && blocked == nil, reason: blocked)
    }
    return panel
  }
  private func submit() {
    let trimmed = text.value.trimmed
    guard source.blockedReason() == nil, picked != nil || !trimmed.isEmpty else { return }
    source.run(
      RunWorkflowRequest(
        description: trimmed, reviewPlanFirst: reviewPlanFirst.value, savedWorkflowID: picked?.id))
    close()
  }
}
struct SaveWorkflowSheet {
  let source: WorkflowSaveSource
  let close: @MainActor () -> Void
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let name = NativeValue.local(String(source.initialName.prefix(NewWorkflowSheet.nameLimit)))
    let panel = PageSheet(
      "Save as workflow", action: "Save workflow", identifier: "save-workflow-save", in: ctx,
      cancel: close
    ) {
      guard !name.value.trimmed.isEmpty, source.blockedReason() == nil else { return }
      source.save(name.value.trimmed)
      close()
    }
    panel.fields.set([
      ctx.muted(
        "The agent saves this plan as a workflow you can run again from Run a workflow. It leaves out the details that change from run to run.",
        style: .body),
      ctx.textField(
        "Triage flaky tests", text: name.prefixing(NewWorkflowSheet.nameLimit),
        id: "save-workflow-name", focus: true),
      ObservedContent { source.blockedReason().map { ctx.formDetail($0) } },
    ])
    panel.validate {
      let blocked = source.blockedReason()
      return .init(enabled: !name.value.trimmed.isEmpty && blocked == nil, reason: blocked)
    }
    return panel.named("save-workflow-sheet")
  }
}
struct WorkflowStepsGraph {
  let graph: WorkflowGraphState
  var perform: (@MainActor (WorkflowStepState, TaskAction) -> Void)?
  static let nodeWidth: CGFloat = platformValue(mac: 240, ios: 220)
  static let columnGap: CGFloat = 24
  static let rowGap: CGFloat = 28
  static let goalHeight: CGFloat = 70
  static let nameHeight: CGFloat = 44
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    let view = WorkflowGraphView()
    update(view, in: ctx)
    return view
  }
  func update(_ view: NativeView, in ctx: NativeViewContext) {
    (view as? WorkflowGraphView)?.show(self, in: ctx)
  }
  static func stateLabel(_ state: StepState) -> String {
    switch state {
    case .waiting: "Not started"
    case .ready: "Ready"
    case .running: "Running"
    case .stopped: "Stopped"
    case .needsInput: TaskTimes.waitingForYou
    case .done: "Done"
    case .failed: "Failed"
    }
  }
}
private final class WorkflowGraphView: NativeLayoutView {
  private let scroll = NativeScrollView(frame: .zero)
  private let (document, canvas) = (GraphCanvas(), GraphCanvas())
  private let (edges, running, heads) = (CAShapeLayer(), CAShapeLayer(), CAShapeLayer())
  private var nodes: [String: WorkflowNode] = [:]
  private var extent = CGSize.zero
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workflow-steps-graph", label: "Workflow steps")
    addSubview(scroll)
    document.addSubview(canvas)
    scroll.configureTwoAxisScroll(document: document)
    setSurface(borderWidth: 0.5, cornerRadius: AutomationStyle.cardRadius)
    backingLayer?.masksToBounds = true
    for shape in [edges, running, heads] {
      canvas.addSublayer(shape)
      (shape.fillColor, shape.lineWidth) = (nil, 1.5)
    }
    running.lineDashPattern = [4, 3]
  }
  func show(_ source: WorkflowStepsGraph, in ctx: NativeViewContext) {
    let graph = source.graph
    var heights = Array(repeating: WorkflowStepsGraph.nameHeight, count: max(graph.rows, 1))
    for step in graph.steps
    where step.goalPreview?.isEmpty == false && heights.indices.contains(step.row) {
      heights[step.row] = WorkflowStepsGraph.goalHeight
    }
    var (tops, cursor) = ([CGFloat](), CGFloat.zero)
    for height in heights {
      tops.append(cursor)
      cursor += height + WorkflowStepsGraph.rowGap
    }
    let columns = CGFloat(max(graph.columns, 1))
    let width = WorkflowStepsGraph.nodeWidth
    let totalWidth = columns * width + (columns - 1) * WorkflowStepsGraph.columnGap
    extent = CGSize(width: totalWidth, height: max(0, cursor - WorkflowStepsGraph.rowGap))
    let tint = NativeColor.secondaryText.resolved(in: ctx)
    setSurface(
      background: tint.withAlphaComponent(0.06), border: tint.withAlphaComponent(0.24),
      borderWidth: 0.5, cornerRadius: AutomationStyle.cardRadius)
    running.strokeColor = ctx.controlAccent.cgColor
    edges.strokeColor = tint.withAlphaComponent(0.55).cgColor
    heads.fillColor = tint.withAlphaComponent(0.7).cgColor
    let previous = nodes
    nodes.removeAll(keepingCapacity: true)
    for step in graph.steps where nodes[step.id] == nil {
      let node = previous[step.id] ?? WorkflowNode()
      if previous[step.id] == nil { canvas.addSubview(node) }
      nodes[step.id] = node
      node.show(step, source: source, in: ctx)
      let origin = CGFloat(step.halfColumn) * (width + WorkflowStepsGraph.columnGap) / 2
      let rowY = tops.indices.contains(step.row) ? tops[step.row] : 0
      let rowH =
        heights.indices.contains(step.row) ? heights[step.row] : WorkflowStepsGraph.nameHeight
      node.place(
        x: ctx.isRightToLeft ? totalWidth - origin - width : origin, y: rowY, width: width,
        height: rowH)
    }
    for (id, node) in previous where nodes[id] == nil { node.removeFromSuperview() }
    drawEdges(graph)
    invalidateMeasurement()
  }
  private func drawEdges(_ graph: WorkflowGraphState) {
    let (standard, active, arrows) = (CGMutablePath(), CGMutablePath(), CGMutablePath())
    var seen = Set<String>()
    for edge in graph.edges {
      guard let from = nodes[edge.from], let to = nodes[edge.to] else { continue }
      let start = CGPoint(x: from.frame.midX, y: from.frame.maxY)
      let end = CGPoint(x: to.frame.midX, y: to.frame.minY)
      let path = to.running ? active : standard
      let bend = max(12, (end.y - start.y) / 2)
      path.move(to: start)
      path.addCurve(
        to: end, control1: CGPoint(x: start.x, y: start.y + bend),
        control2: CGPoint(x: end.x, y: end.y - bend))
      if seen.insert(edge.to).inserted {
        arrows.move(to: CGPoint(x: end.x - 4, y: end.y - 6))
        arrows.addLine(to: end)
        arrows.addLine(to: CGPoint(x: end.x + 4, y: end.y - 6))
        arrows.closeSubpath()
      }
    }
    (edges.path, running.path, heads.path) = (standard, active, arrows)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let margin = Theme.Spacing.large * 2
    return CGSize(
      width: limit.width ?? extent.width + margin, height: min(520, extent.height + margin))
  }
  override func arrange(in rect: CGRect) {
    scroll.place(in: rect)
    let margin = Theme.Spacing.large
    let size = CGSize(
      width: max(rect.width, extent.width + 2 * margin),
      height: max(rect.height, extent.height + 2 * margin))
    scroll.setCanvasContentSize(size)
    document.place(in: CGRect(origin: .zero, size: size))
    canvas.place(
      in: CGRect(origin: CGPoint(x: (size.width - extent.width) / 2, y: margin), size: extent))
  }
}
private final class WorkflowNode: NativeLayoutView {
  private let (border, popover) = (CAShapeLayer(), NativePopover())
  private var (detail, options): (PressableContent?, ContentAction?) = (nil, nil)
  private(set) var running = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSublayer(border)
    setSurface(cornerRadius: 8)
    border.fillColor = nil
  }
  func show(_ step: WorkflowStepState, source: WorkflowStepsGraph, in ctx: NativeViewContext) {
    let total = source.graph.steps.count
    running = step.state == .running
    let state = step.state ?? .waiting
    let color = TaskStyle.segment(state).resolve(in: ctx)
    setSurface(
      background: state == .waiting || state == .ready
        ? ThemeColor.surface.resolve(in: ctx) : color.withAlphaComponent(0.08), cornerRadius: 8)
    border.strokeColor =
      state == .waiting
      ? NativeColor.secondaryText.withAlphaComponent(0.3).cgColor
      : color.withAlphaComponent(0.7).cgColor
    border.lineWidth = running ? 1.5 : 1
    border.lineDashPattern = state == .stopped ? [3, 2] : nil
    let text = vCol(
      Theme.Spacing.tiny,
      [
        ctx.text(step.name, style: .callout, weight: .medium, lines: 2),
        step.goalPreview.flatMap { $0.isEmpty ? nil : ctx.muted($0, style: .caption1, lines: 2) },
      ])
    let row = NativeStack.iconRow(
      TaskGlyph(state: state, number: step.number).makeView(in: ctx), text,
      spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    let label = "Task \(step.number) of \(total): \(step.name)"
    let link = detail ?? PressableContent(row, label: label, in: ctx) {}
    if detail == nil { addSubview(link) }
    (detail, link.content) = (link, row)
    link.button.invoke = { [weak self] in self?.present(step, total: total, in: ctx) }
    link.button.isEnabled = ctx.isEnabled
    link.button.explain(step.name)
    link.button.configureAccessibility(
      id: "workflow-step-\(step.id)", label: label,
      value: step.state.map(WorkflowStepsGraph.stateLabel) ?? "")
    options?.removeFromSuperview()
    options = nil
    if let action = step.action, let perform = source.perform {
      let menu = contentMenu("Actions for \(step.name)", in: ctx) {
        [.item(action.title, symbol: TaskStyle.symbol(action.kind)) { perform(step, action.kind) }]
      }
      options = menu
      addSubview(menu)
    }
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let outline = CGMutablePath()
    outline.addRoundedRect(in: rect.insetBy(dx: 1, dy: 1), cornerWidth: 8, cornerHeight: 8)
    border.path = outline
    let split = rect.divided(
      atDistance: options == nil ? 0 : Theme.Control.target,
      from: isLayoutRightToLeft ? .minXEdge : .maxXEdge)
    detail?.place(in: split.remainder)
    options?.place(in: split.slice)
  }
  private func present(_ step: WorkflowStepState, total: Int, in ctx: NativeViewContext) {
    let body = vCol(
      insets: .init(Theme.Spacing.large),
      [
        ctx.formDetail("Task \(step.number) of \(total)"), ctx.text(step.name, style: .headline),
        step.state.map {
          ctx.text(
            WorkflowStepsGraph.stateLabel($0), style: .caption1, weight: .medium,
            color: TaskStyle.tint($0).resolve(in: ctx))
        }, step.goal.flatMap { $0.isEmpty ? nil : StepDescription(text: $0).makeView(in: ctx) },
      ])
    let scroll = NativeScrollPane(content: body, maximumHeight: 420).named("workflow-step-detail")
    let size = CGSize(width: 340, height: scroll.preferredSize(in: .init(width: 340)).height)
    popover.present(scroll, size: size, from: self, animated: !ctx.accessibilityReduceMotion)
  }
}
private final class GraphCanvas: NativeLayoutView { override func arrange(in rect: CGRect) {} }
final class WorkflowRunSectionContent: NativeSlot {
  private let (rows, list, more) = (WorkflowRunRows(), NativeSlot(), NativeSlot())
  func show(
    runs: WorkflowSectionLoad<WorkflowRunRowState>, hasMore: Bool, isLoadingMore: Bool,
    actions: WorkflowDetailActions, in ctx: NativeViewContext
  ) {
    if content == nil { content = vCol([ctx.formHeading("Runs"), list, more]) }
    var moreView: NativeView?
    switch runs {
    case .loading:
      list.content = ctx.loadingRow("Loading runs…", verticalPadding: Theme.Spacing.medium)
    case .failed:
      list.content = ctx.muted("Couldn’t load runs.", style: .body).named("workflow-runs-error")
    case .loaded(let items) where items.isEmpty && !hasMore:
      list.content = ctx.muted("No runs yet.", style: .body).named("workflow-runs-empty")
    case .loaded(let items):
      rows.show(items, actions: actions, nested: false, in: ctx)
      list.content = rows.named("workflow-runs")
      if hasMore, let load = actions.loadMoreRuns {
        moreView = ctx.loadMoreButton(
          "Load more", loading: isLoadingMore, id: "workflow-runs-more", action: load)
      }
    }
    more.display(moreView)
    invalidateMeasurement()
  }
}
private final class WorkflowRunRows: NativeSlot {
  private let list = vCol(Theme.Spacing.extraSmall)
  private var order: [String] = []
  private var rows: [String: WorkflowRunContent] = [:]
  func show(
    _ runs: [WorkflowRunRowState], actions: WorkflowDetailActions, nested: Bool,
    in ctx: NativeViewContext
  ) {
    let ids = runs.map(\.id)
    if !ids.starts(with: order) {
      list.reset()
      order.removeAll(keepingCapacity: true)
      let retained = Set(ids)
      rows = rows.filter { retained.contains($0.key) }
    }
    for (index, run) in runs.enumerated() {
      let row = rows[run.id] ?? WorkflowRunContent()
      rows[run.id] = row
      row.show(run, actions: actions, nested: nested, in: ctx)
      if index >= order.count { list.append(row) }
    }
    (order, content) = (ids, list)
  }
}
private final class WorkflowRunContent: NativeSlot {
  private let (icon, starter, strip) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let (nestedRuns, controls) = (NativeSlot(), NativeSlot())
  private let title = contentLabel("", font: .systemFont(ofSize: 13), lines: 1)
  private let stamp = contentLabel("", font: .systemFont(ofSize: 11), color: .secondaryText)
  private let state = contentLabel("", font: .systemFont(ofSize: 11))
  private let archived = contentLabel(
    "Archived", font: .systemFont(ofSize: 11), color: .secondaryText)
  private lazy var link = PressableContent(title, label: "", in: .init()) {}
  private var (hoverTracker, since): (NativeHoverTracker?, Date?) = (nil, nil)
  private var hoverColor = NativeColor.clear
  override init(frame: CGRect) {
    super.init(frame: frame)
    let summary = NativeStack.iconRow(
      stamp, state, trailing: [archived], spacing: Theme.Spacing.small, alignment: .center)
    let body = vCol(Theme.Spacing.tiny, [link, summary, starter, strip, nestedRuns])
    content = NativeStack.iconRow(
      icon, body, trailing: [controls], insets: .init(Theme.Spacing.small))
    NotificationCenter.default.addObserver(
      self, selector: #selector(updateStamp), name: .NSCalendarDayChanged, object: nil)
    setSurface(cornerRadius: Theme.Radius.medium)
    hoverTracker = onHover { [weak self] over in
      guard let self else { return }
      setSurface(background: over ? hoverColor : nil, cornerRadius: Theme.Radius.medium)
    }
  }
  @objc private func updateStamp() {
    guard let since else { return }
    stamp.setContent(TaskTimes.stamp(since, now: .now))
    invalidateMeasurement()
  }
  func show(
    _ run: WorkflowRunRowState, actions: WorkflowDetailActions, nested: Bool,
    in ctx: NativeViewContext
  ) {
    identify("workflow-run-\(run.id)")
    hoverColor = ThemeColor.hover.resolve(in: ctx)
    icon.content = TaskGlyph(state: run.glyph, number: 0).makeView(in: ctx)
    (title.font, since) = (ctx.font(.body), run.startedAt)
    title.setContent(run.title)
    link.button.invoke = { actions.openSession?(run.sessionID) }
    link.button.isEnabled = ctx.isEnabled
    link.button.identify("workflow-run-open-\(run.id)", label: run.title)
    link.button.explain("Open the session")
    updateStamp()
    for field in [stamp, state, archived] { field.font = ctx.font(.caption1) }
    state.setContent(run.stateLabel)
    state.textColor = run.isWaiting ? Theme.brandAccent.resolve(in: ctx) : .secondaryText
    state.identify("workflow-run-state-\(run.id)")
    archived.isHidden = !run.isArchived
    starter.display(
      run.startedBy.map { person in
        let label = "Started by \(person.title)"
        return ctx.pressable(
          contentCaption(label, symbol: "arrow.turn.left.up", in: ctx), label: label,
          id: "workflow-run-started-by-\(run.id)", help: "Open the session that started this run"
        ) { actions.openSession?(person.sessionID) }
      })
    strip.isHidden = run.steps.isEmpty
    if !run.steps.isEmpty {
      let progress = WorkflowRunStrip(run: run, actions: actions)
      strip.mountOrUpdate(
        make: { progress.makeView(in: ctx) }, update: { progress.update($0, in: ctx) })
    }
    nestedRuns.isHidden = nested || run.descendants == nil
    if !nested, let descendants = run.descendants {
      let children = WorkflowDescendantsList(run: run, descendants: descendants, actions: actions)
      nestedRuns.mountOrUpdate(
        make: { children.makeView(in: ctx) }, update: { children.update($0, in: ctx) })
    }
    controls.content = workflowRunControls(run: run, actions: actions, in: ctx)
  }
}
struct WorkflowDescendantsList {
  let run: WorkflowRunRowState
  let descendants: WorkflowDescendantsState
  let actions: WorkflowDetailActions
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let view = WorkflowChildren()
    update(view, in: ctx)
    return view
  }
  func update(_ view: NativeView, in ctx: NativeViewContext) {
    (view as? WorkflowChildren)?.show(self, in: ctx)
  }
}
private final class WorkflowChildren: NativeSlot {
  private var choice = DisclosureChoice.automatic
  private let (rows, more, toggle) = (
    WorkflowRunRows(), NativeSlot(), NativeButton("", role: .link)
  )
  private let group: NativeStack
  override init(frame: CGRect) {
    group = NativeStack.iconRow(
      NativeRule(.vertical, thickness: 2), fixed: 2, vCol(Theme.Spacing.extraSmall, [rows, more]),
      alignment: .fill)
    super.init(frame: frame)
    content = vCol(Theme.Spacing.extraSmall, [toggle, group])
  }
  func show(_ source: WorkflowDescendantsList, in ctx: NativeViewContext) {
    let runs = source.descendants
    let shown = choice.isOpen(byDefault: runs.startsOpen)
    toggle.setTitle(runs.label)
    toggle.setSymbol(shown ? "chevron.down" : "chevron.forward")
    toggle.configureAccessibility(
      id: "workflow-run-descendants-\(source.run.id)", label: runs.label,
      value: shown ? "Expanded" : "Collapsed")
    toggle.isEnabled = ctx.isEnabled
    toggle.styleDisclosureLink(font: ctx.font(.caption1), rtl: ctx.isRightToLeft)
    toggle.onPress = { [weak self] in
      self?.choice = shown ? .closed : .open
      self?.show(source, in: ctx)
    }
    group.isHidden = !shown
    if shown {
      rows.show(runs.rows, actions: source.actions, nested: true, in: ctx)
      more.display(
        runs.hasMore
          ? source.actions.loadMoreDescendants.map { load in
            ctx.loadMoreButton(
              "Show more", loading: runs.isLoadingMore,
              id: "workflow-run-descendants-more-\(source.run.id)", spinner: true
            ) { load(source.run.id) }
          } : nil)
    }
    invalidateMeasurement()
  }
}
enum DisclosureChoice: Hashable, Sendable {
  case automatic, open, closed
  func isOpen(byDefault: Bool) -> Bool { self == .automatic ? byDefault : self == .open }
}
struct WorkflowRunStrip {
  let run: WorkflowRunRowState
  let actions: WorkflowDetailActions
  private var strip: TaskProgressStrip {
    let perform: (@MainActor (String, TaskMenuAction) -> Void)? = actions.taskAction.map {
      taskAction in
      let runID = run.id
      return { taskAction(runID, $0, $1) }
    }
    return TaskProgressStrip(
      segments: run.steps.map(TaskProgressSegment.init), prefix: "workflow-run-segment-\(run.id)",
      open: { actions.openTask?(run.sessionID, $0) }, perform: perform)
  }
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView { strip.makeView(in: ctx) }
  func update(_ view: NativeView, in ctx: NativeViewContext) { strip.update(view, in: ctx) }
}
func workflowRunControls(
  run: WorkflowRunRowState, actions: WorkflowDetailActions, in ctx: NativeViewContext
) -> NativeView {
  let controlBtn: NativeView? = run.control.map { control in
    if control == .stopping {
      return hRow(Theme.Spacing.tiny, [NativeSpinner(size: .mini), ctx.formDetail("Stopping…")])
        .named("workflow-run-stopping-\(run.id)")
    }
    let stop = control == .stop
    return ctx.button(
      stop ? "Stop" : "Continue the plan", symbol: stop ? "stop.fill" : "play.fill", iconOnly: true,
      id: "workflow-run-\(stop ? "stop" : "continue")-\(run.id)", enabled: !run.isActing
    ) { actions.runControl?(run.id, control) }
  }
  let workflowBtn = run.workflowLinkID.flatMap { workflowID in
    actions.openWorkflow.map { open in
      ctx.button(
        "Open the workflow", symbol: "flowchart", iconOnly: true,
        id: "workflow-run-workflow-\(run.id)"
      ) { open(workflowID) }
    }
  }
  let line = hRow(Theme.Spacing.extraSmall, [controlBtn, workflowBtn])
  if let graph = run.graph, !graph.steps.isEmpty {
    line.append(
      ctx.button(
        "View this run on the graph", symbol: "arrow.up.left.and.arrow.down.right", iconOnly: true,
        id: "workflow-run-graph-\(run.id)"
      ) { [weak line] in
        ctx.setting(\.presentationAnchor, line).presentSheet(
          run.title, size: CGSize(width: 720, height: 580), showsDone: false
        ) { sheet in
          let summary =
            ([TaskTimes.stamp(run.startedAt, now: .now)] + [run.stateLabel].filter { !$0.isEmpty })
            .joined(separator: " · ")
          let done = NativeButton("Done", role: .cancel, pressed: sheet.dismiss)
          done.isEnabled = sheet.isEnabled
          let header = NativeStack.spread(
            vCol(
              Theme.Spacing.tiny,
              [sheet.text(run.title, style: .headline), sheet.formDetail(summary)]),
            [
              actions.openSession.map { open in
                sheet.button("Open Session", id: "workflow-run-graph-open-session") {
                  sheet.dismiss()
                  open(run.sessionID)
                }
              }, done,
            ])
          let stack = vCol(Theme.Spacing.medium, insets: .init(Theme.Spacing.large), [header])
          let steps = WorkflowStepsGraph(graph: graph) { step, action in
            actions.taskAction?(run.id, step.id, action)
          }
          stack.append(steps.makeView(in: sheet), share: 1)
          return stack.named("workflow-run-graph-sheet")
        }
      })
  }
  return line
}
