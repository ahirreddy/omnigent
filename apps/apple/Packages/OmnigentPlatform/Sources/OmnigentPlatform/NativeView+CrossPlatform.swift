import QuartzCore

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Semantic accessibility roles mapped across AppKit and UIKit.
public nonisolated enum NativeAccessibilityRole: Equatable, Sendable {
  case button, link, header, staticText, image, group, list, tab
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
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
        owner: self, userInfo: [Self.ownerKey: self])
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
    @objc private func handleHover(_ gesture: UIHoverGestureRecognizer) {
      setHovered(gesture.state == .began || gesture.state == .changed)
    }
  #endif
}

#if os(macOS)
  extension NativeView {
    // swiftlint:disable discouraged_optional_boolean
    /// Updates only the supplied accessibility attributes across AppKit and UIKit.
    public func configureAccessibility(
      id: String? = nil, label: String? = nil, value: String? = nil, help: String? = nil,
      role: NativeAccessibilityRole? = nil, isElement: Bool? = nil, selected: Bool? = nil
    ) {
      // swiftlint:enable discouraged_optional_boolean
      if let id { identify(id) }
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
        cell?.setAccessibilityRole(mapped)
      }
      if let isElement { setAccessibilityElement(isElement) }
      if let selected { setAccessibilitySelected(selected) }
    }
    /// Styles layer background, border, and corner radius.
    public func setSurface(
      background: NativeColor? = nil, border: NativeColor? = nil, borderWidth: CGFloat = 0,
      cornerRadius: CGFloat = 0, continuous: Bool = true
    ) {
      wantsLayer = true
      guard let layer else { return }
      effectiveAppearance.performAsCurrentDrawingAppearance {
        (layer.backgroundColor, layer.borderColor) = (background?.cgColor, border?.cgColor)
      }
      (layer.borderWidth, layer.cornerRadius, layer.cornerCurve) = (
        borderWidth, cornerRadius, continuous ? .continuous : .circular
      )
    }
    /// Sets view opacity from `0` (transparent) to `1` (opaque).
    public func setOpacity(_ value: CGFloat) { alphaValue = value }
    /// Marks the view as needing redraw.
    public func setNeedsRedraw() { needsDisplay = true }
    /// Sets or clears hover tooltip text.
    public func setToolTip(_ text: String?) { toolTip = text }
    /// Whether this view is currently attached to a window.
    public var isAttachedToWindow: Bool { unsafe window != nil }
    /// Immediate superview without exposing `unsafe` at call sites.
    public var parentView: NativeView? { unsafe superview }
    /// Display scale factor of the containing window or screen.
    public var displayScale: CGFloat {
      unsafe window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
    }
    /// Forces an immediate layout pass on this subtree.
    public func layoutNow() { layoutSubtreeIfNeeded() }
    /// Inserts `child` behind all existing subviews.
    public func insertAtBack(_ child: NativeView) {
      addSubview(child, positioned: .below, relativeTo: nil)
    }
    /// Inserts `child` below `sibling`, or on top when `sibling` is `nil`.
    public func insert(_ child: NativeView, below sibling: NativeView?) {
      addSubview(child, positioned: sibling == nil ? .above : .below, relativeTo: sibling)
    }
    /// Returns `rect` inset by platform safe areas (no-op on macOS).
    public func safeContentRect(in rect: CGRect) -> CGRect { rect }
    /// Requests keyboard focus for this view.
    public func focusKeyboard() { unsafe window?.makeFirstResponder(self) }
    /// Applies an explicit layout direction on macOS (no-op on iOS).
    public func applyLayoutDirection(_ direction: InterfaceDirection) {
      guard userInterfaceLayoutDirection != direction else { return }
      userInterfaceLayoutDirection = direction
      requestLayout()
    }
    /// Enables or disables touch interaction on iOS (no-op on macOS).
    public func setInteractionEnabled(_ enabled: Bool) {}
    /// Marks this view as an accessible semantic group.
    public func configureSemanticGroup() { configureAccessibility(role: .group, isElement: true) }
    /// Sets the ordered accessible child elements.
    public func setAccessibleElements(_ children: [NativeView]) {
      setAccessibilityChildren(children)
      setAccessibilityChildrenInNavigationOrder(children)
    }
    /// Exposes a boolean selection state to accessibility.
    public func setAccessibilitySelectedValue(_ selected: Bool) { setAccessibilityValue(selected) }
    /// Replaces any prior hover handler attached via `onHover` and tracks pointer enter/exit.
    @discardableResult
    public func onHover(_ handler: @escaping @MainActor (Bool) -> Void) -> NativeHoverTracker {
      for area in trackingAreas
      where area.userInfo?[NativeHoverTracker.ownerKey] is NativeHoverTracker {
        removeTrackingArea(area)
      }
      return NativeHoverTracker(view: self, onHover: handler)
    }
  }
#else
  extension NativeView {
    // swiftlint:disable discouraged_optional_boolean
    /// Updates only the supplied accessibility attributes across AppKit and UIKit.
    public func configureAccessibility(
      id: String? = nil, label: String? = nil, value: String? = nil, help: String? = nil,
      role: NativeAccessibilityRole? = nil, isElement: Bool? = nil, selected: Bool? = nil
    ) {
      // swiftlint:enable discouraged_optional_boolean
      if let id { identify(id) }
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
        if selected { accessibilityTraits.insert(.selected) } else {
          accessibilityTraits.remove(.selected)
        }
      }
    }
    /// Styles layer background, border, and corner radius.
    public func setSurface(
      background: NativeColor? = nil, border: NativeColor? = nil, borderWidth: CGFloat = 0,
      cornerRadius: CGFloat = 0, continuous: Bool = true
    ) {
      backgroundColor = background
      layer.borderColor = border?.resolvedColor(with: traitCollection).cgColor
      (layer.borderWidth, layer.cornerRadius, layer.cornerCurve) = (
        borderWidth, cornerRadius, continuous ? .continuous : .circular
      )
    }
    /// Sets view opacity from `0` (transparent) to `1` (opaque).
    public func setOpacity(_ value: CGFloat) { alpha = value }
    /// Marks the view as needing redraw.
    public func setNeedsRedraw() { setNeedsDisplay() }
    /// Sets or clears hover tooltip text.
    public func setToolTip(_ text: String?) {
      for interaction in interactions where interaction is UIToolTipInteraction {
        removeInteraction(interaction)
      }
      if let text, !text.isEmpty { addInteraction(UIToolTipInteraction(defaultToolTip: text)) }
    }
    /// Whether this view is currently attached to a window.
    public var isAttachedToWindow: Bool { window != nil }
    /// Immediate superview without exposing `unsafe` at call sites.
    public var parentView: NativeView? { superview }
    /// Display scale factor of the containing window or screen.
    public var displayScale: CGFloat { traitCollection.displayScale }
    /// Forces an immediate layout pass on this subtree.
    public func layoutNow() { layoutIfNeeded() }
    /// Inserts `child` behind all existing subviews.
    public func insertAtBack(_ child: NativeView) { insertSubview(child, at: 0) }
    /// Inserts `child` below `sibling`, or on top when `sibling` is `nil`.
    public func insert(_ child: NativeView, below sibling: NativeView?) {
      if let sibling { insertSubview(child, belowSubview: sibling) } else { addSubview(child) }
    }
    /// Returns `rect` inset by platform safe areas (no-op on macOS).
    public func safeContentRect(in rect: CGRect) -> CGRect { rect.inset(by: safeAreaInsets) }
    /// Requests keyboard focus for this view.
    public func focusKeyboard() { _ = becomeFirstResponder() }
    /// Applies an explicit layout direction on macOS (no-op on iOS).
    public func applyLayoutDirection(_ direction: InterfaceDirection) {}
    /// Enables or disables touch interaction on iOS (no-op on macOS).
    public func setInteractionEnabled(_ enabled: Bool) { isUserInteractionEnabled = enabled }
    /// Marks this view as an accessible semantic group.
    public func configureSemanticGroup() { accessibilityContainerType = .semanticGroup }
    /// Sets the ordered accessible child elements.
    public func setAccessibleElements(_ children: [NativeView]) { accessibilityElements = children }
    /// Exposes a boolean selection state to accessibility.
    public func setAccessibilitySelectedValue(_ selected: Bool) {
      configureAccessibility(selected: selected)
    }
    /// Replaces any prior hover handler attached via `onHover` and tracks pointer enter/exit.
    @discardableResult
    public func onHover(_ handler: @escaping @MainActor (Bool) -> Void) -> NativeHoverTracker {
      for recognizer in gestureRecognizers ?? []
      where recognizer is RetainingHoverGestureRecognizer {
        removeGestureRecognizer(recognizer)
      }
      return NativeHoverTracker(view: self, onHover: handler)
    }
  }
#endif
