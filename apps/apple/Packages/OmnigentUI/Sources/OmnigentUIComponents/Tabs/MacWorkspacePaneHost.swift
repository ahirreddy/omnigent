#if os(macOS)
  import AppKit
  import SwiftUI

  /// The tab contents keep their own hosts and responders while the dividers and drop targets move.
  struct MacWorkspacePaneHost: View {
    let controls: WorkspacePaneDividers?
    let classic: TabSplitState?
    let fraction: Double
    let isTiled: Bool
    let tracker: TabDragTracker?
    let focus: @MainActor (CGPoint) -> Void

    @Environment(\.isTabContentHidden) private var hidden

    var body: some View {
      // The layout is installed after mounting. Observe drag start even before it exists.
      let target = hidden || tracker?.draggedID == nil ? nil : tracker?.tileTarget
      MacWorkspacePaneSurface(
        controls: controls, focused: classic?.focused, fraction: fraction,
        tracksClicks: !hidden && (classic != nil || isTiled), highlight: target?.highlight,
        focus: focus
      )
      .overlay {
        if !hidden, !isTiled, target == nil {
          TabDropPreview(isSplit: classic != nil, fraction: fraction)
        }
      }
    }
  }

  private struct MacWorkspacePaneSurface: NSViewRepresentable {
    let controls: WorkspacePaneDividers?
    let focused: TabPane?
    let fraction: Double
    let tracksClicks: Bool
    let highlight: CGRect?
    let focus: @MainActor (CGPoint) -> Void

    func makeNSView(context: Context) -> MacWorkspacePaneView { MacWorkspacePaneView() }

    func updateNSView(_ view: MacWorkspacePaneView, context: Context) {
      let environment = context.environment
      if let controls {
        let color = ThemeColor.border.resolve(in: environment).resolve(in: environment)
        view.setDividers(controls, color: NSColor(cgColor: color.cgColor) ?? .separatorColor)
      } else {
        view.clearDividers()
      }
      view.setFocus(focused, fraction: fraction, locale: environment.locale)
      view.trackClicks(tracksClicks ? focus : nil)
      let color = ThemeColor.focus.resolve(in: environment).resolve(in: environment)
      view.showHighlight(highlight, color: NSColor(cgColor: color.cgColor) ?? .controlAccentColor)
    }
  }

  final class MacWorkspacePaneView: NSView {
    private var monitor: PaneClickMonitor?
    private var dividers: WorkspaceDividerOverlay?
    private var markers: [TabPane: NSView] = [:]
    private var focused: TabPane?
    private var fraction = 0.5
    private var locale: Locale?
    private(set) var highlight: CGRect?
    private var highlightColor = NSColor.controlAccentColor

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
      if resized { placeMarkers() }
    }

    private func placeMarkers() {
      guard !markers.isEmpty else { return }
      let layout = TabSplitLayout(width: bounds.width, fraction: fraction)
      for (pane, marker) in markers { marker.frame = layout.frame(of: pane, in: bounds) }
    }

    func showHighlight(_ frame: CGRect?, color: NSColor) {
      guard frame != highlight || color != highlightColor else { return }
      if let highlight { setNeedsDisplay(highlight) }
      highlight = frame
      highlightColor = color
      if let frame { setNeedsDisplay(frame) }
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let highlight, highlight.intersects(dirtyRect) else { return }
      highlightColor.withAlphaComponent(0.18).setFill()
      NSBezierPath(
        roundedRect: highlight, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium
      ).fill()
    }
  }
#endif
