#if os(iOS)
  import SwiftUI
  import UIKit

  final class MobileTabStripMarks: UIView {
    private let glyph = UIImageView()
    private var activity: UIActivityIndicatorView?
    private var pulse: LoopingLayerHost?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      isAccessibilityElement = false
      glyph.contentMode = .scaleAspectFit
      addSubview(glyph)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ status: TabStatus, environment: EnvironmentValues) {
      let isBusy = status == .running || status == .loading
      isHidden = status == .none
      if isBusy && !environment.accessibilityReduceMotion {
        let spinner = activity ?? UIActivityIndicatorView(style: .medium)
        if activity == nil {
          addSubview(spinner)
          activity = spinner
        }
        spinner.startAnimating()
      } else {
        activity?.removeFromSuperview()
        activity = nil
      }
      let isDot =
        status == .terminalActivity || status == .unread || status == .needsYou
        || (isBusy && activity == nil)
      if isDot {
        let host = pulse ?? LoopingLayerHost()
        if pulse == nil {
          addSubview(host)
          pulse = host
        }
        let shape = LoopingShape.dot(diameter: 7)
        let color =
          status == .needsYou ? Theme.attention : (status == .unread ? Theme.unread : Theme.running)
        host.configure(
          shape: shape, motion: .fade(low: 0.3, duration: 0.7),
          colors: LoopingColors(color, for: shape, in: environment),
          isAnimating: status == .terminalActivity && environment.appearsActive
            && !environment.accessibilityReduceMotion)
      } else {
        pulse?.removeFromSuperview()
        pulse = nil
      }
      let name = status == .failed ? "exclamationmark.triangle.fill" : "stop.circle"
      glyph.isHidden = status != .failed && status != .exited
      if !glyph.isHidden {
        glyph.image = UIImage(
          systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 10))
        glyph.tintColor =
          status == .failed ? UIColor(Theme.failure.resolve(in: environment)) : .secondaryLabel
      }
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      glyph.frame = bounds
      pulse?.frame = bounds
      if let activity {
        activity.center = CGPoint(x: bounds.midX, y: bounds.midY)
        activity.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
      }
    }
  }
#endif
