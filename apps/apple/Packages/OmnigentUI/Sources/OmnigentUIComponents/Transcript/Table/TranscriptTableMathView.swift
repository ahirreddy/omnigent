#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import SwiftUI

  /// A typeset display equation. The SwiftUI block handles uncached math and its selectable fallback.
  final class TranscriptTableMathView: NSImageView, TranscriptTableBlockSurface {
    struct Equation {
      let request: RichBlockRequest
      let rendered: RenderedRichBlock

      static func cached(
        _ block: MarkdownBlock, style: TranscriptTableTextStyle, keeping previous: Self? = nil
      ) -> Self? {
        // ReadingProseStyle resolves custom Dynamic Type sizes inside the hosted block.
        guard case .math(let tex) = block, style.environment.values?.dynamicTypeSize == .large
        else {
          return nil
        }
        let request = RichBlockRequest(
          kind: .math(display: true, size: style.ramp.body), source: tex)
        if previous?.request == request { return previous }
        return RichBlockRenderer.shared.cached(request).map { Self(request: request, rendered: $0) }
      }

      func height(width: CGFloat, scroller: NSScroller.Style) -> CGFloat {
        let showsBar = scroller == .legacy && rendered.size.width.rounded(.up) > width + 0.5
        let bar = showsBar ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        return (rendered.size.height + 2 * Theme.Spacing.small).rounded(.up) + bar
      }
    }

    private var overflow: Overflow?
    private var snapshot: NSImage?
    private(set) var equation: Equation?
    private(set) var piece = -1
    private var offeredWidth: CGFloat = 0
    var markdownTable: MarkdownTable? { nil }
    var idealHeight: CGFloat {
      equation?.height(
        width: offeredWidth, scroller: overflow?.scrollerStyle ?? NSScroller.preferredScrollerStyle)
        ?? 0
    }
    var sizeChanged: (() -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      imageScaling = .scaleNone
      imageAlignment = .alignCenter
      setAccessibilityElement(true)
      setAccessibilityRole(.image)
      setAccessibilityLabel("Math")
      let menu = NSMenu()
      let copy = menu.addItem(withTitle: "Copy TeX", action: #selector(copyTeX), keyEquivalent: "")
      copy.target = self
      self.menu = menu
      setAccessibilityCustomActions([
        NSAccessibilityCustomAction(name: "Copy TeX") { [weak self] in self?.copyTeX() ?? false }
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: Equation, piece: Int, width: CGFloat, tint: NSColor?) {
      self.piece = piece
      offeredWidth = width
      if equation?.request != next.request {
        equation = next
        let rendered = next.rendered
        let image = NSImage(cgImage: rendered.image, size: rendered.size)
        image.isTemplate = true
        snapshot = image
        let tex = next.request.source
        toolTip = tex
        setAccessibilityValue(tex)
        overflow?.contentView.scroll(to: .zero)
      }
      contentTintColor = tint
      if next.rendered.size.width.rounded(.up) > width + 0.5 {
        let scroll = overflow ?? Overflow(frame: .zero)
        if overflow == nil {
          scroll.changed = { [weak self] in self?.sizeChanged?() }
          scroll.menu = menu
          scroll.contentView.menu = menu
          scroll.face.menu = menu
          overflow = scroll
          addSubview(scroll)
        }
        image = nil
        scroll.face.image = snapshot
        scroll.face.contentTintColor = tint
        scroll.face.toolTip = toolTip
        let size = CGSize(
          width: next.rendered.size.width.rounded(.up),
          height: (next.rendered.size.height + 2 * Theme.Spacing.small).rounded(.up))
        if scroll.face.frame.size != size { scroll.face.setFrameSize(size) }
        scroll.frame = bounds
      } else {
        overflow?.removeFromSuperview()
        overflow = nil
        if image !== snapshot { image = snapshot }
      }
    }

    override func layout() {
      super.layout()
      if let overflow, overflow.frame != bounds { overflow.frame = bounds }
    }

    private final class Overflow: InnerScrollView {
      let face = NSImageView()
      var changed: (() -> Void)?
      override var scrollerStyle: NSScroller.Style {
        didSet { if oldValue != scrollerStyle { changed?() } }
      }

      override init(frame: CGRect) {
        super.init(frame: frame)
        drawsBackground = false
        contentView.drawsBackground = false
        hasHorizontalScroller = true
        autohidesScrollers = true
        verticalScrollElasticity = .none
        face.imageScaling = .scaleNone
        face.imageAlignment = .alignCenter
        face.setAccessibilityElement(false)
        setAccessibilityElement(false)
        documentView = face
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    }

    @objc @discardableResult private func copyTeX() -> Bool {
      guard let equation else { return false }
      return Pasteboard.write(equation.request.source)
    }
  }
#endif
