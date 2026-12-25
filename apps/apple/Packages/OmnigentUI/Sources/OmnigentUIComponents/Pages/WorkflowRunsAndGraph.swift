import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct WorkflowStepsGraph {
  let graph: WorkflowGraphState
  var perform: (@MainActor (WorkflowStepState, TaskAction) -> Void)?

  static let nodeWidth: CGFloat = platformValue(mac: 240, ios: 220)
  static let columnGap: CGFloat = 24
  static let rowGap: CGFloat = 28
  static let goalHeight: CGFloat = 70
  static let nameHeight: CGFloat = 44

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = WorkflowGraphView(frame: .zero)
    update(view, in: context)
    return view
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? WorkflowGraphView)?.show(self, in: context)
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
  private let document = GraphCanvas(frame: .zero)
  private let canvas = GraphCanvas(frame: .zero)
  private let edges = CAShapeLayer()
  private let running = CAShapeLayer()
  private let heads = CAShapeLayer()
  private var nodes: [String: WorkflowNode] = [:]
  private var extent = CGSize.zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workflow-steps-graph")
    describeContent("Workflow steps")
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

  func show(_ source: WorkflowStepsGraph, in context: NativeViewContext) {
    let graph = source.graph
    var heights = Array(repeating: WorkflowStepsGraph.nameHeight, count: max(graph.rows, 1))
    for step in graph.steps
    where step.goalPreview?.isEmpty == false && heights.indices.contains(step.row) {
      heights[step.row] = WorkflowStepsGraph.goalHeight
    }
    var tops: [CGFloat] = []
    var cursor: CGFloat = 0
    for height in heights {
      tops.append(cursor)
      cursor += height + WorkflowStepsGraph.rowGap
    }
    let columns = CGFloat(max(graph.columns, 1))
    let totalWidth =
      columns * WorkflowStepsGraph.nodeWidth + (columns - 1) * WorkflowStepsGraph.columnGap
    extent = CGSize(width: totalWidth, height: max(0, cursor - WorkflowStepsGraph.rowGap))
    let tint = NativeColor.secondaryText.resolved(in: context)
    setSurface(
      background: tint.withAlphaComponent(0.06), border: tint.withAlphaComponent(0.24),
      borderWidth: 0.5, cornerRadius: AutomationStyle.cardRadius)
    (running.strokeColor, edges.strokeColor, heads.fillColor) = (
      context.controlAccent.cgColor, tint.withAlphaComponent(0.55).cgColor,
      tint.withAlphaComponent(0.7).cgColor
    )
    let previous = nodes
    nodes.removeAll(keepingCapacity: true)
    let width = WorkflowStepsGraph.nodeWidth
    for step in graph.steps where nodes[step.id] == nil {
      let node = previous[step.id] ?? WorkflowNode(frame: .zero)
      if previous[step.id] == nil { canvas.addSubview(node) }
      nodes[step.id] = node
      node.show(step, source: source, in: context)
      let origin = CGFloat(step.halfColumn) * (width + WorkflowStepsGraph.columnGap) / 2
      let rowY = tops.indices.contains(step.row) ? tops[step.row] : 0
      let rowH =
        heights.indices.contains(step.row) ? heights[step.row] : WorkflowStepsGraph.nameHeight
      node.place(
        x: context.isRightToLeft ? totalWidth - origin - width : origin, y: rowY, width: width,
        height: rowH)
    }
    for (id, node) in previous where nodes[id] == nil { node.removeFromSuperview() }
    drawEdges(graph)
    invalidateMeasurement()
  }

  private func drawEdges(_ graph: WorkflowGraphState) {
    let standard = CGMutablePath()
    let active = CGMutablePath()
    let arrows = CGMutablePath()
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
  private let border = CAShapeLayer()
  private let popover = NativePopover()
  private var detail: PressableContent?
  private var options: ContentAction?
  private(set) var running = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSublayer(border)
    setSurface(cornerRadius: 8)
    border.fillColor = nil
  }

  func show(_ step: WorkflowStepState, source: WorkflowStepsGraph, in context: NativeViewContext) {
    let total = source.graph.steps.count
    running = step.state == .running
    let state = step.state ?? .waiting
    let color = TaskStyle.segment(state).resolve(in: context)
    setSurface(
      background: state == .waiting || state == .ready
        ? ThemeColor.surface.resolve(in: context) : color.withAlphaComponent(0.08),
      cornerRadius: 8)
    border.strokeColor =
      state == .waiting
      ? NativeColor.secondaryText.withAlphaComponent(0.3).cgColor
      : color.withAlphaComponent(0.7).cgColor
    (border.lineWidth, border.lineDashPattern) = (
      running ? 1.5 : 1, state == .stopped ? [3, 2] : nil
    )
    let text = NativeStack.column(
      spacing: Theme.Spacing.tiny,
      [
        context.text(step.name, style: .callout, weight: .medium, lines: 2),
        step.goalPreview.flatMap {
          $0.isEmpty ? nil : context.text($0, style: .caption1, color: .secondaryText, lines: 2)
        },
      ])
    let row = NativeStack.iconRow(
      TaskGlyph(state: state, number: step.number).makeView(in: context), text,
      spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    let label = "Task \(step.number) of \(total): \(step.name)"
    let link = detail ?? PressableContent(row, label: label, in: context) {}
    if detail == nil { addSubview(link) }
    (detail, link.content) = (link, row)
    link.button.invoke = { [weak self] in self?.present(step, total: total, in: context) }
    link.button.isEnabled = context.isEnabled
    link.button.explain(step.name)
    link.button.configureAccessibility(
      id: "workflow-step-\(step.id)", label: label,
      value: step.state.map(WorkflowStepsGraph.stateLabel) ?? "")
    options?.removeFromSuperview()
    options = nil
    if let action = step.action, let perform = source.perform {
      let menu = contentMenu("Actions for \(step.name)", in: context) {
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

  private func present(_ step: WorkflowStepState, total: Int, in context: NativeViewContext) {
    let body = NativeStack.column(
      insets: .init(Theme.Spacing.large),
      [
        context.formDetail("Task \(step.number) of \(total)"),
        context.text(step.name, style: .headline),
        step.state.map {
          context.text(
            WorkflowStepsGraph.stateLabel($0), style: .caption1, weight: .medium,
            color: TaskStyle.tint($0).resolve(in: context))
        },
        step.goal.flatMap { $0.isEmpty ? nil : StepDescription(text: $0).makeView(in: context) },
      ])
    let scroll = NativeScrollPane(content: body, maximumHeight: 420).named("workflow-step-detail")
    let size = CGSize(width: 340, height: scroll.preferredSize(in: .init(width: 340)).height)
    popover.present(scroll, size: size, from: self, animated: !context.accessibilityReduceMotion)
  }
}

private final class GraphCanvas: NativeLayoutView { override func arrange(in rect: CGRect) {} }

final class WorkflowRunSectionContent: NativeSlot {
  private let rows = WorkflowRunRows(frame: .zero)
  private let list = NativeSlot(frame: .zero)
  private let more = NativeSlot(frame: .zero)

  func show(
    runs: WorkflowSectionLoad<WorkflowRunRowState>, hasMore: Bool, isLoadingMore: Bool,
    actions: WorkflowDetailActions, in context: NativeViewContext
  ) {
    if content == nil { content = NativeStack.column([context.formHeading("Runs"), list, more]) }
    var moreView: NativeView?
    switch runs {
    case .loading:
      list.content = context.loadingRow("Loading runs…", verticalPadding: Theme.Spacing.medium)
    case .failed:
      list.content = context.text("Couldn’t load runs.", color: .secondaryText)
        .named("workflow-runs-error")
    case .loaded(let items) where items.isEmpty && !hasMore:
      list.content = context.text("No runs yet.", color: .secondaryText)
        .named("workflow-runs-empty")
    case .loaded(let items):
      rows.show(items, actions: actions, nested: false, in: context)
      list.content = rows.named("workflow-runs")
      if hasMore, let load = actions.loadMoreRuns {
        moreView = context.loadMoreButton(
          "Load more", loading: isLoadingMore, id: "workflow-runs-more", action: load)
      }
    }
    more.display(moreView)
    invalidateMeasurement()
  }
}

private final class WorkflowRunRows: NativeSlot {
  private let list = NativeStack.column(spacing: Theme.Spacing.extraSmall)
  private var order: [String] = []
  private var rows: [String: WorkflowRunContent] = [:]

  func show(
    _ runs: [WorkflowRunRowState], actions: WorkflowDetailActions, nested: Bool,
    in context: NativeViewContext
  ) {
    let ids = runs.map(\.id)
    if !ids.starts(with: order) {
      list.reset()
      order.removeAll(keepingCapacity: true)
      let retained = Set(ids)
      rows = rows.filter { retained.contains($0.key) }
    }
    for (index, run) in runs.enumerated() {
      let row = rows[run.id] ?? WorkflowRunContent(frame: .zero)
      rows[run.id] = row
      row.show(run, actions: actions, nested: nested, in: context)
      if index >= order.count { list.append(row) }
    }
    (order, content) = (ids, list)
  }
}

private final class WorkflowRunContent: NativeSlot {
  private let icon = NativeSlot(frame: .zero)
  private let title = contentLabel("", font: .systemFont(ofSize: 13), lines: 1)
  private let stamp = contentLabel("", font: .systemFont(ofSize: 11), color: .secondaryText)
  private let state = contentLabel("", font: .systemFont(ofSize: 11))
  private let starter = NativeSlot(frame: .zero)
  private let strip = NativeSlot(frame: .zero)
  private let nestedRuns = NativeSlot(frame: .zero)
  private let controls = NativeSlot(frame: .zero)
  private let archived = contentLabel(
    "Archived", font: .systemFont(ofSize: 11), color: .secondaryText)
  private lazy var link = PressableContent(title, label: "", in: .init()) {}
  private var hoverTracker: NativeHoverTracker?
  private var since: Date?
  private var hoverColor = NativeColor.clear

  override init(frame: CGRect) {
    super.init(frame: frame)
    let summary = NativeStack.iconRow(
      stamp, state, trailing: [archived], spacing: Theme.Spacing.small, alignment: .center)
    let body = NativeStack.column(
      spacing: Theme.Spacing.tiny, [link, summary, starter, strip, nestedRuns])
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
    in context: NativeViewContext
  ) {
    identify("workflow-run-\(run.id)")
    hoverColor = ThemeColor.hover.resolve(in: context)
    icon.content = TaskGlyph(state: run.glyph, number: 0).makeView(in: context)
    title.setContent(run.title)
    title.font = context.font(.body)
    link.button.invoke = { actions.openSession?(run.sessionID) }
    link.button.isEnabled = context.isEnabled
    link.button.identify("workflow-run-open-\(run.id)")
    link.button.explain("Open the session")
    link.button.describeContent(run.title)
    since = run.startedAt
    updateStamp()
    for field in [stamp, state, archived] { field.font = context.font(.caption1) }
    state.setContent(run.stateLabel)
    state.textColor = run.isWaiting ? Theme.brandAccent.resolve(in: context) : .secondaryText
    state.identify("workflow-run-state-\(run.id)")
    archived.isHidden = !run.isArchived
    starter.display(
      run.startedBy.map { person in
        let label = "Started by \(person.title)"
        return context.pressable(
          contentCaption(label, symbol: "arrow.turn.left.up", in: context), label: label,
          id: "workflow-run-started-by-\(run.id)", help: "Open the session that started this run"
        ) { actions.openSession?(person.sessionID) }
      })
    strip.isHidden = run.steps.isEmpty
    if !run.steps.isEmpty {
      let progress = WorkflowRunStrip(run: run, actions: actions)
      strip.mountOrUpdate(
        make: { progress.makeView(in: context) }, update: { progress.update($0, in: context) })
    }
    nestedRuns.isHidden = nested || run.descendants == nil
    if !nested, let descendants = run.descendants {
      let children = WorkflowDescendantsList(run: run, descendants: descendants, actions: actions)
      nestedRuns.mountOrUpdate(
        make: { children.makeView(in: context) }, update: { children.update($0, in: context) })
    }
    controls.content = workflowRunControls(run: run, actions: actions, in: context)
  }
}

struct WorkflowDescendantsList {
  let run: WorkflowRunRowState
  let descendants: WorkflowDescendantsState
  let actions: WorkflowDetailActions
  func makeView(in context: NativeViewContext) -> NativeView {
    let view = WorkflowChildren(frame: .zero)
    update(view, in: context)
    return view
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? WorkflowChildren)?.show(self, in: context)
  }
}

private final class WorkflowChildren: NativeSlot {
  private var choice = DisclosureChoice.automatic
  private let rows = WorkflowRunRows(frame: .zero)
  private let more = NativeSlot(frame: .zero)
  private let toggle = NativeButton("", role: .link)
  private let group: NativeStack

  override init(frame: CGRect) {
    group = NativeStack.iconRow(
      NativeRule(.vertical, thickness: 2), fixed: 2,
      NativeStack.column(spacing: Theme.Spacing.extraSmall, [rows, more]), alignment: .fill)
    super.init(frame: frame)
    content = NativeStack.column(spacing: Theme.Spacing.extraSmall, [toggle, group])
  }

  func show(_ source: WorkflowDescendantsList, in context: NativeViewContext) {
    let runs = source.descendants
    let shown = choice.isOpen(byDefault: runs.startsOpen)
    toggle.setTitle(runs.label)
    toggle.setSymbol(shown ? "chevron.down" : "chevron.forward")
    toggle.configureAccessibility(
      id: "workflow-run-descendants-\(source.run.id)", label: runs.label,
      value: shown ? "Expanded" : "Collapsed")
    toggle.isEnabled = context.isEnabled
    toggle.styleDisclosureLink(font: context.font(.caption1), rtl: context.isRightToLeft)
    toggle.onPress = { [weak self] in
      self?.choice = shown ? .closed : .open
      self?.show(source, in: context)
    }
    group.isHidden = !shown
    if shown {
      rows.show(runs.rows, actions: source.actions, nested: true, in: context)
      more.display(
        runs.hasMore
          ? source.actions.loadMoreDescendants.map { load in
            context.loadMoreButton(
              "Show more", loading: runs.isLoadingMore,
              id: "workflow-run-descendants-more-\(source.run.id)", spinner: true
            ) { load(source.run.id) }
          } : nil)
    }
    invalidateMeasurement()
  }
}

enum DisclosureChoice: Hashable, Sendable {
  case automatic
  case open
  case closed
  func isOpen(byDefault: Bool) -> Bool { self == .automatic ? byDefault : self == .open }
}

struct WorkflowRunStrip {
  let run: WorkflowRunRowState
  let actions: WorkflowDetailActions
  private var strip: TaskProgressStrip {
    var perform: (@MainActor (String, TaskMenuAction) -> Void)?
    if let taskAction = actions.taskAction {
      let runID = run.id
      perform = { taskAction(runID, $0, $1) }
    }
    return TaskProgressStrip(
      segments: run.steps.map(TaskProgressSegment.init), prefix: "workflow-run-segment-\(run.id)",
      open: { actions.openTask?(run.sessionID, $0) }, perform: perform)
  }
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    strip.makeView(in: context)
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    strip.update(view, in: context)
  }
}

func workflowRunControls(
  run: WorkflowRunRowState, actions: WorkflowDetailActions, in context: NativeViewContext
) -> NativeView {
  let controlBtn: NativeView? = run.control.map { control in
    if control == .stopping {
      return NativeStack.row(
        spacing: Theme.Spacing.tiny, [NativeSpinner(size: .mini), context.formDetail("Stopping…")]
      ).named("workflow-run-stopping-\(run.id)")
    }
    let stop = control == .stop
    return context.button(
      stop ? "Stop" : "Continue the plan", symbol: stop ? "stop.fill" : "play.fill",
      iconOnly: true, id: "workflow-run-\(stop ? "stop" : "continue")-\(run.id)",
      enabled: !run.isActing
    ) { actions.runControl?(run.id, control) }
  }
  let workflowBtn = run.workflowLinkID.flatMap { workflowID in
    actions.openWorkflow.map { open in
      context.button(
        "Open the workflow", symbol: "flowchart", iconOnly: true,
        id: "workflow-run-workflow-\(run.id)"
      ) { open(workflowID) }
    }
  }
  let line = NativeStack.row(spacing: Theme.Spacing.extraSmall, [controlBtn, workflowBtn])
  if let graph = run.graph, !graph.steps.isEmpty {
    line.append(
      context.button(
        "View this run on the graph", symbol: "arrow.up.left.and.arrow.down.right",
        iconOnly: true, id: "workflow-run-graph-\(run.id)"
      ) { [weak line] in
        var anchor = context
        anchor.presentationAnchor = line
        anchor.presentSheet(run.title, size: CGSize(width: 720, height: 580), showsDone: false) {
          sheet in
          let summary =
            ([TaskTimes.stamp(run.startedAt, now: .now)] + [run.stateLabel].filter { !$0.isEmpty })
            .joined(separator: " · ")
          let done = NativeButton("Done", role: .cancel, pressed: sheet.dismiss)
          done.isEnabled = sheet.isEnabled
          let header = NativeStack.spread(
            NativeStack.column(
              spacing: Theme.Spacing.tiny,
              [sheet.text(run.title, style: .headline), sheet.formDetail(summary)]),
            [
              actions.openSession.map { open in
                sheet.button("Open Session", id: "workflow-run-graph-open-session") {
                  sheet.dismiss()
                  open(run.sessionID)
                }
              },
              done,
            ])
          let stack = NativeStack.column(
            spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large), [header])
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
