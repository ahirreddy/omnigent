import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// One width proposal per nesting level, even for a list of block quotes with wide tables.
final class MarkdownGutterLayout: NativeLayoutView {
  enum Gutter { case baselineMarker, fullHeightRule }
  let gutter: Gutter
  let spacing: CGFloat
  let marker: NativeView
  let body: NativeView
  private let baseline: CGFloat?

  init(
    gutter: Gutter, spacing: CGFloat, marker: NativeView, content: NativeView,
    baseline: CGFloat? = nil
  ) {
    self.gutter = gutter
    self.spacing = spacing
    self.marker = marker
    self.body = content
    self.baseline = baseline
    super.init(frame: .zero)
    addSubview(marker)
    addSubview(body)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    layoutContent(limit.width, placing: false)
  }

  override func arrange(in rect: CGRect) {
    _ = layoutContent(rect.width, placing: true)
  }

  private func layoutContent(_ width: CGFloat?, placing: Bool) -> CGSize {
    let rule = gutter == .fullHeightRule
    let mark = rule ? CGSize(width: 3, height: 0) : marker.contentSizeThatFits()
    let leading = mark.width + spacing
    let proposal = width.map { max(0, $0 - leading) }
    let content = body.contentSizeThatFits(width: proposal)
    #if os(macOS)
      let start = marker.firstBaselineOffsetFromTop
    #else
      let start = (marker as? UILabel)?.font.ascender ?? 0
    #endif
    let offset = rule ? 0 : (baseline ?? start) - start
    let height = max(max(0, offset) + mark.height, max(0, -offset) + content.height)
    if placing, let width, let proposal {
      marker.place(
        in: CGRect(
          x: isLayoutRightToLeft ? width - mark.width : 0,
          y: max(0, offset), width: mark.width, height: rule ? height : mark.height))
      body.place(
        in: CGRect(
          x: isLayoutRightToLeft ? 0 : leading, y: max(0, -offset),
          width: proposal, height: content.height))
    }
    return CGSize(width: leading + content.width, height: height)
  }
}
