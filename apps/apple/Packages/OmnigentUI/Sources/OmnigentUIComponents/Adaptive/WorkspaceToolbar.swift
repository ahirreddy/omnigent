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
  enum Phase: Equatable { case hidden, revealing(Int), shown, hiding(Int) }
  struct Timer: Equatable {
    let token: Int
    let delay: Duration
  }
  static let edgeWidth: CGFloat = 6
  static let (revealDelay, hideDelay) = (Duration.milliseconds(120), Duration.milliseconds(350))
  private(set) var phase: Phase
  private var lastToken = 0
  init(isShown: Bool = false) { phase = isShown ? .shown : .hidden }
  var isShown: Bool { if case .shown = phase { true } else if case .hiding = phase { true } else { false } }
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
    static let (side, gap, points): (CGFloat, CGFloat, CGFloat) = (24, 2, 13)
    static func style(_ button: NSButton) { (button.symbolConfiguration, button.contentTintColor) = (.init(pointSize: points, weight: .medium), .labelColor) }
    static func slot(_ view: NSView) -> NSView {
      guard let button = view as? ContentAction, button.imagePosition == .imageOnly else { return view }
      style(button)
      return SizedContent(button, width: side, height: side)
    }
  }
  final class WorkspaceToolbar: NSObject, NSToolbarDelegate {
    typealias ID = NSToolbarItem.Identifier
    private static let (sidebar, share, separator, tabs, controls, actions) = (
      ID("workspace.sidebar"), ID("workspace.share"), ID("workspace.separator"),
      ID("workspace.tabs"), ID("workspace.controls"), ID("workspace.actions")
    )
    private let (bar, split, space): (NSToolbar, NSSplitView, TitlebarStripSpace)
    private let (anchor, strip, controls, actions) = (TitlebarStripAnchorView(), ToolbarSlot(frame: .zero), ToolbarSlot(frame: .zero), ToolbarSlot(frame: .zero))
    private let (sizing, overflow) = (NativeObservation(), NativeObservation())
    private weak var host: NSWindow?
    private weak var shareButton: ContentAction?
    private var (context, hasTabs, compact, savedTransparency, sidebarHidden) = (NativeViewContext(), false, false, false, false)
    private var (currentTabs, currentConversation): (TabStripContent?, ConversationToolbarItems?) = (nil, nil)
    private var (sessionTitle, savedTitleVisibility): ((name: String, subtitle: String)?, NSWindow.TitleVisibility) = (nil, .visible)
    private(set) var showsStrip = false
    var toggle: (() -> Void)?
    init(split: NSSplitView, space: TitlebarStripSpace) {
      (bar, self.split, self.space, sidebarHidden) = (NSToolbar(identifier: "workspace.toolbar"), split, space, space.isSidebarHidden)
      super.init()
      (bar.displayMode, bar.delegate, anchor.space) = (.iconOnly, self, space)
      strip.addSubview(anchor)
      sizing.start({ Measurement(width: space.stripWidth(sidebarHidden: space.isSidebarHidden), hidden: space.isSidebarHidden) }, deliver: { [weak self] measurement in
        guard let self else { return }
        let visibilityChanged = self.sidebarHidden != measurement.hidden
        self.sidebarHidden = measurement.hidden
        (strip.fixedWidth, anchor.isSidebarHidden) = (measurement.width, measurement.hidden)
        anchor.sizeItem()
        if visibilityChanged { self.synchronize() }
      })
      overflow.bind({ space.stripOffer }, update: { [weak self] _ in
        guard let self, showsStrip, host != nil, let index = bar.items.firstIndex(where: { $0.itemIdentifier == Self.tabs }) else { return }
        bar.removeItem(at: index)
        bar.insertItem(withItemIdentifier: Self.tabs, at: index)
      })
    }
    private struct Measurement: Equatable { let (width, hidden): (CGFloat, Bool) }
    func prepareForSidebar(span: CGFloat) {
      if showsStrip { anchor.narrow(to: TitlebarMetrics.stripWidth(detailWidth: space.detailWidth - span, isSidebarHidden: false, trailingItems: space.trailingItems, controlWidth: space.controlWidth)) }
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
      (self.compact, hasTabs, showsStrip, currentTabs) = (compact, tabs != nil, tabs != nil && !compact, tabs)
      self.context = context.setting(\.tabsInTitlebar, showsStrip)
      strip.showStrip(showsStrip ? tabs : nil, in: self.context)
      updateControls(hadTabs: hadTabs, wasCompact: wasCompact)
      synchronize()
    }
    private func updateControls(hadTabs: Bool, wasCompact: Bool) {
      if let tabs = currentTabs, compact {
        controls.content = TabSwitcherButton(state: tabs.state, actions: tabs.actions).makeView(in: context)
      } else if let tabs = currentTabs {
        #if DEBUG
          RenderTally.count("tab controls")
        #endif
        var buttons = TabStripControls(state: tabs.state, actions: tabs.actions)
        buttons.terminalSplit = currentConversation?.terminalSplit
        if let mounted = controls.content, hadTabs, !wasCompact { buttons.update(mounted, in: context) } else { controls.content = buttons.makeView(in: context) }
      } else { controls.content = context.sessionlessNewTab?(context) }
    }
    private var showsLeadingShare: Bool {
      !sidebarHidden && currentConversation?.extras.share != nil && currentConversation?.isRegular == true
    }
    private func syncShareButton() {
      guard let shareButton else { return }
      let reason = currentConversation?.state.shareUnavailableReason
      shareButton.isEnabled = context.isEnabled && reason == nil
      shareButton.explain(reason ?? "Share this session")
    }
    func conversation(_ items: ConversationToolbarItems?) {
      let hadLeadingShare = showsLeadingShare
      let hadTerminalSplit = currentConversation?.terminalSplit != nil
      currentConversation = items
      syncShareButton()
      if showsStrip, (hadTerminalSplit || items?.terminalSplit != nil) {
        updateControls(hadTabs: hasTabs, wasCompact: compact)
      }
      let actionsChanged = actions.showConversation(items, in: context)
      if actionsChanged || hadLeadingShare != showsLeadingShare || hadTerminalSplit != (items?.terminalSplit != nil) {
        synchronize()
      }
    }
    private var identifiers: [ID] {
      [Self.sidebar] + (showsLeadingShare ? [Self.share] : []) + [Self.separator]
        + (showsStrip ? [Self.tabs] : []) + [.flexibleSpace]
        + (controls.content != nil ? [Self.controls] : [])
        + (actions.content != nil ? [Self.actions] : [])
    }
    // Reserve new buttons before AppKit can fold the strip at its previous width.
    private func reserveControls() {
      let width = controls.fittingSize.width + actions.fittingSize.width + TitlebarMetrics.trailingWidth(items: 0) + Theme.Spacing.small
      guard space.controlWidth != width else { return }
      let delta = width - space.controlWidth
      space.controlWidth = width
      if let room = space.measuredRoom {
        space.measuredRoom = (max(0, room.reserved + delta), room.sidebarHidden)
      }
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
      for (index, identifier) in desired.enumerated() where index >= bar.items.count || bar.items[index].itemIdentifier != identifier { bar.insertItem(withItemIdentifier: identifier, at: index) }
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [ID] { [Self.sidebar, Self.share, Self.separator, Self.tabs, .flexibleSpace, Self.controls, Self.actions] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [ID] { identifiers }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: ID, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
      if id == Self.separator { return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split, dividerIndex: 0) }
      let item = NSToolbarItem(itemIdentifier: id)
      switch id {
      case Self.sidebar:
        item.label = String(localized: "Toggle Sidebar", locale: context.locale)
        let action = ContentAction(item.label, symbol: "sidebar.leading", iconOnly: true, in: context) { [weak self] in self?.toggle?() }
        (item.view, item.visibilityPriority) = (WorkspaceToolbarIcon.slot(action.named("sidebar-toggle")), .high)
      case Self.share:
        item.label = String(localized: "Share", locale: context.locale)
        let action = ContentAction(item.label, symbol: "person.badge.plus", iconOnly: true, in: context) { [weak self] in
          self?.currentConversation?.showShare()
        }
        shareButton = action
        syncShareButton()
        (item.view, item.visibilityPriority) = (WorkspaceToolbarIcon.slot(action.named("header-share")), .high)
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
    static let duration: CFTimeInterval = 0.25
    static let collapse: CAAnimation = {
      let animation = CABasicAnimation()
      animation.duration = 0
      return animation
    }()
    static let animationKey = "sidebar slide"
    static var holdsAnimations = false
    weak var controller: NSSplitViewController?
    let mode: SidebarSlideMode
    private weak var sidebarItem: NSSplitViewItem?
    private var (watch, start): (NSKeyValueObservation?, Start?) = (nil, nil)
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
    }
    init(_ controller: NSSplitViewController, mode: SidebarSlideMode) {
      (self.controller, self.mode) = (controller, mode)
      guard let sidebar = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) else { return }
      (sidebarItem, sidebar.animations) = (sidebar, ["collapsed": Self.collapse])
      watch = sidebar.observe(\.isCollapsed, options: [.prior, .old, .new]) { [weak self] _, change in
        let (isPrior, changed) = (change.isPrior, change.oldValue != change.newValue)
        MainActor.assumeIsolated { if isPrior { self?.willSlide() } else if changed { self?.didSlide() } else { Self.settle() } }
      }
    }
    nonisolated static func collapsesAtOnce(_ item: NSSplitViewItem) -> Bool { (item.animations["collapsed"] as? CAAnimation)?.duration == 0 }
    private var detailItem: NSSplitViewItem? { controller?.splitViewItems.last { $0.behavior == .default && $0 !== sidebarItem } }
    private func willSlide() {
      finish()
      Self.holdsAnimations = true
      Self.holdAnimationGroup()
      guard mode == .prerendered, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        let controller, controller.isViewLoaded, let window = unsafe controller.view.window,
        window.isVisible, !window.inLiveResize, let sidebar = sidebarItem, let detail = detailItem?.viewController.view
      else { return }
      start = Start(hides: !sidebar.isCollapsed, detail: detail.convert(detail.bounds, to: nil))
      for layer in [controller.splitView.layer, Self.titlebar(in: window)?.layer].compactMap({ $0 }) {
        let transition = CATransition()
        (transition.type, transition.duration, transition.timingFunction) = (.fade, Self.duration, CAMediaTimingFunction(name: .easeInEaseOut))
        layer.add(transition, forKey: kCATransition)
        transitions.append(layer)
      }
    }
    private func didSlide() {
      let revision = generation
      MainRunLoop.onMain { [weak self] in
        if self?.generation == revision { self?.animate() }
        Self.settle()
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
      guard let controller, let window = unsafe controller.view.window, let detail = detailItem?.viewController.view, let detailLayer = detail.layer else {
        finish()
        return
      }
      let generation = generation
      window.layoutIfNeeded()
      guard self.generation == generation else { return }
      isSliding = true
      let split = controller.splitView
      let bounds = split.convert(split.bounds, to: nil)
      holdClicks(in: window)
      let end = detail.convert(detail.bounds, to: nil)
      let timing = CAMediaTimingFunction(name: .easeInEaseOut)
      withoutLayerAnimations {
        let ends: @Sendable () -> Void = { [weak self] in
          MainActor.assumeIsolated {
            guard let self, generation == self.generation else { return }
            self.finish()
          }
        }
        CATransaction.setCompletionBlock(ends)
        MainRunLoop.perform(after: Self.duration + 0.25, ends)
        if let parent = unsafe detail.superview { clip(parent.layer) }
        let shift = start.detail.midX - end.midX
        if shift != 0 { slide(detailLayer, from: shift, timing: timing) }
        if !start.hides, let sidebar = sidebarItem?.viewController.view, let sidebarLayer = sidebar.layer {
          let frame = sidebar.convert(sidebar.bounds, to: nil)
          let offset = frame.midX > end.midX ? bounds.maxX - frame.minX : bounds.minX - frame.maxX
          slide(sidebarLayer, from: offset, timing: timing)
        }
      }
    }
    private func slide(_ layer: CALayer, from: CGFloat, timing: CAMediaTimingFunction) {
      let move = CABasicAnimation(keyPath: "transform.translation.x")
      (move.fromValue, move.toValue, move.duration, move.timingFunction, move.fillMode, move.isRemovedOnCompletion) = (from, 0, Self.duration, timing, .both, false)
      layer.add(move, forKey: Self.animationKey)
      moved.append(layer)
    }
    private func clip(_ layer: CALayer?) {
      guard let layer, !layer.masksToBounds else { return }
      clipped.append((layer, layer.masksToBounds))
      layer.masksToBounds = true
    }
    private func holdClicks(in window: NSWindow) {
      guard clicks == nil else { return }
      let number = window.windowNumber
      clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
        guard event.windowNumber == number else { return event }
        return MainActor.assumeIsolated { self?.isSliding == true } ? nil : event
      }
    }
    func finish() {
      (start, generation) = (nil, generation + 1)
      for layer in moved { layer.removeAnimation(forKey: Self.animationKey) }
      for layer in transitions { layer.removeAnimation(forKey: kCATransition) }
      for (layer, wasMasking) in clipped { layer.masksToBounds = wasMasking }
      if let clicks { NSEvent.removeMonitor(clicks) }
      (moved, transitions, clipped, clicks, isSliding) = ([], [], [], nil, false)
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
    var close: (() -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      (accessibilityIdentifier, alpha) = ("phone-sidebar-dismiss", 0)
      addTarget(self, action: #selector(dismiss), for: .primaryActionTriggered)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func apply(layout: PhoneSidebarLayout, shown: Bool, progress: CGFloat? = nil, in context: NativeViewContext) {
      (semanticContentAttribute, accessibilityLabel) = (context.isRightToLeft ? .forceRightToLeft : .forceLeftToRight, String(localized: "Close sidebar", locale: context.locale))
      let dim: CGFloat = layout == .drawer ? 0.24 : (context.isDark ? 0.26 : 0.12)
      (backgroundColor, isEnabled, isAccessibilityElement) = (UIColor.black.withAlphaComponent(dim), shown, shown)
      let target: CGFloat = progress ?? (shown ? 1 : 0)
      guard alpha != target else { return }
      if progress != nil || context.accessibilityReduceMotion || window == nil { alpha = target } else {
        UIView.animate(withDuration: Theme.Motion.feedback, delay: 0, options: .beginFromCurrentState) { self.alpha = target }
      }
    }
    @objc private func dismiss() { close?() }
  }
  /// Soft single-pass canvas fade at the top edge when chat scrolls under floating glass pills.
  private final class TopScrollEdgeMist: UIView {
    private let canvasFade = CAGradientLayer()
    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      canvasFade.startPoint = CGPoint(x: 0.5, y: 0)
      canvasFade.endPoint = CGPoint(x: 0.5, y: 1)
      canvasFade.locations = [0, 0.38, 0.72, 1]
      layer.addSublayer(canvasFade)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func configure(in context: NativeViewContext) {
      let color = (context.omnigentTheme.palette(for: context.colorScheme).canvas ?? .systemBackground)
        .resolvedColor(with: traitCollection)
      withoutLayerAnimations {
        canvasFade.colors = [
          color.withAlphaComponent(0.96).cgColor,
          color.withAlphaComponent(0.76).cgColor,
          color.withAlphaComponent(0.28).cgColor,
          color.withAlphaComponent(0).cgColor,
        ]
      }
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      withoutLayerAnimations {
        canvasFade.frame = bounds
      }
    }
  }
  private final class PhoneWorkspaceBottomBar: NativeLayoutView {
    enum Slot: Int, CaseIterable {
      case chat, tasks, agents, tabs
      var identifier: String {
        switch self {
        case .chat: "phone-bottom-chat"
        case .tasks: "phone-bottom-tasks"
        case .agents: "phone-bottom-agents"
        case .tabs: "phone-bottom-tabs"
        }
      }
      var title: String {
        switch self {
        case .chat: "Chat"
        case .tasks: "Tasks"
        case .agents: "Agents"
        case .tabs: "Tabs"
        }
      }
    }
    static let barHeight: CGFloat = 44
    private let controlsButton = UIButton(type: .system)
    private let selectionPill = UIView()
    private let overview = TabOverviewAnchor()
    private let buttons: [Slot: UIButton]
    private var activeSlot: Slot?
    private var isAnimatingPill = false
    private var (tabs, session, context, rtl): (TabStripContent?, ConversationToolbarItems?, NativeViewContext, Bool) = (nil, nil, .init(), false)
    var hasControls: Bool { session?.harnessMenus != nil }
    override init(frame: CGRect) {
      var made: [Slot: UIButton] = [:]
      for slot in Slot.allCases {
        let button = UIButton(type: .system)
        button.accessibilityIdentifier = slot.identifier
        button.isPointerInteractionEnabled = true
        made[slot] = button
      }
      buttons = made
      super.init(frame: frame)
      hitTestBehavior = .passThroughBackground
      identify("phone-bottom-bar")
      selectionPill.isUserInteractionEnabled = false
      selectionPill.layer.cornerCurve = .continuous
      controlsButton.accessibilityIdentifier = "phone-bottom-controls"
      controlsButton.isPointerInteractionEnabled = true
      controlsButton.showsMenuAsPrimaryAction = true
      controlsButton.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] done in
          done(self?.buildControlsMenu() ?? [])
        },
      ])
      addSubviews(
        [selectionPill, overview] + [.chat, .tasks, .agents].compactMap { made[$0] }
        + [controlsButton] + [made[.tabs]].compactMap(\.self))
      for slot in Slot.allCases {
        made[slot]?.addAction(UIAction { [weak self] _ in self?.activate(slot) }, for: .primaryActionTriggered)
      }
    }
    private func buildControlsMenu() -> [UIMenuElement] {
      session?.harnessMenus?.bottomControlMenuElements(in: context) ?? []
    }
    func configure(_ tabs: TabStripContent?, session: ConversationToolbarItems?, in context: NativeViewContext) {
      (self.tabs, self.session, self.context, rtl) = (tabs, session, context, context.isRightToLeft)
      let showControls = hasControls
      controlsButton.isHidden = !showControls
      if let menus = session?.harnessMenus {
        let isFullAccess = menus.approval?.modes.selected?.risk == .fullAccess
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: "speedometer", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        cfg.contentInsets = .zero
        cfg.baseForegroundColor = isFullAccess ? .systemOrange : .secondaryLabel
        controlsButton.configuration = cfg
        controlsButton.isEnabled = context.isEnabled
        controlsButton.alpha = context.isEnabled ? 1 : 0.42
        controlsButton.accessibilityLabel = context.locale.loc("Model, effort, and permissions")
        let summary = [
          menus.configuration?.configuration.modelTitle,
          menus.configuration?.configuration.effortTitle,
          menus.approval?.modes.selected?.label,
        ].compactMap(\.self).joined(separator: ", ")
        controlsButton.accessibilityValue = summary.isEmpty ? nil : summary
      }
      guard let tabs else { return }
      overview.show(state: tabs.state, actions: tabs.actions, in: context)
      let selectedKind = tabs.state.selected?.kind
      let nextActive: Slot = switch selectedKind {
      case .chat, nil: .chat
      case .tasks: .tasks
      case .agents: .agents
      default: .tabs
      }
      let slotChanged = activeSlot != nil && activeSlot != nextActive
      activeSlot = nextActive
      let options = tabs.actions.newTabMenu?()
      let hasTasks = tabs.state.tabs.contains { $0.kind == .tasks } || options?.actions.openTasks != nil
      let hasAgents = tabs.state.tabs.contains { $0.kind == .agents } || options?.actions.openAgents != nil
      let switcherTabs = tabs.state.tabs.filter { !$0.isExcludedFromPhoneSwitcher }
      let count = max(1, switcherTabs.count)
      selectionPill.backgroundColor = UIColor.label.withAlphaComponent(context.isDark ? 0.14 : 0.075)
      for slot in Slot.allCases {
        guard let button = buttons[slot] else { continue }
        let selected = slot == nextActive
        let slotAvailable: Bool = switch slot {
        case .chat: !tabs.state.tabs.isEmpty
        case .tasks: hasTasks
        case .agents: hasAgents
        case .tabs: true
        }
        let enabled = context.isEnabled && slotAvailable
        let symbol: String = switch slot {
        case .chat: selected ? "bubble.left.and.text.bubble.right.fill" : "bubble.left.and.text.bubble.right"
        case .tasks: "checklist"
        case .agents: selected ? "cpu.fill" : "cpu"
        case .tabs: selected ? "square.on.square.fill" : "square.on.square"
        }
        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: selected ? .semibold : .medium))
        cfg.contentInsets = .zero
        cfg.baseForegroundColor = selected ? .label : .secondaryLabel
        button.configuration = cfg
        button.isEnabled = enabled
        button.alpha = enabled ? 1 : 0.42
        button.accessibilityLabel = slot == .tabs ? context.locale.loc("Tab switcher, \(count) tabs") : context.locale.loc(.init(slot.title))
        button.accessibilityTraits = selected ? [.button, .selected] : [.button]
        if slot == .tabs {
          let openItems: [TabMenuEntry] = switcherTabs.map { tab in
            .action(.init(title: tab.displayTitle, symbol: tab.kind.systemImage, checked: tab.id == tabs.state.selectedID) { tabs.actions.select(tab.id) })
          }
          let newItem: [TabMenuEntry] = (openItems.isEmpty ? [] : [.divider]) + [
            .action(.init(title: context.locale.loc("New Tab"), symbol: "plus", run: tabs.actions.newTab)),
          ]
          button.menu = MobileTabMenu.menu(openItems + newItem)
          button.showsMenuAsPrimaryAction = false
        }
      }
      positionSelectionPill(animated: slotChanged && !context.accessibilityReduceMotion && window != nil)
      requestLayout()
    }
    private func activate(_ slot: Slot) {
      guard let tabs else { return }
      switch slot {
      case .chat:
        if let target = tabs.state.tabs.first(where: { $0.kind == .chat }) ?? tabs.state.tabs.first {
          tabs.actions.select(target.id)
        }
      case .tasks:
        if let existing = tabs.state.tabs.first(where: { $0.kind == .tasks }) {
          tabs.actions.select(existing.id)
        } else {
          tabs.actions.newTabMenu?().actions.openTasks?()
        }
      case .agents:
        if let existing = tabs.state.tabs.first(where: { $0.kind == .agents }) {
          tabs.actions.select(existing.id)
        } else {
          tabs.actions.newTabMenu?().actions.openAgents?()
        }
      case .tabs:
        overview.open()
      }
    }
    private func slotIndex(for slot: Slot) -> Int {
      switch slot {
      case .chat: 0
      case .tasks: 1
      case .agents: 2
      case .tabs: hasControls ? 4 : 3
      }
    }
    private func itemFrame(at index: Int, count: Int, in rect: CGRect) -> CGRect {
      let slotWidth = rect.width / CGFloat(max(1, count))
      let visualIndex = rtl ? count - 1 - index : index
      return CGRect(x: rect.minX + CGFloat(visualIndex) * slotWidth, y: rect.minY, width: slotWidth, height: rect.height)
    }
    private func positionSelectionPill(animated: Bool) {
      guard bounds.width > 0, bounds.height > 0, let activeSlot else { return }
      let total = Slot.allCases.count + (hasControls ? 1 : 0)
      let slotRect = itemFrame(at: slotIndex(for: activeSlot), count: total, in: bounds)
      let pillW = min(62, max(44, slotRect.width - 10))
      let pillH = min(38, bounds.height - 4)
      let target = CGRect(x: slotRect.midX - pillW / 2, y: slotRect.midY - pillH / 2, width: pillW, height: pillH)
      let radius = pillH / 2
      if animated {
        isAnimatingPill = true
        UIView.animate(
          withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.3,
          options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
          self.selectionPill.frame = target
          self.selectionPill.layer.cornerRadius = radius
        } completion: { [weak self] _ in
          self?.isAnimatingPill = false
        }
      } else if !isAnimatingPill {
        selectionPill.place(in: target)
        selectionPill.layer.cornerRadius = radius
      }
    }
    override func arrange(in rect: CGRect) {
      let total = Slot.allCases.count + (hasControls ? 1 : 0)
      for slot in Slot.allCases {
        buttons[slot]?.place(in: itemFrame(at: slotIndex(for: slot), count: total, in: rect))
      }
      if hasControls {
        controlsButton.place(in: itemFrame(at: 3, count: total, in: rect))
      }
      positionSelectionPill(animated: false)
    }
  }
  private final class PassThroughHeaderScrollView: UIScrollView {
    override init(frame: CGRect) {
      super.init(frame: frame)
      canCancelContentTouches = false
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func touchesShouldCancel(in view: UIView) -> Bool {
      !(view is UIControl) && super.touchesShouldCancel(in: view)
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }
  }
  private final class PhoneWorkspaceHeader: NativeLayoutView {
    private static let minimalMenuIcon: UIImage = {
      let size = CGSize(width: 18, height: 18)
      return UIGraphicsImageRenderer(size: size).image { ctx in
        let cg = ctx.cgContext
        cg.setStrokeColor(UIColor.black.cgColor)
        cg.setLineWidth(2.0)
        cg.setLineCap(.round)
        cg.move(to: CGPoint(x: 1.5, y: 6.2))
        cg.addLine(to: CGPoint(x: 16.5, y: 6.2))
        cg.move(to: CGPoint(x: 1.5, y: 12.2))
        cg.addLine(to: CGPoint(x: 12.5, y: 12.2))
        cg.strokePath()
      }.withRenderingMode(.alwaysTemplate)
    }()
    private let (surface, leadingPill, statusPill, trailingPill, controlsViewport) = (
      ThemeBackdrop(.glass(), in: .init(), radius: 21),
      ThemeBackdrop(.glass(), in: .init(), radius: 22),
      ThemeBackdrop(.glass(), in: .init(), radius: 22),
      ThemeBackdrop(.glass(), in: .init(), radius: 22),
      PassThroughHeaderScrollView()
    )
    private let toggleButton = ContentAction("Open sidebar", symbol: "sidebar.leading", iconOnly: true, in: .init()) {}
    private let projectButton = ContentAction("Projects", symbol: "folder", iconOnly: true, in: .init()) {}
    private let add = ContentAction("New Tab", symbol: "plus", iconOnly: true, in: .init()) {}
    private let statusCluster = PhoneHeaderStatusCluster()
    private let titleLabel = NativeLabel(lines: 1)
    private let (strip, controls, conversation, inspector, harness) = (NativeSlot(), NativeSlot(), NativeSlot(), NativeSlot(), NativeSlot())
    private var (hadTabs, vertical, rtl) = (false, false, false)
    private var (sessionTitle, sessionSubtitle) = ("", "")
    var (toggle, projects): ((() -> Void)?, (() -> Void)?) = (nil, nil)
    override init(frame: CGRect) {
      super.init(frame: frame)
      hitTestBehavior = .passThroughBackground
      toggleButton.identify("phone-sidebar-toggle")
      projectButton.identify("phone-folded-projects")
      add.identify("phone-new-tab")
      toggleButton.invoke = { [weak self] in self?.toggle?() }
      projectButton.invoke = { [weak self] in self?.projects?() }
      titleLabel.align(.center)
      for button in [toggleButton, projectButton, add] {
        button.tintColor = .label
        button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 15)
      }
      addSubviews([surface, leadingPill, statusPill, trailingPill, controlsViewport])
      (controlsViewport.contentInsetAdjustmentBehavior, controlsViewport.delaysContentTouches, controlsViewport.showsVerticalScrollIndicator) = (.never, false, false)
      controlsViewport.addSubviews([toggleButton, projectButton, titleLabel, strip, statusCluster, add, controls, conversation, inspector, harness])
    }
    func sidebarShown(_ shown: Bool) { toggleButton.accessibilityLabel = shown ? "Close sidebar" : "Open sidebar" }
    func title(_ title: String, subtitle: String) {
      (sessionTitle, sessionSubtitle) = (title, subtitle)
      (titleLabel.value, titleLabel.accessibilityValue) = (title, subtitle)
    }
    func configure(_ tabs: TabStripContent?, session: ConversationToolbarItems?, alert: WorkspaceHeaderAlert? = nil, showProjects: Bool, in context: NativeViewContext) {
      (vertical, rtl) = (context.usesVerticalSessionToolbar, context.isRightToLeft)
      surface.configure(.glass(), in: context, radius: 21)
      leadingPill.configure(.glass(), in: context, radius: 22)
      statusPill.configure(.glass(), in: context, radius: 22)
      trailingPill.configure(.glass(), in: context, radius: 22)
      let minimalPhoneHeader = !vertical && context.usesPhoneTabMenu
      let phonePillHeader = !vertical && (context.usesPhoneTabMenu || UIDevice.current.userInterfaceIdiom == .phone)
      statusCluster.configure(phonePillHeader ? session : nil, alert: phonePillHeader ? alert : nil, in: context)
      toggleButton.configuration?.image = minimalPhoneHeader
        ? Self.minimalMenuIcon
        : UIImage(systemName: "sidebar.leading", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15))
      (titleLabel.font, titleLabel.isHidden, projectButton.isHidden) = (context.font(.subheadline, weight: .semibold), vertical || context.tabsInTitlebar || minimalPhoneHeader, !showProjects)
      if let selected = tabs?.state.selected, selected.kind != .chat, !selected.displayTitle.isEmpty {
        (titleLabel.value, titleLabel.accessibilityValue) = (selected.displayTitle, sessionTitle)
      } else {
        (titleLabel.value, titleLabel.accessibilityValue) = (sessionTitle, sessionSubtitle)
      }
      strip.showStrip(context.tabsInTitlebar ? tabs : nil, in: context)
      (strip.isHidden, add.isHidden, add.invoke) = (strip.content == nil, tabs == nil || !vertical, { tabs?.actions.newTab() })
      if let tabs {
        let buttons = context.usesPhoneTabMenu ? TabStripControls(menuFor: tabs, session: session) : (!context.tabsInTitlebar ? TabStripControls(switcherFor: tabs) : TabStripControls(state: tabs.state, actions: tabs.actions))
        if let content = controls.content, hadTabs { buttons.update(content, in: context) } else { controls.content = buttons.makeView(in: context) }
      } else {
        controls.content = !vertical && UIDevice.current.userInterfaceIdiom == .phone ? nil : context.sessionlessNewTab?(context)
      }
      (hadTabs, controls.isHidden) = (tabs != nil, controls.content == nil)
      conversation.showConversation(context.usesPhoneTabMenu ? nil : session, in: context)
      conversation.isHidden = conversation.content == nil
      if let session, vertical {
        (inspector.content, harness.content) = (PhoneInspectorToggle(isPresented: session.showsInspector).makeView(in: context), session.harnessMenus.map { SessionHarnessToolbar(menus: $0, sessionID: session.state.header.id).makeView(in: context) })
      } else { (inspector.content, harness.content) = (nil, nil) }
      (inspector.isHidden, harness.isHidden) = (inspector.content == nil, harness.content == nil)
      requestLayout()
    }
    override func arrange(in rect: CGRect) {
      controlsViewport.place(in: rect)
      if vertical {
        (surface.isHidden, leadingPill.isHidden, statusPill.isHidden, trailingPill.isHidden) = (false, true, true, true)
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
      let box = rect.standardized
      let floatingPills = strip.isHidden
      let row = box.insetBy(dx: min(floatingPills ? 14 : 5, box.width / 2), dy: 0)
      var (leading, trailing) = (CGFloat(0), row.width)
      let itemWidth: CGFloat = 44
      func place(_ view: UIView, from start: CGFloat, width: CGFloat) {
        view.place(in: CGRect(x: rtl ? row.maxX - start - width : row.minX + start, y: row.minY, width: max(0, width), height: row.height))
      }
      for button in [toggleButton, projectButton] where !button.isHidden {
        place(button, from: leading, width: itemWidth)
        leading += itemWidth
      }
      let trailingStart = trailing
      for action in [conversation, controls, add] where !action.isHidden {
        let width = max(itemWidth, action.contentSizeThatFits(height: row.height).width)
        trailing -= width
        place(action, from: trailing, width: width)
      }
      let trailingSpan = trailingStart - trailing
      if floatingPills {
        surface.isHidden = true
        let pillHeight = min(44, row.height)
        let pillY = row.midY - pillHeight / 2
        leadingPill.isHidden = leading <= 0
        if !leadingPill.isHidden {
          leadingPill.place(x: rtl ? row.maxX - leading : row.minX, y: pillY, width: leading, height: pillHeight)
        }
        trailingPill.isHidden = trailingSpan <= 0
        if !trailingPill.isHidden {
          trailingPill.place(x: rtl ? row.minX : row.minX + trailing, y: pillY, width: trailingSpan, height: pillHeight)
        }
        let showStatus = !statusCluster.isHidden && statusCluster.hasItems
        let statusGap: CGFloat = trailingSpan > 0 ? 8 : 0
        let maxStatusWidth = max(0, trailing - leading - statusGap - 8)
        if showStatus, maxStatusWidth >= 36 {
          let desired = max(44, statusCluster.contentSizeThatFits(height: pillHeight).width)
          let statusWidth = min(maxStatusWidth, desired)
          let statusStart = trailing - statusGap - statusWidth
          place(statusCluster, from: statusStart, width: statusWidth)
          statusPill.isHidden = false
          statusPill.place(x: rtl ? row.maxX - statusStart - statusWidth : row.minX + statusStart, y: pillY, width: statusWidth, height: pillHeight)
          trailing = statusStart
        } else {
          statusPill.isHidden = true
          if !statusCluster.isHidden { statusCluster.place(in: .zero) }
        }
        if !titleLabel.isHidden {
          let side = max(leading, trailingStart - trailing) + 8
          let centeredWidth = row.width - 2 * side
          if centeredWidth >= 110 {
            place(titleLabel, from: side, width: centeredWidth)
          } else {
            place(titleLabel, from: leading + 6, width: max(0, trailing - leading - 12))
          }
        }
      } else {
        (surface.isHidden, leadingPill.isHidden, statusPill.isHidden, trailingPill.isHidden) = (false, true, true, true)
        surface.place(in: row.insetBy(dx: 0, dy: min(1, row.height / 2)))
        place(strip, from: leading, width: max(0, trailing - leading))
      }
    }
  }
  private enum PhoneSidebarLayout: Equatable {
    case folded, drawer, columns
    init(posture: HingePosture, width: CGFloat) { self = posture == .closed ? .folded : (width >= 760 ? .columns : .drawer) }
    func sidebarWidth(in width: CGFloat) -> CGFloat {
      switch self {
      case .folded: min(336, max(240, (width * 0.84).rounded()))
      case .drawer: min(320, (width * 0.48).rounded())
      case .columns: min(320, width)
      }
    }
  }
  final class WorkspaceColumns: NativeLayoutView, UIGestureRecognizerDelegate {
    let columns: ShellColumns
    let (detail, section) = (NativeSlot(), NativeValue<PhoneSidebarSection>.local(.home))
    var (onLayoutChange, onPeekChange): ((() -> Void)?, (() -> Void)?) = (nil, nil)
    private var context = NativeViewContext()
    private let (sidebar, leading, sidebarVeil, divider) = (NativeSlot(), UIView(), UIView(), UIView())
    private let recessedBackdrop = ThemeBackdrop(.sidebar, in: .init())
    let page = UIView()
    private let pageCard = UIView()
    private let (backdrop, header, topMist, bottomBar) = (
      PhoneSidebarBackdrop(frame: .zero), PhoneWorkspaceHeader(frame: .zero), TopScrollEdgeMist(frame: .zero), PhoneWorkspaceBottomBar(frame: .zero)
    )
    private let edgePan = UIScreenEdgePanGestureRecognizer()
    private let closePan = UIPanGestureRecognizer()
    private var (temporarySidebar, columnsSidebar, initialized, pending, covered) = (false, true, false, false, false)
    private var interactiveProgress: CGFloat?
    private var (isAnimatingSlider, isSidebarSearching) = (false, false)
    private var (lastShadowBounds, lastShadowRadius): (CGRect, CGFloat) = (.zero, -1)
    private var lastFoldedPageSize: CGSize = .zero
    private var (placement, destination, backdropLayout, tabs, items): (Placement?, SidebarDestination?, PhoneSidebarLayout?, TabStripContent?, ConversationToolbarItems?) = (nil, nil, nil, nil, nil)
    private var headerAlert: WorkspaceHeaderAlert?
    init(columns: ShellColumns) {
      self.columns = columns
      super.init(frame: .zero)
      (clipsToBounds, divider.backgroundColor) = (true, PhoneSidebarStyle.divider)
      (sidebarVeil.backgroundColor, sidebarVeil.isUserInteractionEnabled, sidebarVeil.alpha) = (.black, false, 0)
      (page.clipsToBounds, page.backgroundColor, pageCard.clipsToBounds, pageCard.backgroundColor) = (false, .clear, true, .systemBackground)
      pageCard.layer.cornerCurve = .continuous
      leading.addSubviews([sidebar, sidebarVeil, divider])
      page.addSubview(pageCard)
      pageCard.addSubviews([detail, topMist, header, bottomBar, backdrop])
      topMist.isHidden = true
      recessedBackdrop.layer.zPosition = -1
      addSubviews([recessedBackdrop, leading, page])
      applyRecessedSurfaces()
      onAppearanceChange { [weak self] in
        guard let self else { return }
        self.applyRecessedSurfaces()
        self.topMist.configure(in: self.context)
      }
      backdrop.close = { [weak self] in self?.closeSidebar() }
      header.toggle = { [weak self] in self?.toggle() }
      header.projects = { [weak self] in
        self?.section.value = .projects
        self?.setSidebar(true)
      }
      edgePan.addTarget(self, action: #selector(handleEdgePan(_:)))
      edgePan.edges = .left
      edgePan.delegate = self
      addGestureRecognizer(edgePan)
      closePan.addTarget(self, action: #selector(handleClosePan(_:)))
      closePan.delegate = self
      backdrop.addGestureRecognizer(closePan)
    }
    private func applyRecessedSurfaces() {
      let surface = UIColor { traits in
        traits.userInterfaceStyle == .dark
          ? UIColor(white: 0.04, alpha: 1)
          : UIColor(white: 0.93, alpha: 1)
      }
      backgroundColor = surface
      leading.backgroundColor = surface
    }
    private func isSidebarVisible(_ layout: PhoneSidebarLayout) -> Bool { layout == .columns ? columnsSidebar : temporarySidebar }
    func prepare(in context: NativeViewContext) {
      (self.context, backdropLayout) = (context, nil)
      recessedBackdrop.configure(.sidebar, in: context)
      let rtl = context.isRightToLeft
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      edgePan.edges = rtl ? .right : .left
      if bounds.width > 0 { placement = placement(for: bounds.size) }
      configureHeader()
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
      let nextTemporary = destination == nil
      let changedTemporary = initialized && temporarySidebar != nextTemporary
      (self.destination, initialized, temporarySidebar) = (destination, true, nextTemporary)
      if changedTemporary, current.layout != .columns {
        (nextTemporary ? page : leading).endEditing(true)
      }
      configureHeader()
      requestLayout()
    }
    func toggle() { setSidebar(!isSidebarVisible(current.layout)) }
    func closeSidebar() { setSidebar(false) }
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      let layout = current.layout
      if gestureRecognizer === edgePan {
        return layout != .columns && !temporarySidebar
      }
      if gestureRecognizer === closePan {
        guard layout == .folded && temporarySidebar && !isSidebarSearching else { return false }
        let velocity = closePan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
      }
      return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
    @objc private func handleEdgePan(_ gesture: UIScreenEdgePanGestureRecognizer) {
      let layout = current.layout
      guard layout != .columns else { return }
      let span = max(1, sidebarSpan(for: layout, in: bounds.width))
      let delta = gesture.translation(in: self).x * (context.isRightToLeft ? -1 : 1)
      let velocity = gesture.velocity(in: self).x * (context.isRightToLeft ? -1 : 1)
      if layout == .folded {
        let progress = min(1, max(0, delta / span))
        switch gesture.state {
        case .began:
          page.endEditing(true)
          interactiveProgress = progress
          applyFoldedSlider(in: bounds, span: span, progress: progress, rtl: context.isRightToLeft)
        case .changed:
          interactiveProgress = progress
          applyFoldedSlider(in: bounds, span: span, progress: progress, rtl: context.isRightToLeft)
        case .ended, .cancelled, .failed:
          let shouldOpen = gesture.state == .ended && (progress > 0.32 || velocity > 420)
          finishInteractiveSlider(open: shouldOpen, velocity: abs(velocity) / span)
        default: break
        }
      } else if gesture.state == .ended, delta > 36 {
        setSidebar(true)
      }
    }
    @objc private func handleClosePan(_ gesture: UIPanGestureRecognizer) {
      guard current.layout == .folded else { return }
      let span = max(1, sidebarSpan(for: .folded, in: bounds.width))
      let delta = gesture.translation(in: self).x * (context.isRightToLeft ? -1 : 1)
      let velocity = gesture.velocity(in: self).x * (context.isRightToLeft ? -1 : 1)
      let progress = min(1, max(0, 1 + delta / span))
      switch gesture.state {
      case .began, .changed:
        interactiveProgress = progress
        applyFoldedSlider(in: bounds, span: span, progress: progress, rtl: context.isRightToLeft)
      case .ended, .cancelled, .failed:
        let shouldOpen = gesture.state != .ended || (progress > 0.65 && velocity > -420)
        finishInteractiveSlider(open: shouldOpen, velocity: abs(velocity) / span)
      default: break
      }
    }
    private func finishInteractiveSlider(open: Bool, velocity: CGFloat) {
      interactiveProgress = nil
      temporarySidebar = open
      (open ? page : leading).endEditing(true)
      header.sidebarShown(open)
      animateSliderTransition(initialVelocity: min(1.2, max(0.2, velocity)))
    }
    override func accessibilityPerformEscape() -> Bool {
      guard current.layout != .columns, temporarySidebar else { return false }
      closeSidebar()
      return true
    }
    private func setSidebarSearching(_ active: Bool) {
      guard isSidebarSearching != active else { return }
      isSidebarSearching = active
      if active, current.layout == .folded, !temporarySidebar {
        temporarySidebar = true
        header.sidebarShown(true)
      }
      animateSliderTransition(initialVelocity: 0.3)
    }
    private func setSidebar(_ shown: Bool) {
      let layout = current.layout
      guard isSidebarVisible(layout) != shown || (!shown && isSidebarSearching) else { return }
      interactiveProgress = nil
      if !shown, isSidebarSearching {
        isSidebarSearching = false
        (sidebar.content as? SidebarPane)?.exitPhoneSearch(notify: false)
      }
      layoutIfNeeded()
      if layout == .columns {
        columnsSidebar = shown
      } else {
        temporarySidebar = shown
        (shown ? page : leading).endEditing(true)
      }
      header.sidebarShown(shown)
      guard layout != .columns else {
        requestLayout()
        return
      }
      animateSliderTransition(initialVelocity: 0.35)
    }
    private func animateSliderTransition(initialVelocity: CGFloat) {
      let targetShown = temporarySidebar
      if current.layout == .folded {
        leading.isHidden = false
        recessedBackdrop.isHidden = false
      }
      isAnimatingSlider = true
      requestLayout()
      guard !context.accessibilityReduceMotion, window != nil else {
        isAnimatingSlider = false
        if current.layout == .folded, !targetShown, interactiveProgress == nil {
          leading.isHidden = true
          recessedBackdrop.isHidden = true
        }
        return
      }
      UIView.animate(
        withDuration: 0.38, delay: 0, usingSpringWithDamping: 0.90,
        initialSpringVelocity: initialVelocity,
        options: [.beginFromCurrentState, .allowUserInteraction]
      ) {
        self.layoutIfNeeded()
      } completion: { [weak self] _ in
        guard let self else { return }
        self.isAnimatingSlider = false
        if self.current.layout == .folded, !self.temporarySidebar, self.interactiveProgress == nil {
          self.leading.isHidden = true
          self.recessedBackdrop.isHidden = true
        }
      }
    }
    func installCanvas(_ canvas: ThemeBackdrop) {
      pageCard.insertSubview(canvas, at: 0)
      canvas.frame = pageCard.bounds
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
      var sidebarCtx = context
      sidebarCtx.isPhoneRecessedSidebar = current.layout == .folded && !context.hasDeviceHinge
      sidebarCtx.phoneSidebarSearchChanged = { [weak self] active in self?.setSidebarSearching(active) }
      sidebarCtx.phoneSidebarClose = { [weak self] in self?.closeSidebar() }
      sidebar.showSidebar(context.hasDeviceHinge ? input.phoneNavigation(section) { [weak self] in self?.closeSidebar() } : input, in: sidebarCtx)
    }
    func showTabs(_ tabs: TabStripContent?, in context: NativeViewContext) {
      self.tabs = tabs
      configureHeader()
    }
    func detailContext(_ context: NativeViewContext) -> NativeViewContext {
      let position = current
      var values = context
      (values.usesVerticalSessionToolbar, values.usesCompactHeightComposer, values.usesPhoneTabMenu) = (position.vertical, position.short && position.compact, position.usesMenu && tabs != nil)
      values.tabsInTitlebar = tabs != nil && !position.usesMenu && !position.compact && !position.vertical
      values.floatingTopHeaderInset = isFullBleedChatTop(position) ? 54 : 0
      if position.compact { values.layoutWidth = .compact }
      return values
    }
    private func isFullBleedChatTop(_ position: Placement) -> Bool {
      guard !position.vertical, position.usesMenu, tabs != nil else { return false }
      let selected = tabs?.state.selected
      let kind = selected?.kind
      return (kind == .chat || kind == nil) && selected?.viewMode != .terminal
    }
    func title(_ title: String, subtitle: String) { header.title(title, subtitle: subtitle) }
    func showConversation(_ items: ConversationToolbarItems?) {
      self.items = items
      configureHeader()
    }
    func showHeaderAlert(_ alert: WorkspaceHeaderAlert?) {
      headerAlert = alert
      configureHeader()
    }
    private func configureHeader() {
      let position = current
      let detailCtx = detailContext(context)
      topMist.configure(in: detailCtx)
      header.sidebarShown(isSidebarVisible(position.layout))
      header.configure(tabs, session: items, alert: headerAlert, showProjects: context.hasDeviceHinge && position.layout == .folded && destination == nil, in: detailCtx)
      bottomBar.configure(tabs, session: items, in: detailCtx)
      requestLayout()
    }
    private func sidebarSpan(for layout: PhoneSidebarLayout, in width: CGFloat) -> CGFloat {
      if context.hasDeviceHinge { return layout.sidebarWidth(in: width) }
      switch layout {
      case .columns: return min(320, (width * 0.34).rounded())
      case .drawer: return layout.sidebarWidth(in: width)
      case .folded: return layout.sidebarWidth(in: width)
      }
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
      let span = layout == .folded && isSidebarSearching ? rect.width : sidebarSpan(for: layout, in: rect.width)
      if layout == .folded {
        let progress = interactiveProgress ?? (temporarySidebar ? 1 : 0)
        applyFoldedSlider(in: rect, span: span, progress: progress, rtl: rtl)
        if interactiveProgress == nil || pageCard.bounds.size != lastFoldedPageSize {
          lastFoldedPageSize = pageCard.bounds.size
          layoutPage(next, sidebarVisible: false, rtl: rtl)
        }
        return
      }
      let (shown, obscured) = (isSidebarVisible(layout), isSidebarVisible(layout) && layout != .columns)
      let offset = shown && layout != .drawer ? span : 0
      let width = layout == .columns ? max(0, rect.width - offset) : rect.width
      let travel = layout == .drawer && !shown ? -span : 0
      page.transform = .identity
      pageCard.layer.cornerRadius = 0
      pageCard.layer.borderWidth = 0
      page.layer.shadowOpacity = 0
      page.layer.shadowPath = nil
      (lastShadowBounds, lastShadowRadius) = (.zero, -1)
      sidebarVeil.alpha = 0
      recessedBackdrop.isHidden = true
      if leading.isHidden {
        leading.isHidden = false
        leading.notifyVisibilityChanged()
      }
      divider.isHidden = false
      leading.place(in: CGRect(x: rtl ? rect.width - span - travel : travel, y: 0, width: span, height: rect.height))
      (leading.layer.zPosition, leading.isUserInteractionEnabled, leading.accessibilityElementsHidden) = (layout == .drawer ? 1 : 0, shown, !shown)
      page.layer.zPosition = 0
      sidebar.place(in: leading.bounds)
      sidebarVeil.place(in: leading.bounds)
      divider.place(in: CGRect(x: rtl ? 0 : max(0, span - 1), y: 0, width: 1, height: rect.height))
      page.place(in: CGRect(x: rtl ? rect.width - width - offset : offset, y: 0, width: width, height: rect.height))
      pageCard.place(in: page.bounds)
      updateBackdrop(for: layout, obscured: obscured)
      layoutPage(next, sidebarVisible: shown && layout == .columns, rtl: rtl)
    }
    private func applyFoldedSlider(in rect: CGRect, span: CGFloat, progress: CGFloat, rtl: Bool) {
      let clamped = min(1, max(0, progress))
      let active = clamped > 0.001
      let shown = interactiveProgress != nil ? active : temporarySidebar
      let recessShift = (1 - clamped) * (rtl ? 28 : -28)
      recessedBackdrop.isHidden = !active && !isAnimatingSlider
      recessedBackdrop.place(in: rect)
      let hideLeading = !active && !isAnimatingSlider
      if leading.isHidden != hideLeading {
        leading.isHidden = hideLeading
        leading.notifyVisibilityChanged()
      }
      divider.isHidden = true
      leading.layer.zPosition = 0
      page.layer.zPosition = 1
      leading.place(in: CGRect(x: (rtl ? rect.width - span : 0) + recessShift, y: 0, width: span, height: rect.height))
      (leading.isUserInteractionEnabled, leading.accessibilityElementsHidden) = (shown, !shown)
      sidebar.place(in: leading.bounds)
      sidebarVeil.place(in: leading.bounds)
      sidebarVeil.alpha = (1 - clamped) * (context.isDark ? 0.36 : 0.14)

      let scale = 1 - 0.032 * clamped
      let shiftX = (rtl ? -span : span) * clamped
      page.bounds = CGRect(origin: .zero, size: rect.size)
      page.center = CGPoint(x: rect.midX + shiftX, y: rect.midY)
      page.transform = active ? CGAffineTransform(scaleX: scale, y: scale) : .identity
      pageCard.place(in: page.bounds)

      let cornerRadius = 28 * clamped
      pageCard.layer.cornerRadius = cornerRadius
      pageCard.layer.borderWidth = active ? (1 / max(1, traitCollection.displayScale)) : 0
      pageCard.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.38 * clamped).cgColor
      let showShadow = active && !isSidebarSearching
      page.layer.shadowColor = UIColor.black.cgColor
      page.layer.shadowOpacity = showShadow ? Float((context.isDark ? 0.48 : 0.22) * clamped) : 0
      page.layer.shadowRadius = 22
      page.layer.shadowOffset = CGSize(width: rtl ? 6 : -6, height: 0)
      if showShadow {
        let quantizedRadius = round(cornerRadius)
        if lastShadowBounds != page.bounds || lastShadowRadius != quantizedRadius {
          (lastShadowBounds, lastShadowRadius) = (page.bounds, quantizedRadius)
          page.layer.shadowPath = UIBezierPath(roundedRect: page.bounds, cornerRadius: quantizedRadius).cgPath
        }
      } else if page.layer.shadowPath != nil {
        page.layer.shadowPath = nil
        (lastShadowBounds, lastShadowRadius) = (.zero, -1)
      }

      updateBackdrop(for: .folded, obscured: shown, interactiveProgress: interactiveProgress)
    }
    private static func clampedInset(_ rect: CGRect, by insets: UIEdgeInsets) -> CGRect {
      let inset = rect.inset(by: insets)
      return CGRect(
        x: min(rect.maxX, inset.origin.x), y: min(rect.maxY, inset.origin.y),
        width: max(0, inset.width), height: max(0, inset.height))
    }
    private func layoutPage(_ next: Placement, sidebarVisible: Bool, rtl: Bool) {
      var safe = safeAreaInsets
      if sidebarVisible { if rtl { safe.right = 0 } else { safe.left = 0 } }
      var insets = context.hasDeviceHinge && { if case .session = destination { true } else { false } }() ? pageCard.belowCornerInsets(safe) : safe
      let safeArea = Self.clampedInset(pageCard.bounds, by: next.vertical ? insets : safe)
      placeHeader(vertical: next.vertical, rtl: rtl, area: safeArea)
      let fullBleedTop = isFullBleedChatTop(next)
      if next.vertical {
        topMist.isHidden = true
        if rtl { insets.left = max(insets.left, header.frame.maxX + 4) } else { insets.right = max(insets.right, pageCard.bounds.width - header.frame.minX + 4) }
      } else if fullBleedTop {
        insets.top = 0
        topMist.isHidden = false
        topMist.place(x: 0, y: 0, width: pageCard.bounds.width, height: header.frame.maxY + 24)
      } else {
        topMist.isHidden = true
        insets.top = header.frame.maxY + 4
      }
      let displayHeight = superview?.bounds.height ?? bounds.height
      let keyboardOpen = displayHeight - bounds.height > 100
      let showsBottomBar = !next.vertical && next.usesMenu && tabs != nil && !keyboardOpen
      bottomBar.isHidden = !showsBottomBar
      if showsBottomBar {
        let barArea = Self.clampedInset(pageCard.bounds, by: safe)
        let barWidth = min(384, max(0, barArea.width - 20))
        let barHeight = PhoneWorkspaceBottomBar.barHeight
        let barY = max(header.frame.maxY + 4, barArea.maxY - barHeight)
        bottomBar.place(x: barArea.midX - barWidth / 2, y: barY, width: barWidth, height: barHeight)
        insets.bottom = max(insets.bottom, pageCard.bounds.height - bottomBar.frame.minY + 4)
      }
      detail.place(in: Self.clampedInset(pageCard.bounds, by: insets))
    }
    private func updateBackdrop(for layout: PhoneSidebarLayout, obscured: Bool, interactiveProgress: CGFloat? = nil) {
      if backdropLayout != layout || covered != obscured || interactiveProgress != nil {
        (backdropLayout, covered) = (layout, obscured)
        backdrop.apply(layout: layout, shown: obscured, progress: interactiveProgress, in: context)
      }
      backdrop.isUserInteractionEnabled = obscured
      backdrop.place(in: pageCard.bounds)
      let hideContent = obscured
      (detail.accessibilityElementsHidden, header.accessibilityElementsHidden, bottomBar.accessibilityElementsHidden) = (hideContent, hideContent, hideContent)
      (detail.isUserInteractionEnabled, header.isUserInteractionEnabled, bottomBar.isUserInteractionEnabled) = (!hideContent, !hideContent, !hideContent)
    }
    private func placeHeader(vertical: Bool, rtl: Bool, area: CGRect) {
      if vertical {
        let rail: CGFloat = 46
        let origin = rtl ? area.minX + 6 : area.maxX - rail - 6
        let column = CGRect(x: origin, y: area.minY, width: rail, height: area.height)
        let top = max(area.minY, pageCard.topCornerOcclusions.filter { column.intersects($0) }.map(\.maxY).max() ?? 0) + 8
        header.place(in: CGRect(x: origin, y: top, width: rail, height: max(0, area.maxY - top - 8)))
      } else {
        let gutter: CGFloat = area.minY == 0 ? 12 : 0
        let (left, right) = (area.minX == 0 ? gutter : 0, area.maxX == pageCard.bounds.maxX ? gutter : 0)
        header.place(in: CGRect(x: area.minX + left, y: area.minY + 4, width: max(0, area.width - left - right), height: 44))
      }
    }
  }
#endif
