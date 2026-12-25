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

/// Tracks pointer hover transitions over a view via `NSTrackingArea` or `UIHoverGestureRecognizer`.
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
    @objc(mouseEntered:) private func mouseEntered(with event: NSEvent) { setHovered(true) }
    @objc(mouseExited:) private func mouseExited(with event: NSEvent) { setHovered(false) }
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

  /// Styles layer background, border, and corner radius.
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

  /// Immediate superview without exposing `unsafe` at cross-platform call sites.
  public var parentView: NativeView? {
    #if os(macOS)
      unsafe superview
    #else
      superview
    #endif
  }

  /// Display scale factor of the containing window or screen.
  public var displayScale: CGFloat {
    #if os(macOS)
      unsafe window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
    #else
      traitCollection.displayScale
    #endif
  }

  /// Forces an immediate layout pass on this view subtree.
  public func layoutNow() {
    #if os(macOS)
      layoutSubtreeIfNeeded()
    #else
      layoutIfNeeded()
    #endif
  }

  /// Inserts `child` behind all existing subviews.
  public func insertAtBack(_ child: NativeView) {
    #if os(macOS)
      addSubview(child, positioned: .below, relativeTo: nil)
    #else
      insertSubview(child, at: 0)
    #endif
  }

  /// Inserts `child` below `sibling`, or on top when `sibling` is nil.
  public func insert(_ child: NativeView, below sibling: NativeView?) {
    #if os(macOS)
      addSubview(child, positioned: sibling == nil ? .above : .below, relativeTo: sibling)
    #else
      if let sibling { insertSubview(child, belowSubview: sibling) } else { addSubview(child) }
    #endif
  }

  /// Returns `rect` inset by platform safe areas (no-op on macOS).
  public func safeContentRect(in rect: CGRect) -> CGRect {
    #if os(macOS)
      rect
    #else
      rect.inset(by: safeAreaInsets)
    #endif
  }

  /// Requests keyboard focus for this view in its window.
  public func focusKeyboard() {
    #if os(macOS)
      unsafe window?.makeFirstResponder(self)
    #else
      _ = becomeFirstResponder()
    #endif
  }

  /// Applies an explicit layout direction on macOS (no-op on iOS).
  public func applyLayoutDirection(_ direction: InterfaceDirection) {
    #if os(macOS)
      if userInterfaceLayoutDirection != direction {
        userInterfaceLayoutDirection = direction
        requestLayout()
      }
    #endif
  }

  /// Toggles user interaction on iOS (no-op on macOS).
  public func setInteractionEnabled(_ enabled: Bool) {
    #if os(iOS)
      isUserInteractionEnabled = enabled
    #endif
  }

  /// Configures this view as an accessible semantic group across AppKit and UIKit.
  public func configureSemanticGroup() {
    #if os(macOS)
      configureAccessibility(role: .group, isElement: true)
    #else
      accessibilityContainerType = .semanticGroup
    #endif
  }

  /// Sets the ordered accessible child elements exposed to assistive technologies.
  public func setAccessibleElements(_ children: [NativeView]) {
    #if os(macOS)
      setAccessibilityChildren(children)
      setAccessibilityChildrenInNavigationOrder(children)
    #else
      accessibilityElements = children
    #endif
  }

  /// Exposes a boolean selection state to accessibility on both platforms.
  public func setAccessibilitySelectedValue(_ selected: Bool) {
    #if os(macOS)
      setAccessibilityValue(selected)
    #else
      configureAccessibility(selected: selected)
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
