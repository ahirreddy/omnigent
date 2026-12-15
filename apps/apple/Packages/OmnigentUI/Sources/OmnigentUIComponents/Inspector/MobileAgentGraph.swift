#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileAgentGraph: NativeControlConfiguration {
    let state: AgentTreeState
    let open: (@MainActor (String) -> Void)?

    typealias Coordinator = Void
    typealias Control = MobileAgentGraphView
    func makeControl(context: Context) -> MobileAgentGraphView { MobileAgentGraphView() }

    func refresh(_ view: MobileAgentGraphView, context: Context) {
      view.show(state, style: AgentGraphCardStyle(context.environment), open: open)
    }
  }

  final class MobileAgentGraphView: UIView, UIScrollViewDelegate {
    let scroll = UIScrollView()
    private let canvas = UIView()
    private let connectors = AgentGraphConnectors()
    private let zoomControls = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private var cards: [String: MobileGraphButton] = [:]
    private var visible: [String: MobileGraphFace] = [:]
    private var spare: [MobileGraphFace] = []
    private var geometry = AgentGraphGeometry([])
    private var state: AgentTreeState?
    private var style: AgentGraphCardStyle?
    private var open: (@MainActor (String) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      accessibilityLabel = "Agents graph"
      accessibilityContainerType = .semanticGroup
      scroll.delegate = self
      scroll.minimumZoomScale = AgentGraphGeometry.Zoom.minimum
      scroll.maximumZoomScale = AgentGraphGeometry.Zoom.maximum
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.addSubview(canvas)
      addSubview(scroll)
      connectors.isUserInteractionEnabled = false
      connectors.isAccessibilityElement = false
      connectors.isOpaque = false
      canvas.addSubview(connectors)
      configureZoom()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configureZoom() {
      let stack = UIStackView()
      stack.axis = .vertical
      stack.distribution = .fillEqually
      stack.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      zoomControls.contentView.addSubview(stack)
      zoomControls.layer.cornerRadius = Theme.Radius.small
      zoomControls.clipsToBounds = true
      addSubview(zoomControls)
      func add(_ title: String, _ symbol: String, change: @escaping (CGFloat) -> CGFloat) {
        let button = UIButton(
          type: .system,
          primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            scroll.setZoomScale(change(scroll.zoomScale), animated: false)
          })
        button.setImage(UIImage(systemName: symbol), for: .normal)
        button.tintColor = .secondaryLabel
        button.accessibilityLabel = title
        stack.addArrangedSubview(button)
      }
      add("Zoom in", "plus.magnifyingglass", change: AgentGraphGeometry.Zoom.larger)
      add("Zoom out", "minus.magnifyingglass", change: AgentGraphGeometry.Zoom.smaller)
      add("Actual size", "1.magnifyingglass") { _ in 1 }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      scroll.frame = bounds
      let safe = bounds.inset(by: safeAreaInsets)
      let width: CGFloat = 44
      let inset = Theme.Spacing.small
      let left = effectiveUserInterfaceLayoutDirection == .rightToLeft
      zoomControls.frame = CGRect(
        x: left ? safe.minX + inset : safe.maxX - width - inset,
        y: safe.maxY - 3 * width - inset, width: width, height: 3 * width)
      updateVisible()
    }

    func show(
      _ state: AgentTreeState, style: AgentGraphCardStyle, open: (@MainActor (String) -> Void)?
    ) {
      let actionChanged = (self.open != nil) != (open != nil)
      self.open = open
      guard state != self.state || style != self.style || actionChanged else { return }
      let topologyChanged =
        self.state.map { !AgentGraphGeometry.sameTopology($0.nodes, state.nodes) } ?? true
      let edgesChanged =
        topologyChanged
        || self.state?.nodes.elementsEqual(state.nodes) {
          ($0.activity == .working) == ($1.activity == .working)
        } != true
      self.state = state
      self.style = style
      if topologyChanged { placeCards(state.nodes) }
      for node in state.nodes {
        cards[node.id]?.update(node, current: state.currentID == node.id, canOpen: open != nil)
      }
      connectors.nodes = state.nodes
      if edgesChanged { connectors.setNeedsDisplay() }
      updateVisible()
    }

    private func placeCards(_ nodes: [AgentTreeNode]) {
      geometry = AgentGraphGeometry(nodes)
      connectors.geometry = geometry
      for (id, card) in cards where geometry.frames[id] == nil {
        recycle(id)
        card.removeFromSuperview()
        cards.removeValue(forKey: id)
      }
      for node in nodes {
        guard let frame = geometry.frames[node.id] else { continue }
        let button = cards[node.id] ?? MobileGraphButton()
        if cards[node.id] == nil {
          button.addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
          button.reveal = { [weak self, weak button] in
            guard let self, let button else { return }
            scroll.scrollRectToVisible(button.convert(button.bounds, to: scroll), animated: false)
          }
          cards[node.id] = button
          canvas.addSubview(button)
        }
        button.frame = frame
      }
      canvas.bounds.size = geometry.size
      let size = CGSize(
        width: geometry.size.width * scroll.zoomScale,
        height: geometry.size.height * scroll.zoomScale)
      canvas.center = CGPoint(x: size.width / 2, y: size.height / 2)
      scroll.contentSize = size
    }

    @objc private func activate(_ sender: MobileGraphButton) {
      if let id = sender.node?.id { open?(id) }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateVisible() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { updateVisible() }

    private func updateVisible() {
      guard let style else { return }
      let viewport = scroll.convert(scroll.bounds, to: canvas).intersection(canvas.bounds)
      guard !viewport.isNull else { return }
      if connectors.frame != viewport {
        connectors.frame = viewport
        connectors.bounds = viewport
        connectors.setNeedsDisplay()
      }
      for id in visible.keys where cards[id]?.frame.intersects(viewport) != true { recycle(id) }
      for (id, button) in cards where button.frame.intersects(viewport) {
        guard let node = button.node else { continue }
        let face = visible[id] ?? spare.popLast() ?? MobileGraphFace()
        if visible[id] == nil {
          visible[id] = face
          face.frame = button.bounds
          button.addSubview(face)
        }
        face.show(node, current: button.isSelected, enabled: button.isEnabled, style: style)
      }
    }

    private func recycle(_ id: String) {
      guard let face = visible.removeValue(forKey: id) else { return }
      face.removeFromSuperview()
      face.stopActivity()
      spare.append(face)
    }
  }

  private final class AgentGraphConnectors: UIView {
    var geometry = AgentGraphGeometry([])
    var nodes: [AgentTreeNode] = []

    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      geometry.drawEdges(
        in: context, dirtyRect: rect, nodes: nodes, color: UIColor.secondaryLabel.cgColor)
    }
  }

  final class MobileGraphButton: UIButton {
    private(set) var node: AgentTreeNode?
    var reveal: (() -> Void)?

    func update(_ node: AgentTreeNode, current: Bool, canOpen: Bool) {
      guard self.node != node || isSelected != current || isEnabled != canOpen else { return }
      self.node = node
      isSelected = current
      isEnabled = canOpen
      isAccessibilityElement = true
      accessibilityIdentifier = "agent-graph.\(node.id)"
      accessibilityLabel = node.accessibilityLabel
      accessibilityValue = node.rowAccessibilityValue
      accessibilityHint = node.statusHelp
    }

    override func accessibilityActivate() -> Bool {
      guard isEnabled else { return false }
      sendActions(for: .primaryActionTriggered)
      return true
    }

    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      reveal?()
    }
  }
#endif
