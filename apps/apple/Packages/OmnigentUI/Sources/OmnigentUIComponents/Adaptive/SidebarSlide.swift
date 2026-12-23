#if os(macOS)
  import AppKit
  import QuartzCore

  /// How the Mac sidebar shows and hides (`omnigent:sidebar-slide`, read at launch).
  enum SidebarSlideMode: String {
    /// AppKit's animation: the detail column takes a new width, and lays out, every frame.
    case animated
    /// One layout at the final width, with no motion.
    case instant
    /// One layout at the final width with a render-server transition between column arrangements.
    case prerendered

    static let launchValue = read(.standard)

    static func read(_ defaults: UserDefaults) -> Self {
      defaults.string(forKey: "omnigent:sidebar-slide").flatMap(Self.init(rawValue:))
        ?? .prerendered
    }
  }

  @MainActor
  final class SidebarSlide {
    static let duration: CFTimeInterval = 0.25
    /// A collapse that takes no time, which AppKit reads from the item's animations.
    static let collapse: CAAnimation = {
      let animation = CABasicAnimation()
      animation.duration = 0
      return animation
    }()
    static let animationKey = "sidebar slide"

    weak var controller: NSSplitViewController?
    let mode: SidebarSlideMode
    private let isInspector: Bool
    private weak var sidebarItem: NSSplitViewItem?
    private var watch: NSKeyValueObservation?
    private var start: Start?
    private(set) weak var outgoingInspector: NSView?
    private static let inspectorDuration: CFTimeInterval = 0.2
    private var transitions: [CALayer] = []
    private var moved: [CALayer] = []
    private var clipped: [(layer: CALayer, wasMasking: Bool)] = []
    private var clicks: Any?
    private var generation = 0
    /// The animation group a collapse runs in, and its settings before ``holdAnimationGroup()``;
    /// kept by the type, so they come back should the slide go before the collapse is laid out.
    private static var heldGroup: HeldGroup?

    private struct HeldGroup {
      let group: NSAnimationContext
      let duration: TimeInterval
      let allowsImplicitAnimation: Bool
    }
    /// Whether a slide is moving now.
    private(set) var isSliding = false

    /// The detail column's frame before the sidebar changes.
    private struct Start {
      let hides: Bool
      let detail: NSRect
      let distance: CGFloat
      let centeredWidth: CGFloat?

      /// A narrow chat is already flush with its gutter. Only move its spare margin.
      func detailOffset(to end: NSRect) -> CGFloat {
        let shift = detail.midX - end.midX
        guard let centeredWidth else { return shift }
        let margin = max(0, (max(detail.width, end.width) - centeredWidth) / 2)
        return min(margin, max(-margin, shift)) * distance
      }
    }

    init(
      _ controller: NSSplitViewController, mode: SidebarSlideMode,
      inspector: NSSplitViewItem? = nil
    ) {
      self.controller = controller
      self.mode = mode
      isInspector = inspector != nil
      if let inspector {
        inspector.animations = ["collapsed": Self.collapse]
        sidebarItem = inspector
        return
      }
      guard let sidebar = controller.splitViewItems.first(where: { $0.behavior == .sidebar })
      else { return }
      sidebarItem = sidebar
      sidebar.animations = ["collapsed": Self.collapse]
      let options: NSKeyValueObservingOptions = [.prior, .old, .new]
      watch = sidebar.observe(\.isCollapsed, options: options) { [weak self] _, change in
        let isPrior = change.isPrior
        let changed = change.oldValue != change.newValue
        // AppKit collapses on the main thread.
        MainActor.assumeIsolated {
          if isPrior {
            self?.willSlide()
          } else if changed {
            self?.didSlide()
          } else {
            Self.settle()
          }
        }
      }
    }

    /// Whether `item` collapses in one step, so what is beside it takes one new width.
    nonisolated static func collapsesAtOnce(_ item: NSSplitViewItem) -> Bool {
      (item.animations["collapsed"] as? CAAnimation)?.duration == 0
    }

    /// A session handoff or a divider drag changes the inspector without playing a toggle.
    func setInspectorCollapsed(
      _ collapsed: Bool, animated: Bool, centeredWidth: CGFloat, panel: NSView?, in host: NSView
    ) {
      guard let sidebarItem else { return }
      if !animated { finish() }
      guard sidebarItem.isCollapsed != collapsed else { return }
      if animated {
        willSlide(centeredWidth: centeredWidth)
        // The split removes its column immediately. Keep the live panel above it for the exit.
        if collapsed, start != nil, let panel,
          panel.isDescendant(of: sidebarItem.viewController.view)
        {
          let frame = panel.convert(panel.bounds, to: host)
          panel.wantsLayer = true
          host.addSubview(panel)
          panel.frame = frame
          outgoingInspector = panel
          clip(host.layer)
        }
      }
      sidebarItem.isCollapsed = collapsed
      if start != nil { didSlide() }
    }

    private var detailItem: NSSplitViewItem? {
      controller?.splitViewItems.last { $0.behavior == .default && $0 !== sidebarItem }
    }

    /// The sidebar is about to collapse or expand: what the window shows now, where the slide
    /// starts from.
    private func willSlide(centeredWidth: CGFloat? = nil) {
      let distance = isInspector ? remainingInspectorTravel() : 1
      finish()
      // Animating individual views would lay out the window every frame of the slide.
      if !isInspector {
        Self.holdsAnimations = true
        Self.holdAnimationGroup()
      }
      guard mode == .prerendered, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        let controller, controller.isViewLoaded,
        let window = unsafe controller.view.window, window.isVisible, !window.inLiveResize,
        let sidebar = sidebarItem, let detail = detailItem?.viewController.view
      else { return }
      start = Start(
        hides: !sidebar.isCollapsed, detail: detail.convert(detail.bounds, to: nil),
        distance: distance, centeredWidth: centeredWidth)
      guard !isInspector else { return }
      // Capture the old composition on the render server before AppKit changes the model layers.
      let titlebar = Self.titlebar(in: window)?.layer
      for layer in [controller.splitView.layer, titlebar].compactMap({ $0 }) {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = Self.duration
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(transition, forKey: kCATransition)
        transitions.append(layer)
      }
    }

    /// Reversing a toggle travels only as far as the previous animation has gone.
    private func remainingInspectorTravel() -> CGFloat {
      if let start { return 1 - start.distance }
      guard isSliding, let view = outgoingInspector ?? sidebarItem?.viewController.view,
        view.bounds.width > 0, let layer = view.layer,
        let move = layer.animation(forKey: Self.animationKey) as? CABasicAnimation
      else { return 1 }
      let offset = layer.presentation()?.transform.m41 ?? (move.fromValue as? CGFloat ?? 0)
      let hidden = min(1, abs(offset) / view.bounds.width)
      return outgoingInspector == nil ? 1 - hidden : hidden
    }

    /// The sidebar collapsed or expanded, in no time. Once the window is laid out at its new
    /// widths, before that frame is drawn, the columns start moving.
    private func didSlide() {
      let revision = generation
      let inspector = isInspector
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          if self?.generation == revision { self?.animate() }
          if !inspector { Self.settle() }
        }
      }
    }

    /// The collapse is laid out: animations run again as they did.
    private static func settle() {
      holdsAnimations = false
      if let held = heldGroup {
        held.group.duration = held.duration
        held.group.allowsImplicitAnimation = held.allowsImplicitAnimation
      }
      heldGroup = nil
    }

    /// AppKit's toggle collapses inside an animation group that animates every frame changed
    /// in it: the toolbar's items and the hosting views would lay out again at every frame. At
    /// no duration the window takes its new layout at once.
    private static func holdAnimationGroup() {
      let group = NSAnimationContext.current
      if heldGroup == nil {
        heldGroup = HeldGroup(
          group: group, duration: group.duration,
          allowsImplicitAnimation: group.allowsImplicitAnimation)
      }
      group.duration = 0
      group.allowsImplicitAnimation = false
    }

    /// Layout changes stay unanimated inside a sidebar collapse.
    static var holdsAnimations = false

    private func animate() {
      guard let start else { return }
      self.start = nil
      guard start.distance > 0, let controller, let window = unsafe controller.view.window,
        let detail = detailItem?.viewController.view, let detailLayer = detail.layer
      else {
        finish()
        return
      }
      let generation = generation
      window.layoutIfNeeded()
      guard self.generation == generation else { return }
      isSliding = true
      let duration = isInspector ? Self.inspectorDuration * start.distance : Self.duration
      let split = controller.splitView
      let bounds = split.convert(split.bounds, to: nil)
      holdClicks(in: window, inside: isInspector ? bounds : nil)
      let end = detail.convert(detail.bounds, to: nil)
      let timing = CAMediaTimingFunction(name: .easeInEaseOut)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      let ends: @Sendable () -> Void = { [weak self] in
        MainActor.assumeIsolated {
          guard let self, generation == self.generation else { return }
          self.finish()
        }
      }
      CATransaction.setCompletionBlock(ends)
      // Should the animations go without completing, the clicks come back all the same.
      MainRunLoop.perform(after: duration + 0.25, ends)
      // Let the conversation cross the final divider position while the panel is moving.
      if isInspector { clip(split.layer) }
      if let parent = unsafe detail.superview, !isInspector || parent !== split {
        clip(parent.layer, toBounds: !isInspector)
      }
      let shift = start.detailOffset(to: end)
      if shift != 0 { slide(detailLayer, from: shift, duration: duration, timing: timing) }
      if let sidebar = start.hides ? outgoingInspector : sidebarItem?.viewController.view,
        let sidebarLayer = sidebar.layer
      {
        let frame = sidebar.convert(sidebar.bounds, to: nil)
        let offset = frame.midX > end.midX ? bounds.maxX - frame.minX : bounds.minX - frame.maxX
        let to = start.hides ? offset : 0
        let from = start.hides ? offset * (1 - start.distance) : offset * start.distance
        slide(sidebarLayer, from: from, to: to, duration: duration, timing: timing)
      }
      CATransaction.commit()
    }
  }

  extension SidebarSlide {
    /// Moves `layer` sideways from `from` points to `to`, on top of where its view lays it.
    private func slide(
      _ layer: CALayer, from: CGFloat, to: CGFloat = 0, duration: CFTimeInterval,
      timing: CAMediaTimingFunction
    ) {
      let move = CABasicAnimation(keyPath: "transform.translation.x")
      move.fromValue = from
      move.toValue = to
      move.duration = duration
      move.timingFunction = timing
      move.fillMode = .both
      move.isRemovedOnCompletion = false
      layer.add(move, forKey: Self.animationKey)
      moved.append(layer)
    }

    private func clip(_ layer: CALayer?, toBounds: Bool = true) {
      guard let layer, layer.masksToBounds != toBounds else { return }
      clipped.append((layer, layer.masksToBounds))
      layer.masksToBounds = toBounds
    }

    /// Only block clicks on moving controls. The toolbar can reverse the inspector slide.
    private func holdClicks(in window: NSWindow, inside area: NSRect?) {
      guard clicks == nil else { return }
      let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
      let number = window.windowNumber
      clicks = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
        guard event.windowNumber == number, area?.contains(event.locationInWindow) != false
        else { return event }
        let drops = MainActor.assumeIsolated { self?.isSliding == true }
        return drops ? nil : event
      }
    }

    /// Removes presentation animations and restores input at the final column positions.
    func finish() {
      start = nil
      generation += 1
      for layer in moved { layer.removeAnimation(forKey: Self.animationKey) }
      moved = []
      let panel = outgoingInspector
      outgoingInspector = nil
      for layer in transitions { layer.removeAnimation(forKey: kCATransition) }
      transitions = []
      for (layer, wasMasking) in clipped { layer.masksToBounds = wasMasking }
      clipped = []
      if let clicks { NSEvent.removeMonitor(clicks) }
      clicks = nil
      isSliding = false
      panel?.removeFromSuperview()
    }

  }
#endif
