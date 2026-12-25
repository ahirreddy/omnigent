#if os(macOS)
  public import AppKit
  /// Platform scroll view backing ``NativeScrollPane``.
  public typealias NativeScrollView = NSScrollView
#else
  public import UIKit
  /// Platform scroll view backing ``NativeScrollPane``.
  public typealias NativeScrollView = UIScrollView
#endif

/// Single-axis scroll area for forms, prose, strips, and virtualized documents.
@MainActor public final class NativeScrollPane: NativeLayoutView {
  /// Underlying platform scroll view.
  public let scrollView: NativeScrollView
  /// Current document view hosted inside ``scrollView``.
  public private(set) var content: NativeView
  /// Primary scrolling axis.
  public let axis: NativeStack.Axis
  /// Optional maximum height when measured by a parent layout.
  public var maximumHeight: CGFloat? {
    didSet { if maximumHeight != oldValue { invalidateMeasurement() } }
  }
  /// Minimum height requested during layout measurement.
  public var minimumHeight: CGFloat = 0 {
    didSet { if minimumHeight != oldValue { invalidateMeasurement() } }
  }
  /// Maximum width for vertical documents inside wide viewports.
  public var maximumWidth: CGFloat = .greatestFiniteMagnitude {
    didSet { if maximumWidth != oldValue { invalidateMeasurement() } }
  }
  /// Padding around ``content`` inside the scroll viewport.
  public var insets: ContentInsets = .zero {
    didSet { if insets != oldValue { invalidateMeasurement() } }
  }
  /// Centers content that is smaller than the viewport.
  public var centersShortContent: Bool {
    didSet { if centersShortContent != oldValue { requestLayout() } }
  }
  /// Optional explicit document width for horizontal scroll panes.
  public var documentWidth: CGFloat? {
    didSet { if documentWidth != oldValue { requestLayout() } }
  }
  /// Aligns initial horizontal scroll position to the trailing edge.
  public var alignsToEnd = false { didSet { if alignsToEnd != oldValue { requestLayout() } } }
  /// Called whenever the visible viewport changes.
  public var scrolled: ((CGRect) -> Void)?
  /// Resolves virtualized vertical children and returns a corrected vertical scroll offset.
  public var prepare: ((_ width: CGFloat, _ viewport: CGRect) -> CGFloat)?
  private let document = ScrollDocument(frame: .zero)
  private var isPositioning = false
  private var alignedEnd = false
  private var alignedRemaining: CGFloat = 0
  #if os(macOS)
    private var boundsObservation: (any NSObjectProtocol)?
  #endif
  /// Installs `content` inside a new or supplied platform scroll view.
  public init(
    content: NativeView, axis: NativeStack.Axis = .vertical, maximumHeight: CGFloat? = nil,
    centersShortContent: Bool = false, scrollView: NativeScrollView = NativeScrollView(frame: .zero)
  ) {
    (self.scrollView, self.content, self.axis, self.maximumHeight, self.centersShortContent) = (
      scrollView, content, axis, maximumHeight, centersShortContent
    )
    super.init(frame: .zero)
    #if os(macOS)
      (scrollView.drawsBackground, scrollView.contentView.drawsBackground) = (false, false)
      scrollView.hasVerticalScroller = axis == .vertical
      scrollView.hasHorizontalScroller = axis == .horizontal
      scrollView.autohidesScrollers = true
      scrollView.horizontalScrollElasticity = axis == .horizontal ? .automatic : .none
      scrollView.verticalScrollElasticity = axis == .vertical ? .automatic : .none
      scrollView.documentView = document
      scrollView.contentView.postsBoundsChangedNotifications = true
      boundsObservation = NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil
      ) { [weak self] _ in MainActor.assumeIsolated { self?.handleScroll() } }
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
  /// Replaces ``content`` in place without resetting scroll position.
  public func replaceContent(_ view: NativeView) {
    guard view !== content else { return }
    content.removeFromSuperview()
    content = view
    document.addSubview(view)
    invalidateMeasurement()
  }
  /// Scrolls along ``axis`` to `offset`, clamped to document bounds.
  public func move(to offset: CGFloat) {
    let visible = viewport
    if axis == .vertical {
      let maxOffset = max(0, document.frame.height - visible.height)
      scroll(to: CGPoint(x: visible.minX, y: min(maxOffset, max(0, offset))))
    } else {
      let maxOffset = max(0, document.frame.width - visible.width)
      scroll(to: CGPoint(x: min(maxOffset, max(0, offset)), y: visible.minY))
    }
  }
  /// Scrolls minimally to make `rect` visible in document coordinates.
  public func reveal(_ rect: CGRect) {
    #if os(macOS)
      document.scrollToVisible(rect)
    #else
      scrollView.scrollRectToVisible(rect, animated: false)
    #endif
  }
  /// Scrolls to make `child` visible, optionally centered in the viewport.
  public func reveal(_ child: NativeView, center: Bool = false) {
    let frame = document.convert(child.bounds, from: child)
    let visible = viewport
    let (itemStart, itemMid, itemEnd) =
      axis == .vertical
      ? (frame.minY, frame.midY, frame.maxY) : (frame.minX, frame.midX, frame.maxX)
    let (visStart, visSpan, visEnd) =
      axis == .vertical
      ? (visible.minY, visible.height, visible.maxY) : (visible.minX, visible.width, visible.maxX)
    if center {
      move(to: itemMid - visSpan / 2)
    } else if itemStart < visStart {
      move(to: itemStart)
    } else if itemEnd > visEnd {
      move(to: itemEnd - visSpan)
    }
  }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let (width, naturalHeight): (CGFloat, CGFloat)
    if axis == .vertical {
      let cappedWidth = limit.width.map { min($0, maximumWidth) }
      let natural = content.contentSizeThatFits(
        width: cappedWidth.map { max(1, $0 - insets.horizontal) })
      (width, naturalHeight) = (
        cappedWidth ?? min(maximumWidth, natural.width + insets.horizontal), natural.height
      )
    } else {
      let natural = content.contentSizeThatFits(width: nil)
      let naturalWidth = (documentWidth ?? natural.width) + insets.horizontal
      (width, naturalHeight) = (min(maximumWidth, limit.width ?? naturalWidth), natural.height)
    }
    let rawHeight = naturalHeight + insets.vertical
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
    if axis == .vertical { arrangeVertical(viewportSize) } else { arrangeHorizontal(viewportSize) }
  }
  private func placeDocument(_ size: CGSize) {
    document.place(in: CGRect(origin: .zero, size: size))
    #if os(iOS)
      if scrollView.contentSize != size { scrollView.contentSize = size }
    #endif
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
    placeDocument(size)
    if centersShortContent {
      let placedWidth = min(contentWidth, natural.width)
      document.contentFrame = CGRect(
        x: max(0, (size.width - placedWidth) / 2),
        y: insets.top + max(0, (size.height - insets.vertical - naturalHeight) / 2),
        width: placedWidth, height: naturalHeight)
    } else {
      let originX = rtl ? viewportSize.width - contentWidth - insets.leading : insets.leading
      let contentHeight =
        prepare != nil ? naturalHeight : max(naturalHeight, size.height - insets.vertical)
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
    placeDocument(size)
    document.contentFrame =
      centersShortContent
      ? CGRect(
        x: max(0, (size.width - natural.width) / 2), y: max(0, (size.height - natural.height) / 2),
        width: natural.width, height: natural.height)
      : insets.inset(document.bounds, rtl: isLayoutRightToLeft)
    content.place(in: document.contentFrame)
    let right = alignsToEnd != isLayoutRightToLeft
    let remaining = max(0, size.width - viewportSize.width)
    guard viewportSize.width > 0, targetWidth > 0,
      alignedEnd != right || (alignsToEnd && alignedRemaining != remaining)
    else { return }
    (alignedEnd, alignedRemaining) = (right, remaining)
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
    public func scrollViewDidScroll(_ scrollView: UIScrollView) { handleScroll() }
  }
#endif

private final class ScrollDocument: NativeLayoutView {
  var contentFrame = CGRect.zero
  override func arrange(in rect: CGRect) {
    for child in subviews { child.place(in: contentFrame) }
  }
}
