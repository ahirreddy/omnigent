import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Independently measured groups keep large Markdown and notebook previews lazy.
final class PreviewSections: WorkspaceSurface {
  private let column = PreviewColumn(frame: .zero)
  private lazy var pane = WorkspaceScroll(column)

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(pane)
    pane.prepare = { [weak column] width, viewport in
      column?.prepare(width: width, viewport: viewport) ?? viewport.minY
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    count: Int, spacing: CGFloat, padding: CGFloat = 20,
    maximumWidth: CGFloat = .greatestFiniteMagnitude, estimate: CGFloat? = nil,
    context: NativeViewContext, render: @escaping (Int) -> NativeView
  ) {
    use(context)
    pane.use(context)
    pane.maximumWidth = maximumWidth
    column.use(context)
    column.reset(
      count: count, spacing: spacing, padding: padding, estimate: estimate, render: render)
    pane.move(to: 0)
    pane.requestLayout()
  }

  var retainedIndex: Int? {
    get { column.retainedIndex }
    set { column.retainedIndex = newValue }
  }

  var visibleItems: [Int: NativeView] { column.mounted }

  func reveal(_ index: Int, center: Bool = false) {
    guard let offset = column.offset(index) else { return }
    let height = column.rowHeight(index)
    pane.move(to: center ? offset + (height - pane.bounds.height) / 2 : offset)
    pane.requestLayout()
  }

  override func placeContents() { pane.place(in: bounds) }
}

protocol PreviewSectionViewport: AnyObject {
  func visible(in rect: CGRect)
}

private final class PreviewColumn: WorkspaceSurface {
  var retainedIndex: Int?
  private(set) var mounted: [Int: NativeView] = [:]
  private var render: ((Int) -> NativeView)?
  private var estimate: CGFloat?
  private var spacing: CGFloat = 0
  private var padding: CGFloat = 0
  private var width: CGFloat = 0
  private var heights: [CGFloat] = []
  private var edges: [CGFloat] = []
  private var dirty = false
  private var lastViewport: CGRect?

  func reset(
    count: Int, spacing: CGFloat, padding: CGFloat, estimate: CGFloat?,
    render: @escaping (Int) -> NativeView
  ) {
    for view in mounted.values { view.removeFromSuperview() }
    mounted.removeAll(keepingCapacity: true)
    self.render = render
    self.spacing = spacing
    self.padding = padding
    self.estimate = estimate
    heights = Array(repeating: estimate ?? 1, count: count)
    dirty = true
    lastViewport = nil
    recalculate()
  }

  func rowHeight(_ index: Int) -> CGFloat { heights[index] }

  func offset(_ index: Int) -> CGFloat? {
    heights.indices.contains(index) ? edges[index] : nil
  }

  private func recalculate() {
    edges.removeAll(keepingCapacity: true)
    var total = padding
    edges.append(total)
    for height in heights {
      total += height + spacing
      edges.append(total)
    }
  }

  private func row(at position: CGFloat) -> Int {
    var lower = 0
    var upper = heights.count
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if edges[middle + 1] <= position { lower = middle + 1 } else { upper = middle }
    }
    return lower
  }

  private func prepareRow(_ index: Int) -> Bool {
    guard let render else { return false }
    let child = mounted[index] ?? render(index)
    if mounted[index] == nil {
      mounted[index] = child
      addSubview(child)
      (child as? NativeLayoutView)?.sizeDidChange = { [weak self] in
        self?.dirty = true
        self?.invalidateMeasurement()
      }
    }
    let height = max(1, ceil(child.contentSizeThatFits(width: width).height))
    guard heights[index] != height else { return false }
    heights[index] = height
    return true
  }

  /// Resolve the group under the top edge first so a late measurement above it never moves it.
  func prepare(width available: CGFloat, viewport: CGRect) -> CGFloat {
    guard !heights.isEmpty else { return viewport.minY }
    let index = min(row(at: viewport.minY), heights.count - 1)
    let distance = viewport.minY - edges[index]
    let next = max(1, available - 2 * padding)
    if width != next {
      width = next
      dirty = true
      heights = Array(repeating: estimate ?? 1, count: heights.count)
      recalculate()
    }
    let refresh = dirty
    dirty = false
    if !refresh && (estimate == nil || lastViewport == viewport) { return viewport.minY }
    lastViewport = viewport
    let first = estimate == nil ? 0 : max(0, index - 1)
    var bottom = -distance
    var end = first
    var changed = false
    while end < heights.count && (estimate == nil || bottom < viewport.height + 180 || end <= index)
    {
      if refresh || mounted[end] == nil {
        if prepareRow(end) { changed = true }
      }
      if end >= index { bottom += heights[end] + spacing }
      end += 1
    }
    for (key, view) in mounted where key != retainedIndex && !(first..<end).contains(key) {
      view.removeFromSuperview()
      mounted[key] = nil
    }
    if changed { recalculate() }
    for (index, view) in mounted {
      (view as? any PreviewSectionViewport)?.visible(
        in: viewport.offsetBy(dx: -padding, dy: -edges[index]))
    }
    requestLayout()
    return edges[index] + distance
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let total = (edges.last ?? 0) + padding - (heights.isEmpty ? 0 : spacing)
    return CGSize(width: limit.width ?? bounds.width, height: max(0, total))
  }

  override func placeContents() {
    for (index, view) in mounted {
      view.place(x: padding, y: edges[index], width: width, height: heights[index])
    }
  }
}
