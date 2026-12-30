public import CoreGraphics
public import Foundation
import QuartzCore
#if os(macOS)
  public import AppKit
#else
  public import UIKit
  public extension Notification.Name {
    /// Posted when a container toggles hidden state on iOS so hidden descendants can pause work.
    nonisolated static let omnigentVisibilityDidChange = Notification.Name("ai.omnigent.visibilityDidChange")
  }
  public extension UIView {
    /// True when attached to a foreground window with no hidden or invisible ancestor.
    var isVisibleInWindow: Bool {
      guard window != nil, UIApplication.shared.applicationState != .background else { return false }
      var cursor: UIView? = self
      while let current = cursor {
        if current.isHidden || current.alpha <= 0.001 { return false }
        cursor = current.superview
      }
      return true
    }
    /// Notifies hidden/shown descendants to re-evaluate ``isVisibleInWindow``.
    func notifyVisibilityChanged() {
      NotificationCenter.default.post(name: .omnigentVisibilityDidChange, object: nil)
    }
  }
  /// Observes iOS app background/foreground and ancestor-visibility transitions.
  @MainActor public final class VisibilityObserver {
    private var tokens: [any NSObjectProtocol] = []
    public init(_ handler: @escaping @MainActor () -> Void) {
      let names: [Notification.Name] = [
        .omnigentVisibilityDidChange,
        UIApplication.didEnterBackgroundNotification,
        UIApplication.willEnterForegroundNotification,
        UIApplication.didBecomeActiveNotification,
      ]
      tokens = names.map { name in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated { handler() }
        }
      }
    }
    isolated deinit {
      for token in tokens { NotificationCenter.default.removeObserver(token) }
    }
  }
#endif
/// Runs `body` inside a `CATransaction` with implicit layer animations disabled.
@MainActor
public func withoutLayerAnimations(_ body: () -> Void) {
  CATransaction.begin()
  CATransaction.setDisableActions(true)
  body()
  CATransaction.commit()
}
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
  public init(horizontal: CGFloat, vertical: CGFloat) { self.init(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal) }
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
    CGRect(x: bounds.minX + (rtl ? trailing : leading), y: bounds.minY + top, width: max(0, bounds.width - horizontal), height: max(0, bounds.height - vertical))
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
        size = (self as? UILabel)?.sizeThatFits(CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)) ?? intrinsicContentSize
      #endif
    }
    let measuredWidth = size.width.isFinite && size.width >= 0 ? ceil(size.width) : width ?? 0
    let measuredHeight = size.height.isFinite && size.height >= 0 ? ceil(size.height) : height ?? 0
    return CGSize(width: min(measuredWidth, width ?? measuredWidth), height: min(measuredHeight, height ?? measuredHeight))
  }
  /// Sets `frame` only when the sanitized `rect` differs from the current frame.
  public func place(in rect: CGRect) {
    guard !rect.isNull, !rect.isInfinite,
      rect.origin.x.isFinite, rect.origin.y.isFinite,
      rect.size.width.isFinite, rect.size.height.isFinite
    else { return }
    let sanitized =
      rect.size.width >= 0 && rect.size.height >= 0
      ? rect
      : CGRect(
        x: rect.origin.x, y: rect.origin.y,
        width: max(0, rect.size.width), height: max(0, rect.size.height))
    if frame != sanitized { frame = sanitized }
  }
  /// Sets `frame` at explicit coordinates, clamping negative dimensions to zero.
  public func place(x left: CGFloat, y top: CGFloat, width: CGFloat, height: CGFloat) {
    place(in: CGRect(x: left, y: top, width: width, height: height))
  }
  /// Attaches `child` when `visible` is true and detaches it otherwise.
  public func display(_ child: NativeView, when visible: Bool) {
    if visible { if child.parentView !== self { addSubview(child) } } else { child.removeFromSuperview() }
  }
  /// Whether this view's effective layout direction is right-to-left.
  public var isLayoutRightToLeft: Bool {
    #if os(macOS)
      userInterfaceLayoutDirection == .rightToLeft
    #else
      effectiveUserInterfaceLayoutDirection == .rightToLeft
    #endif
  }
  /// Schedules a layout pass without invalidating measurement.
  public func requestLayout() {
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
  }
  /// Sets the accessibility identifier across platforms and macOS button cells.
  public func identify(_ identifier: String?) {
    #if os(macOS)
      setAccessibilityIdentifier(identifier)
      (self as? NSButton)?.cell?.setAccessibilityIdentifier(identifier)
    #else
      accessibilityIdentifier = identifier
    #endif
  }
  /// Sets both accessibility identifier and spoken accessibility label.
  public func identify(_ id: String?, label: String) {
    identify(id)
    #if os(macOS)
      setAccessibilityLabel(label)
      (self as? NSControl)?.cell?.setAccessibilityLabel(label)
    #else
      accessibilityLabel = label
    #endif
  }
  func identifyOptional(_ id: String?, label: String?) {
    if let label { identify(id, label: label) } else { identify(id) }
  }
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
      registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self, UITraitAccessibilityContrast.self]) { (view: Self, _: UITraitCollection) in
        view.appearanceHandler?()
      }
    #endif
  }
  /// Layout views are created programmatically.
  @available(*, unavailable) public required init?(coder: NSCoder) { nil }
  /// Returns the preferred size fitting within `limit`.
  open func preferredSize(in limit: ControlSizeLimit) -> CGSize { CGSize(width: limit.width ?? 0, height: limit.height ?? 0) }
  /// Invalidates intrinsic size, schedules layout, and notifies ancestors.
  public func invalidateMeasurement() {
    invalidateIntrinsicContentSize()
    requestLayout()
    if let sizeDidChange { sizeDidChange() } else { (parentView as? NativeLayoutView)?.invalidateMeasurement() }
  }
  func replaceChild(_ previous: NativeView?, with next: NativeView?, in container: NativeView? = nil) {
    previous?.removeFromSuperview()
    if let next { (container ?? self).addSubview(next) }
    invalidateMeasurement()
  }
  /// Lays out visible subviews within `rect`.
  open func arrange(in rect: CGRect) { for child in subviews where !child.isHidden { child.place(in: rect) } }
  open override var intrinsicContentSize: CGSize { preferredSize(in: .init(width: bounds.width > 0 ? bounds.width : nil)) }
  private func filterHit(_ hit: NativeView?) -> NativeView? {
    switch hitTestBehavior {
    case .normal: hit
    case .ignoreAll: nil
    case .passThroughBackground: hit === self ? nil : hit
    }
  }
  #if os(macOS)
    nonisolated public override var isFlipped: Bool { true }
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
    open override func hitTest(_ point: NSPoint) -> NSView? { hitTestBehavior == .ignoreAll ? nil : filterHit(super.hitTest(point)) }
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
  /// Currently mounted child view, replaced only on identity change.
  public var content: NativeView? {
    didSet { if content !== oldValue { replaceChild(oldValue, with: content) } }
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
