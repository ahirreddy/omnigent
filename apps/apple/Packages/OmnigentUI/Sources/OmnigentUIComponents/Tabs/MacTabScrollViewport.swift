#if os(macOS)
  import AppKit
  import QuartzCore
  import OmnigentPlatform

  /// Owns scrolling, sizing and active-tab reveal. Scroll events only update the clip's fade.
  final class MacTabScrollViewport: NSView {
    private let document = MacTabStripGroupView()
    private let scroll: NSScrollView?
    private let fade = MacTabOverflowFade(width: TabOverflowFade.width)
    private var activeID: String?
    private var reveal = true
    private var firstLayout = true
    private var reduceMotion = false

    override var isFlipped: Bool { true }

    init(pinned: Bool) {
      scroll = pinned ? nil : NSScrollView()
      super.init(frame: .zero)
      clipsToBounds = false
      document.viewport = self
      if let scroll {
        let clip = scroll.contentView
        clip.drawsBackground = false
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
          self, selector: #selector(updateFade),
          name: NSView.boundsDidChangeNotification, object: clip)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        scroll.wantsLayer = true
        addSubview(scroll)
      } else {
        addSubview(document)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ strip: MacTabStripGroup, environment: NativeViewContext) {
      let selected = strip.tabs.first { $0.id == strip.activeID }?.id
      if selected != activeID { reveal = true }
      activeID = selected
      reduceMotion = environment.accessibilityReduceMotion
      if document.update(strip, environment: environment) || reveal { needsLayout = true }
    }

    override func layout() {
      super.layout()
      if let scroll, scroll.frame != bounds {
        if let active = document.buttons.first(where: { $0.tabID == activeID }),
          scroll.contentView.bounds.intersects(active.frame)
        {
          reveal = true
        }
        scroll.frame = bounds
      }
      let width = scroll?.contentSize.width ?? bounds.width
      guard width > 0 else { return }
      let frame = NSRect(
        x: 0, y: 0, width: document.measure(viewportWidth: width), height: bounds.height)
      if document.frame != frame { document.frame = frame }
      document.positionButtons()
      if let scroll, reveal {
        let clip = scroll.contentView
        let button = document.buttons.first { $0.tabID == activeID }
        let initial =
          document.userInterfaceLayoutDirection == .rightToLeft ? document.bounds.maxX - width : 0
        let current = firstLayout ? initial : clip.bounds.minX
        let target = Self.revealOrigin(
          current: current, viewport: width, content: document.bounds.width, button: button?.frame)
        let origin = NSPoint(x: target, y: clip.bounds.minY)
        if !firstLayout && !reduceMotion && windowIsVisible && clip.bounds.origin != origin {
          NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            clip.animator().setBoundsOrigin(origin)
          }
        } else {
          clip.scroll(to: origin)
        }
      }
      firstLayout = false
      reveal = false
      updateFade()
    }

    private var windowIsVisible: Bool {
      guard let owner = unsafe window else { return false }
      return owner.isVisible
    }

    static func revealOrigin(current: CGFloat, viewport: CGFloat, content: CGFloat, button: NSRect?)
      -> CGFloat
    {
      let maximum = max(0, content - viewport)
      guard let button else { return min(max(0, current), maximum) }
      let origin = min(button.minX, max(current, button.maxX - viewport))
      return min(max(0, origin), maximum)
    }

    @objc private func updateFade() {
      if let scroll { fade.update(scroll) }
    }
  }

  /// Fades the scrollable edges without changing tab placement or hit testing.
  final class MacTabOverflowFade {
    private let width: CGFloat
    private let gradient = CAGradientLayer()
    private var shownEdges = TabOverflow()

    init(width: CGFloat) {
      self.width = width
      gradient.startPoint = CGPoint(x: 0, y: 0.5)
      gradient.endPoint = CGPoint(x: 1, y: 0.5)
    }

    func update(_ scroll: NSScrollView) {
      guard scroll.bounds.width > 0, let layer = scroll.layer, let document = scroll.documentView
      else { return }
      let visible = scroll.contentView.bounds
      let left = visible.minX > 1
      let right = visible.maxX < document.bounds.maxX - 1
      let edges = TabOverflow(leading: left, trailing: right)
      guard edges != shownEdges || gradient.frame != scroll.bounds else { return }
      shownEdges = edges
      guard left || right else {
        if layer.mask != nil { layer.mask = nil }
        return
      }
      let edge = min(0.5, width / scroll.bounds.width)
      let opaque = NSColor.black.cgColor
      let clear = NSColor.clear.cgColor
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      gradient.frame = scroll.bounds
      gradient.colors = [left ? clear : opaque, opaque, opaque, right ? clear : opaque]
      gradient.locations = [0, edge, 1 - edge, 1].map { .init(value: Double($0)) }
      if layer.mask !== gradient { layer.mask = gradient }
      CATransaction.commit()
    }
  }
#endif
