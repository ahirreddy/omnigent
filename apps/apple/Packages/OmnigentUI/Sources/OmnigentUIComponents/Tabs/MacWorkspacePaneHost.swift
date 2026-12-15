#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
#endif
