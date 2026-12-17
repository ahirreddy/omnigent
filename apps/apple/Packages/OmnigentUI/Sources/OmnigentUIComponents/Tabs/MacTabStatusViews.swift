#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Native tab activity marks shared by strip faces and overview items.
  final class MacTabStatusViews {
    let image = NSImageView()
    private var spinner: NSProgressIndicator?
    private var live: LoopingLayerHost?
    private(set) var width: CGFloat = 0
    private var lastMark: TabStatus?

    private func showActivity(_ mark: TabStatus, in parent: NSView, environment: NativeViewContext)
    {
      if mark == .terminalActivity {
        let host = live ?? LoopingLayerHost()
        if live == nil {
          parent.addSubview(host)
          live = host
        }
        let shape = LoopingShape.dot(diameter: 7)
        host.configure(
          shape: shape, motion: .fade(low: 0.3, duration: 0.7),
          colors: LoopingColors(Theme.running, for: shape, in: environment),
          isAnimating: !environment.accessibilityReduceMotion && environment.appearsActive
            && environment.windowIsActive)
      } else if let live {
        live.removeFromSuperview()
        self.live = nil
      }
      let spinning = mark == .running || mark == .loading
      if spinning && spinner == nil {
        let indicator = NSProgressIndicator()
        indicator.style = .spinning
        indicator.controlSize = .mini
        indicator.isDisplayedWhenStopped = false
        parent.addSubview(indicator)
        indicator.startAnimation(nil)
        spinner = indicator
      } else if !spinning, let spinner {
        spinner.stopAnimation(nil)
        spinner.removeFromSuperview()
        self.spinner = nil
      }
    }

    func show(_ mark: TabStatus, in parent: NSView, environment: NativeViewContext) {
      showActivity(mark, in: parent, environment: environment)
      image.isHidden = spinner != nil || mark == .terminalActivity || mark == .none
      switch mark {
      case .needsYou:
        if lastMark != mark {
          image.image = MacTabFaceView.symbol("hand.raised.fill", size: 11)
        }
        image.contentTintColor = Theme.attention.resolve(in: environment)
        width = 12
      case .unread:
        if lastMark != mark { image.image = Self.dot }
        image.contentTintColor = Theme.unread.resolve(in: environment)
        width = 12
      case .failed, .exited:
        if lastMark != mark {
          image.image = MacTabFaceView.symbol(
            mark == .failed ? "exclamationmark.triangle.fill" : "stop.circle", size: 10)
        }
        image.contentTintColor =
          mark == .failed ? Theme.failure.resolve(in: environment) : .secondaryLabelColor
        width = 12
      case .running, .loading: width = 12
      case .terminalActivity: width = 12
      case .none: width = 0
      }
      lastMark = mark
    }

    func layout(in frame: NSRect) {
      image.frame = frame
      spinner?.frame = frame
      live?.frame = CGRect(x: frame.midX - 3.5, y: frame.midY - 3.5, width: 7, height: 7)
    }

    private static let dot: NSImage = {
      let image = NSImage(size: NSSize(width: 7, height: 7), flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(ovalIn: rect).fill()
        return true
      }
      image.isTemplate = true
      return image
    }()
  }
#endif
