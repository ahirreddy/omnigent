import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A workflow's steps top to bottom by dependency (web `WorkflowStepsGraph`): steps that can run
/// at once share a row, each box shows its number, name and a line of its description, and arrows
/// join a step to those that wait for it. In a run, each box takes its state's glyph and tint, and
/// its menu offers the task's action. A box shows the whole step in a popover.
struct WorkflowStepsGraph {
  let graph: WorkflowGraphState
  var perform: (@MainActor (WorkflowStepState, TaskAction) -> Void)?

  #if os(macOS)
    static let nodeWidth: CGFloat = 240
  #else
    static let nodeWidth: CGFloat = 220
  #endif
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

/// Where each row and box sits: rows as tall as their tallest box.
private struct GraphLayout {
  let rowTops: [CGFloat]
  let rowHeights: [CGFloat]
  let width: CGFloat
  let height: CGFloat

  init(graph: WorkflowGraphState) {
    var heights = Array(repeating: WorkflowStepsGraph.nameHeight, count: max(graph.rows, 1))
    for step in graph.steps where step.goalPreview?.isEmpty == false {
      if heights.indices.contains(step.row) { heights[step.row] = WorkflowStepsGraph.goalHeight }
    }
    var tops: [CGFloat] = []
    var next: CGFloat = 0
    for height in heights {
      tops.append(next)
      next += height + WorkflowStepsGraph.rowGap
    }
    rowTops = tops
    rowHeights = heights
    let columns = CGFloat(max(graph.columns, 1))
    width =
      columns * WorkflowStepsGraph.nodeWidth + (columns - 1) * WorkflowStepsGraph.columnGap
    height = max(0, next - WorkflowStepsGraph.rowGap)
  }

  func x(_ step: WorkflowStepState) -> CGFloat {
    CGFloat(step.halfColumn) * (WorkflowStepsGraph.nodeWidth + WorkflowStepsGraph.columnGap) / 2
  }

  func y(ofRow row: Int) -> CGFloat { rowTops.indices.contains(row) ? rowTops[row] : 0 }

  func height(ofRow row: Int) -> CGFloat {
    rowHeights.indices.contains(row) ? rowHeights[row] : WorkflowStepsGraph.nameHeight
  }
}

/// The document scrolls in two directions. Edges use the same layout and origin as the buttons.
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
    #if os(macOS)
      document.wantsLayer = true
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.hasHorizontalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = document
      canvas.wantsLayer = true
      wantsLayer = true
      let surface = layer
      let drawing = canvas.layer
    #else
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.addSubview(document)
      let drawing: CALayer? = canvas.layer
      let surface: CALayer? = layer
    #endif
    surface?.cornerRadius = AutomationStyle.cardRadius
    surface?.borderWidth = 0.5
    surface?.masksToBounds = true
    for shape in [edges, running, heads] {
      drawing?.addSublayer(shape)
      shape.fillColor = nil
      shape.lineWidth = 1.5
    }
    running.lineDashPattern = [4, 3]
  }

  func show(_ source: WorkflowStepsGraph, in context: NativeViewContext) {
    let layout = GraphLayout(graph: source.graph)
    extent = CGSize(width: layout.width, height: layout.height)
    let tint = NativeColor.secondaryText.resolved(in: context)
    #if os(macOS)
      layer?.backgroundColor = tint.withAlphaComponent(0.06).cgColor
      layer?.borderColor = tint.withAlphaComponent(0.24).cgColor
    #else
      layer.backgroundColor = tint.withAlphaComponent(0.06).cgColor
      layer.borderColor = tint.withAlphaComponent(0.24).cgColor
    #endif
    running.strokeColor = context.controlAccent.cgColor
    edges.strokeColor = tint.withAlphaComponent(0.55).cgColor
    heads.fillColor = tint.withAlphaComponent(0.7).cgColor
    let previous = nodes
    nodes.removeAll(keepingCapacity: true)
    for step in source.graph.steps where nodes[step.id] == nil {
      let node = previous[step.id] ?? WorkflowNode(frame: .zero)
      if previous[step.id] == nil { canvas.addSubview(node) }
      nodes[step.id] = node
      node.show(step, source: source, in: context)
      let origin = layout.x(step)
      let width = WorkflowStepsGraph.nodeWidth
      node.place(
        in: CGRect(
          x: context.isRightToLeft ? layout.width - origin - width : origin,
          y: layout.y(ofRow: step.row), width: width, height: layout.height(ofRow: step.row)))
    }
    for (id, node) in previous where nodes[id] == nil { node.removeFromSuperview() }
    drawEdges(source.graph)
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
    edges.path = standard
    running.path = active
    heads.path = arrows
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
    #if os(iOS)
      scroll.contentSize = size
    #endif
    document.place(in: CGRect(origin: .zero, size: size))
    canvas.place(
      in: CGRect(origin: CGPoint(x: (size.width - extent.width) / 2, y: margin), size: extent))
  }
}

private final class WorkflowNode: NativeLayoutView {
  private let border = CAShapeLayer()
  private var detail: PressableContent?
  private var options: ContentAction?
  private(set) var running = false
  #if os(macOS)
    private let popover = NSPopover()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      layer?.addSublayer(border)
      layer?.cornerRadius = 8
    #else
      layer.addSublayer(border)
      layer.cornerRadius = 8
    #endif
    border.fillColor = nil
  }

  func show(_ step: WorkflowStepState, source: WorkflowStepsGraph, in context: NativeViewContext) {
    let total = source.graph.steps.count
    running = step.state == .running
    let state = step.state ?? .waiting
    style(state, in: context)
    let text = NativeStack(spacing: Theme.Spacing.tiny)
    text.append(contentLabel(step.name, font: context.font(.callout, weight: .medium), lines: 2))
    if let preview = step.goalPreview, !preview.isEmpty {
      text.append(
        contentLabel(preview, font: context.font(.caption1), color: .secondaryText, lines: 2))
    }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      alignment: .start)
    row.append(TaskGlyph(state: state, number: step.number).makeView(in: context))
    row.append(text, share: 1)
    let label = "Task \(step.number) of \(total): \(step.name)"
    let link = detail ?? PressableContent(row, label: label, in: context) {}
    if detail == nil { addSubview(link) }
    detail = link
    link.content = row
    link.button.invoke = { [weak self] in self?.present(step, total: total, in: context) }
    link.button.isEnabled = context.isEnabled
    link.button.explain(step.name)
    link.button.identify("workflow-step-\(step.id)")
    link.button.describeContent(label)
    let value = step.state.map(WorkflowStepsGraph.stateLabel) ?? ""
    #if os(macOS)
      link.button.setAccessibilityValue(value)
    #else
      link.button.accessibilityValue = value
    #endif
    options?.removeFromSuperview()
    options = nil
    if let action = step.action, let perform = source.perform {
      let menu = contentMenu("Actions for \(step.name)", in: context) {
        [
          .action(
            .init(title: action.title, symbol: TaskStyle.symbol(action.kind)) {
              perform(step, action.kind)
            })
        ]
      }
      options = menu
      addSubview(menu)
    }
    requestLayout()
  }

  private func style(_ state: StepState, in context: NativeViewContext) {
    let color = TaskStyle.segment(state).resolve(in: context)
    let fill =
      state == .waiting || state == .ready
      ? ThemeColor.surface.resolve(in: context)
      : color.withAlphaComponent(0.08)
    #if os(macOS)
      layer?.backgroundColor = fill.cgColor
    #else
      backgroundColor = fill
    #endif
    border.strokeColor =
      state == .waiting
      ? NativeColor.secondaryText.withAlphaComponent(0.3).cgColor
      : color.withAlphaComponent(0.7).cgColor
    border.lineWidth = running ? 1.5 : 1
    border.lineDashPattern = state == .stopped ? [3, 2] : nil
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
    let body = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large))
    body.append(
      contentLabel(
        "Task \(step.number) of \(total)", font: context.font(.caption1), color: .secondaryText))
    body.append(contentLabel(step.name, font: context.font(.headline)))
    if let state = step.state {
      body.append(
        contentLabel(
          WorkflowStepsGraph.stateLabel(state),
          font: context.font(.caption1, weight: .medium),
          color: TaskStyle.tint(state).resolve(in: context)))
    }
    if let goal = step.goal, !goal.isEmpty {
      body.append(StepDescription(text: goal).makeView(in: context))
    }
    let scroll = NativeScrollPane(content: body, maximumHeight: 420).named("workflow-step-detail")
    let size = CGSize(width: 340, height: scroll.preferredSize(in: .init(width: 340)).height)
    #if os(macOS)
      let controller = NSViewController()
      controller.view = scroll
      popover.contentViewController = controller
      popover.contentSize = size
      popover.behavior = .transient
      popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    #else
      let controller = UIViewController()
      controller.view = scroll
      controller.view.backgroundColor = .systemBackground
      controller.modalPresentationStyle = .popover
      controller.preferredContentSize = size
      controller.popoverPresentationController?.sourceView = self
      controller.popoverPresentationController?.sourceRect = bounds
      containingController?.present(controller, animated: !context.accessibilityReduceMotion)
    #endif
  }
}

/// Node frames belong to the graph layout.
private final class GraphCanvas: NativeView {
  #if os(macOS)
    override var isFlipped: Bool { true }
  #endif
}

// MARK: - WorkflowRunRowView

struct WorkflowRunsSection {
  let runs: WorkflowSectionLoad<WorkflowRunRowState>
  let hasMore: Bool
  let isLoadingMore: Bool
  let actions: WorkflowDetailActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = WorkflowRunSectionContent(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? WorkflowRunSectionContent)?.show(self, in: context)
  }
}

private final class WorkflowRunSectionContent: NativeSlot {
  private let rows = WorkflowRunRows(frame: .zero)
  private let list = NativeSlot(frame: .zero)
  private let more = NativeSlot(frame: .zero)

  func show(_ source: WorkflowRunsSection, in context: NativeViewContext) {
    if content == nil {
      let heading = contentLabel("Runs", font: context.font(.headline))
      #if os(macOS)
        heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      #else
        heading.accessibilityTraits.insert(.header)
      #endif
      content = NativeStack(spacing: Theme.Spacing.small, views: [heading, list, more])
    }
    more.content = nil
    switch source.runs {
    case .loading:
      list.content = AutomationLoadingRow(
        title: "Loading runs…", verticalPadding: Theme.Spacing.medium
      )
      .makeView(in: context)
    case .failed:
      list.content = contentLabel(
        "Couldn’t load runs.", font: context.font(.body), color: .secondaryText
      )
      .named("workflow-runs-error")
    case .loaded(let runs) where runs.isEmpty && !source.hasMore:
      list.content = contentLabel("No runs yet.", font: context.font(.body), color: .secondaryText)
        .named("workflow-runs-empty")
    case .loaded(let runs):
      rows.show(runs, actions: source.actions, nested: false, in: context)
      list.content = rows.named("workflow-runs")
      if source.hasMore, let load = source.actions.loadMoreRuns {
        let button = ContentAction(
          source.isLoadingMore ? "Loading…" : "Load more", in: context, action: load)
        button.isEnabled = context.isEnabled && !source.isLoadingMore
        more.content = button.named("workflow-runs-more")
      }
    }
    more.isHidden = more.content == nil
    invalidateMeasurement()
  }
}

/// Reuse visible controls by run id on a live status update or paged append.
private final class WorkflowRunRows: NativeSlot {
  private let list = NativeStack(spacing: Theme.Spacing.extraSmall)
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
    order = ids
    content = list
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
  private var since: Date?
  private var hoverColor = NativeColor.clear

  override init(frame: CGRect) {
    super.init(frame: frame)
    let summary = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    summary.append(stamp)
    summary.append(state, share: 1)
    summary.append(archived)
    let column = NativeStack(
      spacing: Theme.Spacing.tiny, views: [link, summary, starter, strip, nestedRuns])
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(Theme.Spacing.small), alignment: .start)
    line.append(icon)
    line.append(column, share: 1)
    line.append(controls)
    content = line
    NotificationCenter.default.addObserver(
      self, selector: #selector(updateStamp), name: .NSCalendarDayChanged, object: nil)
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = Theme.Radius.medium
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
          owner: self, userInfo: nil))
    #else
      layer.cornerRadius = Theme.Radius.medium
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
    #endif
  }

  #if os(macOS)
    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = hoverColor.cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
  #else
    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
      backgroundColor = gesture.state == .began || gesture.state == .changed ? hoverColor : .clear
    }
  #endif

  @objc private func updateStamp() {
    if let since {
      stamp.setContent(TaskTimes.stamp(since, now: .now))
      invalidateMeasurement()
    }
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
    starter.isHidden = run.startedBy == nil
    if let person = run.startedBy {
      let label = "Started by \(person.title)"
      let row = contentCaption(label, symbol: "arrow.turn.left.up", in: context)
      let action = PressableContent(row, label: label, in: context) {
        actions.openSession?(person.sessionID)
      }
      action.button.explain("Open the session that started this run")
      action.button.identify("workflow-run-started-by-\(run.id)")
      starter.content = action
    }
    strip.isHidden = run.steps.isEmpty
    if !run.steps.isEmpty {
      let progress = WorkflowRunStrip(run: run, actions: actions)
      if let view = strip.content {
        progress.update(view, in: context)
      } else {
        strip.content = progress.makeView(in: context)
      }
    }
    nestedRuns.isHidden = nested || run.descendants == nil
    if !nested, let descendants = run.descendants {
      let children = WorkflowDescendantsList(run: run, descendants: descendants, actions: actions)
      if let view = nestedRuns.content {
        children.update(view, in: context)
      } else {
        nestedRuns.content = children.makeView(in: context)
      }
    }
    controls.content = WorkflowRunControls(run: run, actions: actions).makeView(in: context)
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
  private let toggle = ContentAction("", in: .init()) {}
  private let group = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .fill)

  override init(frame: CGRect) {
    super.init(frame: frame)
    group.append(contentDivider(vertical: true), fixed: 2)
    group.append(NativeStack(spacing: Theme.Spacing.extraSmall, views: [rows, more]), share: 1)
    content = NativeStack(spacing: Theme.Spacing.extraSmall, views: [toggle, group])
  }

  func show(_ source: WorkflowDescendantsList, in context: NativeViewContext) {
    let runs = source.descendants
    let shown = choice.isOpen(byDefault: runs.startsOpen)
    let value = shown ? "Expanded" : "Collapsed"
    let icon = shown ? "chevron.down" : "chevron.forward"
    toggle.identify("workflow-run-descendants-\(source.run.id)")
    toggle.describeContent(runs.label)
    toggle.isEnabled = context.isEnabled
    #if os(macOS)
      toggle.alignment = context.isRightToLeft ? .right : .left
      toggle.title = runs.label
      toggle.font = context.font(.caption1)
      toggle.imagePosition = .imageLeading
      toggle.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      toggle.contentTintColor = .secondaryLabelColor
      toggle.setAccessibilityValue(value)
    #else
      toggle.contentHorizontalAlignment = .leading
      toggle.configuration?.title = runs.label
      toggle.configuration?.image = UIImage(systemName: icon)
      toggle.accessibilityValue = value
      toggle.tintColor = .secondaryLabel
    #endif
    toggle.invoke = { [weak self] in
      self?.choice = shown ? .closed : .open
      self?.show(source, in: context)
    }
    group.isHidden = !shown
    if shown {
      rows.show(runs.rows, actions: source.actions, nested: true, in: context)
      if runs.hasMore, let load = source.actions.loadMoreDescendants {
        let button = ContentAction("Show more", in: context) { load(source.run.id) }
        button.isEnabled = context.isEnabled && !runs.isLoadingMore
        let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
        if runs.isLoadingMore { line.append(inspectorSpinner(compact: true)) }
        line.append(button.named("workflow-run-descendants-more-\(source.run.id)"))
        more.content = line
      } else {
        more.content = nil
      }
      more.isHidden = more.content == nil
    }
    invalidateMeasurement()
  }
}

/// Whether a list the user can fold is open: as the data says until the user chooses.
enum DisclosureChoice: Hashable, Sendable {
  /// It follows its default.
  case automatic
  /// The user opened it.
  case open
  /// The user closed it.
  case closed

  /// Whether it shows, given what it would do by itself.
  func isOpen(byDefault: Bool) -> Bool {
    switch self {
    case .automatic: byDefault
    case .open: true
    case .closed: false
    }
  }
}

// MARK: - WorkflowRunControls

struct WorkflowRunStrip {
  let run: WorkflowRunRowState
  let actions: WorkflowDetailActions

  private var strip: TaskProgressStrip {
    TaskProgressStrip(
      segments: run.steps.map(TaskProgressSegment.init), prefix: "workflow-run-segment-\(run.id)",
      open: { actions.openTask?(run.sessionID, $0) },
      perform: actions.taskAction.map { perform in { id, kind in perform(run.id, id, kind) } })
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    strip.makeView(in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    strip.update(view, in: context)
  }
}

struct WorkflowRunControls {
  let run: WorkflowRunRowState
  let actions: WorkflowDetailActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    if let control = run.control { line.append(runControl(control, in: context)) }
    if let workflowID = run.workflowLinkID, let open = actions.openWorkflow {
      let link = ContentAction(
        "Open the workflow", symbol: "flowchart", iconOnly: true,
        in: context
      ) { open(workflowID) }
      line.append(link.named("workflow-run-workflow-\(run.id)"))
    }
    if let graph = run.graph, !graph.steps.isEmpty {
      let zoom = ContentAction(
        "View this run on the graph", symbol: "arrow.up.left.and.arrow.down.right",
        iconOnly: true, in: context
      ) { [weak line] in
        var anchor = context
        anchor.presentationAnchor = line
        anchor.presentSheet(
          run.title, size: CGSize(width: 720, height: 580), showsDone: false
        ) { sheet in
          graphSheet(graph, in: sheet)
        }
      }
      line.append(zoom.named("workflow-run-graph-\(run.id)"))
    }
    return line
  }

  private func runControl(_ control: WorkflowRunControl, in context: NativeViewContext)
    -> NativeView
  {
    if control == .stopping {
      return NativeStack(
        .horizontal, spacing: Theme.Spacing.tiny,
        views: [
          inspectorSpinner(compact: true),
          contentLabel("Stopping…", font: context.font(.caption1), color: .secondaryText),
        ]
      )
      .named("workflow-run-stopping-\(run.id)")
    }
    let stop = control == .stop
    let button = ContentAction(
      stop ? "Stop" : "Continue the plan", symbol: stop ? "stop.fill" : "play.fill",
      iconOnly: true, in: context
    ) { actions.runControl?(run.id, control) }
    button.isEnabled = !run.isActing && context.isEnabled
    return button.named("workflow-run-\(stop ? "stop" : "continue")-\(run.id)")
  }

  private func graphSheet(_ graph: WorkflowGraphState, in context: NativeViewContext) -> NativeView
  {
    let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let title = NativeStack(spacing: Theme.Spacing.tiny)
    title.append(contentLabel(run.title, font: context.font(.headline)))
    let summary =
      ([TaskTimes.stamp(run.startedAt, now: .now)] + [run.stateLabel].filter { !$0.isEmpty })
      .joined(separator: " · ")
    title.append(contentLabel(summary, font: context.font(.caption1), color: .secondaryText))
    header.append(title, share: 1)
    if let open = actions.openSession {
      let link = ContentAction("Open Session", in: context) {
        context.dismiss()
        open(run.sessionID)
      }
      header.append(link.named("workflow-run-graph-open-session"))
    }
    let done = ContentAction("Done", in: context, action: context.dismiss)
    #if os(macOS)
      done.keyEquivalent = "\u{1b}"
    #endif
    header.append(done)
    stack.append(header)
    let steps = WorkflowStepsGraph(graph: graph) { step, action in
      actions.taskAction?(run.id, step.id, action)
    }
    stack.append(steps.makeView(in: context), share: 1)
    return stack.named("workflow-run-graph-sheet")
  }
}
