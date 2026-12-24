public import OmnigentPlatform

#if os(iOS)
  public import UIKit
#endif

/// Fold state of the display hosting the current window.
nonisolated public enum HingePosture: Equatable, Sendable {
  /// The device has no hinge, or the OS does not report it.
  case unavailable
  /// Folded shut.
  case closed
  /// Partly open, for example tent or laptop posture.
  case partiallyOpen
  /// Flat.
  case fullyOpen
}

extension NativeViewContext {
  /// The hinge posture of the display hosting this view.
  public var hingePosture: HingePosture {
    get { self[HingePostureOption.self] }
    set { self[HingePostureOption.self] = newValue }
  }

  private enum HingePostureOption: NativeContextKey {
    static let defaultValue: HingePosture = .unavailable
  }
}

#if os(iOS)
  /// Fades scrolling text under the status cluster without masking the entire transcript.
  @MainActor final class StatusCornerShade {
    private var gradient: CAGradientLayer?

    func show(_ corner: CGRect?, above list: UIView, in context: NativeViewContext) {
      guard let corner, let parent = list.superview else {
        gradient?.removeFromSuperlayer()
        gradient = nil
        return
      }
      let palette = context.omnigentTheme.palette(for: context.colorScheme)
      let color = (palette.canvas ?? .systemBackground).resolvedColor(with: parent.traitCollection)
      let left = corner.minX == parent.bounds.minX
      let shade = gradient ?? CAGradientLayer()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      shade.type = .radial
      shade.startPoint = CGPoint(x: left ? 0 : 1, y: 0)
      shade.endPoint = CGPoint(x: left ? 1 : 0, y: 1)
      shade.colors = [color.cgColor, color.cgColor, color.withAlphaComponent(0).cgColor]
      shade.locations = [0, 0.62, 1]
      shade.frame = corner
      if gradient == nil {
        parent.layer.insertSublayer(shade, above: list.layer)
        gradient = shade
      }
      CATransaction.commit()
    }
  }

  extension UIView {
    /// The status cluster only occupies a corner of the cover display.
    var topCornerOcclusions: [CGRect] {
      guard #available(iOS 27.1, *) else { return [] }
      return reservedRegions(kind: .occlusion).compactMap { region in
        guard region.isActive else { return nil }
        let frame = bounds.intersection(region.frame)
        guard !frame.isEmpty, frame.minY == bounds.minY, frame.maxY < bounds.maxY,
          frame.width < bounds.width / 2, frame.minX == bounds.minX || frame.maxX == bounds.maxX
        else { return nil }
        return frame
      }
    }

    func belowCornerInsets(_ safe: UIEdgeInsets) -> UIEdgeInsets {
      var content = safe
      for frame in topCornerOcclusions {
        if frame.minX == bounds.minX { content.left = 0 }
        if frame.maxX == bounds.maxX { content.right = 0 }
      }
      return content
    }

    /// An unfolded device's vertical hinge in local coordinates.
    public func sideBySideHinge() -> CGRect? {
      guard #available(iOS 27.1, *) else { return nil }
      return reservedRegions(kind: .division).first {
        $0.isActive && $0.frame.height > $0.frame.width
      }?.frame
    }

    /// Division margins at the edge of a pane, reported in the pane's coordinate space.
    public func hingeMargins() -> UIEdgeInsets {
      guard #available(iOS 27.1, *) else { return .zero }
      let divisions = reservedRegions(kind: .division).filter(\.isActive)
      return divisions.reduce(into: .zero) { result, region in
        result.top = max(result.top, region.margins.top)
        result.left = max(result.left, region.margins.left)
        result.bottom = max(result.bottom, region.margins.bottom)
        result.right = max(result.right, region.margins.right)
      }
    }

    /// Only posture changes affect layout. Continuous angle updates require no view updates.
    public func trackHingePosture(_ receive: @escaping @MainActor (HingePosture) -> Void) {
      guard #available(iOS 27.1, *) else { return }
      var current = HingePosture.unavailable
      let tracker = UIHingeInteraction { _, update in
        let posture = HingePosture(update.hinge)
        guard posture != .unavailable, current != posture else { return }
        current = posture
        receive(posture)
      }
      addInteraction(tracker)
    }
  }

  @available(iOS 27.1, *)
  extension HingePosture {
    init(_ hinge: UIHinge?) {
      guard let hinge else {
        self = .unavailable
        return
      }
      switch hinge.status {
      case .closed: self = .closed
      case .partiallyOpen: self = .partiallyOpen
      case .fullyOpen: self = .fullyOpen
      default: self = .unavailable
      }
    }
  }

#endif
