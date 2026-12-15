import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A horizontal document for wide tables and command strips.
final class WorkspaceStrip: WorkspaceSurface {
  let document = WorkspaceSurface(frame: .zero)
  #if os(macOS)
    let scroll = NSScrollView()
  #else
    let scroll = UIScrollView()
  #endif
  var documentWidth: CGFloat = 0 {
    didSet { if oldValue != documentWidth { requestLayout() } }
  }
  var alignsToEnd = false
  private var aligned = false
  private var alignedWidth: CGFloat = 0
  var scrolled: (() -> Void)?

  var viewport: CGRect {
    #if os(macOS)
      scroll.documentVisibleRect
    #else
      scroll.bounds
    #endif
  }

  @objc private func didScroll() { scrolled?() }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(scroll)
    #if os(macOS)
      scroll.hasHorizontalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
      scroll.documentView = document
      scroll.contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(didScroll),
        name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    #else
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.isDirectionalLockEnabled = true
      scroll.addSubview(document)
      scroll.delegate = self
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func placeContents() {
    scroll.place(in: bounds)
    #if os(macOS)
      let height = scroll.contentSize.height
    #else
      let height = bounds.height
    #endif
    document.place(x: 0, y: 0, width: max(bounds.width, documentWidth), height: height)
    #if os(iOS)
      if scroll.contentSize != document.bounds.size { scroll.contentSize = document.bounds.size }
    #endif
    let right = alignsToEnd != rtl
    let remaining = max(0, documentWidth - bounds.width)
    guard bounds.width > 0, documentWidth > 0,
      aligned != right || (alignsToEnd && alignedWidth != remaining)
    else { return }
    aligned = right
    alignedWidth = remaining
    let offset = CGPoint(x: right ? remaining : 0, y: 0)
    #if os(macOS)
      scroll.contentView.scroll(to: offset)
      scroll.reflectScrolledClipView(scroll.contentView)
    #else
      scroll.setContentOffset(offset, animated: false)
    #endif
  }

  func reveal(_ rect: CGRect) {
    #if os(macOS)
      document.scrollToVisible(rect)
    #else
      scroll.scrollRectToVisible(rect, animated: false)
    #endif
  }
}

#if os(iOS)
  extension WorkspaceStrip: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { didScroll() }
  }
#endif
