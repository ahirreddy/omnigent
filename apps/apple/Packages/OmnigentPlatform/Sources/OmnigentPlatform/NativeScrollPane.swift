#if os(macOS)
  public import AppKit
  /// The AppKit scroller for a native pane.
  public typealias NativeScrollView = NSScrollView
#else
  public import UIKit
  /// The UIKit scroller for a native pane.
  public typealias NativeScrollView = UIScrollView
#endif

/// A single-axis scroll area for forms, prose, strips, and virtualized documents.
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
  /// Optional width cap for vertical documents inside wide viewports.
  public var maximumWidth: CGFloat = .greatestFiniteMagnitude {
    didSet { if maximumWidth != oldValue { invalidateMeasurement() } }
  }
  /// Padding around the document inside the scroll viewport.
  public var insets: ContentInsets = .zero {
    didSet { if insets != oldValue { invalidateMeasurement() } }
  }
  /// Center content that falls short of the viewport.
  public var centersShortContent: Bool {
    didSet { if centersShortContent != oldValue { requestLayout() } }
  }
  /// Explicit horizontal document width for horizontal strips; nil measures `content` naturally.
  public var documentWidth: CGFloat? {
    didSet { if documentWidth != oldValue { requestLayout() } }
  }
  /// Starts horizontal scrolling at the trailing edge (respecting RTL).
  public var alignsToEnd = false {
    didSet { if alignsToEnd != oldValue { requestLayout() } }
  }
  /// Invoked whenever the visible viewport changes.
  public var scrolled: ((CGRect) -> Void)?
  /// Virtualized vertical documents resolve visible children and return a corrected scroll Y.
  public var prepare: ((_ width: CGFloat, _ viewport: CGRect) -> CGFloat)?

  private let document = ScrollDocument(frame: .zero)
  private var isPositioning = false
  private var alignedEnd = false
  private var alignedRemaining: CGFloat = 0
  #if os(macOS)
    private var boundsObservation: (any NSObjectProtocol)?
  #endif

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
      scrollView.contentView.postsBoundsChangedNotifications = true
      boundsObservation = NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleScroll() }
      }
    #else
      scrollView.contentInsetAdjustmentBehavior = .never
      scrollView.showsHorizontalScrollIndicator = axis == .horizontal
      scrollView.showsVerticalScrollIndicator = axis == .vertical
      scrollView.isDirectionalLockEnabled = axis == .horizontal
      scrollView.addSubview(document)
      if scrollView.delegate == nil { scrollView.delegate = self }
    #endif
    addSubview(scrollView)
    document.sizeDidChange = { [weak self] in self?.invalidateMeasurement() }
    document.addSubview(content)
  }

  #if os(macOS)
    isolated deinit {
      if let boundsObservation { NotificationCenter.default.removeObserver(boundsObservation) }
    }
  #endif

  /// Visible portion of the document in document coordinates.
  public var viewport: CGRect {
    #if os(macOS)
      scrollView.documentVisibleRect
    #else
      scrollView.bounds
    #endif
  }

  /// Replaces the document without losing the reader's position.
  public func replaceContent(_ view: NativeView) {
    guard view !== content else { return }
    content.removeFromSuperview()
    content = view
    document.addSubview(view)
    invalidateMeasurement()
  }

  /// Scrolls along the primary axis to `offset`, clamped within the document bounds.
  public func move(to offset: CGFloat) {
    let visible = viewport
    let point: CGPoint
    if axis == .vertical {
      let maxOffset = max(0, document.frame.height - visible.height)
      point = CGPoint(x: visible.minX, y: min(maxOffset, max(0, offset)))
    } else {
      let maxOffset = max(0, document.frame.width - visible.width)
      point = CGPoint(x: min(maxOffset, max(0, offset)), y: visible.minY)
    }
    scroll(to: point)
  }

  /// Scrolls the minimum distance needed to make `rect` (in document coordinates) visible.
  public func reveal(_ rect: CGRect) {
    #if os(macOS)
      document.scrollToVisible(rect)
    #else
      scrollView.scrollRectToVisible(rect, animated: false)
    #endif
  }

  /// Scrolls to make `child` visible, optionally centering it in the viewport.
  public func reveal(_ child: NativeView, center: Bool = false) {
    let frame = document.convert(child.bounds, from: child)
    let visible = viewport
    if axis == .vertical {
      if center {
        move(to: frame.midY - visible.height / 2)
      } else if frame.minY < visible.minY {
        move(to: frame.minY)
      } else if frame.maxY > visible.maxY {
        move(to: frame.maxY - visible.height)
      }
    } else {
      if center {
        move(to: frame.midX - visible.width / 2)
      } else if frame.minX < visible.minX {
        move(to: frame.minX)
      } else if frame.maxX > visible.maxX {
        move(to: frame.maxX - visible.width)
      }
    }
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    if axis == .vertical {
      let cappedWidth = limit.width.map { min($0, maximumWidth) }
      let contentWidth = cappedWidth.map { max(1, $0 - insets.horizontal) }
      let natural = content.contentSizeThatFits(width: contentWidth)
      let width = cappedWidth ?? min(maximumWidth, natural.width + insets.horizontal)
      let rawHeight = natural.height + insets.vertical
      let height = max(minimumHeight, min(maximumHeight ?? rawHeight, rawHeight))
      return CGSize(width: width, height: min(limit.height ?? height, height))
    }
    let natural = content.contentSizeThatFits(width: nil)
    let naturalWidth = (documentWidth ?? natural.width) + insets.horizontal
    let width = min(maximumWidth, limit.width ?? naturalWidth)
    let rawHeight = natural.height + insets.vertical
    let height = max(minimumHeight, min(maximumHeight ?? rawHeight, rawHeight))
    return CGSize(width: width, height: min(limit.height ?? height, height))
  }

  public override func arrange(in rect: CGRect) {
    scrollView.place(in: rect)
    #if os(macOS)
      let viewportSize = scrollView.contentSize
    #else
      let viewportSize = scrollView.bounds.size
    #endif
    guard viewportSize.width > 0 || viewportSize.height > 0 else { return }
    if axis == .vertical {
      arrangeVertical(viewportSize)
    } else {
      arrangeHorizontal(viewportSize)
    }
  }

  private func arrangeVertical(_ viewportSize: CGSize) {
    guard viewportSize.width > 0 else { return }
    let rtl = isLayoutRightToLeft
    let contentWidth = max(1, min(maximumWidth, viewportSize.width) - insets.horizontal)
    isPositioning = true
    defer { isPositioning = false }
    let origin = viewport.minY
    let corrected = prepare?(
      contentWidth, CGRect(x: 0, y: origin, width: viewportSize.width, height: viewportSize.height))
    let natural = content.contentSizeThatFits(width: contentWidth)
    let naturalHeight = ceil(natural.height)
    let size = CGSize(
      width: viewportSize.width, height: max(viewportSize.height, naturalHeight + insets.vertical))
    document.place(in: CGRect(origin: .zero, size: size))
    #if os(iOS)
      if scrollView.contentSize != size { scrollView.contentSize = size }
    #endif
    let originX = rtl ? viewportSize.width - contentWidth - insets.leading : insets.leading
    let contentHeight =
      prepare != nil ? naturalHeight : max(naturalHeight, size.height - insets.vertical)
    if centersShortContent {
      let placedWidth = min(contentWidth, natural.width)
      document.contentFrame = CGRect(
        x: max(0, (size.width - placedWidth) / 2),
        y: insets.top + max(0, (size.height - insets.vertical - naturalHeight) / 2),
        width: placedWidth, height: naturalHeight)
    } else {
      document.contentFrame = CGRect(
        x: originX, y: insets.top, width: contentWidth, height: contentHeight)
    }
    content.place(in: document.contentFrame)
    if let corrected, abs(origin - corrected) > 0.5 { move(to: corrected) }
    if prepare != nil && abs(viewport.minY - (corrected ?? origin)) > 1 { requestLayout() }
  }

  private func arrangeHorizontal(_ viewportSize: CGSize) {
    let natural = content.contentSizeThatFits(width: nil)
    let targetWidth = documentWidth ?? natural.width
    let size = CGSize(
      width: max(viewportSize.width, targetWidth + insets.horizontal), height: viewportSize.height)
    document.place(in: CGRect(origin: .zero, size: size))
    #if os(iOS)
      if scrollView.contentSize != size { scrollView.contentSize = size }
    #endif
    if centersShortContent {
      document.contentFrame = CGRect(
        x: max(0, (size.width - natural.width) / 2),
        y: max(0, (size.height - natural.height) / 2),
        width: natural.width, height: natural.height)
    } else {
      document.contentFrame = insets.inset(document.bounds, rtl: isLayoutRightToLeft)
    }
    content.place(in: document.contentFrame)
    let right = alignsToEnd != isLayoutRightToLeft
    let remaining = max(0, size.width - viewportSize.width)
    guard viewportSize.width > 0, targetWidth > 0,
      alignedEnd != right || (alignsToEnd && alignedRemaining != remaining)
    else { return }
    alignedEnd = right
    alignedRemaining = remaining
    scroll(to: CGPoint(x: right ? remaining : 0, y: 0))
  }

  private func scroll(to point: CGPoint) {
    #if os(macOS)
      scrollView.contentView.scroll(to: point)
      scrollView.reflectScrolledClipView(scrollView.contentView)
    #else
      scrollView.setContentOffset(point, animated: false)
    #endif
  }

  fileprivate func handleScroll() {
    if prepare != nil && !isPositioning { requestLayout() }
    scrolled?(viewport)
  }
}

#if os(iOS)
  extension NativeScrollPane: UIScrollViewDelegate {
    /// Forwards UIKit scroll updates to ``scrolled`` and ``prepare``.
    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
      handleScroll()
    }
  }
#endif

private final class ScrollDocument: NativeLayoutView {
  var contentFrame = CGRect.zero
  override func arrange(in rect: CGRect) {
    for child in subviews { child.place(in: contentFrame) }
  }
}
