import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Keeps narrow documents inline. A wider document scrolls across without capturing vertical
/// scrolls destined for the transcript.
final class SidewaysScrollView: NativeLayoutView {
  private let document: NativeView
  private var pane: NativeScrollPane?

  init(content: NativeView) {
    document = content
    super.init(frame: .zero)
    addSubview(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let natural = document.contentSizeThatFits()
    let width = limit.width ?? natural.width
    var height = ceil(natural.height)
    #if os(macOS)
      if natural.width > width + 0.5 && NSScroller.preferredScrollerStyle == .legacy {
        height += NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
      }
    #endif
    return CGSize(width: width, height: height)
  }

  override func arrange(in rect: CGRect) {
    let size = document.contentSizeThatFits()
    guard size.width > rect.width + 0.5 else {
      if let pane {
        document.removeFromSuperview()
        pane.removeFromSuperview()
        self.pane = nil
        addSubview(document)
      }
      let left = isLayoutRightToLeft ? rect.maxX - size.width : rect.minX
      document.place(in: CGRect(x: left, y: rect.minY, width: size.width, height: size.height))
      return
    }
    if pane == nil {
      document.removeFromSuperview()
      #if os(macOS)
        let scroll = InnerScrollView(frame: .zero)
      #else
        let scroll = UIScrollView(frame: .zero)
      #endif
      let content = NativeScrollPane(content: document, axis: .horizontal, scrollView: scroll)
      addSubview(content)
      pane = content
    }
    pane?.place(in: rect)
  }
}
