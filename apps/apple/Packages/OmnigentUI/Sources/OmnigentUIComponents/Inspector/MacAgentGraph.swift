#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacAgentGraph: NativeControlConfiguration {
    let state: AgentTreeState
    let zoom: CGFloat
    let open: (@MainActor (String) -> Void)?

    typealias Coordinator = Void
    typealias Control = AgentGraphScrollView
    func makeControl(context: Context) -> AgentGraphScrollView { AgentGraphScrollView() }

    func refresh(_ view: AgentGraphScrollView, context: Context) {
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
    private var geometry = AgentGraphGeometry([])
    private var zoom: CGFloat = 0
    private var currentID: String?
    private var style: AgentGraphCardStyle?
    private var open: (@MainActor (String) -> Void)?

    override var isFlipped: Bool { true }

    func show(
      _ state: AgentTreeState, zoom: CGFloat, open: (@MainActor (String) -> Void)?,
      environment: NativeViewContext
    ) {
      let nextStyle = AgentGraphCardStyle(environment)
      let canOpen = self.open != nil
      self.open = open
      let changed = nodes != state.nodes
      let topologyChanged = changed && !AgentGraphGeometry.sameTopology(nodes, state.nodes)
      if topologyChanged { placeCards(state.nodes) }
      if zoom != self.zoom || topologyChanged {
        self.zoom = zoom
        setFrameSize(NSSize(width: geometry.size.width * zoom, height: geometry.size.height * zoom))
        setBoundsSize(geometry.size)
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
      geometry = AgentGraphGeometry(nodes)
      for (id, button) in cards where geometry.frames[id] == nil {
        button.removeFromSuperview()
        cards.removeValue(forKey: id)
      }
      for node in nodes {
        guard let frame = geometry.frames[node.id] else { continue }
        let button = cards[node.id] ?? AgentGraphButton()
        if cards[node.id] == nil {
          cards[node.id] = button
          button.target = self
          button.action = #selector(openAgent)
          addSubview(button)
        }
        button.frame = frame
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
      guard let id = sender.node?.id else { return }
      open?(id)
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      geometry.drawEdges(
        in: context, dirtyRect: dirtyRect, nodes: nodes, color: NSColor.secondaryLabelColor.cgColor)
    }
  }
#endif
