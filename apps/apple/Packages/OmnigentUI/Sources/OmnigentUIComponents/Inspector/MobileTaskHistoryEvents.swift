#if canImport(UIKit)
  import SwiftUI
  import UIKit

  struct MobileTaskHistoryEvents: UIViewRepresentable {
    let entries: [TaskHistoryLine]

    func makeUIView(context: Context) -> MobileTaskHistoryDocument { MobileTaskHistoryDocument() }

    func updateUIView(_ view: MobileTaskHistoryDocument, context: Context) {
      view.show(entries, environment: context.environment)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, uiView: MobileTaskHistoryDocument,
      context: Context
    ) -> CGSize? {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: uiView.content.geometry(width: width).height)
    }
  }

  final class MobileTaskHistoryDocument: UIView {
    let content = TaskHistoryEventLayout()
    private var canvases: [Int: TaskHistoryCanvas] = [:]
    private let pageHeight: CGFloat = 384
    private weak var scroll: UIScrollView?
    private var observation: NSKeyValueObservation?
    private var accessible = BoundedCache<Int, TaskHistoryEventElement>(limit: 64)
    private var rtl = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ entries: [TaskHistoryLine], environment: EnvironmentValues) {
      let direction = environment.layoutDirection == .rightToLeft
      let changed = content.update(entries, environment: environment)
      guard changed || rtl != direction else { return }
      rtl = direction
      invalidateIntrinsicContentSize()
      setNeedsLayout()
      for canvas in canvases.values { canvas.setNeedsDisplay() }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      observeViewport()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      observeViewport()
      positionCanvas()
    }

    private func observeViewport() {
      var ancestor = superview
      while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
      let next = window == nil ? nil : ancestor as? UIScrollView
      guard scroll !== next else { return }
      scroll = next
      observation = next?.observe(\.bounds) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.positionCanvas() }
      }
    }

    private func positionCanvas() {
      guard let window else { return }
      let viewport =
        scroll.map { convert($0.bounds, from: $0) } ?? convert(window.bounds, from: window)
      let visible = viewport.intersection(bounds)
      guard !visible.isEmpty, !visible.isNull else { return }
      let first = Int(floor(visible.minY / pageHeight))
      let last = max(first, Int(ceil(visible.maxY / pageHeight)) - 1)
      // Retain adjacent painted pages so reversing a drag can reuse them.
      for (index, canvas) in canvases where index < first - 1 || index > last + 1 {
        canvas.removeFromSuperview()
        canvases.removeValue(forKey: index)
      }
      for index in first...last {
        let canvas: TaskHistoryCanvas
        if let existing = canvases[index] {
          canvas = existing
        } else {
          canvas = TaskHistoryCanvas()
          canvas.document = self
          canvas.isOpaque = false
          canvas.isUserInteractionEnabled = false
          canvas.isAccessibilityElement = false
          canvases[index] = canvas
          addSubview(canvas)
        }
        let origin = CGFloat(index) * pageHeight
        let next = CGRect(
          x: 0, y: origin, width: bounds.width,
          height: min(pageHeight, max(0, bounds.height - origin)))
        if canvas.frame != next {
          canvas.frame = next
          canvas.setNeedsDisplay()
        }
      }
    }

    fileprivate func drawVisible(in region: CGRect) {
      let geometry = content.geometry(width: bounds.width)
      let separatorSize = content.restart.size()
      let gap = Theme.Spacing.small
      for index in geometry.firstVisible(at: region.minY)..<content.lines.count {
        let frame = geometry.frames[index]
        if frame.minY - ceil(separatorSize.height) - gap > region.maxY { break }
        let line = content.lines[index]
        if line.entry.restarted {
          let title = CGRect(
            x: max(0, (bounds.width - separatorSize.width) / 2),
            y: frame.minY - gap - ceil(separatorSize.height),
            width: min(bounds.width, ceil(separatorSize.width)), height: ceil(separatorSize.height))
          UIColor.separator.setFill()
          UIRectFill(CGRect(x: 0, y: floor(title.midY), width: max(0, title.minX - gap), height: 1))
          UIRectFill(
            CGRect(
              x: title.maxX + gap, y: floor(title.midY),
              width: max(0, bounds.width - title.maxX - gap), height: 1))
          content.restart.draw(in: title)
        }
        draw(line, in: frame)
      }
    }

    private func draw(_ line: TaskHistoryEventLayout.Line, in frame: CGRect) {
      func directed(_ rect: CGRect) -> CGRect {
        rtl
          ? CGRect(
            x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
          : rect
      }
      let gap = Theme.Spacing.small
      let stacked = content.stacked
      let time = CGRect(
        x: stacked ? 6 + gap : frame.maxX - line.timeWidth,
        y: stacked ? frame.maxY - content.lineHeight : frame.minY,
        width: line.timeWidth, height: content.lineHeight)
      let label = CGRect(
        x: 6 + gap, y: frame.minY,
        width: max(0, frame.width - 6 - 2 * gap - (stacked ? 0 : time.width)),
        height: frame.height - (stacked ? content.lineHeight + gap : 0))
      let dot = CGRect(x: 0, y: frame.minY + ceil(content.font.ascender) - 6, width: 6, height: 6)
      line.tint.setFill()
      UIBezierPath(ovalIn: directed(dot)).fill()
      line.text.draw(
        with: directed(label), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      line.time.draw(in: directed(time))
    }

    override func accessibilityElementCount() -> Int { content.lines.count }

    override func accessibilityElement(at index: Int) -> Any? {
      guard content.lines.indices.contains(index) else { return nil }
      let id = content.lines[index].entry.id
      if let element = accessible.cached(index), element.id == id { return element }
      let element = TaskHistoryEventElement(index: index, id: id, document: self)
      accessible.store(element, for: index)
      return element
    }

    override func index(ofAccessibilityElement element: Any) -> Int {
      (element as? TaskHistoryEventElement)?.indexInDocument ?? NSNotFound
    }

    func reveal(_ rect: CGRect) {
      guard let scroll else { return }
      scroll.scrollRectToVisible(convert(rect, to: scroll), animated: false)
    }
  }

  private final class TaskHistoryCanvas: UIView {
    weak var document: MobileTaskHistoryDocument?

    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      context.saveGState()
      context.translateBy(x: 0, y: -frame.minY)
      document?.drawVisible(in: rect.offsetBy(dx: 0, dy: frame.minY))
      context.restoreGState()
    }
  }
#endif
