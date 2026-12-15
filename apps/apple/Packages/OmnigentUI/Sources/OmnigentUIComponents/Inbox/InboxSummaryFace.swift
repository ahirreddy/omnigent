import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias InboxSummaryPlatformView = NSView
#else
  import UIKit
  typealias InboxSummaryPlatformView = UIView
#endif

/// One backing view lays out a row's text, including wrapped headlines and the optional execution context.
final class InboxSummaryFace: InboxSummaryPlatformView {
  private(set) var summary: InboxSummary?
  private var style: InboxSummaryStyle?
  private var markers = NSAttributedString(string: "")
  private var age = NSAttributedString(string: "")
  private var lines: [NSAttributedString] = []
  private var measuredWidth: CGFloat?
  private var measuredSize: CGSize = .zero
  private var frames: [CGRect] = []

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    @objc var drawnText: String { summary?.lines.joined(separator: "\n") ?? "" }
  #endif

  @discardableResult
  func update(_ summary: InboxSummary, environment: NativeViewContext) -> Bool {
    let style = InboxSummaryStyle(environment)
    guard self.summary != summary || self.style != style else { return false }
    self.summary = summary
    self.style = style
    markers = style.markers(summary)
    age = style.text(summary.age, font: style.caption, color: style.secondary)
    lines = [style.text(summary.headline, font: style.headline, color: style.primary)]
    if !summary.source.isEmpty {
      lines.append(style.text(summary.source, font: style.body, color: style.secondary))
    }
    if !summary.execution.isEmpty {
      lines.append(style.text(summary.execution, font: style.caption, color: style.secondary))
    }
    measuredWidth = nil
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
    return true
  }

  func size(for proposedWidth: CGFloat?) -> CGSize {
    let width = max(1, proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth)
    guard width != measuredWidth else { return measuredSize }
    let gap = Theme.Spacing.extraSmall
    let rtl = style?.rtl == true
    let markerWidth = ceil(markers.size().width)
    let ageWidth = ceil(age.size().width)
    let sameLine = markerWidth + Theme.Spacing.small + ageWidth <= width
    let markerSize = measured(markers, width: sameLine ? markerWidth : width)
    let ageSize = measured(age, width: min(width, ageWidth))
    let ageY = sameLine ? 0 : markerSize.height + gap
    frames = [
      CGRect(
        x: rtl ? width - markerSize.width : 0, y: 0, width: markerSize.width,
        height: markerSize.height),
      CGRect(
        x: rtl ? 0 : width - ageSize.width, y: ageY, width: ageSize.width, height: ageSize.height),
    ]
    var rowBottom = max(markerSize.height, ageY + ageSize.height)
    for line in lines {
      rowBottom += gap
      let size = measured(line, width: width)
      frames.append(CGRect(x: 0, y: rowBottom, width: width, height: size.height))
      rowBottom += size.height
    }
    measuredWidth = width
    measuredSize = CGSize(width: width, height: ceil(rowBottom))
    return measuredSize
  }

  private var idealWidth: CGFloat {
    ceil(
      max(
        markers.size().width + age.size().width + Theme.Spacing.small,
        lines.map { $0.size().width }.max() ?? 0))
  }

  private func measured(_ text: NSAttributedString, width: CGFloat) -> CGSize {
    let rect = text.boundingRect(
      with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    return CGSize(width: width, height: ceil(rect.height))
  }

  override func draw(_ rect: CGRect) {
    _ = size(for: bounds.width)
    for (text, frame) in zip([markers, age] + lines, frames) where frame.intersects(rect) {
      text.draw(with: frame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
  }
}
