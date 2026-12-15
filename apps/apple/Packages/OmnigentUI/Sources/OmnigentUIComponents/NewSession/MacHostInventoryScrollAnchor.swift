#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Keeps a jump to the bottom at the bottom as newly visible host reports take their full height.
  struct MacHostInventoryScrollAnchor: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = Anchor
    func makeControl(context: Context) -> Anchor { Anchor() }
    func refresh(_ nsView: Anchor, context: Context) {}

    final class Anchor: NSView {
      private weak var scroll: NSScrollView?
      private var lastY: CGFloat = 0
      private var followsEnd = false
      private var scheduled = false

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(
          self, name: NSView.boundsDidChangeNotification, object: scroll?.contentView)
        center.removeObserver(
          self, name: NSView.frameDidChangeNotification, object: scroll?.documentView)
        followsEnd = false
        scroll = unsafe window == nil ? nil : enclosingScrollView
        guard let scroll, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        lastY = clip.bounds.minY
        clip.postsBoundsChangedNotifications = true
        document.postsFrameChangedNotifications = true
        center.addObserver(
          self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(
          self, selector: #selector(resized), name: NSView.frameDidChangeNotification,
          object: document)
      }

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      @objc private func moved() {
        guard let scroll else { return }
        let origin = scroll.contentView.bounds.minY
        guard origin != lastY else { return }
        followsEnd = origin > lastY && bottom(in: scroll).map { origin >= $0.y - 0.5 } == true
        lastY = origin
      }

      @objc private func resized() {
        guard followsEnd, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          scheduled = false
          guard followsEnd, let scroll, let bottom = bottom(in: scroll),
            bottom.y > scroll.contentView.bounds.minY + 0.5
          else { return }
          scroll.contentView.scroll(to: bottom)
          scroll.reflectScrolledClipView(scroll.contentView)
        }
      }

      private func bottom(in scroll: NSScrollView) -> CGPoint? {
        guard let document = scroll.documentView, document.isFlipped else { return nil }
        let clip = scroll.contentView
        var end = clip.bounds
        end.origin.y = document.frame.maxY
        return clip.constrainBoundsRect(end).origin
      }
    }
  }

  /// Only mount the rows near the clip view. Keep measurements when scrolling them out.
  final class MacInventoryColumn: NativeLayoutView {
    private let count: Int
    private let build: (Int) -> NativeView
    private var heights: [CGFloat]
    private var mounted: [Int: NativeView] = [:]
    private weak var clip: NSClipView?
    private var queued = false

    init(count: Int, estimatedHeight: CGFloat, build: @escaping (Int) -> NativeView) {
      self.count = count
      self.build = build
      heights = Array(repeating: estimatedHeight, count: count)
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      if let clip {
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
      }
      clip = unsafe window == nil ? nil : enclosingScrollView?.contentView
      guard let clip else { return }
      clip.postsBoundsChangedNotifications = true
      center.addObserver(
        self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
      requestLayout()
    }

    @objc private func scrolled() { requestLayout() }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: limit.width ?? 480, height: heights.reduce(0, +))
    }

    override func arrange(in rect: CGRect) {
      guard rect.width > 0 else { return }
      let visible = clip.map { convert($0.bounds, from: $0).insetBy(dx: 0, dy: -220) } ?? rect
      var top = rect.minY
      var keep = Set<Int>()
      for index in 0..<count {
        if top > visible.maxY { break }
        guard top + heights[index] >= visible.minY else {
          top += heights[index]
          continue
        }
        let row = mounted[index] ?? build(index)
        if mounted[index] == nil {
          mounted[index] = row
          addSubview(row)
          (row as? NativeLayoutView)?.sizeDidChange = { [weak self] in self?.requestLayout() }
        }
        keep.insert(index)
        let height = ceil(row.contentSizeThatFits(width: rect.width).height) + 20
        row.place(in: CGRect(x: rect.minX, y: top + 10, width: rect.width, height: height - 20))
        top += height
        if heights[index] != height {
          heights[index] = height
          publishHeight()
        }
      }
      for index in mounted.keys where !keep.contains(index) {
        mounted.removeValue(forKey: index)?.removeFromSuperview()
      }
    }

    private func publishHeight() {
      guard !queued else { return }
      queued = true
      Task { @MainActor [weak self] in
        guard let self else { return }
        queued = false
        invalidateMeasurement()
      }
    }
  }
#endif
