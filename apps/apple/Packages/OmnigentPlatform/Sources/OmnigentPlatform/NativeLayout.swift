#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Directional margins used by the shared layout code.
public struct ContentInsets: Equatable, Sendable {
  /// Space above the content in points.
  public var top: CGFloat
  /// Space before the content in reading order.
  public var leading: CGFloat
  /// Space below the content in points.
  public var bottom: CGFloat
  /// Space after the content in reading order.
  public var trailing: CGFloat

  /// Set individual edges in reading order.
  public init(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) {
    self.top = top
    self.leading = leading
    self.bottom = bottom
    self.trailing = trailing
  }

  /// Use symmetric padding on each axis.
  public init(horizontal: CGFloat, vertical: CGFloat) {
    self.init(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
  }

  /// Use the same inset on all four sides.
  public init(_ all: CGFloat) { self.init(horizontal: all, vertical: all) }
  /// No space on any edge.
  public static let zero = Self()
  /// Width consumed by the two side insets.
  public var horizontal: CGFloat { leading + trailing }
  /// Height consumed above and below the content.
  public var vertical: CGFloat { top + bottom }

  /// Apply the insets in the given layout direction without returning negative sizes.
  public func inset(_ bounds: CGRect, rtl: Bool) -> CGRect {
    CGRect(
      x: bounds.minX + (rtl ? trailing : leading), y: bounds.minY + top,
      width: max(0, bounds.width - horizontal), height: max(0, bounds.height - vertical))
  }
}

extension NativeView {
  /// Measures the native control at its real wrapping width, without a constraint update pass.
  public func contentSizeThatFits(width: CGFloat? = nil, height: CGFloat? = nil) -> CGSize {
    let width = width.flatMap { $0.isFinite ? max(0, $0) : nil }
    let height = height.flatMap { $0.isFinite ? max(0, $0) : nil }
    let size: CGSize
    if let control = self as? any NativeMeasuring {
      size = control.preferredSize(in: .init(width: width, height: height))
    } else {
      #if os(macOS)
        if let label = self as? NSTextField, let width, let cell = label.cell, cell.wraps {
          size = cell.cellSize(
            forBounds: CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude))
        } else if let label = self as? NSTextField, !label.isEditable, let cell = label.cell {
          // A label's intrinsic width can omit the insets its cell uses when drawing.
          let intrinsic = label.intrinsicContentSize
          size = CGSize(width: max(intrinsic.width, cell.cellSize.width), height: intrinsic.height)
        } else {
          size = intrinsicContentSize
        }
      #else
        if let label = self as? UILabel {
          size = label.sizeThatFits(
            CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        } else {
          size = intrinsicContentSize
        }
      #endif
    }
    let measuredWidth = size.width.isFinite && size.width >= 0 ? ceil(size.width) : width ?? 0
    let measuredHeight = size.height.isFinite && size.height >= 0 ? ceil(size.height) : height ?? 0
    return CGSize(
      width: min(measuredWidth, width ?? measuredWidth),
      height: min(measuredHeight, height ?? measuredHeight))
  }

  /// Suppresses redundant frame notifications during scrolling and live resize.
  public func place(in rect: CGRect) {
    if frame != rect { frame = rect }
  }

  /// Places the view at explicit coordinates, clamping negative dimensions to zero.
  public func place(x left: CGFloat, y top: CGFloat, width: CGFloat, height: CGFloat) {
    place(in: CGRect(x: left, y: top, width: max(0, width), height: max(0, height)))
  }

  /// Attaches `child` when `visible` is true and detaches it otherwise.
  public func display(_ child: NativeView, when visible: Bool) {
    if visible {
      if child.parentView !== self { addSubview(child) }
    } else {
      child.removeFromSuperview()
    }
  }

  /// Embeds `controller` under the nearest ancestor view controller and adds its view.
  public func attachChildController(_ controller: NativeViewController) {
    guard let owner = containingController, controller.parent !== owner else { return }
    if controller.parent != nil { detachChildController(controller) }
    owner.addChild(controller)
    #if os(macOS)
      if unsafe controller.view.superview !== self { addSubview(controller.view) }
    #else
      if controller.view.superview !== self { addSubview(controller.view) }
      controller.didMove(toParent: owner)
    #endif
  }

  /// Removes an embedded child view controller and its view from this hierarchy.
  public func detachChildController(_ controller: NativeViewController) {
    guard controller.parent != nil else { return }
    #if os(iOS)
      controller.willMove(toParent: nil)
    #endif
    controller.view.removeFromSuperview()
    controller.removeFromParent()
  }

  /// Direction of the actual control, including a window's local override.
  public var isLayoutRightToLeft: Bool {
    #if os(macOS)
      userInterfaceLayoutDirection == .rightToLeft
    #else
      effectiveUserInterfaceLayoutDirection == .rightToLeft
    #endif
  }

  /// Schedule a layout pass without changing the preferred size.
  public func requestLayout() {
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
  }

  /// Stable identity used by native accessibility and focus restoration.
  public func identify(_ identifier: String?) {
    #if os(macOS)
      setAccessibilityIdentifier(identifier)
      (self as? NSButton)?.cell?.setAccessibilityIdentifier(identifier)
    #else
      accessibilityIdentifier = identifier
    #endif
  }

  /// Sets both stable accessibility identity and spoken accessibility label.
  public func identify(_ id: String?, label: String) {
    identify(id)
    #if os(macOS)
      setAccessibilityLabel(label)
      (self as? NSControl)?.cell?.setAccessibilityLabel(label)
    #else
      accessibilityLabel = label
    #endif
  }
}

/// Hit-testing behavior for ``NativeLayoutView`` containers and overlays.
public nonisolated enum NativeHitTestBehavior: Equatable, Sendable {
  case normal
  case passThroughBackground
  case ignoreAll
}

/// A top-left coordinate space for native panes, rows and overlays.
@MainActor open class NativeLayoutView: NativeView, NativeMeasuring {
  /// Container-owned callbacks must capture their owners weakly.
  public var sizeDidChange: (() -> Void)?
  /// Receives true when the view enters a window and false when it leaves.
  public var attachmentDidChange: ((Bool) -> Void)?
  /// Controls whether hits on empty background or the whole view pass through.
  public var hitTestBehavior: NativeHitTestBehavior = .normal {
    didSet {
      #if os(iOS)
        isUserInteractionEnabled = hitTestBehavior != .ignoreAll
      #endif
    }
  }
  private var appearanceHandler: (@MainActor () -> Void)?
  #if os(iOS)
    private var observesAppearanceTraits = false
  #endif

  public override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      setAccessibilityElement(false)
    #endif
  }

  /// Registers a callback invoked when appearance, contrast, or text size traits change.
  public func onAppearanceChange(_ handler: @escaping @MainActor () -> Void) {
    appearanceHandler = handler
    #if os(iOS)
      guard !observesAppearanceTraits else { return }
      observesAppearanceTraits = true
      registerForTraitChanges([
        UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self,
        UITraitAccessibilityContrast.self,
      ]) { (view: NativeLayoutView, _: UITraitCollection) in
        view.appearanceHandler?()
      }
    #endif
  }

  /// Layout views are created in code.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  open func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 0, height: limit.height ?? 0)
  }

  /// Called only for a size-affecting change, never from the layout pass itself.
  public func invalidateMeasurement() {
    invalidateIntrinsicContentSize()
    requestLayout()
    if let sizeDidChange {
      sizeDidChange()
    } else {
      (parentView as? NativeLayoutView)?.invalidateMeasurement()
    }
  }

  /// Arranges existing children. Views with a single child fill the available area by default.
  open func arrange(in rect: CGRect) {
    for child in subviews where !child.isHidden { child.place(in: rect) }
  }

  open override var intrinsicContentSize: CGSize {
    preferredSize(in: .init(width: bounds.width > 0 ? bounds.width : nil))
  }

  #if os(macOS)
    public override var isFlipped: Bool { true }
    open override func layout() {
      super.layout()
      arrange(in: bounds)
    }
    open override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      attachmentDidChange?(unsafe window != nil)
    }
    open override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      appearanceHandler?()
    }
    open override func hitTest(_ point: NSPoint) -> NSView? {
      switch hitTestBehavior {
      case .normal: return super.hitTest(point)
      case .ignoreAll: return nil
      case .passThroughBackground:
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
      }
    }
  #else
    open override func layoutSubviews() {
      super.layoutSubviews()
      arrange(in: bounds)
    }
    open override func sizeThatFits(_ size: CGSize) -> CGSize {
      preferredSize(in: .init(size))
    }
    open override func didMoveToWindow() {
      super.didMoveToWindow()
      attachmentDidChange?(window != nil)
    }
    open override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      switch hitTestBehavior {
      case .normal: return super.hitTest(point, with: event)
      case .ignoreAll: return nil
      case .passThroughBackground:
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
      }
    }
  #endif
}

/// A replaceable child for small conditional regions, such as the result of an asynchronous load.
@MainActor open class NativeSlot: NativeLayoutView {
  private var child: NativeView?

  /// The mounted view, replaced only when its identity changes.
  public var content: NativeView? {
    get { child }
    set {
      guard child !== newValue else { return }
      child?.removeFromSuperview()
      child = newValue
      if let newValue { addSubview(newValue) }
      invalidateMeasurement()
    }
  }

  public override init(frame: CGRect) {
    super.init(frame: frame)
  }

  /// Create a slot with an optional first child.
  public convenience init(content: NativeView?) {
    self.init(frame: .zero)
    self.content = content
  }

  open override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard let content, !content.isHidden else { return .zero }
    return content.contentSizeThatFits(width: limit.width, height: limit.height)
  }
}

/// A layout surface that tracks observable model reads, appearance/trait updates, and RTL layout.
@MainActor open class NativeObservedSurface: NativeLayoutView {
  private var render: (@MainActor () -> Void)?
  private let observation = NativeObservation()
  private var supplied: NativeViewContext?

  /// Resolved window traits or the caller-supplied override context.
  public private(set) var context = NativeViewContext()

  /// Reading direction resolved from ``context``.
  public var isRightToLeft: Bool { context.isRightToLeft }

  public override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      registerForTraitChanges([
        UITraitUserInterfaceStyle.self, UITraitDisplayScale.self, UITraitLayoutDirection.self,
        UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self,
      ]) { (view: Self, _: UITraitCollection) in
        view.refresh()
      }
    #endif
  }

  /// Connects an observed render pass with an optional context override.
  public func bind(_ context: NativeViewContext?, render: @escaping @MainActor () -> Void) {
    supplied = context
    self.render = render
    refresh()
  }

  /// Updates ``context`` from explicit overrides or current window traits and re-runs observation.
  open func refresh() {
    context = supplied ?? NativeViewContext(view: self)
    if supplied != nil {
      #if os(macOS)
        if userInterfaceLayoutDirection != context.layoutDirection {
          userInterfaceLayoutDirection = context.layoutDirection
        }
      #else
        let direction: UISemanticContentAttribute =
          context.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        if semanticContentAttribute != direction { semanticContentAttribute = direction }
      #endif
    }
    appearanceDidChange()
    guard let render else { return }
    observation.observe { [weak self] in
      render()
      self?.requestLayout()
    }
  }

  /// Applies an explicit view context override and refreshes the surface.
  public func use(_ context: NativeViewContext) {
    self.context = context
    supplied = context
    refresh()
    requestLayout()
  }

  /// Places `child` from the leading edge, mirroring automatically in RTL layouts.
  public func position(
    _ child: NativeView, leading: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat
  ) {
    child.place(
      x: isRightToLeft ? bounds.width - leading - width : leading, y: top,
      width: width, height: height)
  }

  /// Hook invoked whenever resolved appearance or traits refresh.
  open func appearanceDidChange() {}

  /// Hook invoked when the view attaches to or detaches from a window.
  open func attached(_ visible: Bool) {}

  #if os(macOS)
    open override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      if supplied == nil { refresh() }
    }

    open override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      attached(unsafe window != nil)
    }
  #else
    open override func didMoveToWindow() {
      super.didMoveToWindow()
      attached(window != nil)
    }
  #endif
}
