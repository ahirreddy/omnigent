public import CoreGraphics
#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Directional margins used by shared layout containers.
public struct ContentInsets: Equatable, Sendable {
  /// Top inset in points.
  public var top: CGFloat
  /// Leading inset in points.
  public var leading: CGFloat
  /// Bottom inset in points.
  public var bottom: CGFloat
  /// Trailing inset in points.
  public var trailing: CGFloat
  /// Creates insets for individual edges in reading order.
  public init(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) {
    (self.top, self.leading, self.bottom, self.trailing) = (top, leading, bottom, trailing)
  }
  /// Creates symmetric horizontal and vertical insets.
  public init(horizontal: CGFloat, vertical: CGFloat) {
    self.init(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal)
  }
  /// Creates uniform insets on all four sides.
  public init(_ all: CGFloat) { self.init(horizontal: all, vertical: all) }
  /// Zero insets on all sides.
  public static let zero = Self()
  /// Sum of leading and trailing insets.
  public var horizontal: CGFloat { leading + trailing }
  /// Sum of top and bottom insets.
  public var vertical: CGFloat { top + bottom }
  /// Returns `bounds` shrunk by these insets in the given layout direction.
  public func inset(_ bounds: CGRect, rtl: Bool) -> CGRect {
    CGRect(
      x: bounds.minX + (rtl ? trailing : leading), y: bounds.minY + top,
      width: max(0, bounds.width - horizontal), height: max(0, bounds.height - vertical))
  }
}
/// Clamps proposed layout dimensions to at least a minimum size.
public enum MinimumSizeLayout {
  /// Resolves `proposal` against `minimum`, never returning smaller than `minimum`.
  public static func size(for proposal: ControlSizeLimit, minimum: CGSize) -> CGSize {
    CGSize(width: max(minimum.width, proposal.width ?? minimum.width), height: max(minimum.height, proposal.height ?? minimum.height))
  }
}
extension NativeView {
  /// Measures the view within optional width and height limits without Auto Layout.
  public func contentSizeThatFits(width: CGFloat? = nil, height: CGFloat? = nil) -> CGSize {
    let (width, height) = (width.flatMap { $0.isFinite ? max(0, $0) : nil }, height.flatMap { $0.isFinite ? max(0, $0) : nil })
    let size: CGSize
    if let control = self as? any NativeMeasuring {
      size = control.preferredSize(in: .init(width: width, height: height))
    } else {
      #if os(macOS)
        if let label = self as? NSTextField, let width, let cell = label.cell, cell.wraps {
          size = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude))
        } else if let label = self as? NSTextField, !label.isEditable, let cell = label.cell {
          let intrinsic = label.intrinsicContentSize
          size = CGSize(width: max(intrinsic.width, cell.cellSize.width), height: intrinsic.height)
        } else { size = intrinsicContentSize }
      #else
        size =
          (self as? UILabel)?.sizeThatFits(CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
          ?? intrinsicContentSize
      #endif
    }
    let measuredWidth = size.width.isFinite && size.width >= 0 ? ceil(size.width) : width ?? 0
    let measuredHeight = size.height.isFinite && size.height >= 0 ? ceil(size.height) : height ?? 0
    return CGSize(width: min(measuredWidth, width ?? measuredWidth), height: min(measuredHeight, height ?? measuredHeight))
  }
  /// Sets `frame` only when `rect` differs from the current frame.
  public func place(in rect: CGRect) { if frame != rect { frame = rect } }
  /// Sets `frame` at explicit coordinates, clamping negative dimensions to zero.
  public func place(x left: CGFloat, y top: CGFloat, width: CGFloat, height: CGFloat) {
    place(in: CGRect(x: left, y: top, width: max(0, width), height: max(0, height)))
  }
  /// Attaches `child` when `visible` is true and detaches it otherwise.
  public func display(_ child: NativeView, when visible: Bool) {
    if visible { if child.parentView !== self { addSubview(child) } } else { child.removeFromSuperview() }
  }
  /// Embeds `controller` under the nearest ancestor controller and attaches its view.
  public func attachChildController(_ controller: NativeViewController) {
    guard let owner = containingController, controller.parent !== owner else { return }
    if controller.parent != nil { detachChildController(controller) }
    owner.addChild(controller)
    if controller.view.parentView !== self { addSubview(controller.view) }
    #if os(iOS)
      controller.didMove(toParent: owner)
    #endif
  }
  /// Detaches an embedded child view controller and removes its view.
  public func detachChildController(_ controller: NativeViewController) {
    guard controller.parent != nil else { return }
    #if os(iOS)
      controller.willMove(toParent: nil)
    #endif
    controller.view.removeFromSuperview()
    controller.removeFromParent()
  }
  #if os(macOS)
    /// Whether this view's effective layout direction is right-to-left.
    public var isLayoutRightToLeft: Bool { userInterfaceLayoutDirection == .rightToLeft }
    /// Schedules a layout pass without invalidating measurement.
    public func requestLayout() { needsLayout = true }
    /// Sets the accessibility identifier across platforms and macOS button cells.
    public func identify(_ identifier: String?) {
      setAccessibilityIdentifier(identifier)
      (self as? NSButton)?.cell?.setAccessibilityIdentifier(identifier)
    }
    /// Sets both accessibility identifier and spoken accessibility label.
    public func identify(_ id: String?, label: String) {
      identify(id)
      setAccessibilityLabel(label)
      (self as? NSControl)?.cell?.setAccessibilityLabel(label)
    }
  #else
    /// Whether this view's effective layout direction is right-to-left.
    public var isLayoutRightToLeft: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
    /// Schedules a layout pass without invalidating measurement.
    public func requestLayout() { setNeedsLayout() }
    /// Sets the accessibility identifier across platforms and macOS button cells.
    public func identify(_ identifier: String?) { accessibilityIdentifier = identifier }
    /// Sets both accessibility identifier and spoken accessibility label.
    public func identify(_ id: String?, label: String) {
      identify(id)
      accessibilityLabel = label
    }
  #endif
}
/// Hit-testing behavior for ``NativeLayoutView`` containers and overlays.
public nonisolated enum NativeHitTestBehavior: Equatable, Sendable { case normal, passThroughBackground, ignoreAll }
/// Top-left coordinate layout base view for native panes, rows, and overlays.
@MainActor open class NativeLayoutView: NativeView, NativeMeasuring {
  /// Invoked when ``invalidateMeasurement()`` is called.
  public var sizeDidChange: (() -> Void)?
  /// Invoked when the view enters (`true`) or leaves (`false`) a window.
  public var attachmentDidChange: ((Bool) -> Void)?
  /// Controls whether empty background or all hits pass through.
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
  /// Registers a callback invoked when appearance, contrast, or text-size traits change.
  public func onAppearanceChange(_ handler: @escaping @MainActor () -> Void) {
    appearanceHandler = handler
    #if os(iOS)
      guard !observesAppearanceTraits else { return }
      observesAppearanceTraits = true
      registerForTraitChanges([
        UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self,
      ]) { (view: NativeLayoutView, _: UITraitCollection) in view.appearanceHandler?() }
    #endif
  }
  /// Layout views are created programmatically.
  @available(*, unavailable) public required init?(coder: NSCoder) { nil }
  /// Returns the preferred size fitting within `limit`.
  open func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 0, height: limit.height ?? 0)
  }
  /// Invalidates intrinsic size, schedules layout, and notifies ancestors.
  public func invalidateMeasurement() {
    invalidateIntrinsicContentSize()
    requestLayout()
    if let sizeDidChange { sizeDidChange() } else { (parentView as? NativeLayoutView)?.invalidateMeasurement() }
  }
  /// Lays out visible subviews within `rect`.
  open func arrange(in rect: CGRect) { for child in subviews where !child.isHidden { child.place(in: rect) } }
  open override var intrinsicContentSize: CGSize {
    preferredSize(in: .init(width: bounds.width > 0 ? bounds.width : nil))
  }
  private func filterHit(_ hit: NativeView?) -> NativeView? {
    switch hitTestBehavior {
    case .normal: hit
    case .ignoreAll: nil
    case .passThroughBackground: hit === self ? nil : hit
    }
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
      hitTestBehavior == .ignoreAll ? nil : filterHit(super.hitTest(point))
    }
  #else
    open override func layoutSubviews() {
      super.layoutSubviews()
      arrange(in: bounds)
    }
    open override func sizeThatFits(_ size: CGSize) -> CGSize { preferredSize(in: .init(size)) }
    open override func didMoveToWindow() {
      super.didMoveToWindow()
      attachmentDidChange?(window != nil)
    }
    open override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      hitTestBehavior == .ignoreAll ? nil : filterHit(super.hitTest(point, with: event))
    }
  #endif
}
/// Replaceable single-child container for conditional view regions.
@MainActor open class NativeSlot: NativeLayoutView {
  private var child: NativeView?
  /// Currently mounted child view, replaced only on identity change.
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
  public override init(frame: CGRect) { super.init(frame: frame) }
  /// Creates a slot with an optional initial child view.
  public convenience init(content: NativeView?) {
    self.init(frame: .zero)
    self.content = content
  }
  open override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard let content, !content.isHidden else { return .zero }
    return content.contentSizeThatFits(width: limit.width, height: limit.height)
  }
}
/// Layout surface tracking observable model reads, appearance traits, and RTL placement.
@MainActor open class NativeObservedSurface: NativeLayoutView {
  private var render: (@MainActor () -> Void)?
  private let observation = NativeObservation()
  private var supplied: NativeViewContext?
  /// Resolved window traits or explicit caller override.
  public private(set) var context = NativeViewContext()
  /// Reading direction resolved from ``context``.
  public var isRightToLeft: Bool { context.isRightToLeft }
  public override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      registerForTraitChanges([
        UITraitUserInterfaceStyle.self, UITraitDisplayScale.self, UITraitLayoutDirection.self,
        UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self,
      ]) { (view: Self, _: UITraitCollection) in view.refresh() }
    #endif
  }
  /// Connects an observed render closure with an optional context override.
  public func bind(_ context: NativeViewContext?, render: @escaping @MainActor () -> Void) {
    (supplied, self.render) = (context, render)
    refresh()
  }
  /// Refreshes ``context`` from overrides or window traits and restarts observation.
  open func refresh() {
    context = supplied ?? NativeViewContext(view: self)
    if supplied != nil {
      #if os(macOS)
        if userInterfaceLayoutDirection != context.layoutDirection { userInterfaceLayoutDirection = context.layoutDirection }
      #else
        let direction: UISemanticContentAttribute = context.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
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
    (self.context, supplied) = (context, context)
    refresh()
    requestLayout()
  }
  /// Places `child` from the leading edge, mirroring in RTL layouts.
  public func position(_ child: NativeView, leading: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) {
    child.place(x: isRightToLeft ? bounds.width - leading - width : leading, y: top, width: width, height: height)
  }
  /// Called whenever resolved appearance or traits refresh.
  open func appearanceDidChange() {}
  /// Called when the surface attaches to or detaches from a window.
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
