#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacAgentGraph: NSViewRepresentable {
    let state: AgentTreeState
    let zoom: CGFloat
    let open: (@MainActor (String) -> Void)?

    func makeNSView(context: Context) -> AgentGraphScrollView { AgentGraphScrollView() }

    func updateNSView(_ view: AgentGraphScrollView, context: Context) {
      view.graph.show(state, zoom: zoom, open: open, environment: context.environment)
    }
  }

  final class AgentGraphScrollView: NSScrollView {
    let graph = AgentGraphDocument()

    init() {
      super.init(frame: .zero)
      drawsBackground = false
      hasHorizontalScroller = true
      hasVerticalScroller = true
      autohidesScrollers = true
      documentView = graph
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
      super.reflectScrolledClipView(clipView)
      graph.updateVisibleActivity()
    }
  }

  final class AgentGraphDocument: NSView {
    private var nodes: [AgentTreeNode] = []
    private var cards: [String: AgentGraphButton] = [:]
    private var animating: [AgentGraphButton] = []
    private var logicalSize: CGSize = .zero
    private var zoom: CGFloat = 0
    private var currentID: String?
    private var style: AgentGraphCardStyle?
    private var open: (@MainActor (String) -> Void)?

    override var isFlipped: Bool { true }

    func show(
      _ state: AgentTreeState, zoom: CGFloat, open: (@MainActor (String) -> Void)?,
      environment: EnvironmentValues
    ) {
      let nextStyle = AgentGraphCardStyle(environment)
      let canOpen = self.open != nil
      self.open = open
      let changed = nodes != state.nodes
      let topologyChanged =
        changed
        && !nodes.elementsEqual(state.nodes) {
          $0.id == $1.id && $0.parentID == $1.parentID
        }
      if topologyChanged { placeCards(state.nodes) }
      if zoom != self.zoom || topologyChanged {
        self.zoom = zoom
        setFrameSize(NSSize(width: logicalSize.width * zoom, height: logicalSize.height * zoom))
        setBoundsSize(logicalSize)
      }
      if changed || currentID != state.currentID || style != nextStyle || canOpen != (open != nil) {
        let redrawEdges =
          topologyChanged
          || !nodes.elementsEqual(state.nodes) {
            ($0.activity == .working) == ($1.activity == .working)
          }
        nodes = state.nodes
        currentID = state.currentID
        style = nextStyle
        updateCards(state, style: nextStyle)
        if redrawEdges { needsDisplay = true }
      }
      updateVisibleActivity()
    }

    private func placeCards(_ nodes: [AgentTreeNode]) {
      let layout = AgentTreeLayout.layout(nodes)
      let padding = AgentTreeGraph.padding
      let size = AgentTreeLayout.nodeSize
      logicalSize = NSSize(
        width: layout.size.width + 2 * padding, height: layout.size.height + 2 * padding)
      for (id, button) in cards where layout.centers[id] == nil {
        button.removeFromSuperview()
        cards.removeValue(forKey: id)
      }
      for node in nodes {
        guard let center = layout.centers[node.id] else { continue }
        let button = cards[node.id] ?? AgentGraphButton()
        if cards[node.id] == nil {
          cards[node.id] = button
          button.target = self
          button.action = #selector(openAgent)
          addSubview(button)
        }
        button.frame = NSRect(
          x: center.x + padding - size.width / 2, y: center.y + padding - size.height / 2,
          width: size.width, height: size.height)
      }
    }

    private func updateCards(_ state: AgentTreeState, style: AgentGraphCardStyle) {
      animating.removeAll(keepingCapacity: true)
      for node in state.nodes {
        guard let button = cards[node.id] else { continue }
        button.show(node, current: node.id == state.currentID, canOpen: open != nil, style: style)
        if button.showsActivity { animating.append(button) }
      }
    }

    func updateVisibleActivity() {
      let visible = visibleRect
      for button in animating { button.setSpinning(visible.intersects(button.frame)) }
    }

    @objc private func openAgent(_ sender: AgentGraphButton) {
      guard let id = sender.node?.id, id != currentID else { return }
      open?(id)
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      for node in nodes {
        guard let parent = node.parentID, let from = cards[parent]?.frame,
          let to = cards[node.id]?.frame
        else { continue }
        let start = NSPoint(x: from.midX, y: from.maxY)
        let end = NSPoint(x: to.midX, y: to.minY)
        let extent = NSRect(
          x: min(start.x, end.x), y: start.y, width: abs(start.x - end.x), height: end.y - start.y)
        guard extent.insetBy(dx: -1, dy: -1).intersects(dirtyRect) else { continue }
        let middle = (start.y + end.y) / 2
        let path = NSBezierPath()
        path.move(to: start)
        path.curve(
          to: end, controlPoint1: NSPoint(x: start.x, y: middle),
          controlPoint2: NSPoint(x: end.x, y: middle))
        NSColor.secondaryLabelColor.withAlphaComponent(node.activity == .working ? 0.6 : 0.3)
          .setStroke()
        path.lineWidth = 1.5
        path.stroke()
      }
    }
  }
#endif
