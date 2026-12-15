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
}

/// A top-left coordinate space for native panes, rows and overlays.
@MainActor open class NativeLayoutView: NativeView, NativeMeasuring {
  /// Container-owned callbacks must capture their owners weakly.
  public var sizeDidChange: (() -> Void)?
  /// Receives true when the view enters a window and false when it leaves.
  public var attachmentDidChange: ((Bool) -> Void)?

  public override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      setAccessibilityElement(false)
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
      #if os(macOS)
        let parent = unsafe superview
      #else
        let parent = superview
      #endif
      (parent as? NativeLayoutView)?.invalidateMeasurement()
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
