import Foundation

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import QuartzCore
#elseif os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  public import UIKit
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
  static let (revealDelay, hideDelay) = (Duration.milliseconds(120), Duration.milliseconds(350))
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
    let (onEdge, onPanel) = (offset.map { $0 <= Self.edgeWidth } ?? false, offset.map { $0 <= panelWidth } ?? false)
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
    static let (side, gap, points): (CGFloat, CGFloat, CGFloat) = (28, 4, 14)
    static func style(_ button: NSButton) {
      (button.symbolConfiguration, button.contentTintColor) = (.init(pointSize: points, weight: .medium), .labelColor)
    }
    static func slot(_ view: NSView) -> NSView {
      guard let button = view as? ContentAction, button.imagePosition == .imageOnly else { return view }
      style(button)
      return SizedContent(button, width: side, height: side)
    }
  }
  final class WorkspaceToolbar: NSObject, NSToolbarDelegate {
    typealias ID = NSToolbarItem.Identifier
    private static let (sidebar, separator, tabs, controls, actions) = (ID("workspace.sidebar"), ID("workspace.separator"), ID("workspace.tabs"), ID("workspace.controls"), ID("workspace.actions"))
    private let bar = NSToolbar(identifier: "workspace.toolbar")
    private let split: NSSplitView
    private let space: TitlebarStripSpace
    private let (anchor, strip, controls, actions) = (TitlebarStripAnchorView(), ToolbarSlot(frame: .zero), ToolbarSlot(frame: .zero), ToolbarSlot(frame: .zero))
    private let (sizing, overflow) = (NativeObservation(), NativeObservation())
    private weak var host: NSWindow?
    private var (context, hasTabs, compact, savedTransparency) = (NativeViewContext(), false, false, false)
    private var (sessionTitle, savedTitleVisibility): ((name: String, subtitle: String)?, NSWindow.TitleVisibility) = (nil, .visible)
    private(set) var showsStrip = false
    var toggle: (() -> Void)?
    init(split: NSSplitView, space: TitlebarStripSpace) {
      (self.split, self.space) = (split, space)
      super.init()
      (bar.displayMode, bar.delegate, anchor.space) = (.iconOnly, self, space)
      strip.addSubview(anchor)
      sizing.start {
        Measurement(width: space.stripWidth(sidebarHidden: space.isSidebarHidden), hidden: space.isSidebarHidden)
      } deliver: { [weak self] measurement in
        guard let self else { return }
        (self.strip.fixedWidth, self.anchor.isSidebarHidden) = (measurement.width, measurement.hidden)
        self.anchor.sizeItem()
      }
      overflow.bind { space.stripOffer } update: { [weak self] _ in
        guard let self, self.showsStrip, self.host != nil, let index = self.bar.items.firstIndex(where: { $0.itemIdentifier == Self.tabs }) else { return }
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
      anchor.narrow(to: TitlebarMetrics.stripWidth(detailWidth: space.detailWidth - span, isSidebarHidden: false, trailingItems: space.trailingItems, controlWidth: space.controlWidth))
    }
    func install(in window: NSWindow) {
      guard host !== window || window.toolbar !== bar else { return }
      (host, savedTitleVisibility, savedTransparency, window.titlebarAppearsTransparent, window.toolbar) = (window, window.titleVisibility, window.titlebarAppearsTransparent, true, bar)
      synchronize()
    }
    func uninstall() {
      anchor.cancelOffer()
      if let host, host.toolbar === bar { (host.toolbar, host.titlebarAppearsTransparent, host.titleVisibility, host.subtitle) = (nil, savedTransparency, savedTitleVisibility, "") }
      host = nil
    }
    func title(_ title: String, subtitle: String) {
      sessionTitle = (title, subtitle)
      applyTitle()
    }
    private func applyTitle() {
      // The Window menu and accessibility clients still use the title behind a tab strip.
      guard let host, let sessionTitle else { return }
      if !sessionTitle.name.isEmpty, host.title != sessionTitle.name { host.title = sessionTitle.name }
      let subtitle = showsStrip ? "" : sessionTitle.subtitle
      if host.subtitle != subtitle { host.subtitle = subtitle }
    }
    func show(_ tabs: TabStripContent?, compact: Bool, in context: NativeViewContext) {
      let (wasCompact, hadTabs) = (self.compact, hasTabs)
      (self.compact, hasTabs, showsStrip) = (compact, tabs != nil, tabs != nil && !compact)
      self.context = context.setting(\.tabsInTitlebar, showsStrip)
      strip.showStrip(showsStrip ? tabs : nil, in: self.context)
      if let tabs, compact {
        controls.content = TabSwitcherButton(state: tabs.state, actions: tabs.actions).makeView(in: self.context)
      } else if let tabs {
        #if DEBUG
          RenderTally.count("tab controls")
        #endif
        let buttons = TabStripControls(state: tabs.state, actions: tabs.actions)
        if let mounted = controls.content, hadTabs, !wasCompact { buttons.update(mounted, in: self.context) } else { controls.content = buttons.makeView(in: self.context) }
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
      [Self.sidebar, Self.separator] + (showsStrip ? [Self.tabs] : []) + [.flexibleSpace]
        + (controls.content != nil ? [Self.controls] : []) + (actions.content != nil ? [Self.actions] : [])
    }
    // Reserve new buttons before AppKit can fold the strip at its previous width.
    private func reserveControls() {
      let width = controls.fittingSize.width + actions.fittingSize.width + TitlebarMetrics.trailingWidth(items: 0) + Theme.Spacing.small
      guard space.controlWidth != width else { return }
      (space.controlWidth, space.measuredRoom) = (width, nil)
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
      for index in bar.items.indices.reversed() where !desired.contains(bar.items[index].itemIdentifier) { bar.removeItem(at: index) }
      for (index, identifier) in desired.enumerated() where index >= bar.items.count || bar.items[index].itemIdentifier != identifier {
        bar.insertItem(withItemIdentifier: identifier, at: index)
      }
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [ID] { [Self.sidebar, Self.separator, Self.tabs, .flexibleSpace, Self.controls, Self.actions] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [ID] { identifiers }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: ID, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
      if id == Self.separator { return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split, dividerIndex: 0) }
      let item = NSToolbarItem(itemIdentifier: id)
      switch id {
      case Self.sidebar:
        item.label = String(localized: "Toggle Sidebar", locale: context.locale)
        let action = ContentAction(item.label, symbol: "sidebar.leading", iconOnly: true, in: context) { [weak self] in self?.toggle?() }
        (item.view, item.visibilityPriority) = (WorkspaceToolbarIcon.slot(action.named("sidebar-toggle")), .high)
      case Self.tabs: (item.label, item.view, item.isNavigational) = (String(localized: "Tabs", locale: context.locale), strip, true)
      case Self.controls: (item.label, item.view, item.visibilityPriority) = (String(localized: "Tab controls", locale: context.locale), controls, .high)
      case Self.actions: (item.label, item.view) = (String(localized: "Conversation", locale: context.locale), actions)
      default: return nil
      }
      item.paletteLabel = item.label
      return item
    }
  }
  private final class ToolbarSlot: NativeSlot {
    var fixedWidth: CGFloat? { didSet { if oldValue != fixedWidth { invalidateIntrinsicContentSize() } } }
    override var intrinsicContentSize: NSSize { NSSize(width: fixedWidth ?? content?.contentSizeThatFits().width ?? 0, height: 32) }
    override var fittingSize: NSSize { intrinsicContentSize }
  }
  final class LeadingEdgePointerTracker: NativeLayoutView {
    var (visibility, panelWidth): (NativeValue<Bool>?, CGFloat) = (nil, 0)
    var (peek, isRightToLeft) = (SidebarPeek(), false)
    private var (area, delay): (NSTrackingArea?, Task<Void, Never>?) = (nil, nil)
    override init(frame: CGRect) {
      super.init(frame: frame)
      hitTestBehavior = .ignoreAll
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard area == nil else { return }
      let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
      addTrackingArea(area)
      self.area = area
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      delay?.cancel()
      (delay, peek) = (nil, SidebarPeek(isShown: peek.isShown))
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
        do { try await Task.sleep(for: Theme.Timing.pause(timer.delay)) } catch { return }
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
    case animated, instant, prerendered
    static let launchValue = read(.standard)
    static func read(_ defaults: UserDefaults) -> Self { defaults.string(forKey: "omnigent:sidebar-slide").flatMap(Self.init(rawValue:)) ?? .prerendered }
  }
  @MainActor final class SidebarSlide {
    static let (duration, inspectorDuration): (CFTimeInterval, CFTimeInterval) = (0.25, 0.2)
    static let collapse: CAAnimation = {
      let animation = CABasicAnimation()
      animation.duration = 0
      return animation
    }()
    static let animationKey = "sidebar slide"
    static var holdsAnimations = false
    weak var controller: NSSplitViewController?
    let (mode, isInspector): (SidebarSlideMode, Bool)
    private weak var sidebarItem: NSSplitViewItem?
    private var (watch, start): (NSKeyValueObservation?, Start?) = (nil, nil)
    private(set) weak var outgoingInspector: NSView?
    private var (transitions, moved, clipped): ([CALayer], [CALayer], [(layer: CALayer, wasMasking: Bool)]) = ([], [], [])
    private var (clicks, generation): (Any?, Int) = (nil, 0)
    private(set) var isSliding = false
    private static var heldGroup: HeldGroup?
    private struct HeldGroup {
      let group: NSAnimationContext
      let duration: TimeInterval
      let allowsImplicitAnimation: Bool
    }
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
    init(_ controller: NSSplitViewController, mode: SidebarSlideMode, inspector: NSSplitViewItem? = nil) {
      (self.controller, self.mode, isInspector) = (controller, mode, inspector != nil)
      if let inspector {
        (inspector.animations, sidebarItem) = (["collapsed": Self.collapse], inspector)
        return
      }
      guard let sidebar = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) else { return }
      (sidebarItem, sidebar.animations) = (sidebar, ["collapsed": Self.collapse])
      watch = sidebar.observe(\.isCollapsed, options: [.prior, .old, .new]) { [weak self] _, change in
        let (isPrior, changed) = (change.isPrior, change.oldValue != change.newValue)
        MainActor.assumeIsolated { if isPrior { self?.willSlide() } else if changed { self?.didSlide() } else { Self.settle() } }
      }
    }
    nonisolated static func collapsesAtOnce(_ item: NSSplitViewItem) -> Bool { (item.animations["collapsed"] as? CAAnimation)?.duration == 0 }
    func setInspectorCollapsed(_ collapsed: Bool, animated: Bool, centeredWidth: CGFloat, panel: NSView?, in host: NSView) {
      guard let sidebarItem else { return }
      if !animated { finish() }
      guard sidebarItem.isCollapsed != collapsed else { return }
      if animated {
        willSlide(centeredWidth: centeredWidth)
        if collapsed, start != nil, let panel, panel.isDescendant(of: sidebarItem.viewController.view) {
          let frame = panel.convert(panel.bounds, to: host)
          panel.wantsLayer = true
          host.addSubview(panel)
          (panel.frame, outgoingInspector) = (frame, panel)
          clip(host.layer)
        }
      }
      sidebarItem.isCollapsed = collapsed
      if start != nil { didSlide() }
    }
    private var detailItem: NSSplitViewItem? { controller?.splitViewItems.last { $0.behavior == .default && $0 !== sidebarItem } }
    private func willSlide(centeredWidth: CGFloat? = nil) {
      let distance = isInspector ? remainingInspectorTravel() : 1
      finish()
      if !isInspector {
        Self.holdsAnimations = true
        Self.holdAnimationGroup()
      }
      guard mode == .prerendered, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        let controller, controller.isViewLoaded, let window = unsafe controller.view.window,
        window.isVisible, !window.inLiveResize, let sidebar = sidebarItem, let detail = detailItem?.viewController.view
      else { return }
      start = Start(hides: !sidebar.isCollapsed, detail: detail.convert(detail.bounds, to: nil), distance: distance, centeredWidth: centeredWidth)
      guard !isInspector else { return }
      for layer in [controller.splitView.layer, Self.titlebar(in: window)?.layer].compactMap({ $0 }) {
        let transition = CATransition()
        (transition.type, transition.duration, transition.timingFunction) = (.fade, Self.duration, CAMediaTimingFunction(name: .easeInEaseOut))
        layer.add(transition, forKey: kCATransition)
        transitions.append(layer)
      }
    }
    private func remainingInspectorTravel() -> CGFloat {
      if let start { return 1 - start.distance }
      guard isSliding, let view = outgoingInspector ?? sidebarItem?.viewController.view, view.bounds.width > 0,
        let layer = view.layer, let move = layer.animation(forKey: Self.animationKey) as? CABasicAnimation
      else { return 1 }
      let offset = layer.presentation()?.transform.m41 ?? (move.fromValue as? CGFloat ?? 0)
      let hidden = min(1, abs(offset) / view.bounds.width)
      return outgoingInspector == nil ? 1 - hidden : hidden
    }
    private func didSlide() {
      let (revision, inspector) = (generation, isInspector)
      MainRunLoop.onMain { [weak self] in
        if self?.generation == revision { self?.animate() }
        if !inspector { Self.settle() }
      }
    }
    private static func settle() {
      holdsAnimations = false
      if let held = heldGroup { (held.group.duration, held.group.allowsImplicitAnimation) = (held.duration, held.allowsImplicitAnimation) }
      heldGroup = nil
    }
    private static func holdAnimationGroup() {
      let group = NSAnimationContext.current
      if heldGroup == nil { heldGroup = HeldGroup(group: group, duration: group.duration, allowsImplicitAnimation: group.allowsImplicitAnimation) }
      (group.duration, group.allowsImplicitAnimation) = (0, false)
    }
    private func animate() {
      guard let start else { return }
      self.start = nil
      guard start.distance > 0, let controller, let window = unsafe controller.view.window, let detail = detailItem?.viewController.view, let detailLayer = detail.layer else {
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
      if let parent = unsafe detail.superview, !isInspector || parent !== split { clip(parent.layer, toBounds: !isInspector) }
      let shift = start.detailOffset(to: end)
      if shift != 0 { slide(detailLayer, from: shift, duration: duration, timing: timing) }
      if let sidebar = start.hides ? outgoingInspector : sidebarItem?.viewController.view, let sidebarLayer = sidebar.layer {
        let frame = sidebar.convert(sidebar.bounds, to: nil)
        let offset = frame.midX > end.midX ? bounds.maxX - frame.minX : bounds.minX - frame.maxX
        slide(sidebarLayer, from: start.hides ? offset * (1 - start.distance) : offset * start.distance, to: start.hides ? offset : 0, duration: duration, timing: timing)
      }
      CATransaction.commit()
    }
    private func slide(_ layer: CALayer, from: CGFloat, to: CGFloat = 0, duration: CFTimeInterval, timing: CAMediaTimingFunction) {
      let move = CABasicAnimation(keyPath: "transform.translation.x")
      (move.fromValue, move.toValue, move.duration, move.timingFunction, move.fillMode, move.isRemovedOnCompletion) = (from, to, duration, timing, .both, false)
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
      let number = window.windowNumber
      clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
        guard event.windowNumber == number, area?.contains(event.locationInWindow) != false else { return event }
        return MainActor.assumeIsolated { self?.isSliding == true } ? nil : event
      }
    }
    func finish() {
      (start, generation) = (nil, generation + 1)
      for layer in moved { layer.removeAnimation(forKey: Self.animationKey) }
      let panel = outgoingInspector
      for layer in transitions { layer.removeAnimation(forKey: kCATransition) }
      for (layer, wasMasking) in clipped { layer.masksToBounds = wasMasking }
      if let clicks { NSEvent.removeMonitor(clicks) }
      (moved, outgoingInspector, transitions, clipped, clicks, isSliding) = ([], nil, [], [], nil, false)
      panel?.removeFromSuperview()
    }
    static func controller(holding view: NSView) -> NSSplitViewController? {
      var ancestor = unsafe view.superview
      while let current = ancestor {
        if let split = current as? NSSplitView, let controller = split.delegate as? NSSplitViewController { return controller }
        ancestor = unsafe current.superview
      }
      return nil
    }
    static func titlebar(in window: NSWindow) -> NSView? {
      var view = unsafe window.standardWindowButton(.closeButton)?.superview
      while let current = view, current.frame.width < window.frame.width - 1 { view = unsafe current.superview }
      return view
    }
  }
#endif
#if os(iOS)
  @MainActor final class StatusCornerShade {
    private var gradient: CAGradientLayer?
    func show(_ corner: CGRect?, above list: UIView, in context: NativeViewContext) {
      guard let corner, let parent = list.superview else {
        gradient?.removeFromSuperlayer()
        gradient = nil
        return
      }
      let color = (context.omnigentTheme.palette(for: context.colorScheme).canvas ?? .systemBackground).resolvedColor(with: parent.traitCollection)
      let (left, shade) = (corner.minX == parent.bounds.minX, gradient ?? CAGradientLayer())
      withoutLayerAnimations {
        (shade.type, shade.startPoint, shade.endPoint) = (.radial, CGPoint(x: left ? 0 : 1, y: 0), CGPoint(x: left ? 1 : 0, y: 1))
        (shade.colors, shade.locations, shade.frame) = ([color.cgColor, color.cgColor, color.withAlphaComponent(0).cgColor], [0, 0.62, 1], corner)
        if gradient == nil {
          parent.layer.insertSublayer(shade, above: list.layer)
          gradient = shade
        }
      }
    }
  }
  extension UIView {
    var topCornerOcclusions: [CGRect] {
      guard #available(iOS 27.1, *) else { return [] }
      return reservedRegions(kind: .occlusion).compactMap { region in
        guard region.isActive else { return nil }
        let frame = bounds.intersection(region.frame)
        guard !frame.isEmpty, frame.minY == bounds.minY, frame.maxY < bounds.maxY, frame.width < bounds.width / 2, frame.minX == bounds.minX || frame.maxX == bounds.maxX else { return nil }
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
      return reservedRegions(kind: .division).first { $0.isActive && $0.frame.height > $0.frame.width }?.frame
    }
    /// Division margins at the edge of a pane in local coordinates.
    public func hingeMargins() -> UIEdgeInsets {
      guard #available(iOS 27.1, *) else { return .zero }
      return reservedRegions(kind: .division).filter(\.isActive).reduce(into: .zero) { result, region in
        (result.top, result.left, result.bottom, result.right) = (max(result.top, region.margins.top), max(result.left, region.margins.left), max(result.bottom, region.margins.bottom), max(result.right, region.margins.right))
      }
    }
    /// Reports discrete hinge posture changes for this view's display.
    public func trackHingePosture(_ receive: @escaping @MainActor (HingePosture) -> Void) {
      guard #available(iOS 27.1, *) else { return }
      var current = HingePosture.unavailable
      addInteraction(UIHingeInteraction { _, update in
        let posture = HingePosture(update.hinge)
        guard posture != .unavailable, current != posture else { return }
        current = posture
        receive(posture)
      })
    }
  }
  @available(iOS 27.1, *) extension HingePosture {
    init(_ hinge: UIHinge?) {
      switch hinge?.status {
      case .closed: self = .closed
      case .partiallyOpen: self = .partiallyOpen
      case .fullyOpen: self = .fullyOpen
      default: self = .unavailable
      }
    }
  }
  private final class PhoneSidebarBackdrop: TouchPrimaryActionButton {
    private let edge = UIView()
    var close: (() -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (accessibilityIdentifier, alpha) = ("phone-sidebar-dismiss", 0)
      addTarget(self, action: #selector(dismiss), for: .primaryActionTriggered)
      (edge.backgroundColor, edge.isUserInteractionEnabled, edge.isAccessibilityElement) = (UIColor.black.withAlphaComponent(0.12), false, false)
      edge.setLayerShadow(opacity: 0.25, radius: 3, offset: .zero)
      addSubview(edge)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func apply(layout: PhoneSidebarLayout, shown: Bool, in context: NativeViewContext) {
      (semanticContentAttribute, accessibilityLabel) = (context.isRightToLeft ? .forceRightToLeft : .forceLeftToRight, String(localized: "Close sidebar", locale: context.locale))
      (edge.isHidden, backgroundColor, isEnabled, isAccessibilityElement) = (layout != .folded, UIColor.black.withAlphaComponent(layout == .drawer ? 0.24 : 0.06), shown, shown)
      let target: CGFloat = shown ? 1 : 0
      guard alpha != target else { return }
      if context.accessibilityReduceMotion || window == nil { alpha = target } else {
        UIView.animate(withDuration: Theme.Motion.feedback, delay: 0, options: .beginFromCurrentState) { self.alpha = target }
      }
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      edge.place(x: 0, y: 0, width: 1, height: bounds.height)
      if edge.layer.shadowPath?.boundingBox != edge.bounds { edge.layer.shadowPath = UIBezierPath(rect: edge.bounds).cgPath }
    }
    @objc private func dismiss() { close?() }
  }
  private final class PhoneWorkspaceHeader: NativeLayoutView {
    private let (surface, controlsViewport) = (ThemeBackdrop(.glass(), in: .init(), radius: 21), UIScrollView())
    private let toggleButton = ContentAction("Open sidebar", symbol: "sidebar.leading", iconOnly: true, in: .init()) {}
    private let projectButton = ContentAction("Projects", symbol: "folder", iconOnly: true, in: .init()) {}
    private let add = ContentAction("New Tab", symbol: "plus", iconOnly: true, in: .init()) {}
    private let titleLabel = NativeLabel(lines: 1)
    private let (strip, controls, conversation, inspector, harness) = (NativeSlot(), NativeSlot(), NativeSlot(), NativeSlot(), NativeSlot())
    private var (hadTabs, vertical, rtl) = (false, false, false)
    var (toggle, projects): ((() -> Void)?, (() -> Void)?) = (nil, nil)
    override init(frame: CGRect) {
      super.init(frame: frame)
      toggleButton.identify("phone-sidebar-toggle")
      projectButton.identify("phone-folded-projects")
      add.identify("phone-new-tab")
      toggleButton.invoke = { [weak self] in self?.toggle?() }
      projectButton.invoke = { [weak self] in self?.projects?() }
      titleLabel.align(.center)
      for button in [toggleButton, projectButton, add] {
        (button.tintColor, button.configuration?.preferredSymbolConfigurationForImage) = (.label, UIImage.SymbolConfiguration(pointSize: 15))
      }
      addSubviews([surface, controlsViewport])
      (controlsViewport.contentInsetAdjustmentBehavior, controlsViewport.delaysContentTouches, controlsViewport.showsVerticalScrollIndicator) = (.never, false, false)
      controlsViewport.addSubviews([toggleButton, projectButton, titleLabel, strip, add, controls, conversation, inspector, harness])
    }
    func sidebarShown(_ shown: Bool) { toggleButton.accessibilityLabel = shown ? "Close sidebar" : "Open sidebar" }
    func title(_ title: String, subtitle: String) { (titleLabel.value, titleLabel.accessibilityValue) = (title, subtitle) }
    func configure(_ tabs: TabStripContent?, session: ConversationToolbarItems?, showProjects: Bool, in context: NativeViewContext) {
      (vertical, rtl) = (context.usesVerticalSessionToolbar, context.isRightToLeft)
      surface.configure(.glass(), in: context, radius: 21)
      (titleLabel.font, titleLabel.isHidden, projectButton.isHidden) = (context.font(.subheadline, weight: .semibold), vertical || context.tabsInTitlebar, !showProjects)
      strip.showStrip(context.tabsInTitlebar ? tabs : nil, in: context)
      (strip.isHidden, add.isHidden, add.invoke) = (strip.content == nil, tabs == nil || (!vertical && !context.usesPhoneTabMenu), { tabs?.actions.newTab() })
      if let tabs {
        let buttons = context.usesPhoneTabMenu ? TabStripControls(menuFor: tabs, session: session) : (!context.tabsInTitlebar ? TabStripControls(switcherFor: tabs) : TabStripControls(state: tabs.state, actions: tabs.actions))
        if let content = controls.content, hadTabs { buttons.update(content, in: context) } else { controls.content = buttons.makeView(in: context) }
      } else {
        controls.content = context.sessionlessNewTab?(context)
      }
      (hadTabs, controls.isHidden) = (tabs != nil, controls.content == nil)
      conversation.showConversation(context.usesPhoneTabMenu ? nil : session, in: context)
      conversation.isHidden = conversation.content == nil
      if let session, vertical {
        inspector.content = PhoneInspectorToggle(isPresented: session.showsInspector).makeView(in: context)
        harness.content = session.harnessMenus.map { SessionHarnessToolbar(menus: $0, sessionID: session.state.header.id).makeView(in: context) }
      } else {
        (inspector.content, harness.content) = (nil, nil)
      }
      (inspector.isHidden, harness.isHidden) = (inspector.content == nil, harness.content == nil)
      requestLayout()
    }
    override func arrange(in rect: CGRect) {
      controlsViewport.place(in: rect)
      if vertical {
        var cursor = rect.minY + 4
        for view in [toggleButton, projectButton, controls, add, inspector, harness, conversation] where !view.isHidden {
          let height = view === harness ? view.contentSizeThatFits(width: rect.width).height : 44
          view.place(in: CGRect(x: rect.minX, y: cursor, width: rect.width, height: height))
          cursor += height + 3
        }
        let height = cursor + 1
        (controlsViewport.contentSize, controlsViewport.isScrollEnabled) = (CGSize(width: rect.width, height: height), height > rect.height)
        if !controlsViewport.isScrollEnabled { controlsViewport.contentOffset = .zero }
        surface.place(in: CGRect(x: rect.minX, y: 0, width: rect.width, height: min(rect.height, height)))
        return
      }
      (controlsViewport.isScrollEnabled, controlsViewport.contentSize, controlsViewport.contentOffset) = (false, rect.size, .zero)
      let row = rect.insetBy(dx: 5, dy: 0)
      surface.place(in: row.insetBy(dx: 0, dy: 1))
      var (leading, trailing) = (CGFloat(0), row.width)
      func place(_ view: UIView, from start: CGFloat, width: CGFloat) {
        view.place(in: CGRect(x: rtl ? row.maxX - start - width : row.minX + start, y: row.minY, width: max(0, width), height: row.height))
      }
      for button in [toggleButton, projectButton] where !button.isHidden {
        place(button, from: leading, width: 44)
        leading += 44
      }
      for action in [conversation, controls, add] where !action.isHidden {
        let width = max(44, action.contentSizeThatFits(height: row.height).width)
        trailing -= width
        place(action, from: trailing, width: width)
      }
      place(strip.isHidden ? titleLabel : strip, from: leading, width: max(0, trailing - leading))
    }
  }
  private enum PhoneSidebarLayout: Equatable {
    case folded, drawer, columns
    init(posture: HingePosture, width: CGFloat) { self = posture == .closed ? .folded : (width >= 760 ? .columns : .drawer) }
    func sidebarWidth(in width: CGFloat) -> CGFloat {
      switch self {
      case .folded: max(0, width - 24)
      case .drawer: min(320, (width * 0.48).rounded())
      case .columns: min(320, width)
      }
    }
  }
  final class WorkspaceColumns: NativeLayoutView {
    let columns: ShellColumns
    let (detail, section) = (NativeSlot(), NativeValue<PhoneSidebarSection>.local(.home))
    var (onLayoutChange, onPeekChange): ((() -> Void)?, (() -> Void)?) = (nil, nil)
    private var context = NativeViewContext()
    private let (sidebar, leading, divider) = (NativeSlot(), UIView(), UIView())
    let page = UIView()
    private let (backdrop, header) = (PhoneSidebarBackdrop(frame: .zero), PhoneWorkspaceHeader(frame: .zero))
    private var (temporarySidebar, columnsSidebar, initialized, pending, covered) = (false, true, false, false, false)
    private var (placement, destination, backdropLayout, tabs, items): (Placement?, SidebarDestination?, PhoneSidebarLayout?, TabStripContent?, ConversationToolbarItems?) = (nil, nil, nil, nil, nil)
    init(columns: ShellColumns) {
      self.columns = columns
      super.init(frame: .zero)
      (clipsToBounds, divider.backgroundColor, leading.backgroundColor, page.backgroundColor) = (true, PhoneSidebarStyle.divider, PhoneSidebarStyle.surface, .systemBackground)
      leading.addSubviews([sidebar, divider])
      page.addSubviews([detail, header, backdrop])
      addSubviews([leading, page])
      backdrop.close = { [weak self] in self?.closeSidebar() }
      header.toggle = { [weak self] in self?.toggle() }
      header.projects = { [weak self] in
        self?.section.value = .projects
        self?.setSidebar(true)
      }
      let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(openFromEdge(_:)))
      edge.edges = .left
      addGestureRecognizer(edge)
    }
    private func isSidebarVisible(_ layout: PhoneSidebarLayout) -> Bool { layout == .columns ? columnsSidebar : temporarySidebar }
    func prepare(in context: NativeViewContext) {
      (self.context, backdropLayout) = (context, nil)
      let rtl = context.isRightToLeft
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      for case let edge as UIScreenEdgePanGestureRecognizer in gestureRecognizers ?? [] { edge.edges = rtl ? .right : .left }
      if bounds.width > 0 { placement = placement(for: bounds.size) }
      requestLayout()
    }
    private struct Placement: Equatable {
      var layout: PhoneSidebarLayout
      var (vertical, compact, short, usesMenu): (Bool, Bool, Bool, Bool)
    }
    private func placement(for size: CGSize) -> Placement {
      let (phone, hinge) = (traitCollection.userInterfaceIdiom == .phone, context.hasDeviceHinge)
      let small = ShortWindowLayout.horizontalClass(horizontal: traitCollection.horizontalSizeClass, vertical: traitCollection.verticalSizeClass) == .compact || size.width < 560
      // The keyboard shortens the panes but leaves the enclosing workspace unchanged.
      let display = superview?.bounds.size ?? size
      let vertical = hinge && display.width > display.height && context.hingePosture != .closed
      let layout = hinge ? PhoneSidebarLayout(posture: context.hingePosture, width: size.width) : (small || phone ? .folded : .columns)
      return Placement(layout: layout, vertical: vertical, compact: small, short: size.height < 320, usesMenu: !vertical && (hinge || phone))
    }
    private var current: Placement { placement ?? placement(for: bounds.size) }
    func destination(_ selection: NativeValue<SidebarDestination?>) -> NativeValue<SidebarDestination?> {
      NativeValue({ selection.value }, { [weak self] value in
        selection.value = value
        if value != nil, self?.current.layout != .columns { self?.closeSidebar() }
      })
    }
    func selected(_ destination: SidebarDestination?) {
      guard !initialized || self.destination != destination else { return }
      (self.destination, initialized, temporarySidebar) = (destination, true, destination == nil)
      configureHeader()
      requestLayout()
    }
    func toggle() { setSidebar(!isSidebarVisible(current.layout)) }
    func closeSidebar() { setSidebar(false) }
    @objc private func openFromEdge(_ gesture: UIScreenEdgePanGestureRecognizer) {
      guard gesture.state == .ended, !isSidebarVisible(current.layout) else { return }
      let translation = gesture.translation(in: self).x
      if (context.isRightToLeft ? -translation : translation) > 36 { setSidebar(true) }
    }
    override func accessibilityPerformEscape() -> Bool {
      guard current.layout != .columns, temporarySidebar else { return false }
      closeSidebar()
      return true
    }
    private func setSidebar(_ shown: Bool) {
      let layout = current.layout
      guard isSidebarVisible(layout) != shown else { return }
      layoutIfNeeded()
      if layout == .columns { columnsSidebar = shown } else { temporarySidebar = shown }
      header.sidebarShown(shown)
      requestLayout()
      guard layout != .columns, !context.accessibilityReduceMotion, window != nil else { return }
      UIView.animate(withDuration: Theme.Motion.disclosure, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) { self.layoutIfNeeded() }
    }
    func installCanvas(_ canvas: ThemeBackdrop) {
      page.insertSubview(canvas, at: 0)
      canvas.frame = page.bounds
    }
    func installInShell(_ shell: NativeView) {
      (shell.keyboardLayoutGuide.usesBottomSafeArea, translatesAutoresizingMaskIntoConstraints) = (false, false)
      NSLayoutConstraint.activate([
        leadingAnchor.constraint(equalTo: shell.leadingAnchor), trailingAnchor.constraint(equalTo: shell.trailingAnchor),
        topAnchor.constraint(equalTo: shell.topAnchor), bottomAnchor.constraint(equalTo: shell.keyboardLayoutGuide.topAnchor),
      ])
    }
    func placeInShell(_ rect: CGRect) {}
    func showSidebar(_ input: SidebarView, in context: NativeViewContext) {
      sidebar.showSidebar(context.hasDeviceHinge ? input.phoneNavigation(section) { [weak self] in self?.closeSidebar() } : input, in: context)
    }
    func showTabs(_ tabs: TabStripContent?, in context: NativeViewContext) {
      self.tabs = tabs
      configureHeader()
    }
    func detailContext(_ context: NativeViewContext) -> NativeViewContext {
      let position = current
      var values = context
      (values.usesVerticalSessionToolbar, values.usesCompactHeightComposer, values.usesPhoneTabMenu) = (position.vertical, position.short && position.compact, position.usesMenu && tabs != nil)
      values.tabsInTitlebar = tabs != nil && (position.usesMenu || (!position.compact && !position.vertical))
      if position.compact { values.layoutWidth = .compact }
      return values
    }
    func title(_ title: String, subtitle: String) { header.title(title, subtitle: subtitle) }
    func showConversation(_ items: ConversationToolbarItems?) {
      self.items = items
      configureHeader()
    }
    private func configureHeader() {
      let position = current
      header.sidebarShown(isSidebarVisible(position.layout))
      header.configure(tabs, session: items, showProjects: context.hasDeviceHinge && position.layout == .folded && destination == nil, in: detailContext(context))
      requestLayout()
    }
    override func arrange(in rect: CGRect) {
      guard rect.width > 0, rect.height > 0 else { return }
      let next = placement(for: rect.size)
      if placement != next {
        placement = next
        if !pending {
          pending = true
          Task { @MainActor [weak self] in
            self?.pending = false
            self?.onLayoutChange?()
          }
        }
      }
      let (rtl, layout) = (context.isRightToLeft, next.layout)
      let (shown, obscured) = (isSidebarVisible(layout), isSidebarVisible(layout) && layout != .columns)
      let span = context.hasDeviceHinge ? layout.sidebarWidth(in: rect.width) : layout == .columns ? min(320, (rect.width * 0.34).rounded()) : rect.width
      let offset = shown && layout != .drawer ? span : 0
      let width = layout == .columns ? max(0, rect.width - offset) : rect.width
      let travel = layout == .drawer && !shown ? -span : 0
      leading.place(in: CGRect(x: rtl ? rect.width - span - travel : travel, y: 0, width: span, height: rect.height))
      (leading.layer.zPosition, leading.isUserInteractionEnabled, leading.accessibilityElementsHidden) = (layout == .drawer ? 1 : 0, shown, !shown)
      sidebar.place(in: leading.bounds)
      divider.place(in: CGRect(x: rtl ? 0 : max(0, span - 1), y: 0, width: 1, height: rect.height))
      page.place(in: CGRect(x: rtl ? rect.width - width - offset : offset, y: 0, width: width, height: rect.height))
      updateBackdrop(for: layout, obscured: obscured)
      layoutPage(next, sidebarVisible: shown && layout == .columns, rtl: rtl)
    }
    private func layoutPage(_ next: Placement, sidebarVisible: Bool, rtl: Bool) {
      var safe = safeAreaInsets
      if sidebarVisible { if rtl { safe.right = 0 } else { safe.left = 0 } }
      var insets = context.hasDeviceHinge && { if case .session = destination { true } else { false } }() ? page.belowCornerInsets(safe) : safe
      placeHeader(vertical: next.vertical, rtl: rtl, area: page.bounds.inset(by: next.vertical ? insets : safe))
      if next.vertical {
        if rtl { insets.left = max(insets.left, header.frame.maxX + 4) } else { insets.right = max(insets.right, page.bounds.width - header.frame.minX + 4) }
      } else {
        insets.top = header.frame.maxY + 4
      }
      detail.place(in: page.bounds.inset(by: insets))
    }
    private func updateBackdrop(for layout: PhoneSidebarLayout, obscured: Bool) {
      if backdropLayout != layout || covered != obscured {
        (backdropLayout, covered) = (layout, obscured)
        backdrop.apply(layout: layout, shown: obscured, in: context)
      }
      backdrop.isUserInteractionEnabled = obscured
      backdrop.place(in: page.bounds)
      (detail.accessibilityElementsHidden, header.accessibilityElementsHidden, detail.isUserInteractionEnabled, header.isUserInteractionEnabled) = (obscured, obscured, !obscured, !obscured)
    }
    private func placeHeader(vertical: Bool, rtl: Bool, area: CGRect) {
      if vertical {
        let rail: CGFloat = 46
        let origin = rtl ? area.minX + 6 : area.maxX - rail - 6
        let column = CGRect(x: origin, y: area.minY, width: rail, height: area.height)
        let top = max(area.minY, page.topCornerOcclusions.filter { column.intersects($0) }.map(\.maxY).max() ?? 0) + 8
        header.place(in: CGRect(x: origin, y: top, width: rail, height: max(0, area.maxY - top - 8)))
      } else {
        let gutter: CGFloat = area.minY == 0 ? 12 : 0
        let (left, right) = (area.minX == 0 ? gutter : 0, area.maxX == page.bounds.maxX ? gutter : 0)
        header.place(in: CGRect(x: area.minX + left, y: area.minY + 4, width: max(0, area.width - left - right), height: 44))
      }
    }
  }
#endif
