import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias PlanChecklistScrollBase = InnerScrollView
#else
  import UIKit
  typealias PlanChecklistScrollBase = UIScrollView
#endif

struct PlanChecklist {
  let todos: [SectionReading.Todo]
  let maxHeight: CGFloat
  let horizontalInset: CGFloat
  let verticalInset: CGFloat
}

#if os(macOS)
  extension PlanChecklist: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = PlanChecklistScroll
    func makeControl(context: Context) -> PlanChecklistScroll { PlanChecklistScroll(frame: .zero) }
    func refresh(_ view: PlanChecklistScroll, context: Context) {
      view.update(self, style: PlanChecklistStyle(context.environment))
    }
    func measure(
      _ proposal: ControlSizeLimit, control nsView: PlanChecklistScroll, context: Context
    )
      -> CGSize?
    {
      nsView.size(at: proposal.width)
    }
  }
#else
  extension PlanChecklist: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = PlanChecklistScroll
    func makeControl(context: Context) -> PlanChecklistScroll { PlanChecklistScroll(frame: .zero) }
    func refresh(_ view: PlanChecklistScroll, context: Context) {
      view.update(self, style: PlanChecklistStyle(context.environment))
    }
    func measure(
      _ proposal: ControlSizeLimit, control uiView: PlanChecklistScroll, context: Context
    )
      -> CGSize?
    {
      uiView.size(at: proposal.width)
    }
  }
#endif

private final class PlanChecklistDocument: PlanChecklistViewBase {
  #if os(macOS)
    override var isFlipped: Bool { true }
  #endif
}

final class PlanChecklistScroll: PlanChecklistScrollBase {
  private let document = PlanChecklistDocument(frame: .zero)
  private var checklist: PlanChecklist?
  private var style: PlanChecklistStyle?
  private var appearances: [SectionReading.TodoState: PlanStepAppearance] = [:]
  private(set) var rows: [PlanChecklistStep] = []
  private var fittedSize: CGSize?
  private var measurement: (width: CGFloat, height: CGFloat)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      drawsBackground = false
      contentView.drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      horizontalScrollElasticity = .none
      documentView = document
    #else
      contentInsetAdjustmentBehavior = .never
      showsHorizontalScrollIndicator = false
      addSubview(document)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func update(_ checklist: PlanChecklist, style: PlanChecklistStyle) {
    let old = self.checklist
    let styleChanged = self.style != style
    self.checklist = checklist
    self.style = style
    guard
      old?.todos != checklist.todos || styleChanged
        || old?.horizontalInset != checklist.horizontalInset
        || old?.verticalInset != checklist.verticalInset || old?.maxHeight != checklist.maxHeight
    else { return }
    var available = Dictionary(grouping: zip(old?.todos ?? [], rows).reversed(), by: { $0.0.id })
    if styleChanged { appearances.removeAll(keepingCapacity: true) }
    rows = checklist.todos.map { todo in
      let match = available[todo.id]?.popLast()
      let row = match?.1 ?? PlanChecklistStep(frame: .zero)
      if styleChanged || match?.0 != todo {
        let appearance = appearances[todo.state] ?? PlanStepAppearance(todo.state, style: style)
        appearances[todo.state] = appearance
        row.configure(todo, appearance: appearance)
      }
      if match == nil { document.addSubview(row) }
      return row
    }
    for group in available.values {
      for (_, row) in group { row.removeFromSuperview() }
    }
    measurement = nil
    fittedSize = nil
    #if os(macOS)
      document.setAccessibilityChildren(rows)
      needsLayout = true
    #else
      document.accessibilityElements = rows
      setNeedsLayout()
    #endif
  }

  func size(at proposedWidth: CGFloat?) -> CGSize {
    let width =
      proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
      ?? rows.reduce(0) { max($0, $1.idealWidth) } + 2 * (checklist?.horizontalInset ?? 0)
    let total = documentHeight(at: width)
    return CGSize(width: width, height: min(total, checklist?.maxHeight ?? 0))
  }

  private func documentHeight(at width: CGFloat) -> CGFloat {
    if let measurement, measurement.width == width { return measurement.height }
    guard let checklist else { return 0 }
    let rowWidth = max(0, width - 2 * checklist.horizontalInset)
    let gaps = CGFloat(max(0, rows.count - 1)) * Theme.Spacing.small
    let height = rows.reduce(2 * checklist.verticalInset + gaps) { $0 + $1.height(at: rowWidth) }
    measurement = (width, height)
    return height
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      fit(to: contentView.bounds.size)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      fit(to: bounds.size)
    }
  #endif

  private func fit(to viewport: CGSize) {
    guard let checklist, viewport.width > 0, fittedSize != viewport else { return }
    fittedSize = viewport
    let height = documentHeight(at: viewport.width)
    let size = CGSize(width: viewport.width, height: height)
    let width = max(0, viewport.width - 2 * checklist.horizontalInset)
    var top = checklist.verticalInset
    for row in rows {
      let frame = CGRect(
        x: checklist.horizontalInset, y: top, width: width, height: row.height(at: width))
      if row.frame != frame { row.frame = frame }
      top = frame.maxY + Theme.Spacing.small
    }
    #if os(macOS)
      if document.frame.size != size { document.setFrameSize(size) }
    #else
      document.frame = CGRect(origin: .zero, size: size)
      contentSize = size
      isScrollEnabled = height > viewport.height
      let limit = max(0, height - viewport.height)
      if contentOffset.y > limit { contentOffset.y = limit }
    #endif
  }
}
