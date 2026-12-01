#if os(macOS)
  import AppKit
  import QuartzCore
  import SwiftUI

  /// Owns scrolling, sizing and active-tab reveal. Scroll events only update the clip's fade.
  final class MacTabScrollViewport: NSView {
    private let document = MacTabStripGroupView()
    private let scroll: NSScrollView?
    private let gradient = CAGradientLayer()
    private var shownEdges = TabOverflow()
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
        let clip = TabClip()
        clip.drawsBackground = false
        clip.didScroll = { [weak self] in self?.updateFade() }
        scroll.contentView = clip
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        scroll.wantsLayer = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        addSubview(scroll)
      } else {
        addSubview(document)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ strip: MacTabStripGroup, environment: EnvironmentValues) {
      if activeID != strip.activeID
        || (strip.activeID != nil && !document.buttons.contains { $0.tabID == strip.activeID })
      {
        reveal = true
      }
      activeID = strip.activeID
      reduceMotion = environment.accessibilityReduceMotion
      document.update(strip, environment: environment)
      needsLayout = true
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

    private func updateFade() {
      guard let scroll, scroll.bounds.width > 0, let layer = scroll.layer else { return }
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
      let edge = min(0.5, TabOverflowFade.width / scroll.bounds.width)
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

    private final class TabClip: NSClipView {
      var didScroll: (() -> Void)?
      override func setBoundsOrigin(_ origin: NSPoint) {
        super.setBoundsOrigin(origin)
        didScroll?()
      }
    }
  }
#endif
