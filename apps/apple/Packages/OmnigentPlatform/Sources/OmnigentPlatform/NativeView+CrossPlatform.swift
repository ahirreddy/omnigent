import QuartzCore
#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Semantic accessibility roles mapped across AppKit and UIKit.
public nonisolated enum NativeAccessibilityRole: Equatable, Sendable {
  case button, link, header, staticText, image, group, list, tab
  #if os(macOS)
    fileprivate var macRole: NSAccessibility.Role {
      switch self {
      case .button: .button
      case .link: .link
      case .header: .init(rawValue: "AXHeading")
      case .staticText: .staticText
      case .image: .image
      case .group: .group
      case .list: .list
      case .tab: .radioButton
      }
    }
  #else
    fileprivate var touchTrait: UIAccessibilityTraits {
      switch self {
      case .button, .tab: .button
      case .link: .link
      case .header: .header
      case .staticText: .staticText
      case .image: .image
      case .group, .list: .none
      }
    }
  #endif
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
  /// Whether the pointer is currently over the tracked view.
  public private(set) var isHovered = false
  /// Attaches hover tracking to `view` and calls `onHover` on enter/exit transitions.
  public init(view: NativeView, onHover: @escaping @MainActor (Bool) -> Void) {
    (self.view, handler) = (view, onHover)
    super.init()
    #if os(macOS)
      let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self, userInfo: [Self.ownerKey: self])
      trackingArea = area
      view.addTrackingArea(area)
    #else
      let hover = RetainingHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
      (hover.tracker, recognizer) = (self, hover)
      view.addGestureRecognizer(hover)
    #endif
  }
  /// Removes hover tracking and resets ``isHovered``.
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
    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) { setHovered(gesture.state == .began || gesture.state == .changed) }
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
    applyAccessibilityText(label: label, value: value, help: help)
    applyAccessibilityTraits(role: role, isElement: isElement, selected: selected)
  }
  private func applyAccessibilityText(label: String?, value: String?, help: String?) {
    #if os(macOS)
      let cell = (self as? NSControl)?.cell
      if let label {
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
      }
      if let value {
        setAccessibilityValue(value)
        cell?.setAccessibilityValue(value)
      }
      if let help {
        setAccessibilityHelp(help)
        cell?.setAccessibilityHelp(help)
      }
    #else
      if let label { accessibilityLabel = label }
      if let value { accessibilityValue = value }
      if let help { accessibilityHint = help }
    #endif
  }
  // swiftlint:disable:next discouraged_optional_boolean
  private func applyAccessibilityTraits(role: NativeAccessibilityRole?, isElement: Bool?, selected: Bool?) {
    #if os(macOS)
      if let role {
        setAccessibilityRole(role.macRole)
        (self as? NSControl)?.cell?.setAccessibilityRole(role.macRole)
      }
      if let isElement { setAccessibilityElement(isElement) }
      if let selected { setAccessibilitySelected(selected) }
    #else
      if let role {
        accessibilityTraits.subtract([.button, .link, .header, .staticText, .image])
        if role.touchTrait != .none { accessibilityTraits.insert(role.touchTrait) }
      }
      if let isElement { isAccessibilityElement = isElement }
      if let selected { if selected { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) } }
    #endif
  }
  /// Styles layer background, border, and corner radius.
  public func setSurface(
    background: NativeColor? = nil, border: NativeColor? = nil, borderWidth: CGFloat = 0,
    cornerRadius: CGFloat = 0, continuous: Bool = true
  ) {
    #if os(macOS)
      if !wantsLayer { wantsLayer = true }
      guard let targetLayer = layer else { return }
      if background == nil && border == nil {
        if targetLayer.backgroundColor != nil { targetLayer.backgroundColor = nil }
        if targetLayer.borderColor != nil { targetLayer.borderColor = nil }
      } else {
        effectiveAppearance.performAsCurrentDrawingAppearance {
          let nextBg = background?.cgColor
          let nextBorder = border?.cgColor
          if targetLayer.backgroundColor != nextBg { targetLayer.backgroundColor = nextBg }
          if targetLayer.borderColor != nextBorder { targetLayer.borderColor = nextBorder }
        }
      }
    #else
      backgroundColor = background
      let targetLayer = layer
      targetLayer.borderColor = border?.resolvedColor(with: traitCollection).cgColor
    #endif
    if targetLayer.borderWidth != borderWidth { targetLayer.borderWidth = borderWidth }
    if targetLayer.cornerRadius != cornerRadius { targetLayer.cornerRadius = cornerRadius }
    let nextCurve: CALayerCornerCurve = continuous ? .continuous : .circular
    if targetLayer.cornerCurve != nextCurve { targetLayer.cornerCurve = nextCurve }
  }
  /// Sets view opacity from `0` (transparent) to `1` (opaque).
  public func setOpacity(_ value: CGFloat) {
    #if os(macOS)
      alphaValue = value
    #else
      alpha = value
    #endif
  }
  /// Marks the view as needing redraw.
  public func setNeedsRedraw() {
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
  }
  /// Sets or clears hover tooltip text.
  public func setToolTip(_ text: String?) {
    #if os(macOS)
      toolTip = text
    #else
      for interaction in interactions where interaction is UIToolTipInteraction { removeInteraction(interaction) }
      if let text, !text.isEmpty { addInteraction(UIToolTipInteraction(defaultToolTip: text)) }
    #endif
  }
  /// Whether this view is currently attached to a window.
  public var isAttachedToWindow: Bool {
    #if os(macOS)
      unsafe window != nil
    #else
      window != nil
    #endif
  }
  /// Immediate superview without exposing `unsafe` at call sites.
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
  /// Forces an immediate layout pass on this subtree.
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
  /// Inserts `child` below `sibling`, or on top when `sibling` is `nil`.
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
  /// Requests keyboard focus for this view.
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
      guard userInterfaceLayoutDirection != direction else { return }
      userInterfaceLayoutDirection = direction
      requestLayout()
    #endif
  }
  /// Enables or disables touch interaction on iOS (no-op on macOS).
  public func setInteractionEnabled(_ enabled: Bool) {
    #if os(iOS)
      isUserInteractionEnabled = enabled
    #endif
  }
  /// Marks this view as an accessible semantic group.
  public func configureSemanticGroup() {
    #if os(macOS)
      configureAccessibility(role: .group, isElement: true)
    #else
      accessibilityContainerType = .semanticGroup
    #endif
  }
  /// Sets the ordered accessible child elements.
  public func setAccessibleElements(_ children: [NativeView]) {
    #if os(macOS)
      setAccessibilityChildren(children)
      setAccessibilityChildrenInNavigationOrder(children)
    #else
      isAccessibilityElement = false
      accessibilityElements = children
    #endif
  }
  /// Exposes a boolean selection state to accessibility.
  public func setAccessibilitySelectedValue(_ selected: Bool) {
    #if os(macOS)
      setAccessibilityValue(selected)
    #else
      configureAccessibility(selected: selected)
    #endif
  }
  /// Replaces any prior hover handler attached via `onHover` and tracks pointer enter/exit.
  @discardableResult
  public func onHover(_ handler: @escaping @MainActor (Bool) -> Void) -> NativeHoverTracker {
    #if os(macOS)
      for area in trackingAreas where area.userInfo?[NativeHoverTracker.ownerKey] is NativeHoverTracker { removeTrackingArea(area) }
    #else
      for recognizer in gestureRecognizers ?? [] where recognizer is RetainingHoverGestureRecognizer { removeGestureRecognizer(recognizer) }
    #endif
    return NativeHoverTracker(view: self, onHover: handler)
  }
}
