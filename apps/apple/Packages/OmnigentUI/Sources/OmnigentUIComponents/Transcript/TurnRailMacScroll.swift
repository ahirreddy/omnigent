#if os(macOS)
  import AppKit
  import SwiftUI

  struct TurnRailNativeViewport: NSViewRepresentable {
    let content: TurnRailContent

    func makeNSView(context: Context) -> TurnRailMacScroll { TurnRailMacScroll() }

    func updateNSView(_ scroll: TurnRailMacScroll, context: Context) {
      scroll.show(content, enabled: context.environment.isEnabled)
    }
  }

  final class TurnRailMacScroll: NSScrollView {
    private final class Page: NSView {
      override var isFlipped: Bool { true }
    }

    private let page = Page()
    private let ticks = TurnRailMacTicks.Document()
    private let fade = TurnRailFade()
    private var content: TurnRailContent?
    private var follow = TurnRailFollow()
    private var live = false
    private var wheel = false
    private var positioning = false
    private var lastOffset: CGFloat = 0

    init() {
      super.init(frame: .zero)
      borderType = .noBorder
      drawsBackground = false
      hasVerticalScroller = false
      hasHorizontalScroller = false
      automaticallyAdjustsContentInsets = false
      documentView = page
      page.addSubview(ticks)
      wantsLayer = true
      layer?.mask = fade.layer
      contentView.postsBoundsChangedNotifications = true
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(moved(_:)), name: NSView.boundsDidChangeNotification,
        object: contentView)
      center.addObserver(
        self, selector: #selector(startLive(_:)),
        name: NSScrollView.willStartLiveScrollNotification,
        object: self)
      center.addObserver(
        self, selector: #selector(endLive(_:)), name: NSScrollView.didEndLiveScrollNotification,
        object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: TurnRailContent, enabled: Bool) {
      content = next
      ticks.show(next, enabled: enabled)
      positionDocument()
    }

    override func layout() {
      super.layout()
      fade.fit(bounds)
      positionDocument()
    }

    private func positionDocument() {
      guard let content, !positioning else { return }
      let viewport = contentView.bounds
      guard !viewport.isEmpty else { return }
      positioning = true
      defer { positioning = false }
      let size = NSSize(width: viewport.width, height: content.documentHeight)
      if page.frame.size != size { page.setFrameSize(size) }
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let frame = NSRect(
        x: rtl ? 0 : Theme.Spacing.small, y: TurnRail.fade, width: TurnRail.tickWidth,
        height: CGFloat(content.turns.count) * TurnRail.pitch)
      if ticks.frame != frame { ticks.frame = frame }
      if let target = follow.target(
        for: content, offset: viewport.minY, height: viewport.height, scrolling: live || wheel)
      {
        contentView.scroll(to: NSPoint(x: 0, y: target))
        reflectScrolledClipView(contentView)
      }
    }

    override func scrollWheel(with event: NSEvent) {
      wheel = true
      super.scrollWheel(with: event)
      wheel = false
    }

    @objc private func startLive(_ notification: Notification) { live = true }
    @objc private func endLive(_ notification: Notification) { live = false }

    @objc private func moved(_ notification: Notification) {
      let offset = contentView.bounds.minY
      guard lastOffset != offset else { return }
      lastOffset = offset
      content?.offsetChanged(offset)
      if !positioning, live || wheel, offset < 40 { content?.loadOlder() }
    }
  }
#endif
