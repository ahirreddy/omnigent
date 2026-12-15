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
  var perform: (@MainActor (WorkflowStepState, TaskMenuAction) -> Void)?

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

  static func stateLabel(_ state: TaskState) -> String {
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

  private func style(_ state: TaskState, in context: NativeViewContext) {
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
