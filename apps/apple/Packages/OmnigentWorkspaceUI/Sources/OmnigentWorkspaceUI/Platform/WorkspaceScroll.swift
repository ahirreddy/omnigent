import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A top-aligned vertical document. Width follows the viewport, height follows its content.
final class WorkspaceScroll: WorkspaceSurface {
  let document: NativeLayoutView
  var maximumWidth = CGFloat.greatestFiniteMagnitude
  var insets = ContentInsets.zero
  var centersShortContent = false
  var scrolled: ((CGRect) -> Void)?
  /// A virtualized document resolves visible children and returns the anchor's corrected offset.
  var prepare: ((_ width: CGFloat, _ viewport: CGRect) -> CGFloat)?
  private let canvas = WorkspaceSurface(frame: .zero)
  private var positioned = false
  #if os(macOS)
    let scroll = NSScrollView()
  #else
    let scroll = UIScrollView()
  #endif

  init(_ document: NativeLayoutView) {
    self.document = document
    super.init(frame: .zero)
    addSubview(scroll)
    canvas.addSubview(document)
    #if os(macOS)
      scroll.hasVerticalScroller = true
      scroll.drawsBackground = false
      scroll.documentView = canvas
      scroll.contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(didScroll), name: NSView.boundsDidChangeNotification,
        object: scroll.contentView)
    #else
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.addSubview(canvas)
      scroll.delegate = self
    #endif
    document.sizeDidChange = { [weak self] in self?.invalidateMeasurement() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  var viewport: CGRect {
    #if os(macOS)
      scroll.documentVisibleRect
    #else
      scroll.bounds
    #endif
  }

  @objc func didScroll() {
    if prepare != nil && !positioned { requestLayout() }
    scrolled?(viewport)
  }

  func move(to offset: CGFloat) {
    let visible = viewport
    let top = min(max(0, canvas.frame.height - visible.height), max(0, offset))
    let point = CGPoint(x: 0, y: top)
    #if os(macOS)
      scroll.contentView.scroll(to: point)
      scroll.reflectScrolledClipView(scroll.contentView)
    #else
      scroll.setContentOffset(point, animated: false)
    #endif
  }

  func reveal(_ child: NativeView, center: Bool = false) {
    let frame = canvas.convert(child.bounds, from: child)
    let visible = viewport
    if center {
      move(to: frame.midY - visible.height / 2)
    } else if frame.minY < visible.minY {
      move(to: frame.minY)
    } else if frame.maxY > visible.maxY {
      move(to: frame.maxY - visible.height)
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? bounds.width, maximumWidth)
    let height = document.contentSizeThatFits(width: max(1, width - insets.horizontal)).height
    return CGSize(
      width: width, height: min(height + insets.vertical, limit.height ?? .greatestFiniteMagnitude))
  }

  override func placeContents() {
    scroll.place(in: bounds)
    #if os(macOS)
      let width = scroll.contentSize.width
    #else
      let width = bounds.width
    #endif
    guard width > 0 else { return }
    let content = max(1, min(maximumWidth, width) - insets.horizontal)
    positioned = true
    defer { positioned = false }
    let origin = viewport.minY
    let corrected = prepare?(content, CGRect(x: 0, y: origin, width: width, height: bounds.height))
    let height = ceil(document.contentSizeThatFits(width: content).height)
    let size = CGSize(width: width, height: max(bounds.height, height + insets.vertical))
    #if os(iOS)
      if scroll.contentSize != size { scroll.contentSize = size }
    #endif
    canvas.place(in: CGRect(origin: .zero, size: size))
    document.place(
      x: rtl ? width - content - insets.leading : insets.leading,
      y: insets.top + (centersShortContent ? (size.height - height - insets.vertical) / 2 : 0),
      width: content, height: height)
    if let corrected, abs(origin - corrected) > 0.5 { move(to: corrected) }
    if prepare != nil && abs(viewport.minY - (corrected ?? origin)) > 1 { requestLayout() }
  }
}

#if os(iOS)
  extension WorkspaceScroll: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { didScroll() }
  }
#endif
