import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
final class StackedContextView: WorkspaceSurface {
  private let header = PatchHeaderView(frame: .zero), spinner = NativeSpinner(size: .mini, spinning: false)
  private let failure = WorkspaceLabel(style: .caption, lines: 1)
  private var buttons: [DiffExpansion: DiffExpansionButton] = [:], directions: [DiffExpansion] = []
  private var running = false, viewport: CGFloat = 0, expand: ((DiffExpansion) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    failure.setSelectable()
    (failure.textColor, failure.isHidden) = (.systemRed, true)
    addSubviews([header, spinner, failure])
  }
  func show(_ row: StackedDiffRow, model: StackedDiffPage, context: NativeViewContext) {
    use(context)
    var (label, loading, issue, next, identity): (String, Bool, String?, [DiffExpansion], (String, Int)?) = ("", false, nil, [], nil)
    switch row {
    case .hunk(_, _, let title): (label, expand) = (title, nil)
    case .gap(let path, let gap, let title, let hidden):
      let presentation = DiffGapPresentation(gap: gap, header: title, hidden: hidden), state = model.content.context[path], busy = state?.isLoading == true
      (label, loading, issue, next, identity, expand) = (
        presentation.label, busy, state?.failure, busy || model.actions.expand == nil ? [] : presentation.expansions,
        (path, gap.index), model.actions.expand.map { action in { action(path, gap, $0) } })
    default: return
    }
    header.show(label, current: false, scheme: context.colorScheme, rightToLeft: rtl)
    viewport = model.width
    updateButtons(next, gap: identity, enabled: context.isEnabled)
    (running, spinner.isSpinning, spinner.isHidden, failure.value, failure.isHidden) = (loading, loading, !loading, issue ?? "", issue == nil)
    failure.setToolTip(issue)
    requestLayout()
  }
  private func updateButtons(_ next: [DiffExpansion], gap: (String, Int)?, enabled: Bool) {
    if directions != next {
      directions = next
      for (direction, button) in buttons { button.isHidden = !next.contains(direction) }
      for direction in next where buttons[direction] == nil {
        let button = DiffExpansionButton(direction) { [weak self] in if let self, directions.contains(direction) { expand?(direction) } }
        addSubview(button)
        buttons[direction] = button
      }
      requestLayout()
    }
    for direction in next { if let button = buttons[direction] { (button.gap, button.isEnabled) = (gap, enabled) } }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? bounds.width, height: max(platformValue(mac: 22, touch: directions.isEmpty && !running ? 22 : 44), WorkspaceTheme.lineHeight))
  }
  override func placeContents() {
    let width = max(0, min(bounds.width, viewport > 0 ? viewport : bounds.width))
    let (buttonSize, buttonStep): (CGFloat, CGFloat) = (platformValue(mac: 18, touch: min(44, bounds.height)), platformValue(mac: 24, touch: 44))
    header.place(x: 0, y: 0, width: width, height: bounds.height)
    var leading: CGFloat = 10, trailing: CGFloat = 10
    for direction in directions {
      if let button = buttons[direction] { position(button, leading: leading, top: floor((bounds.height - buttonSize) / 2), width: buttonSize, height: buttonSize) }
      leading += buttonStep
    }
    if running {
      position(spinner, leading: leading, top: floor((bounds.height - 14) / 2), width: 14, height: 14)
      leading += 20
    }
    header.leadingInset = leading
    if !failure.isHidden {
      let size = failure.intrinsicContentSize, available = max(0, width - leading - trailing - 6)
      let warningWidth = min(size.width, max(available - header.textWidth, available / 2))
      let start = leading + min(header.textWidth, available - warningWidth) + 6
      position(failure, leading: start, top: floor((bounds.height - size.height) / 2), width: warningWidth, height: size.height)
      trailing = max(trailing, width - start + 6)
    }
    header.trailingInset = trailing
  }
}
final class DiffExpansionButton: NativeButtonBase {
  let direction: DiffExpansion
  var gap: (String, Int)?
  private let performAction: @MainActor () -> Void
  fileprivate var pressedGap: (String, Int)?
  init(_ direction: DiffExpansion, perform: @escaping @MainActor () -> Void) {
    (self.direction, performAction) = (direction, perform)
    super.init(frame: .zero)
    configureAccessibility(label: direction.label, help: direction.help, role: .button, isElement: true)
    configurePlatform()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  @objc fileprivate func trigger() { if isEnabled && !isHidden { performAction() } }
}
private final class StackedTopFileReporter {
  private var reportedPath: String?, pending = false
  func schedule(model: StackedDiffPage?, topFile: @escaping @MainActor () -> String?) {
    guard !pending, model?.actions.topFileChanged != nil else { return }
    pending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      pending = false
      guard let path = topFile(), reportedPath != path else { return }
      reportedPath = path
      model?.actions.topFileChanged?(path)
    }
  }
}
#if os(macOS)
  typealias PlatformStackedDiffScroll = MacStackedDiffScroll
  extension DiffExpansionButton {
    fileprivate func configurePlatform() {
      (title, isBordered, imagePosition, toolTip, target, action, image) = (
        "", false, .imageOnly, direction.help, self, #selector(trigger), NativeImage.symbol(direction.symbol, pointSize: 11))
    }
    override func mouseDown(with event: NSEvent) {
      pressedGap = isEnabled ? gap : nil
      highlight(pressedGap != nil)
    }
    override func mouseUp(with event: NSEvent) {
      defer {
        pressedGap = nil
        highlight(false)
      }
      guard let pressedGap, let gap, pressedGap == gap, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      trigger()
    }
    override func accessibilityPerformPress() -> Bool {
      guard isEnabled, !isHidden else { return false }
      trigger()
      return true
    }
  }
  final class MacStackedDiffScroll: DiffTableScrollView {
    private let extent = StackedDiffWidth(), reporter = StackedTopFileReporter()
    private var model: StackedDiffPage?, environment = NativeViewContext(), pendingJump: StackedDiffScroll?
    init() {
      super.init(automaticHeights: true, allowDescendantControls: true)
      contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(self, selector: #selector(scheduleReport), name: NSView.boundsDidChangeNotification, object: contentView)
    }
    func show(_ next: StackedDiffPage, environment: NativeViewContext) {
      let previous = model
      (self.environment, model) = (environment, next)
      if table.rowHeight != WorkspaceTheme.lineHeight { table.rowHeight = WorkspaceTheme.lineHeight }
      let switched = previous?.split != next.split, top = switched ? topFile(in: previous?.layout) : nil
      hasHorizontalScroller = !next.split
      extent.prepare(next) { [weak self] in self?.sizeColumn() }
      sizeColumn()
      if previous?.layout !== next.layout {
        if let previous, !switched { NativeTableRowDiff(from: previous.layout.rows.map(\.id), to: next.layout.rows.map(\.id)).apply(to: table) }
        else { table.reloadData() }
      }
      table.enumerateAvailableRowViews { row, index in if let cell = row.view(atColumn: 0) as? MacStackedCell { self.configure(cell, at: index) } }
      if let request = next.content.scroll, previous?.content.scroll != request {
        pendingJump = request
        DispatchQueue.main.async { [weak self] in self?.perform(request) }
      } else if let top, next.content.scroll == nil { reveal(.file(top)) }
      scheduleReport()
    }
    private func sizeColumn() {
      guard let model else { return }
      let viewport = viewportWidth(for: model.width)
      updateWidth(model.split ? viewport : extent.width(viewport: viewport))
    }
    private func perform(_ request: StackedDiffScroll) {
      guard pendingJump == request, model?.content.scroll == request else { return }
      reveal(request.target)
      pendingJump = nil
      model?.actions.scrolled?(request.token)
    }
    private func reveal(_ target: StackedDiffScroll.Target) {
      guard let index = model?.layout.rowIndex(of: target) else { return }
      table.scrollRowToVisible(index)
      table.layoutSubtreeIfNeeded()
      let row = table.rect(ofRow: index)
      let offsetY: CGFloat = if case .line = target { row.midY - contentView.bounds.height / 2 } else { row.minY }
      scroll(toY: offsetY, resetX: false, animated: false)
    }
    @objc private func scheduleReport() { reporter.schedule(model: model) { [weak self] in self?.topFile(in: self?.model?.layout) } }
    private func topFile(in layout: StackedDiffLayout?) -> String? {
      let visible = table.rows(in: documentVisibleRect)
      return visible.length > 0 ? layout?.filePath(at: visible.location) : nil
    }
    override func numberOfRows(in tableView: NSTableView) -> Int { model?.layout.rows.count ?? 0 }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let model, model.layout.rows.indices.contains(row) else { return nil }
      let id = switch model.layout.rows[row].row {
        case .line: "unified"
        case .split: "split"
        case .gap, .hunk: "context"
        default: "review"
        }
      let cell = reuse(id: id) { MacStackedCell(id: id) }
      configure(cell, at: row)
      return cell
    }
    private func configure(_ cell: MacStackedCell, at index: Int) {
      guard let model, model.layout.rows.indices.contains(index) else { return }
      cell.show(model.layout.rows[index], model: model, environment: environment)
      if let width = cell.sourceWidth, extent.includeVisible(width) { DispatchQueue.main.async { [weak self] in self?.sizeColumn() } }
    }
  }
  private final class MacStackedCell: NSTableCellView {
    private let hosted: NSView, isSurface: Bool
    private lazy var height = heightAnchor.constraint(equalToConstant: WorkspaceTheme.lineHeight)
    private var viewport: CGFloat = 0
    var sourceWidth: CGFloat? { (hosted as? PatchLineView)?.measuredSourceWidth }
    init(id: String) {
      let view: NSView = switch id {
        case "unified": PatchLineView(frame: .zero)
        case "split": PatchPairView(frame: .zero)
        case "context": StackedContextView(frame: .zero)
        default: StackedReviewRow(frame: .zero)
        }
      (hosted, isSurface) = (view, view is WorkspaceSurface)
      super.init(frame: .zero)
      if !isSurface { view.autoresizingMask = [.width, .height] }
      addSubview(view)
      height.isActive = true
      (view as? WorkspaceSurface)?.sizeDidChange = { [weak self] in self?.measureSurface() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ entry: StackedDiffEntry, model: StackedDiffPage, environment: NativeViewContext) {
      viewport = model.width
      let (rtl, scheme) = (environment.isRightToLeft, environment.colorScheme)
      switch entry.row {
      case .line(let path, let hunk, let line, let highlight):
        guard let face = hosted as? PatchLineView else { return }
        face.updateReview(model.review(line: line, path: path, hunk: hunk))
        face.show(.unified(line, compact: DiffGutter.isCompact(model.width)), highlight: highlight, scheme: scheme, rightToLeft: rtl)
      case .split(let path, let hunk, let left, let right, let highlight):
        guard let pair = hosted as? PatchPairView else { return }
        pair.left.updateReview(model.review(left, side: .old, path: path, hunk: hunk))
        pair.right.updateReview(model.review(right, side: .new, path: path, hunk: hunk))
        pair.show(left, right, scheme: scheme, rightToLeft: rtl, highlight: highlight)
      case .gap, .hunk: (hosted as? StackedContextView)?.show(entry.row, model: model, context: environment)
      default: (hosted as? StackedReviewRow)?.show(entry, model: model, context: environment)
      }
      if isSurface { measureSurface() } else {
        if height.constant != WorkspaceTheme.lineHeight { height.constant = WorkspaceTheme.lineHeight }
        hosted.frame = bounds
      }
    }
    private func measureSurface() {
      guard let surface = hosted as? WorkspaceSurface else { return }
      let next = max(1, surface.measuredHeight(width: viewport))
      if height.constant != next { height.constant = next }
      needsLayout = true
    }
    override func layout() {
      super.layout()
      (hosted as? WorkspaceSurface)?.placePinned(viewport: viewport, in: bounds)
    }
  }
#else
  typealias PlatformStackedDiffScroll = MobileStackedDiffCollection
  extension DiffExpansionButton {
    fileprivate func configurePlatform() {
      var style = UIButton.Configuration.plain()
      style.image = NativeImage.symbol(direction.symbol, pointSize: 12)
      configuration = style
      addTarget(self, action: #selector(trigger), for: .primaryActionTriggered)
    }
  }
  final class MobileStackedDiffCollection: DiffCollectionView {
    private let extent = StackedDiffWidth(), reporter = StackedTopFileReporter()
    private var model: StackedDiffPage?, environment = NativeViewContext(), heights: [String: CGFloat] = [:]
    private var lineHeight: CGFloat = 0, resizing = false
    init() {
      super.init()
      register(MobileStackedAccessoryCell.self, forCellWithReuseIdentifier: "accessory")
    }
    func show(_ next: StackedDiffPage, environment: NativeViewContext) {
      let previous = model
      let (reflow, directionChanged, top, changed, resized) = (
        previous?.split != next.split, environment.isRightToLeft != self.environment.isRightToLeft,
        topFile(), previous?.layout !== next.layout, next.width != previous?.width || WorkspaceTheme.lineHeight != lineHeight)
      (self.environment, model) = (environment, next)
      extent.prepare(next) { [weak self] in self?.updateWidth() }
      updateWidth()
      if resized || changed {
        if resized { heights.removeAll(keepingCapacity: true) }
        updateHeights(next)
      }
      if changed && (reflow || previous?.layout.rows.map(\.id) != next.layout.rows.map(\.id)) { reloadData() }
      else { refreshVisible(configure) }
      if reflow || directionChanged { scroll(top: bounds.minY, resetLeading: true, rightToLeft: environment.isRightToLeft) }
      if let request = next.content.scroll, previous?.content.scroll != request {
        DispatchQueue.main.async { [weak self] in
          guard let self, model?.content.scroll == request else { return }
          reveal(request.target)
          model?.actions.scrolled?(request.token)
        }
      } else if reflow, let top, next.content.scroll == nil { reveal(.file(top)) }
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
      setRowEdges(page.layout.rows.map { entry in
        switch entry.row {
        case .line, .split: lineHeight
        case .hunk: max(22, lineHeight)
        default: heights[entry.id] ?? 44
        }
      })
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
        let anchor = geometry.row(at: bounds.minY), offset = bounds.minY - geometry.rowEdges[anchor]
        updateWidth()
        updateHeights(model)
        if !isDragging && !isDecelerating { scroll(top: geometry.rowEdges[anchor] + offset, resetLeading: false, rightToLeft: environment.isRightToLeft) }
      }
    }
    private func reveal(_ target: StackedDiffScroll.Target) {
      guard let index = model?.layout.rowIndex(of: target) else { return }
      let rowTop = geometry.rowEdges[index]
      let targetTop: CGFloat = if case .line = target { (rowTop + geometry.rowEdges[index + 1] - bounds.height) / 2 } else { rowTop }
      scroll(top: targetTop, resetLeading: false, rightToLeft: environment.isRightToLeft)
    }
    private func topFile() -> String? { model?.layout.filePath(at: geometry.row(at: bounds.minY)) }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { scheduleReport() }
    private func scheduleReport() { reporter.schedule(model: model) { [weak self] in self?.topFile() } }
    override func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { model?.layout.rows.count ?? 0 }
    override func collectionView(_ collectionView: UICollectionView, cellForItemAt index: IndexPath) -> UICollectionViewCell {
      let id = switch model?.layout.rows[index.item].row {
        case .hunk: "hunk"
        case .line: "line"
        case .split: "pair"
        default: "accessory"
        }
      let cell = dequeueReusableCell(withReuseIdentifier: id, for: index)
      configure(cell, at: index)
      return cell
    }
    private func configure(_ cell: UICollectionViewCell, at index: IndexPath) {
      guard let model, model.layout.rows.indices.contains(index.item) else { return }
      let entry = model.layout.rows[index.item], (scheme, rtl) = (environment.colorScheme, environment.isRightToLeft)
      switch entry.row {
      case .line(let path, let hunk, let line, let highlight):
        guard let cell = cell as? MobileDiffCodeCell else { return }
        cell.show(.unified(line, compact: DiffGutter.isCompact(model.width)), selection: selection,
          scheme: scheme, rtl: rtl, highlight: highlight, review: model.review(line: line, path: path, hunk: hunk))
        if extent.includeVisible(cell.leading.measuredSourceWidth) { scheduleResize() }
      case .split(let path, let hunk, let left, let right, let highlight):
        (cell as? MobileDiffCodeCell)?.showPair(left, right, selection: selection, scheme: scheme, rtl: rtl,
          highlight: highlight, leftReview: model.review(left, side: .old, path: path, hunk: hunk),
          rightReview: model.review(right, side: .new, path: path, hunk: hunk))
      case .hunk(_, _, let title): (cell as? MobileDiffHunkCell)?.header.show(title, current: false, scheme: scheme, rightToLeft: rtl)
      default:
        guard let cell = cell as? MobileStackedAccessoryCell else { return }
        let identity = entry.id
        cell.measured = { [weak self] in self?.measure($0, id: identity) }
        cell.show(entry, model: model, context: environment)
      }
    }
  }
  final class MobileStackedAccessoryCell: UICollectionViewCell {
    private var row: WorkspaceSurface?, viewport: CGFloat = 0
    var measured: ((CGFloat) -> Void)?
    func show(_ entry: StackedDiffEntry, model: StackedDiffPage, context: NativeViewContext) {
      viewport = model.width
      if case .gap = entry.row { install(row as? StackedContextView ?? StackedContextView(frame: .zero)).show(entry.row, model: model, context: context) }
      else { install(row as? StackedReviewRow ?? StackedReviewRow(frame: .zero)).show(entry, model: model, context: context) }
      setNeedsLayout()
      measure()
    }
    private func install<Surface: WorkspaceSurface>(_ view: Surface) -> Surface {
      if view !== row {
        contentView.installChild(&row, view)
        view.sizeDidChange = { [weak self] in self?.measure() }
      }
      return view
    }
    private func measure() { if let row { measured?(max(1, ceil(row.measuredHeight(width: viewport)))) } }
    override func prepareForReuse() {
      super.prepareForReuse()
      measured = nil
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      row?.placePinned(viewport: viewport, in: bounds)
    }
  }
#endif
