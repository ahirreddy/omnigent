import QuartzCore

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Semantic accessibility roles mapped across AppKit and UIKit.
public nonisolated enum NativeAccessibilityRole: Equatable, Sendable {
  case button
  case link
  case header
  case staticText
  case image
  case group
  case list
  case tab
}

#if os(iOS)
  @MainActor
  private final class RetainingHoverGestureRecognizer: UIHoverGestureRecognizer {
    var tracker: NativeHoverTracker?
  }
#endif

/// Tracks pointer hover transitions over a view via `NSTrackingArea` (macOS) or `UIHoverGestureRecognizer` (iOS).
@MainActor
public final class NativeHoverTracker: NSObject {
  #if os(macOS)
    fileprivate static let ownerKey = "NativeHoverTracker.owner"
    private weak var trackingArea: NSTrackingArea?
  #else
    private weak var recognizer: RetainingHoverGestureRecognizer?
  #endif
  private weak var view: NativeView?
  private let handler: @MainActor (Bool) -> Void

  /// Whether the pointer is currently inside the tracked view.
  public private(set) var isHovered = false

  /// Attaches hover tracking to `view` and invokes `onHover` on enter and exit transitions.
  public init(view: NativeView, onHover: @escaping @MainActor (Bool) -> Void) {
    self.view = view
    handler = onHover
    super.init()
    #if os(macOS)
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
        owner: self, userInfo: [Self.ownerKey: self])
      trackingArea = area
      view.addTrackingArea(area)
    #else
      let hover = RetainingHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
      hover.tracker = self
      recognizer = hover
      view.addGestureRecognizer(hover)
    #endif
  }

  /// Removes hover tracking and resets the hovered state if active.
  public func invalidate() {
    setHovered(false)
    #if os(macOS)
      if let view, let trackingArea { view.removeTrackingArea(trackingArea) }
      trackingArea = nil
    #else
      if let view, let recognizer {
        view.removeGestureRecognizer(recognizer)
        recognizer.tracker = nil
      }
      recognizer = nil
    #endif
    view = nil
  }

  private func setHovered(_ inside: Bool) {
    guard inside != isHovered else { return }
    isHovered = inside
    handler(inside)
  }

  #if os(macOS)
    @objc private func mouseEntered(with event: NSEvent) { setHovered(true) }
    @objc private func mouseExited(with event: NSEvent) { setHovered(false) }
  #else
    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
      setHovered(gesture.state == .began || gesture.state == .changed)
    }
  #endif
}

extension NativeView {
  // swiftlint:disable discouraged_optional_boolean
  /// Updates only the supplied accessibility attributes across AppKit and UIKit.
  public func configureAccessibility(
    id: String? = nil, label: String? = nil, value: String? = nil, help: String? = nil,
    role: NativeAccessibilityRole? = nil, isElement: Bool? = nil, selected: Bool? = nil
  ) {
    // swiftlint:enable discouraged_optional_boolean
    if let id { identify(id) }
    #if os(macOS)
      let controlCell = (self as? NSControl)?.cell
      if let label {
        setAccessibilityLabel(label)
        controlCell?.setAccessibilityLabel(label)
      }
      if let value {
        setAccessibilityValue(value)
        controlCell?.setAccessibilityValue(value)
      }
      if let help {
        setAccessibilityHelp(help)
        controlCell?.setAccessibilityHelp(help)
      }
      if let role {
        let mapped: NSAccessibility.Role =
          switch role {
          case .button: .button
          case .link: .link
          case .header: .init(rawValue: "AXHeading")
          case .staticText: .staticText
          case .image: .image
          case .group: .group
          case .list: .list
          case .tab: .radioButton
          }
        setAccessibilityRole(mapped)
        controlCell?.setAccessibilityRole(mapped)
      }
      if let isElement { setAccessibilityElement(isElement) }
      if let selected { setAccessibilitySelected(selected) }
    #else
      if let label { accessibilityLabel = label }
      if let value { accessibilityValue = value }
      if let help { accessibilityHint = help }
      if let role {
        accessibilityTraits.subtract([.button, .link, .header, .staticText, .image])
        let mapped: UIAccessibilityTraits =
          switch role {
          case .button, .tab: .button
          case .link: .link
          case .header: .header
          case .staticText: .staticText
          case .image: .image
          case .group, .list: .none
          }
        if mapped != .none { accessibilityTraits.insert(mapped) }
      }
      if let isElement { isAccessibilityElement = isElement }
      if let selected {
        if selected {
          accessibilityTraits.insert(.selected)
        } else {
          accessibilityTraits.remove(.selected)
        }
      }
    #endif
  }

  /// Styles layer background, border, and corner radius, resolving dynamic colors in current appearance.
  public func setSurface(
    background: NativeColor? = nil, border: NativeColor? = nil, borderWidth: CGFloat = 0,
    cornerRadius: CGFloat = 0, continuous: Bool = true
  ) {
    let curve: CALayerCornerCurve = continuous ? .continuous : .circular
    #if os(macOS)
      wantsLayer = true
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = background?.cgColor
        layer?.borderColor = border?.cgColor
      }
      layer?.borderWidth = borderWidth
      layer?.cornerRadius = cornerRadius
      layer?.cornerCurve = curve
    #else
      backgroundColor = background
      layer.borderColor = border?.resolvedColor(with: traitCollection).cgColor
      layer.borderWidth = borderWidth
      layer.cornerRadius = cornerRadius
      layer.cornerCurve = curve
    #endif
  }

  /// Sets the view's opacity (`0` transparent to `1` opaque).
  public func setOpacity(_ value: CGFloat) {
    #if os(macOS)
      alphaValue = value
    #else
      alpha = value
    #endif
  }

  /// Marks the view as needing a display pass.
  public func setNeedsRedraw() {
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
  }

  /// Sets or clears hover tooltip text on the view.
  public func setToolTip(_ text: String?) {
    #if os(macOS)
      toolTip = text
    #else
      for interaction in interactions where interaction is UIToolTipInteraction {
        removeInteraction(interaction)
      }
      if let text, !text.isEmpty { addInteraction(UIToolTipInteraction(defaultToolTip: text)) }
    #endif
  }

  /// Whether this view is currently mounted inside a window.
  public var isAttachedToWindow: Bool {
    #if os(macOS)
      unsafe window != nil
    #else
      window != nil
    #endif
  }

  /// Replaces any prior hover handler attached via `onHover` and tracks pointer enter/exit events.
  @discardableResult
  public func onHover(_ handler: @escaping @MainActor (Bool) -> Void) -> NativeHoverTracker {
    #if os(macOS)
      for area in trackingAreas
      where area.userInfo?[NativeHoverTracker.ownerKey] is NativeHoverTracker {
        removeTrackingArea(area)
      }
    #else
      for recognizer in gestureRecognizers ?? []
      where recognizer is RetainingHoverGestureRecognizer {
        removeGestureRecognizer(recognizer)
      }
    #endif
    return NativeHoverTracker(view: self, onHover: handler)
  }
}
