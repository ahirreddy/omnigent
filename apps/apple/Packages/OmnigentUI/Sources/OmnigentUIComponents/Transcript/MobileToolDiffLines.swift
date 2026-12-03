#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileToolDiffLines: UIViewRepresentable {
    let lines: ArraySlice<DiffSummary.Line>
    let font: Font
    let wraps: Bool

    func makeUIView(context: Context) -> MobileToolDiffView { MobileToolDiffView() }

    func updateUIView(_ view: MobileToolDiffView, context: Context) {
      view.show(lines, font: font, wraps: wraps, in: context.environment)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView view: MobileToolDiffView, context: Context
    ) -> CGSize? {
      view.size(fitting: proposal.width)
    }
  }

  final class MobileToolDiffView: UIScrollView {
    private let document: ToolDiffDocument
    private let text: UITextView
    private var wraps = false
    private var paintedSize: CGSize?
    private var paintedScale: CGFloat = 0
    private var strips: [CALayer] = []
    private let inset = UIEdgeInsets(
      top: Theme.Spacing.small, left: Theme.Spacing.medium,
      bottom: Theme.Spacing.small, right: Theme.Spacing.medium)

    init() {
      let document = ToolDiffDocument()
      self.document = document
      text = UITextView(frame: .zero, textContainer: document.container)
      super.init(frame: .zero)
      contentInsetAdjustmentBehavior = .never
      showsVerticalScrollIndicator = false
      isDirectionalLockEnabled = true
      text.backgroundColor = .clear
      text.isEditable = false
      text.isSelectable = true
      text.isScrollEnabled = false
      text.textContainerInset = inset
      document.container.widthTracksTextView = false
      document.container.heightTracksTextView = false
      addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(
      _ lines: ArraySlice<DiffSummary.Line>, font: Font, wraps: Bool,
      in environment: EnvironmentValues
    ) {
      let changed = document.show(
        lines, font: font, in: environment, selection: text.selectedRange
      ) { [text] range in
        if text.selectedRange != range { text.selectedRange = range }
      }
      guard changed || self.wraps != wraps else { return }
      self.wraps = wraps
      paintedSize = nil
      invalidateIntrinsicContentSize()
      setNeedsLayout()
    }

    func size(fitting width: CGFloat?) -> CGSize {
      let offered = width.flatMap { $0.isFinite ? max(0, $0) : nil }
      let content = contentSize(fitting: offered)
      return CGSize(width: offered ?? content.width, height: content.height)
    }

    private func contentSize(fitting width: CGFloat?) -> CGSize {
      let padding = inset.left + inset.right
      let glyphs = document.measure(wrappingAt: wraps ? width.map { max(1, $0 - padding) } : nil)
      return CGSize(width: glyphs.width + padding, height: glyphs.height + inset.top + inset.bottom)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let size = contentSize(fitting: bounds.width)
      let width = wraps ? bounds.width : max(size.width, bounds.width)
      let frame = CGRect(x: 0, y: 0, width: width, height: size.height)
      updateFills(size: frame.size)
      if text.frame != frame { text.frame = frame }
      if contentSize != frame.size { contentSize = frame.size }
    }

    // Each texture is one pixel wide. Revealing a distant line only composites its cached color.
    private func updateFills(size: CGSize) {
      guard size.width > 0 else { return }
      let scale = max(1, traitCollection.displayScale)
      let geometry = CGSize(width: wraps ? size.width : 0, height: size.height)
      if paintedSize == geometry && paintedScale == scale {
        for strip in strips where strip.frame.width != size.width {
          strip.frame.size.width = size.width
        }
        return
      }
      paintedSize = geometry
      paintedScale = scale
      let format = UIGraphicsImageRendererFormat()
      format.scale = scale
      format.opaque = false
      let pixels = Int(ceil(size.height * scale))
      var count = 0
      for start in stride(from: 0, to: pixels, by: 4096) {
        let top = CGFloat(start) / scale
        let height = CGFloat(min(pixels - start, 4096)) / scale
        let area = CGRect(x: 0, y: top - inset.top, width: size.width, height: height)
        let textureSize = CGSize(width: 1 / scale, height: height)
        let image = UIGraphicsImageRenderer(size: textureSize, format: format).image { context in
          document.enumerateFills(in: area) { line, color in
            color.setFill()
            context.fill(
              CGRect(x: 0, y: line.minY - area.minY, width: textureSize.width, height: line.height))
          }
        }
        let strip: CALayer
        if count < strips.count {
          strip = strips[count]
        } else {
          strip = CALayer()
          strip.magnificationFilter = .nearest
          strip.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
          layer.insertSublayer(strip, below: text.layer)
          strips.append(strip)
        }
        strip.contents = image.cgImage
        strip.frame = CGRect(x: 0, y: top, width: size.width, height: height)
        count += 1
      }
      while strips.count > count { strips.removeLast().removeFromSuperlayer() }
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
      if recognizer === panGestureRecognizer {
        let velocity = panGestureRecognizer.velocity(in: self)
        if wraps || contentSize.width <= bounds.width || abs(velocity.y) > abs(velocity.x) {
          return false
        }
      }
      return super.gestureRecognizerShouldBegin(recognizer)
    }
  }
#endif
