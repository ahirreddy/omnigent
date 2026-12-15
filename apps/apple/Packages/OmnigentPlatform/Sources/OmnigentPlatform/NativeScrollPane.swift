#if os(macOS)
  public import AppKit
  /// The AppKit scroller for a native pane.
  public typealias NativeScrollView = NSScrollView
#else
  public import UIKit
  /// The UIKit scroller for a native pane.
  public typealias NativeScrollView = UIScrollView
#endif

/// A single-axis scroll area for forms, prose and diagrams. Large lists own their own scroll view.
@MainActor public final class NativeScrollPane: NativeLayoutView {
  /// The platform scroller that owns the viewport.
  public let scrollView: NativeScrollView
  /// The current document inside the viewport.
  public private(set) var content: NativeView
  /// The direction in which content can exceed the viewport.
  public let axis: NativeStack.Axis
  /// Optional height cap used when the parent measures the pane.
  public var maximumHeight: CGFloat? {
    didSet { if maximumHeight != oldValue { invalidateMeasurement() } }
  }
  /// Minimum height requested from the enclosing layout.
  public var minimumHeight: CGFloat = 0 {
    didSet { if minimumHeight != oldValue { invalidateMeasurement() } }
  }
  /// Center content that falls short of the viewport.
  public var centersShortContent: Bool {
    didSet { if centersShortContent != oldValue { requestLayout() } }
  }
  private let document = ScrollDocument(frame: .zero)

  /// Install content inside a new or supplied platform scroller.
  public init(
    content: NativeView, axis: NativeStack.Axis = .vertical, maximumHeight: CGFloat? = nil,
    centersShortContent: Bool = false, scrollView: NativeScrollView = NativeScrollView(frame: .zero)
  ) {
    self.scrollView = scrollView
    self.content = content
    self.axis = axis
    self.maximumHeight = maximumHeight
    self.centersShortContent = centersShortContent
    super.init(frame: .zero)
    #if os(macOS)
      scrollView.drawsBackground = false
      scrollView.contentView.drawsBackground = false
      scrollView.hasVerticalScroller = axis == .vertical
      scrollView.hasHorizontalScroller = axis == .horizontal
      scrollView.autohidesScrollers = true
      scrollView.horizontalScrollElasticity = axis == .horizontal ? .automatic : .none
      scrollView.verticalScrollElasticity = axis == .vertical ? .automatic : .none
      scrollView.documentView = document
    #else
      scrollView.contentInsetAdjustmentBehavior = .never
      scrollView.showsHorizontalScrollIndicator = axis == .horizontal
      scrollView.showsVerticalScrollIndicator = axis == .vertical
      scrollView.addSubview(document)
    #endif
    addSubview(scrollView)
    document.sizeDidChange = { [weak self] in self?.invalidateMeasurement() }
    document.addSubview(content)
  }

  /// Replaces the document without losing the reader’s position.
  public func replaceContent(_ view: NativeView) {
    guard view !== content else { return }
    content.removeFromSuperview()
    content = view
    document.addSubview(view)
    invalidateMeasurement()
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let natural = content.contentSizeThatFits(width: axis == .vertical ? limit.width : nil)
    let width = limit.width ?? natural.width
    let height = max(minimumHeight, min(maximumHeight ?? natural.height, natural.height))
    return CGSize(width: width, height: min(limit.height ?? height, height))
  }

  public override func arrange(in rect: CGRect) {
    scrollView.place(in: rect)
    #if os(macOS)
      let viewport = scrollView.contentSize
    #else
      let viewport = scrollView.bounds.size
    #endif
    let natural = content.contentSizeThatFits(width: axis == .vertical ? viewport.width : nil)
    let size = CGSize(
      width: axis == .vertical ? viewport.width : max(natural.width, viewport.width),
      height: axis == .vertical ? max(viewport.height, natural.height) : viewport.height)
    document.place(in: CGRect(origin: .zero, size: size))
    #if os(iOS)
      if scrollView.contentSize != size { scrollView.contentSize = size }
    #endif
    if centersShortContent {
      document.contentFrame = CGRect(
        x: max(0, (size.width - natural.width) / 2), y: max(0, (size.height - natural.height) / 2),
        width: natural.width, height: natural.height)
    } else {
      document.contentFrame = document.bounds
    }
    content.place(in: document.contentFrame)
  }
}

private final class ScrollDocument: NativeLayoutView {
  var contentFrame = CGRect.zero
  override func arrange(in rect: CGRect) {
    for child in subviews { child.place(in: contentFrame) }
  }
}
