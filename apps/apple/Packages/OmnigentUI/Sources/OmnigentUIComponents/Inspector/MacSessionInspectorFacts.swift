#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacSessionInspectorFacts: NativeControlConfiguration {
    let facts: [SessionInspectorFact]

    typealias Coordinator = Void
    typealias Control = MacSessionFactColumn
    func makeControl(context: Context) -> MacSessionFactColumn { MacSessionFactColumn() }
    func refresh(_ view: MacSessionFactColumn, context: Context) {
      view.show(facts, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacSessionFactColumn, context: Context
    )
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.height(at: width))
    }
  }

  /// An intrinsic-height group within the inspector's single scrolling document.
  final class MacSessionFactColumn: NSView {
    private var rows: [MacSessionFactRow] = []
    private var readingDirection = InterfaceDirection.leftToRight
    private var measuredWidth: CGFloat?
    private var heights: [CGFloat] = []
    override var isFlipped: Bool { true }

    func show(_ facts: [SessionInspectorFact], environment: NativeViewContext) {
      let previous = Dictionary(uniqueKeysWithValues: rows.map { ($0.factID, $0) })
      let faceFont = environment.font(.body)
      var changed = readingDirection != environment.layoutDirection || rows.count != facts.count
      readingDirection = environment.layoutDirection
      let next = facts.map { fact in
        let row = previous[fact.id] ?? MacSessionFactRow(id: fact.id)
        if row.show(fact, font: faceFont, environment: environment) { changed = true }
        if previous[fact.id] == nil { addSubview(row) }
        return row
      }
      guard changed || !zip(rows, next).allSatisfy({ $0 === $1 }) else { return }
      let live = Set(facts.map(\.id))
      for row in rows where !live.contains(row.factID) { row.removeFromSuperview() }
      rows = next
      for (index, row) in rows.enumerated() {
        row.firstInGroup = index == 0
        row.lastInGroup = index == rows.count - 1
      }
      setAccessibilityChildren(rows)
      setAccessibilityChildrenInNavigationOrder(rows)
      measuredWidth = nil
      invalidateIntrinsicContentSize()
      needsLayout = true
    }

    func height(at width: CGFloat) -> CGFloat {
      if measuredWidth != width {
        measuredWidth = width
        heights = rows.map { $0.height(at: width) }
      }
      return heights.reduce(0, +)
    }

    override func layout() {
      super.layout()
      _ = height(at: bounds.width)
      var top: CGFloat = 0
      for (index, row) in rows.enumerated() {
        let next = CGRect(x: 0, y: top, width: bounds.width, height: heights[index])
        if row.frame != next { row.frame = next }
        row.showsSeparator = index + 1 < rows.count
        top = next.maxY
      }
    }
  }
#endif
