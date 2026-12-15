#if os(iOS)
  import OmnigentPlatform
  import UIKit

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
