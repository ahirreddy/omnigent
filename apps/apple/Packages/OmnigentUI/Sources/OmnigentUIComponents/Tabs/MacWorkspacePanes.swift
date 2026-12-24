#if os(macOS)
  import AppKit
  import Observation
  import OmnigentPlatform
  import QuartzCore

  /// The tab contents keep their own hosts and responders while the dividers and drop targets move.
  struct MacWorkspacePaneHost: NativeControlConfiguration {
    let controls: WorkspacePaneDividers?
    let classic: TabSplitState?
    let fraction: Double
    let isTiled: Bool
    let tracker: TabDragTracker?
    let focus: @MainActor (CGPoint) -> Void

    typealias Coordinator = Void
    typealias Control = MacWorkspacePaneView
    func makeControl(context: Context) -> MacWorkspacePaneView { MacWorkspacePaneView() }

    func refresh(_ view: MacWorkspacePaneView, context: Context) {
      let environment = context.environment
      if let controls {
        let color = ThemeColor.border.resolve(in: environment)
        view.setDividers(controls, color: NSColor(cgColor: color.cgColor) ?? .separatorColor)
      } else {
        view.clearDividers()
      }
      view.setFocus(classic?.focused, fraction: fraction, locale: environment.locale)
      let hidden = context.environment.isTabContentHidden
      view.trackClicks(!hidden && (classic != nil || isTiled) ? focus : nil)
      let color = ThemeColor.focus.resolve(in: environment)
      view.updateDropPreview(
        tracker: hidden ? nil : tracker, tiled: isTiled, fraction: classic == nil ? 0.5 : fraction,
        style: .init(
          color: NSColor(cgColor: color.cgColor) ?? .controlAccentColor, locale: environment.locale,
          animated: !environment.accessibilityReduceMotion && Theme.Motion.isEnabled))
    }
  }

  final class MacWorkspacePaneView: NSView {
    private var monitor: PaneClickMonitor?
    private var dividers: WorkspaceDividerOverlay?
    private var markers: [TabPane: NSView] = [:]
    private var focused: TabPane?
    private var fraction = 0.5
    private var locale: Locale?
    private var preview: MacWorkspaceDropPreview?
    var highlight: CGRect? { preview?.tileFrame }

    override var isFlipped: Bool { true }

    /// The split owns just its divider hit areas. All other events belong to the tab underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let dividers else { return nil }
      return unsafe dividers.hitTest(convert(point, from: superview))
    }

    func trackClicks(_ action: (@MainActor (CGPoint) -> Void)?) {
      guard let action else {
        monitor?.removeFromSuperview()
        monitor = nil
        return
      }
      if monitor == nil {
        let view = PaneClickMonitor()
        install(view)
        monitor = view
      }
      monitor?.onClick = action
    }

    func setDividers(_ controls: WorkspacePaneDividers, color: NSColor) {
      let view = dividers ?? WorkspaceDividerOverlay()
      if dividers == nil {
        install(view)
        dividers = view
      }
      view.update(
        controls.layout, source: controls.source, color: color,
        drag: controls.drag, commit: controls.commit)
    }

    func clearDividers() {
      dividers?.removeFromSuperview()
      dividers = nil
    }

    private func install(_ view: NSView) {
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      addSubview(view)
    }

    func setFocus(_ focused: TabPane?, fraction: Double, locale: Locale) {
      guard self.focused != focused || self.fraction != fraction || self.locale != locale else {
        return
      }
      self.focused = focused
      self.fraction = fraction
      self.locale = locale
      guard let focused else {
        for marker in markers.values { marker.removeFromSuperview() }
        markers.removeAll()
        return
      }
      for pane in TabPane.allCases {
        let marker: NSView
        if let existing = markers[pane] {
          marker = existing
        } else {
          marker = NSView()
          marker.setAccessibilityElement(true)
          marker.setAccessibilityRole(.group)
          marker.setAccessibilityIdentifier("tab-pane-\(pane.rawValue)")
          addSubview(marker)
          markers[pane] = marker
        }
        let description: String.LocalizationValue =
          focused == pane ? "\(pane.label) pane, focused" : "\(pane.label) pane"
        marker.setAccessibilityLabel(String(localized: description, locale: locale))
      }
      placeMarkers()
    }

    override func setFrameSize(_ size: NSSize) {
      let resized = size != frame.size
      super.setFrameSize(size)
      if resized {
        placeMarkers()
        preview?.setContentSize(size)
      }
    }

    private func placeMarkers() {
      guard !markers.isEmpty else { return }
      let layout = TabSplitLayout(width: bounds.width, fraction: fraction)
      for (pane, marker) in markers { marker.frame = layout.frame(of: pane, in: bounds) }
    }

    func updateDropPreview(
      tracker: TabDragTracker?, tiled: Bool, fraction: Double, style: MacWorkspaceDropPreview.Style
    ) {
      guard let tracker else {
        preview?.removeFromSuperview()
        preview = nil
        return
      }
      let view = preview ?? MacWorkspaceDropPreview()
      if preview == nil {
        addSubview(view)
        preview = view
      }
      view.configure(
        tracker: tracker, tiled: tiled, size: bounds.size, fraction: fraction, style: style)
    }
  }

  // MARK: - MacWorkspaceDividers

  struct MacWorkspaceDividers: NativeControlConfiguration {
    let layout: WorkspaceDividerLayout
    let source: WorkspaceDividerLayout
    let drag: ([Int], Double) -> Void
    let commit: ([Int], Double) -> Void

    typealias Coordinator = Void
    typealias Control = WorkspaceDividerOverlay
    func makeControl(context: Context) -> WorkspaceDividerOverlay { WorkspaceDividerOverlay() }

    func refresh(_ view: WorkspaceDividerOverlay, context: Context) {
      let color = ThemeColor.border.resolve(in: context.environment)
      view.update(
        layout, source: source, color: NSColor(cgColor: color.cgColor) ?? .separatorColor,
        drag: drag,
        commit: commit)
    }
  }

  final class WorkspaceDividerOverlay: NSView {
    private var model: WorkspaceDividerLayout?
    private var source: WorkspaceDividerLayout?
    private var color = NSColor.separatorColor
    private var grips: [[Int]: WorkspaceDividerGrip] = [:]
    fileprivate var drag: (([Int], Double) -> Void)?
    fileprivate var commit: (([Int], Double) -> Void)?

    override var isFlipped: Bool { true }

    func update(
      _ model: WorkspaceDividerLayout, source: WorkspaceDividerLayout, color: NSColor,
      drag: @escaping ([Int], Double) -> Void, commit: @escaping ([Int], Double) -> Void
    ) {
      if self.source != source {
        self.source = source
        for grip in grips.values { grip.cancelDrag() }
      }
      self.drag = drag
      self.commit = commit
      guard model != self.model || color != self.color else { return }
      self.model = model
      self.color = color
      placeGrips()
    }

    override func setFrameSize(_ size: NSSize) {
      let changed = size != frame.size
      super.setFrameSize(size)
      if changed { placeGrips() }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }

    private func placeGrips() {
      guard let model else { return }
      let placements = model.grips(in: bounds)
      let paths = Set(placements.map(\.divider.path))
      for path in grips.keys where !paths.contains(path) {
        grips.removeValue(forKey: path)?.removeFromSuperview()
      }
      for placement in placements {
        let divider = placement.divider
        let grip: WorkspaceDividerGrip
        if let existing = grips[divider.path] {
          grip = existing
        } else {
          grip = WorkspaceDividerGrip()
          grips[divider.path] = grip
          addSubview(grip)
        }
        grip.show(placement, color: color)
      }
    }

    fileprivate func focusNeighbor(of path: [Int], backwards: Bool) -> Bool {
      guard let model else { return false }
      let paths = model.grips(in: bounds).map(\.divider.path)
      guard let index = paths.firstIndex(of: path) else { return false }
      let neighbor = index + (backwards ? -1 : 1)
      guard paths.indices.contains(neighbor), let grip = grips[paths[neighbor]],
        let window = unsafe window
      else { return false }
      return window.makeFirstResponder(grip)
    }
  }

  final class WorkspaceDividerGrip: NSView {
    private var placement: WorkspaceDividerGeometry?
    private var divider: PaneDivider? { placement?.divider }
    private var color = NSColor.separatorColor
    private var gesture: WorkspaceDividerDrag?
    var isDraggingColumn: Bool { gesture != nil && divider?.axis == .columns }
    private var owner: WorkspaceDividerOverlay? { unsafe superview as? WorkspaceDividerOverlay }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    // Keep the whole divider draggable, but draw keyboard focus at its midpoint.
    override var focusRingMaskBounds: NSRect {
      let vertical = divider?.axis == .columns
      let width = min(bounds.width, vertical ? 3 : 36)
      let height = min(bounds.height, vertical ? 36 : 3)
      return NSRect(
        x: bounds.midX - width / 2, y: bounds.midY - height / 2,
        width: width, height: height)
    }

    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 1.5, yRadius: 1.5).fill()
    }

    func show(_ next: WorkspaceDividerGeometry, color: NSColor) {
      guard placement != next || self.color != color else { return }
      let previous = placement
      placement = next
      self.color = color
      frame = next.frame
      if previous?.frame.size != next.frame.size || previous?.divider.axis != next.divider.axis {
        noteFocusRingMaskChanged()
      }
      if previous == nil {
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
      }
      if previous?.divider.axis != next.divider.axis {
        setAccessibilityOrientation(next.divider.axis == .columns ? .vertical : .horizontal)
        unsafe window?.invalidateCursorRects(for: self)
      }
      if previous?.identifier != next.identifier {
        setAccessibilityIdentifier(next.identifier)
        setAccessibilityLabel(next.label)
      }
      if previous?.divider.ratio != next.divider.ratio || previous?.isClassic != next.isClassic {
        setAccessibilityValue(next.value)
      }
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      color.setFill()
      let thickness = TabSplitMetrics.divider
      if divider?.axis == .columns {
        NSRect(x: bounds.midX - thickness / 2, y: 0, width: thickness, height: bounds.height).fill()
      } else {
        NSRect(x: 0, y: bounds.midY - thickness / 2, width: bounds.width, height: thickness).fill()
      }
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: divider?.axis == .columns ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
      if let window = unsafe window { window.makeFirstResponder(self) }
      gesture = location(of: event).map { WorkspaceDividerDrag(start: $0) }
    }

    fileprivate func cancelDrag() { gesture = nil }

    private func location(of event: NSEvent) -> CGPoint? {
      owner?.convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
      guard let placement, let point = location(of: event),
        let ratio = gesture?.move(to: point, in: placement)
      else { return }
      owner?.drag?(placement.divider.path, ratio)
    }

    override func mouseUp(with event: NSEvent) {
      defer { cancelDrag() }
      guard let placement, let point = location(of: event),
        let ratio = gesture?.finish(at: point, in: placement)
      else { return }
      owner?.commit?(placement.divider.path, ratio)
    }

    override func keyDown(with event: NSEvent) {
      let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
      if event.keyCode == 48, modifiers.subtracting(.shift).isEmpty, let divider {
        if owner?.focusNeighbor(of: divider.path, backwards: modifiers.contains(.shift)) == true {
          return
        }
        if let window = unsafe window {
          if modifiers.contains(.shift) {
            window.selectKeyView(preceding: self)
          } else {
            window.selectKeyView(following: self)
          }
          return
        }
      }
      if modifiers.isEmpty, let divider {
        switch (divider.axis, event.keyCode) {
        case (.columns, 123), (.rows, 126):
          _ = adjust(.decrement)
          return
        case (.columns, 124), (.rows, 125):
          _ = adjust(.increment)
          return
        default: break
        }
      }
      super.keyDown(with: event)
    }

    override func accessibilityPerformIncrement() -> Bool { adjust(.increment) }
    override func accessibilityPerformDecrement() -> Bool { adjust(.decrement) }

    private func adjust(_ direction: AdjustmentStep) -> Bool {
      guard let placement, let commit = owner?.commit else { return false }
      commit(placement.divider.path, placement.adjusted(direction))
      return true
    }
  }

  // MARK: - MacWorkspaceDropPreview

  /// Observes pointer movement directly so dragging a tab never rebuilds the rest of the workspace.
  final class MacWorkspaceDropPreview: NSView {
    private enum Target: Equatable {
      case pane(TabPane)
      case tile(CGRect)
    }

    struct Style {
      let color: NSColor
      let locale: Locale
      let animated: Bool
    }

    private weak var tracker: TabDragTracker?
    private var observation = 0
    private var tiled = false
    private var target: Target?
    private var contentSize: CGSize = .zero
    private var fraction = 0.5
    private var style = Style(color: .controlAccentColor, locale: .current, animated: false)
    private var badge: MacWorkspaceDropBadge?

    var tileFrame: CGRect? {
      if case .tile(let rect)? = target { return rect }
      return nil
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      isHidden = true
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
      tracker: TabDragTracker, tiled: Bool, size: CGSize, fraction: Double, style: Style
    ) {
      let changedGeometry = self.contentSize != size || self.fraction != fraction
      let changedLocale = self.style.locale != style.locale
      if self.style.color != style.color { needsDisplay = true }
      self.contentSize = size
      self.fraction = fraction
      self.style = style
      if changedGeometry { place() }
      if changedLocale, case .pane(let pane)? = target { configureBadge(for: pane) }
      guard self.tracker !== tracker || self.tiled != tiled else { return }
      self.tracker = tracker
      self.tiled = tiled
      observation += 1
      scheduleObservation(tracker, generation: observation)
    }

    private func observeTarget(_ tracker: TabDragTracker, generation: Int) {
      let value: Target? = withObservationTracking {
        guard tracker.draggedID != nil else { return nil }
        if let tile = tracker.tileTarget { return .tile(tile.highlight) }
        return tiled ? nil : tracker.target.map(Target.pane)
      } onChange: { [weak self, weak tracker] in
        guard let self, let tracker else { return }
        self.scheduleObservation(tracker, generation: generation)
      }
      setTarget(value)
    }

    private nonisolated func scheduleObservation(_ tracker: TabDragTracker, generation: Int) {
      MainRunLoop.perform { [weak self, weak tracker] in
        MainActor.assumeIsolated {
          guard let self, let tracker, self.observation == generation else { return }
          self.observeTarget(tracker, generation: generation)
        }
      }
    }

    func setContentSize(_ size: CGSize) {
      guard contentSize != size else { return }
      contentSize = size
      place()
    }

    private func setTarget(_ value: Target?) {
      guard target != value else { return }
      target = value
      if case .pane(let pane)? = value {
        configureBadge(for: pane)
      } else {
        badge?.isHidden = true
      }
      let revealing = isHidden && value != nil
      isHidden = value == nil
      place()
      needsDisplay = true
      if revealing, style.animated, case .pane? = value {
        wantsLayer = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.16
        layer?.add(fade, forKey: "tabDrop")
      }
    }

    private func place() {
      switch target {
      case .tile(let rect):
        frame = rect
      case .pane(let pane):
        let divider = contentSize.width * fraction
        let origin = pane == .leading ? 0 : divider
        let width = pane == .leading ? divider : contentSize.width - divider
        let inset = Theme.Spacing.small
        frame = NSRect(
          x: origin + inset, y: inset, width: max(0, width - 2 * inset),
          height: max(0, contentSize.height - 2 * inset))
      case nil: break
      }
    }

    private func configureBadge(for pane: TabPane) {
      let view = badge ?? MacWorkspaceDropBadge()
      if badge == nil {
        addSubview(view)
        badge = view
      }
      view.label.stringValue = String(localized: "\(pane.label) Pane", locale: style.locale)
      view.setAccessibilityLabel(view.label.stringValue)
      view.setAccessibilityIdentifier("tab-drop-\(pane.rawValue)")
      view.isHidden = false
      needsLayout = true
    }

    override func layout() {
      super.layout()
      guard let badge, !badge.isHidden else { return }
      let ideal = badge.contentView?.fittingSize ?? .zero
      let width = min(bounds.width, ideal.width)
      let height = min(bounds.height, ideal.height)
      badge.cornerRadius = height / 2
      badge.frame = NSRect(
        x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let target else { return }
      let classic = tileFrame == nil
      let rect = classic ? bounds.insetBy(dx: 1, dy: 1) : bounds
      let path = NSBezierPath(
        roundedRect: rect, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
      style.color.withAlphaComponent(classic ? 0.12 : 0.18).setFill()
      path.fill()
      if case .pane = target {
        style.color.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 2
        path.stroke()
      }
    }
  }

  private final class MacWorkspaceDropBadge: NSGlassEffectView {
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
      super.init(frame: frame)
      label.font = .systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
      let image = NSImageView()
      image.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: nil)
      let stack = NSStackView(views: [image, label])
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = Theme.Spacing.small
      stack.edgeInsets = NSEdgeInsets(
        top: Theme.Spacing.small, left: Theme.Spacing.medium,
        bottom: Theme.Spacing.small, right: Theme.Spacing.medium)
      contentView = stack
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityChildren([])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  }
#endif
