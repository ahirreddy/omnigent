import Foundation

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import QuartzCore
#endif

nonisolated struct SidebarPeek: Equatable {
  enum Phase: Equatable {
    case hidden
    case revealing(Int)
    case shown
    case hiding(Int)
  }

  struct Timer: Equatable {
    let token: Int
    let delay: Duration
  }

  static let edgeWidth: CGFloat = 6
  static let revealDelay = Duration.milliseconds(120)
  static let hideDelay = Duration.milliseconds(350)

  private(set) var phase: Phase
  private var lastToken = 0

  init(isShown: Bool = false) { phase = isShown ? .shown : .hidden }

  var isShown: Bool {
    switch phase {
    case .shown, .hiding: true
    case .hidden, .revealing: false
    }
  }

  var pendingTimer: Timer? {
    switch phase {
    case .revealing(let token): Timer(token: token, delay: Self.revealDelay)
    case .hiding(let token): Timer(token: token, delay: Self.hideDelay)
    case .hidden, .shown: nil
    }
  }

  mutating func pointerMoved(to offset: CGFloat?, panelWidth: CGFloat, isBlocked: Bool) {
    let onEdge = offset.map { $0 <= Self.edgeWidth } ?? false
    let onPanel = offset.map { $0 <= panelWidth } ?? false
    switch phase {
    case .hidden: if onEdge, !isBlocked { phase = .revealing(nextToken()) }
    case .revealing: if !onEdge || isBlocked { phase = .hidden }
    case .shown: if !onPanel, !isBlocked { phase = .hiding(nextToken()) }
    case .hiding: if onPanel || isBlocked { phase = .shown }
    }
  }

  mutating func timerFired(_ token: Int) {
    switch phase {
    case .revealing(token): phase = .shown
    case .hiding(token): phase = .hidden
    default: break
    }
  }

  mutating func reset() { phase = .hidden }

  private mutating func nextToken() -> Int {
    lastToken += 1
    return lastToken
  }
}

#if os(macOS)
  enum WorkspaceToolbarIcon {
    static let side: CGFloat = 28
    static let gap: CGFloat = 4
    static let points: CGFloat = 14

    static func style(_ button: NSButton) {
      button.symbolConfiguration = .init(pointSize: points, weight: .medium)
      button.contentTintColor = .labelColor
    }

    static func slot(_ view: NSView) -> NSView {
      guard let button = view as? ContentAction, button.imagePosition == .imageOnly else {
        return view
      }
      style(button)
      return SizedContent(button, width: side, height: side)
    }
  }

  final class WorkspaceToolbar: NSObject, NSToolbarDelegate {
    typealias ID = NSToolbarItem.Identifier
    private static let sidebar = ID("workspace.sidebar")
    private static let separator = ID("workspace.separator")
    private static let tabs = ID("workspace.tabs")
    private static let controls = ID("workspace.controls")
    private static let actions = ID("workspace.actions")
    private let bar = NSToolbar(identifier: "workspace.toolbar")
    private let split: NSSplitView
    private let space: TitlebarStripSpace
    private let anchor = TitlebarStripAnchorView()
    private let strip = ToolbarSlot(frame: .zero)
    private let controls = ToolbarSlot(frame: .zero)
    private let actions = ToolbarSlot(frame: .zero)
    private let sizing = NativeObservation()
    private let overflow = NativeObservation()
    private weak var host: NSWindow?
    private var context = NativeViewContext()
    private var hasTabs = false
    private var compact = false
    private var sessionTitle: (name: String, subtitle: String)?
    private var savedTitleVisibility = NSWindow.TitleVisibility.visible
    private var savedTransparency = false
    private(set) var showsStrip = false
    var toggle: (() -> Void)?

    init(split: NSSplitView, space: TitlebarStripSpace) {
      self.split = split
      self.space = space
      super.init()
      bar.displayMode = .iconOnly
      bar.delegate = self
      anchor.space = space
      strip.addSubview(anchor)
      sizing.start {
        Measurement(
          width: space.stripWidth(sidebarHidden: space.isSidebarHidden),
          hidden: space.isSidebarHidden)
      } deliver: { [weak self] measurement in
        guard let self else { return }
        self.strip.fixedWidth = measurement.width
        self.anchor.isSidebarHidden = measurement.hidden
        self.anchor.sizeItem()
      }
      overflow.bind {
        space.stripOffer
      } update: { [weak self] _ in
        guard let self, self.showsStrip, self.host != nil,
          let index = self.bar.items.firstIndex(where: { $0.itemIdentifier == Self.tabs })
        else { return }
        self.bar.removeItem(at: index)
        self.bar.insertItem(withItemIdentifier: Self.tabs, at: index)
      }
    }

    private struct Measurement: Equatable {
      var width: CGFloat
      var hidden: Bool
    }

    func prepareForSidebar(span: CGFloat) {
      guard showsStrip else { return }
      let target = TitlebarMetrics.stripWidth(
        detailWidth: space.detailWidth - span, isSidebarHidden: false,
        trailingItems: space.trailingItems, controlWidth: space.controlWidth)
      anchor.narrow(to: target)
    }

    func install(in window: NSWindow) {
      guard host !== window || window.toolbar !== bar else { return }
      host = window
      savedTitleVisibility = window.titleVisibility
      savedTransparency = window.titlebarAppearsTransparent
      window.titlebarAppearsTransparent = true
      window.toolbar = bar
      synchronize()
    }

    func uninstall() {
      anchor.cancelOffer()
      if let host, host.toolbar === bar {
        host.toolbar = nil
        host.titlebarAppearsTransparent = savedTransparency
        host.titleVisibility = savedTitleVisibility
        host.subtitle = ""
      }
      host = nil
    }

    func title(_ title: String, subtitle: String) {
      sessionTitle = (title, subtitle)
      applyTitle()
    }

    private func applyTitle() {
      // The Window menu and accessibility clients still use the title behind a tab strip.
      guard let host, let sessionTitle else { return }
      if !sessionTitle.name.isEmpty, host.title != sessionTitle.name {
        host.title = sessionTitle.name
      }
      let subtitle = showsStrip ? "" : sessionTitle.subtitle
      if host.subtitle != subtitle { host.subtitle = subtitle }
    }

    func show(_ tabs: TabStripContent?, compact: Bool, in context: NativeViewContext) {
      let wasCompact = self.compact
      let hadTabs = hasTabs
      self.compact = compact
      hasTabs = tabs != nil
      showsStrip = hasTabs && !compact
      self.context = context.setting(\.tabsInTitlebar, showsStrip)
      strip.showStrip(showsStrip ? tabs : nil, in: self.context)
      if let tabs, compact {
        controls.content = TabSwitcherButton(state: tabs.state, actions: tabs.actions).makeView(
          in: self.context)
      } else if let tabs {
        #if DEBUG
          RenderTally.count("tab controls")
        #endif
        let buttons = TabStripControls(state: tabs.state, actions: tabs.actions)
        if let mounted = controls.content, hadTabs, !wasCompact {
          buttons.update(mounted, in: self.context)
        } else {
          controls.content = buttons.makeView(in: self.context)
        }
      } else {
        controls.content = context.sessionlessNewTab?(context)
      }
      synchronize()
    }

    func conversation(_ items: ConversationToolbarItems?) {
      actions.showConversation(items, in: context)
      synchronize()
    }

    private var identifiers: [ID] {
      var ids = [Self.sidebar, Self.separator]
      if showsStrip { ids.append(Self.tabs) }
      ids.append(.flexibleSpace)
      if controls.content != nil { ids.append(Self.controls) }
      if actions.content != nil { ids.append(Self.actions) }
      return ids
    }

    // Reserve new buttons before AppKit can fold the strip at its previous width.
    private func reserveControls() {
      let width =
        controls.fittingSize.width + actions.fittingSize.width
        + TitlebarMetrics.trailingWidth(items: 0) + Theme.Spacing.small
      guard space.controlWidth != width else { return }
      space.controlWidth = width
      space.measuredRoom = nil
      let target = space.stripWidth(sidebarHidden: space.isSidebarHidden)
      strip.fixedWidth = target
      anchor.narrow(to: target)
    }

    private func synchronize() {
      guard let host, host.toolbar === bar else { return }
      if showsStrip { reserveControls() }
      let visibility: NSWindow.TitleVisibility = showsStrip ? .hidden : savedTitleVisibility
      if host.titleVisibility != visibility { host.titleVisibility = visibility }
      applyTitle()
      let desired = identifiers
      for index in bar.items.indices.reversed()
      where !desired.contains(bar.items[index].itemIdentifier) {
        bar.removeItem(at: index)
      }
      for (index, identifier) in desired.enumerated() {
        if index >= bar.items.count || bar.items[index].itemIdentifier != identifier {
          bar.insertItem(withItemIdentifier: identifier, at: index)
        }
      }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [ID] {
      [Self.sidebar, Self.separator, Self.tabs, .flexibleSpace, Self.controls, Self.actions]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [ID] { identifiers }

    func toolbar(
      _ toolbar: NSToolbar, itemForItemIdentifier id: ID,
      willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
      if id == Self.separator {
        return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split, dividerIndex: 0)
      }
      let item = NSToolbarItem(itemIdentifier: id)
      switch id {
      case Self.sidebar:
        item.label = String(localized: "Toggle Sidebar", locale: context.locale)
        let action = ContentAction(
          item.label, symbol: "sidebar.leading", iconOnly: true, in: context
        ) { [weak self] in self?.toggle?() }
        item.view = WorkspaceToolbarIcon.slot(action.named("sidebar-toggle"))
        item.visibilityPriority = .high
      case Self.tabs:
        item.label = String(localized: "Tabs", locale: context.locale)
        item.view = strip
        item.isNavigational = true
      case Self.controls:
        item.label = String(localized: "Tab controls", locale: context.locale)
        item.view = controls
        item.visibilityPriority = .high
      case Self.actions:
        item.label = String(localized: "Conversation", locale: context.locale)
        item.view = actions
      default: return nil
      }
      item.paletteLabel = item.label
      return item
    }
  }

  private final class ToolbarSlot: NativeSlot {
    var fixedWidth: CGFloat? {
      didSet { if oldValue != fixedWidth { invalidateIntrinsicContentSize() } }
    }

    override var intrinsicContentSize: NSSize {
      NSSize(width: fixedWidth ?? content?.contentSizeThatFits().width ?? 0, height: 32)
    }

    override var fittingSize: NSSize { intrinsicContentSize }
  }

  final class LeadingEdgePointerTracker: NativeLayoutView {
    var visibility: NativeValue<Bool>?
    var panelWidth: CGFloat = 0
    var peek = SidebarPeek()
    var isRightToLeft = false
    private var area: NSTrackingArea?
    private var delay: Task<Void, Never>?

    override init(frame: CGRect) {
      super.init(frame: frame)
      hitTestBehavior = .ignoreAll
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard area == nil else { return }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self)
      addTrackingArea(area)
      self.area = area
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      delay?.cancel()
      delay = nil
      peek = SidebarPeek(isShown: peek.isShown)
    }

    override func mouseEntered(with event: NSEvent) { report(event) }
    override func mouseMoved(with event: NSEvent) { report(event) }
    override func mouseExited(with event: NSEvent) { move(to: nil) }

    private func report(_ event: NSEvent) {
      let pointX = convert(event.locationInWindow, from: nil).x
      move(to: isRightToLeft ? bounds.width - pointX : pointX)
    }

    private func move(to offset: CGFloat?) {
      let previous = peek.pendingTimer
      peek.pointerMoved(to: offset, panelWidth: panelWidth, isBlocked: isBlocked)
      guard previous != peek.pendingTimer else { return }
      delay?.cancel()
      delay = nil
      guard let timer = peek.pendingTimer else { return }
      delay = Task { [weak self] in
        do {
          try await Task.sleep(for: Theme.Timing.pause(timer.delay))
        } catch { return }
        guard !Task.isCancelled, let self, peek.pendingTimer == timer else { return }
        delay = nil
        if isBlocked {
          peek.pointerMoved(to: offset, panelWidth: panelWidth, isBlocked: true)
        } else {
          peek.timerFired(timer.token)
          visibility?.wrappedValue = peek.isShown
        }
      }
    }

    private var isBlocked: Bool {
      let hasSheet = unsafe window?.attachedSheet != nil
      return NSEvent.pressedMouseButtons != 0 || hasSheet || NSApp.modalWindow != nil
    }
  }

  enum SidebarSlideMode: String {
    case animated
    case instant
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
    private static var heldGroup: HeldGroup?

    private struct HeldGroup {
      let group: NSAnimationContext
      let duration: TimeInterval
      let allowsImplicitAnimation: Bool
    }
    private(set) var isSliding = false

    private struct Start {
      let hides: Bool
      let detail: NSRect
      let distance: CGFloat
      let centeredWidth: CGFloat?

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

    nonisolated static func collapsesAtOnce(_ item: NSSplitViewItem) -> Bool {
      (item.animations["collapsed"] as? CAAnimation)?.duration == 0
    }

    func setInspectorCollapsed(
      _ collapsed: Bool, animated: Bool, centeredWidth: CGFloat, panel: NSView?, in host: NSView
    ) {
      guard let sidebarItem else { return }
      if !animated { finish() }
      guard sidebarItem.isCollapsed != collapsed else { return }
      if animated {
        willSlide(centeredWidth: centeredWidth)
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

    private func willSlide(centeredWidth: CGFloat? = nil) {
      let distance = isInspector ? remainingInspectorTravel() : 1
      finish()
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

    private static func settle() {
      holdsAnimations = false
      if let held = heldGroup {
        held.group.duration = held.duration
        held.group.allowsImplicitAnimation = held.allowsImplicitAnimation
      }
      heldGroup = nil
    }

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
      MainRunLoop.perform(after: duration + 0.25, ends)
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

  extension SidebarSlide {
    static func controller(holding view: NSView) -> NSSplitViewController? {
      var ancestor = unsafe view.superview
      while let current = ancestor {
        if let split = current as? NSSplitView,
          let controller = split.delegate as? NSSplitViewController
        {
          return controller
        }
        ancestor = unsafe current.superview
      }
      return nil
    }

    static func titlebar(in window: NSWindow) -> NSView? {
      var view = unsafe window.standardWindowButton(.closeButton)?.superview
      while let current = view, current.frame.width < window.frame.width - 1 {
        view = unsafe current.superview
      }
      return view
    }
  }
#endif
