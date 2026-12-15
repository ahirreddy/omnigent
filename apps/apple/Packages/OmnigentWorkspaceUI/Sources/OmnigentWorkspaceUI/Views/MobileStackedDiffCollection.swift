#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Shares the single-file diff's two-axis layout. Only visible review rows need measuring.
  final class MobileStackedDiffCollection: UICollectionView, UICollectionViewDataSource,
    UICollectionViewDelegate
  {
    private let geometry = MobileSourceLayout()
    private let extent = StackedDiffWidth()
    private let selection = MobilePatchSelection()
    private var model: StackedDiffPage?
    private var environment = NativeViewContext()
    private var heights: [String: CGFloat] = [:]
    private var lineHeight: CGFloat = 0
    private var resizing = false
    private var reportPending = false
    private var reportedPath: String?

    init() {
      super.init(frame: .zero, collectionViewLayout: geometry)
      geometry.inset = 0
      backgroundColor = .clear
      contentInsetAdjustmentBehavior = .never
      allowsSelection = false
      allowsFocus = false
      dataSource = self
      delegate = self
      register(MobileDiffCodeCell.self, forCellWithReuseIdentifier: "line")
      register(MobileDiffCodeCell.self, forCellWithReuseIdentifier: "pair")
      register(MobileDiffHunkCell.self, forCellWithReuseIdentifier: "hunk")
      register(MobileStackedAccessoryCell.self, forCellWithReuseIdentifier: "accessory")
      accessibilityLabel = String(localized: "File changes")
    }

    required init?(coder: NSCoder) { nil }

    func show(_ next: StackedDiffPage, environment: NativeViewContext) {
      let previous = model
      let reflow = previous?.split != next.split
      let directionChanged = environment.isRightToLeft != self.environment.isRightToLeft
      let top = topFile()
      let changed = previous?.layout !== next.layout
      let resized = next.width != previous?.width || WorkspaceTheme.lineHeight != lineHeight
      self.environment = environment
      model = next
      extent.prepare(next) { [weak self] in self?.updateWidth() }
      updateWidth()
      if resized || changed {
        if resized { heights.removeAll(keepingCapacity: true) }
        updateHeights(next)
      }
      if changed && (reflow || previous?.layout.rows.map(\.id) != next.layout.rows.map(\.id)) {
        reloadData()
      } else {
        for index in indexPathsForVisibleItems {
          if let cell = cellForItem(at: index) { configure(cell, at: index) }
        }
      }
      if reflow || directionChanged { move(to: bounds.minY, resetLeading: true) }
      if let request = next.content.scroll, previous?.content.scroll != request {
        DispatchQueue.main.async { [weak self] in
          guard let self, model?.content.scroll == request else { return }
          reveal(request.target)
          model?.actions.scrolled?(request.token)
        }
      } else if reflow, let top, next.content.scroll == nil {
        reveal(.file(top))
      }
      scheduleReport()
    }

    private func updateWidth() {
      guard let model else { return }
      let width = model.split ? model.width : extent.width(viewport: model.width)
      guard width != geometry.documentWidth else { return }
      geometry.documentWidth = width
      geometry.invalidateLayout()
    }

    private func updateHeights(_ page: StackedDiffPage) {
      lineHeight = WorkspaceTheme.lineHeight
      var edges: [CGFloat] = [0]
      edges.reserveCapacity(page.layout.rows.count + 1)
      var bottom: CGFloat = 0
      for entry in page.layout.rows {
        switch entry.row {
        case .line, .split: bottom += lineHeight
        case .hunk: bottom += max(22, lineHeight)
        default: bottom += heights[entry.id] ?? 44
        }
        edges.append(bottom)
      }
      geometry.rowEdges = edges
      geometry.invalidateLayout()
    }

    private func measure(_ height: CGFloat, id: String) {
      guard (heights[id] ?? 44) != height else { return }
      heights[id] = height
      scheduleResize()
    }

    private func scheduleResize() {
      guard !resizing else { return }
      resizing = true
      DispatchQueue.main.async { [weak self] in
        guard let self, let model else { return }
        resizing = false
        let anchor = geometry.row(at: bounds.minY)
        let offset = bounds.minY - geometry.rowEdges[anchor]
        updateWidth()
        updateHeights(model)
        if !isDragging && !isDecelerating {
          move(to: geometry.rowEdges[anchor] + offset)
        }
      }
    }

    private func move(to top: CGFloat, resetLeading: Bool = false) {
      layoutIfNeeded()
      let leading = environment.isRightToLeft ? max(0, contentSize.width - bounds.width) : 0
      let origin = CGPoint(
        x: resetLeading ? leading : bounds.minX,
        y: min(max(0, top), max(0, contentSize.height - bounds.height)))
      if contentOffset != origin { setContentOffset(origin, animated: false) }
    }

    private func reveal(_ target: StackedDiffScroll.Target) {
      guard let layout = model?.layout, let id = layout.id(of: target),
        let index = layout.paths[id]?.index
      else { return }
      let rowTop = geometry.rowEdges[index]
      if case .line = target {
        move(to: (rowTop + geometry.rowEdges[index + 1] - bounds.height) / 2)
      } else {
        move(to: rowTop)
      }
    }

    private func topFile() -> String? {
      let index = geometry.row(at: bounds.minY)
      guard let layout = model?.layout, layout.rows.indices.contains(index) else { return nil }
      return layout.paths[layout.rows[index].id]?.path
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { scheduleReport() }

    private func scheduleReport() {
      guard !reportPending, model?.actions.topFileChanged != nil else { return }
      reportPending = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        reportPending = false
        guard let path = topFile(), reportedPath != path else { return }
        reportedPath = path
        model?.actions.topFileChanged?(path)
      }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int)
      -> Int
    {
      model?.layout.rows.count ?? 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt index: IndexPath)
      -> UICollectionViewCell
    {
      let identifier: String
      switch model?.layout.rows[index.item].row {
      case .hunk: identifier = "hunk"
      case .line: identifier = "line"
      case .split: identifier = "pair"
      default: identifier = "accessory"
      }
      let cell = dequeueReusableCell(withReuseIdentifier: identifier, for: index)
      configure(cell, at: index)
      return cell
    }

    private func configure(_ cell: UICollectionViewCell, at index: IndexPath) {
      guard let model, model.layout.rows.indices.contains(index.item) else { return }
      let entry = model.layout.rows[index.item]
      let scheme = environment.colorScheme
      let rtl = environment.isRightToLeft
      switch entry.row {
      case .line(let path, let hunk, let line, let highlight):
        guard let cell = cell as? MobileDiffCodeCell else { return }
        cell.show(
          .unified(line, compact: DiffGutter.isCompact(model.width)), selection: selection,
          scheme: scheme, rtl: rtl, highlight: highlight,
          review: model.review(line: line, path: path, hunk: hunk))
        if extent.includeVisible(cell.leading.measuredSourceWidth) { scheduleResize() }
      case .split(let path, let hunk, let left, let right, let highlight):
        (cell as? MobileDiffCodeCell)?.showPair(
          left, right, selection: selection, scheme: scheme, rtl: rtl, highlight: highlight,
          leftReview: model.review(left, side: .old, path: path, hunk: hunk),
          rightReview: model.review(right, side: .new, path: path, hunk: hunk))
      case .hunk(_, _, let title):
        (cell as? MobileDiffHunkCell)?.show(title, current: false, scheme: scheme, rtl: rtl)
      default:
        guard let cell = cell as? MobileStackedAccessoryCell else { return }
        let identity = entry.id
        cell.measured = { [weak self] in self?.measure($0, id: identity) }
        cell.show(entry, model: model, context: environment)
      }
    }
  }
#endif
