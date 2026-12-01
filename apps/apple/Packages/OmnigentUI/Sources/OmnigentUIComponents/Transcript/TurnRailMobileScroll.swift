#if os(iOS)
  import SwiftUI
  import UIKit

  struct TurnRailNativeViewport: UIViewRepresentable {
    let content: TurnRailContent

    func makeUIView(context: Context) -> TurnRailMobileScroll { TurnRailMobileScroll() }

    func updateUIView(_ view: TurnRailMobileScroll, context: Context) {
      view.show(
        content, enabled: context.environment.isEnabled,
        reduceMotion: context.environment.accessibilityReduceMotion)
    }
  }

  final class TurnRailMobileScroll: UIView, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let ticks = TurnRailMobileTicks()
    private let fade = TurnRailFade()
    private var follow = TurnRailFollow()
    private var positioning = false
    private var lastOffset: CGFloat = 0

    init() {
      super.init(frame: .zero)
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.showsVerticalScrollIndicator = false
      scroll.showsHorizontalScrollIndicator = false
      scroll.scrollsToTop = false
      scroll.alwaysBounceVertical = true
      scroll.delegate = self
      addSubview(scroll)
      scroll.addSubview(ticks)
      layer.mask = fade.layer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: TurnRailContent, enabled: Bool, reduceMotion: Bool) {
      ticks.show(next, enabled: enabled, reduceMotion: reduceMotion)
      positionDocument()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if scroll.frame != bounds { scroll.frame = bounds }
      fade.fit(bounds)
      positionDocument()
    }

    private func positionDocument() {
      guard !positioning, let content = ticks.content, !scroll.bounds.isEmpty else { return }
      positioning = true
      let offset = scroll.contentOffset.y
      let size = CGSize(width: scroll.bounds.width, height: content.documentHeight)
      if ticks.frame.size != size { ticks.frame = CGRect(origin: .zero, size: size) }
      if scroll.contentSize != size { scroll.contentSize = size }
      if let target = follow.target(
        for: content, offset: offset, height: scroll.bounds.height,
        scrolling: scroll.isTracking || scroll.isDragging || scroll.isDecelerating)
      {
        scroll.contentOffset = CGPoint(x: 0, y: target)
      }
      positioning = false
      ticks.tile(in: scroll.bounds)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      let offset = scrollView.contentOffset.y
      guard offset != lastOffset else { return }
      lastOffset = offset
      ticks.content?.offsetChanged(offset)
      guard !positioning else { return }
      ticks.tile(in: scrollView.bounds)
      if scrollView.isTracking || scrollView.isDragging, offset < 40 { ticks.content?.loadOlder() }
    }
  }
#endif
