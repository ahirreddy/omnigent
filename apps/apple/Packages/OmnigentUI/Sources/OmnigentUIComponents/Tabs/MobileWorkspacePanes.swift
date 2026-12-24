#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Taps and drops are observed on the parent so the content keeps normal touch handling.
  final class MobileWorkspacePaneView: NativeLayoutView {
    private let dividers = WorkspaceDividerLayer()
    private let tap = PaneTapRecognizer()
    private let highlight = UIView()
    private let caption = UILabel()
    private let fallbackTracker = TabDragTracker()
    private let observation = NativeObservation()
    private var markers: [TabPane: UIView] = [:]
    private var classic: TabSplitState?
    private var layout: TabSplitLayout?
    private var drop: PaneLayout<String>?
    private var actions: TabActions?
    private var focus: ((CGPoint) -> Void)?
    private var context = NativeViewContext()
    private var tracker: TabDragTracker { context.tabDragTracker ?? fallbackTracker }

    func observeInteractions(on parent: UIView) {
      tap.addTarget(self, action: #selector(tapped))
      parent.addGestureRecognizer(tap)
      parent.addInteraction(UIDropInteraction(delegate: self))
      addSubview(dividers)
      highlight.layer.cornerRadius = Theme.Radius.medium
      highlight.isUserInteractionEnabled = false
      highlight.isHidden = true
      highlight.addSubview(caption)
      addSubview(highlight)
      caption.textAlignment = .center
      caption.layer.cornerRadius = 15
      caption.clipsToBounds = true
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    @objc private func tapped() {
      if tap.state == .ended { focus?(tap.location(in: self)) }
    }

    struct Presentation {
      let dividers: WorkspacePaneDividers?
      let classic: TabSplitState?
      let drop: PaneLayout<String>?
      let actions: TabActions
    }

    func show(
      _ presentation: Presentation, in context: NativeViewContext,
      focus: @escaping (CGPoint) -> Void, cancel: @escaping () -> Void
    ) {
      let controls = presentation.dividers
      self.context = context
      drop = presentation.drop
      classic = presentation.classic
      actions = presentation.actions
      self.focus = focus
      let enabled = controls != nil && !context.isTabContentHidden
      if tap.isEnabled != enabled { tap.isEnabled = enabled }
      dividers.show(controls, in: context, cancel: cancel)
      if case .classic(let fraction, let hinge) = controls?.layout {
        layout = TabSplitLayout(width: bounds.width, fraction: fraction, hinge: hinge)
      } else {
        layout = nil
      }
      showMarkers()
      if context.tabDragTracker == nil {
        fallbackTracker.tileLayout = drop
        fallbackTracker.contentFrame = tabCoordinates
        fallbackTracker.isSplit = classic != nil
      }
      observation.observe { [weak self] in self?.showPreview() }
    }

    override func arrange(in rect: CGRect) {
      dividers.place(in: rect)
      showMarkers()
      showPreview()
    }

    private func showMarkers() {
      guard let layout, let classic else {
        for marker in markers.values { marker.removeFromSuperview() }
        markers.removeAll()
        return
      }
      for pane in TabPane.allCases {
        let marker = markers[pane] ?? UIView()
        if markers[pane] == nil {
          marker.isUserInteractionEnabled = false
          marker.isAccessibilityElement = true
          marker.accessibilityIdentifier = "tab-pane-\(pane.rawValue)"
          markers[pane] = marker
          addSubview(marker)
        }
        marker.accessibilityLabel =
          classic.focused == pane ? "\(pane.label) pane, focused" : "\(pane.label) pane"
        marker.place(in: layout.frame(of: pane, in: bounds))
      }
    }

    private func showPreview() {
      let color = ThemeColor.focus.resolve(in: context)
      if let tile = tracker.tileTarget {
        highlight.place(in: tile.highlight)
        highlight.backgroundColor = color.withAlphaComponent(0.18)
        highlight.layer.borderWidth = 0
        caption.isHidden = true
        highlight.identify(nil)
      } else if let pane = tracker.target {
        let frames = layout ?? TabSplitLayout(width: bounds.width, fraction: 0.5)
        let frame = frames.frame(of: pane, in: bounds)
        highlight.place(in: frame.insetBy(dx: 8, dy: 8))
        highlight.backgroundColor = color.withAlphaComponent(0.12)
        highlight.layer.borderColor = color.withAlphaComponent(0.6).cgColor
        highlight.layer.borderWidth = 2
        highlight.identify("tab-drop-\(pane.rawValue)")
        caption.isHidden = false
        caption.text = "\(pane.label) Pane"
        caption.font = context.font(.callout, weight: .medium)
        caption.backgroundColor = .secondarySystemBackground
        let width = min(highlight.bounds.width, ceil(caption.intrinsicContentSize.width) + 28)
        caption.place(
          in: CGRect(
            x: highlight.bounds.midX - width / 2, y: highlight.bounds.midY - 15, width: width,
            height: 30))
      } else {
        highlight.isHidden = true
        return
      }
      highlight.isHidden = context.isTabContentHidden
    }
  }

  extension MobileWorkspacePaneView: UIDropInteractionDelegate {
    private func source(_ session: any UIDropSession) -> String? {
      guard session.items.count == 1 else { return nil }
      return (session.items.first?.localObject as? TabReorderDrag)?.tab
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession)
      -> Bool
    {
      !context.isTabContentHidden && actions?.showInPane != nil && source(session) != nil
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      guard let key = source(session) else { return UIDropProposal(operation: .forbidden) }
      let point = session.location(in: self)
      let pane = TabPane.allCases.first { classic?.activeID($0) == key }
      tracker.update(id: key, pane: pane, location: convert(point, to: nil))
      return UIDropProposal(
        operation: drop != nil && tracker.tileTarget == nil ? .forbidden : .move)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) {
      tracker.end()
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession)
    {
      tracker.end()
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
      defer { tracker.end() }
      guard let key = source(session), let actions, let show = actions.showInPane else { return }
      let point = session.location(in: self)
      if let drop {
        _ = TabTileDrop.find(in: drop, size: bounds.size, at: point)?.perform(key, actions: actions)
      } else {
        show(key, point.x < bounds.midX ? .leading : .trailing)
      }
    }
  }

  // MARK: - MobileWorkspaceDividers

  struct MobileWorkspaceDividers: NativeControlConfiguration {
    let layout: WorkspaceDividerLayout
    let source: WorkspaceDividerLayout
    let drag: ([Int], Double) -> Void
    let commit: ([Int], Double) -> Void
    let cancel: () -> Void

    typealias Coordinator = Void
    typealias Control = MobileDividerOverlay
    func makeControl(context: Context) -> MobileDividerOverlay { MobileDividerOverlay() }

    func refresh(_ view: MobileDividerOverlay, context: Context) {
      let values = context.environment
      let color = ThemeColor.border.resolve(in: values)
      view.update(self, color: UIColor(cgColor: color.cgColor))
    }
  }

  final class MobileDividerOverlay: UIView {
    private var layout: WorkspaceDividerLayout?
    fileprivate var configuration: MobileWorkspaceDividers?
    private var placedBounds: CGRect?
    private var color = UIColor.separator
    private var grips: [[Int]: MobileDividerGrip] = [:]
    fileprivate weak var tracking: MobileDividerGrip?

    func update(_ next: MobileWorkspaceDividers, color: UIColor) {
      let sourceChanged = configuration?.source != next.source
      configuration = next
      if sourceChanged { tracking?.abandon() }
      let current = sourceChanged ? next.source : next.layout
      guard current != self.layout || color != self.color else { return }
      self.layout = current
      self.color = color
      placeGrips()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if bounds != placedBounds { placeGrips() }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    private func placeGrips() {
      guard let layout else { return }
      placedBounds = bounds
      let placements = layout.grips(in: bounds)
      let paths = Set(placements.map(\.divider.path))
      for path in grips.keys where !paths.contains(path) {
        grips.removeValue(forKey: path)?.removeFromSuperview()
      }
      for placement in placements {
        let path = placement.divider.path
        let grip = grips[path] ?? MobileDividerGrip()
        if grips[path] == nil {
          grips[path] = grip
          addSubview(grip)
        }
        grip.show(placement, color: color)
      }
      accessibilityElements = placements.compactMap { $0.isLocked ? nil : grips[$0.divider.path] }
    }
  }

  final class MobileDividerGrip: UIControl {
    private let line = UIView()
    private var placement: WorkspaceDividerGeometry?
    private var gesture: WorkspaceDividerDrag?
    private var overlay: MobileDividerOverlay? { superview as? MobileDividerOverlay }

    override init(frame: CGRect) {
      super.init(frame: frame)
      line.isUserInteractionEnabled = false
      addSubview(line)
      accessibilityTraits = .adjustable
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    fileprivate func show(_ next: WorkspaceDividerGeometry, color: UIColor) {
      line.backgroundColor = color
      guard placement != next else { return }
      placement = next
      frame = next.frame
      let thickness = TabSplitMetrics.divider
      line.frame =
        next.divider.axis == .columns
        ? CGRect(x: bounds.midX - thickness / 2, y: 0, width: thickness, height: bounds.height)
        : CGRect(x: 0, y: bounds.midY - thickness / 2, width: bounds.width, height: thickness)
      isAccessibilityElement = !next.isLocked
      isUserInteractionEnabled = !next.isLocked
      accessibilityIdentifier = next.isLocked ? nil : next.identifier
      accessibilityLabel = next.label
      accessibilityValue = next.value
      if next.isLocked { cancelDrag() }
    }

    func begin(at point: CGPoint) -> Bool {
      guard placement?.isLocked == false, let overlay, overlay.tracking == nil else { return false }
      gesture = .init(start: point)
      overlay.tracking = self
      return true
    }

    func move(to point: CGPoint) {
      guard let placement, let ratio = gesture?.move(to: point, in: placement) else { return }
      overlay?.configuration?.drag(placement.divider.path, ratio)
    }

    func end(at point: CGPoint) {
      let ratio = placement.flatMap { gesture?.finish(at: point, in: $0) }
      abandon()
      if let placement, let ratio { overlay?.configuration?.commit(placement.divider.path, ratio) }
    }

    fileprivate func abandon() {
      gesture = nil
      if overlay?.tracking === self { overlay?.tracking = nil }
    }

    func cancelDrag() {
      let previewed = gesture?.lastRatio != nil
      abandon()
      if previewed { overlay?.configuration?.cancel() }
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      begin(at: touch.location(in: overlay))
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      move(to: touch.location(in: overlay))
      return gesture != nil
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
      guard let touch else {
        cancelDrag()
        return
      }
      end(at: touch.location(in: overlay))
    }

    override func cancelTracking(with event: UIEvent?) { cancelDrag() }

    override func accessibilityIncrement() { adjust(.increment) }
    override func accessibilityDecrement() { adjust(.decrement) }

    private func adjust(_ direction: AdjustmentStep) {
      guard let placement, !placement.isLocked else { return }
      overlay?.configuration?.commit(placement.divider.path, placement.adjusted(direction))
    }
  }
#endif
