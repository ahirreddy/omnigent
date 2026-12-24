import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  // MARK: - macOS Table

  final class MacStackedDiffScroll: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = StackedPatchTable()
    private let column = NSTableColumn(identifier: .init("patch"))
    private let extent = StackedDiffWidth()
    private var model: StackedDiffPage?
    private var environment = NativeViewContext()
    private var reportedPath: String?
    private var reportPending = false
    private var pendingJump: StackedDiffScroll?

    override init(frame: NSRect) {
      super.init(frame: frame)
      drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      table.headerView = nil
      table.style = .plain
      table.backgroundColor = .clear
      table.intercellSpacing = .zero
      table.usesAutomaticRowHeights = true
      table.selectionHighlightStyle = .none
      table.columnAutoresizingStyle = .noColumnAutoresizing
      column.minWidth = 0
      column.maxWidth = .greatestFiniteMagnitude
      column.resizingMask = []
      table.addTableColumn(column)
      table.dataSource = self
      table.delegate = self
      table.setAccessibilityLabel("File changes")
      documentView = table
      contentView.postsBoundsChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(scheduleReport), name: NSView.boundsDidChangeNotification,
        object: contentView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(_ next: StackedDiffPage, environment: NativeViewContext) {
      let previous = model
      self.environment = environment
      let lineHeight = WorkspaceTheme.lineHeight
      if table.rowHeight != lineHeight { table.rowHeight = lineHeight }
      model = next
      let switched = previous?.split != next.split
      let top = switched ? topFile(in: previous?.layout) : nil
      hasHorizontalScroller = !next.split
      extent.prepare(next) { [weak self] in self?.sizeColumn() }
      sizeColumn()
      let changed = previous?.layout !== next.layout
      if changed {
        if let previous, !switched {
          updateRows(from: previous.layout, to: next.layout)
        } else {
          table.reloadData()
        }
      }
      table.enumerateAvailableRowViews { row, index in
        if let cell = row.view(atColumn: 0) as? NSView { self.configure(cell, at: index) }
      }
      if let request = next.content.scroll, previous?.content.scroll != request {
        pendingJump = request
        DispatchQueue.main.async { [weak self] in self?.perform(request) }
      } else if let top, next.content.scroll == nil {
        reveal(.file(top))
      }
      scheduleReport()
    }

    private func sizeColumn() {
      guard let model else { return }
      let viewport = max(
        1, model.width - (scrollerStyle == .legacy ? verticalScroller?.frame.width ?? 0 : 0))
      let width = model.split ? viewport : extent.width(viewport: viewport)
      if column.width != width {
        column.width = width
        table.setFrameSize(CGSize(width: width, height: table.frame.height))
      }
    }

    private func updateRows(from old: StackedDiffLayout, to new: StackedDiffLayout) {
      let oldIDs = old.rows.map(\.id)
      let newIDs = new.rows.map(\.id)
      guard oldIDs != newIDs else { return }
      let changes = newIDs.difference(from: oldIDs)
      let removed = IndexSet(
        changes.removals.compactMap { change in
          if case .remove(let offset, _, _) = change { return offset }
          return nil
        })
      let inserted = IndexSet(
        changes.insertions.compactMap { change in
          if case .insert(let offset, _, _) = change { return offset }
          return nil
        })
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        table.beginUpdates()
        table.removeRows(at: removed, withAnimation: [])
        table.insertRows(at: inserted, withAnimation: [])
        table.endUpdates()
      }
    }

    private func perform(_ request: StackedDiffScroll) {
      guard pendingJump == request, model?.content.scroll == request else { return }
      reveal(request.target)
      pendingJump = nil
      model?.actions.scrolled?(request.token)
    }

    private func reveal(_ target: StackedDiffScroll.Target) {
      guard let layout = model?.layout, let id = layout.id(of: target),
        let index = layout.paths[id]?.index
      else { return }
      // Materializing the destination resolves the height of its header and review content.
      table.scrollRowToVisible(index)
      table.layoutSubtreeIfNeeded()
      let row = table.rect(ofRow: index)
      let clip = contentView.bounds
      let targetY: CGFloat = if case .line = target { row.midY - clip.height / 2 } else { row.minY }
      let origin = contentView.constrainBoundsRect(
        CGRect(origin: CGPoint(x: clip.minX, y: targetY), size: clip.size)
      ).origin
      contentView.scroll(to: origin)
      reflectScrolledClipView(contentView)
    }

    @objc private func scheduleReport() {
      guard !reportPending, model?.actions.topFileChanged != nil else { return }
      reportPending = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        reportPending = false
        guard let model, let path = topFile(in: model.layout), reportedPath != path else { return }
        reportedPath = path
        model.actions.topFileChanged?(path)
      }
    }

    private func topFile(in layout: StackedDiffLayout?) -> String? {
      let visible = table.rows(in: documentVisibleRect)
      guard visible.length > 0, let layout, layout.rows.indices.contains(visible.location) else {
        return nil
      }
      return layout.paths[layout.rows[visible.location].id]?.path
    }

    func numberOfRows(in tableView: NSTableView) -> Int { model?.layout.rows.count ?? 0 }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let model, model.layout.rows.indices.contains(row) else { return nil }
      let kind = MacStackedCellKind(model.layout.rows[row].row)
      let identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
      let cell = table.makeView(withIdentifier: identifier, owner: nil) ?? kind.makeView()
      cell.identifier = identifier
      configure(cell, at: row)
      return cell
    }

    private func configure(_ cell: NSView, at index: Int) {
      guard let model, model.layout.rows.indices.contains(index) else { return }
      let entry = model.layout.rows[index]
      if let code = cell as? MacStackedCodeCell {
        code.show(entry.row, model: model, environment: environment)
        if let width = code.sourceWidth, extent.includeVisible(width) {
          DispatchQueue.main.async { [weak self] in self?.sizeColumn() }
        }
      } else if let context = cell as? MacStackedContextCell {
        context.show(entry.row, model: model, environment: environment)
      } else if let hosted = cell as? MacStackedReviewCell {
        hosted.show(entry, model: model, environment: environment)
      }
    }
  }

  private final class StackedPatchTable: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let control = responder as? NSControl, control.isDescendant(of: self) { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }

  // MARK: - macOS Diff Cell

  enum MacStackedCellKind: String {
    case unified, split, context, review

    init(_ row: StackedDiffRow) {
      switch row {
      case .line: self = .unified
      case .split: self = .split
      case .gap, .hunk: self = .context
      default: self = .review
      }
    }

    func makeView() -> NSView {
      switch self {
      case .unified: MacStackedCodeCell(face: MacPatchLineView())
      case .split: MacStackedCodeCell(face: PatchPair())
      case .context: MacStackedContextCell()
      case .review: MacStackedReviewCell()
      }
    }
  }

  private final class MacStackedCodeCell: NSTableCellView {
    private let face: NSView
    private lazy var height = heightAnchor.constraint(equalToConstant: WorkspaceTheme.lineHeight)

    var sourceWidth: CGFloat? { (face as? MacPatchLineView)?.measuredSourceWidth }

    init(face: NSView) {
      self.face = face
      super.init(frame: .zero)
      face.autoresizingMask = [.width, .height]
      addSubview(face)
      height.isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(_ row: StackedDiffRow, model: StackedDiffPage, environment: NativeViewContext) {
      let rtl = environment.layoutDirection == .rightToLeft
      let scheme = environment.colorScheme
      switch row {
      case .line(let path, let hunk, let line, let highlight):
        guard let face = face as? MacPatchLineView else { return }
        let compact = DiffGutter.isCompact(model.width)
        face.updateReview(model.review(line: line, path: path, hunk: hunk))
        face.show(
          .unified(line, compact: compact), highlight: highlight, scheme: scheme, rightToLeft: rtl)
      case .split(let path, let hunk, let left, let right, let highlight):
        guard let pair = face as? PatchPair else { return }
        pair.left.updateReview(model.review(left, side: .old, path: path, hunk: hunk))
        pair.right.updateReview(model.review(right, side: .new, path: path, hunk: hunk))
        pair.show(left, right, scheme: scheme, rightToLeft: rtl, highlight: highlight)
      default: return
      }
      if height.constant != WorkspaceTheme.lineHeight {
        height.constant = WorkspaceTheme.lineHeight
      }
      face.frame = bounds
    }
  }

  private final class MacStackedReviewCell: NSTableCellView {
    private let review = StackedReviewRow(frame: .zero)
    private lazy var height = heightAnchor.constraint(equalToConstant: 1)
    private var viewport: CGFloat = 0

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(review)
      height.isActive = true
      review.sizeDidChange = { [weak self] in self?.measure() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ entry: StackedDiffEntry, model: StackedDiffPage, environment: NativeViewContext) {
      viewport = model.width
      review.show(entry, model: model, context: environment)
      measure()
    }

    private func measure() {
      let size = review.preferredSize(in: .init(width: viewport))
      if height.constant != size.height { height.constant = max(1, size.height) }
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let width = min(viewport, bounds.width)
      review.place(
        x: review.rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
    }
  }

  // MARK: - macOS Context Cell

  /// A reusable hunk heading or the controls for the unchanged lines beside it.
  private final class MacStackedContextCell: NSTableCellView {
    private let header = PatchHeader()
    private var buttons: [DiffExpansion: MacDiffExpansionButton] = [:]
    private var spinner: NSProgressIndicator?
    private var failure: NSTextField?
    private var directions: [DiffExpansion] = []
    private var running = false
    private var rightToLeft = false
    private var viewport: CGFloat = 0
    private var expand: ((DiffExpansion) -> Void)?
    private lazy var height = heightAnchor.constraint(equalToConstant: 22)

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(header)
      height.isActive = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
    }

    func show(_ row: StackedDiffRow, model: StackedDiffPage, environment: NativeViewContext) {
      let label: String
      let loading: Bool
      let issue: String?
      let next: [DiffExpansion]
      var identity: MacDiffExpansionButton.Gap?
      switch row {
      case .hunk(_, _, let title):
        label = title
        loading = false
        issue = nil
        next = []
        expand = nil
      case .gap(let path, let gap, let title, let hidden):
        let presentation = DiffGapPresentation(gap: gap, header: title, hidden: hidden)
        label = presentation.label
        let state = model.content.context[path]
        loading = state?.isLoading == true
        issue = state?.failure
        next = loading || model.actions.expand == nil ? [] : presentation.expansions
        identity = .init(path: path, index: gap.index)
        expand = model.actions.expand.map { action in { direction in action(path, gap, direction) }
        }
      default: return
      }
      let rtl = environment.layoutDirection == .rightToLeft
      header.show(label, current: false, scheme: environment.colorScheme, rightToLeft: rtl)
      let rowHeight = max(22, WorkspaceTheme.lineHeight)
      if height.constant != rowHeight { height.constant = rowHeight }
      if viewport != model.width || rightToLeft != rtl {
        viewport = model.width
        rightToLeft = rtl
        needsLayout = true
      }
      updateButtons(next, gap: identity, enabled: environment.isEnabled)
      report(issue, loading: loading)
    }

    private func updateButtons(
      _ next: [DiffExpansion], gap: MacDiffExpansionButton.Gap?, enabled: Bool
    ) {
      if directions != next {
        directions = next
        for (direction, button) in buttons { button.isHidden = !next.contains(direction) }
        for direction in next where buttons[direction] == nil {
          let button = MacDiffExpansionButton(direction)
          button.target = self
          button.action = #selector(pressed(_:))
          addSubview(button)
          buttons[direction] = button
        }
        needsLayout = true
      }
      for direction in next {
        buttons[direction]?.gap = gap
        buttons[direction]?.isEnabled = enabled
      }
    }

    @objc private func pressed(_ button: MacDiffExpansionButton) {
      guard directions.contains(button.direction) else { return }
      expand?(button.direction)
    }

    private func report(_ issue: String?, loading: Bool) {
      if running != loading {
        running = loading
        if loading {
          if spinner == nil {
            let indicator = NSProgressIndicator()
            indicator.style = .spinning
            indicator.controlSize = .mini
            indicator.isDisplayedWhenStopped = false
            addSubview(indicator)
            spinner = indicator
          }
          spinner?.startAnimation(nil)
        } else {
          spinner?.stopAnimation(nil)
        }
        needsLayout = true
      }
      if let issue, failure == nil {
        let field = NSTextField(labelWithString: issue)
        field.isSelectable = true
        field.font = .preferredFont(forTextStyle: .caption1)
        field.textColor = .systemRed
        field.lineBreakMode = .byTruncatingTail
        addSubview(field)
        failure = field
        needsLayout = true
      }
      let failureText = issue ?? ""
      if let failure, failure.stringValue != failureText || failure.isHidden != (issue == nil) {
        if failure.stringValue != failureText { failure.stringValue = failureText }
        failure.isHidden = issue == nil
        failure.toolTip = issue
        needsLayout = true
      }
    }

    override func layout() {
      super.layout()
      let width = max(0, min(bounds.width, viewport))
      func frame(_ start: CGFloat, width itemWidth: CGFloat, height itemHeight: CGFloat) -> CGRect {
        CGRect(
          x: rightToLeft ? width - start - itemWidth : start,
          y: floor(bounds.midY - itemHeight / 2),
          width: itemWidth, height: itemHeight)
      }
      header.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
      var leading: CGFloat = 10
      for direction in directions {
        buttons[direction]?.frame = frame(leading, width: 18, height: 18)
        leading += 24
      }
      if running {
        spinner?.frame = frame(leading, width: 14, height: 14)
        leading += 20
      }
      header.leadingInset = leading
      var trailing: CGFloat = 10
      if let failure, !failure.isHidden {
        let size = failure.intrinsicContentSize
        let available = max(0, width - leading - trailing - 6)
        let warningWidth = min(size.width, max(available - header.textWidth, available / 2))
        let start = leading + min(header.textWidth, available - warningWidth) + 6
        failure.frame = frame(start, width: warningWidth, height: size.height)
        trailing = max(trailing, width - start + 6)
      }
      header.trailingInset = trailing
    }
  }

  final class MacDiffExpansionButton: NSButton {
    struct Gap: Equatable {
      let path: String
      let index: Int
    }
    let direction: DiffExpansion
    var gap: Gap?
    private var pressedGap: Gap?

    init(_ direction: DiffExpansion) {
      self.direction = direction
      super.init(frame: .zero)
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      image = NSImage(systemSymbolName: direction.symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
      toolTip = direction.help
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(direction.label)
      cell?.setAccessibilityLabel(direction.label)
    }
    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is unavailable")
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
      guard let pressedGap, pressedGap == gap,
        bounds.contains(convert(event.locationInWindow, from: nil))
      else { return }
      _ = accessibilityPerformPress()
    }

    override func accessibilityPerformPress() -> Bool {
      isEnabled && !isHidden && sendAction(action, to: target)
    }
  }
#endif

#if os(iOS)
  // MARK: - iOS Collection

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

  // MARK: - iOS Accessory Cell

  final class MobileStackedAccessoryCell: UICollectionViewCell {
    private var row: WorkspaceSurface?
    private var viewport: CGFloat = 0
    var measured: ((CGFloat) -> Void)?

    func show(_ entry: StackedDiffEntry, model: StackedDiffPage, context: NativeViewContext) {
      viewport = model.width
      if case .gap(let path, let gap, let title, let hidden) = entry.row {
        let controls = row as? MobileStackedGap ?? MobileStackedGap(frame: .zero)
        let info = DiffGapPresentation(gap: gap, header: title, hidden: hidden)
        controls.show(path, gap: gap, info: info, model: model, context: context)
        install(controls)
      } else {
        let review = row as? StackedReviewRow ?? StackedReviewRow(frame: .zero)
        review.show(entry, model: model, context: context)
        install(review)
      }
      setNeedsLayout()
      measure()
    }

    private func install(_ view: WorkspaceSurface) {
      guard view !== row else { return }
      row?.removeFromSuperview()
      row = view
      contentView.addSubview(view)
      view.sizeDidChange = { [weak self] in self?.measure() }
    }

    private func measure() {
      guard let row else { return }
      measured?(max(1, ceil(row.preferredSize(in: .init(width: viewport)).height)))
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      measured = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let row else { return }
      let width = min(viewport, bounds.width)
      row.place(x: row.rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
    }
  }

  private final class MobileStackedGap: WorkspaceSurface {
    private let label = WorkspaceLabel(secondary: true, lines: 1)
    private let failure = WorkspaceLabel(style: .caption, lines: 1)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var buttons: [DiffExpansion: WorkspaceButton] = [:]
    private var directions: [DiffExpansion] = []
    private var expandAction: ((String, DiffGap, DiffExpansion) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      failure.textColor = .systemRed
      addSubview(label)
      addSubview(failure)
      addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ path: String, gap: DiffGap, info: DiffGapPresentation,
      model: StackedDiffPage, context: NativeViewContext
    ) {
      use(context)
      let state = model.content.context[path]
      let loading = state?.isLoading == true
      backgroundColor = WorkspaceTheme.hunkBackground(context.colorScheme)
      label.value = info.label
      label.font = CodeTypography.shared.nativeFont(size: 11)
      failure.value = state?.failure ?? ""
      if loading { spinner.startAnimating() } else { spinner.stopAnimating() }
      let expand = model.actions.expand
      expandAction = expand
      directions = loading || expand == nil ? [] : info.expansions
      for (direction, button) in buttons { button.isHidden = !directions.contains(direction) }
      for direction in directions {
        let button =
          buttons[direction]
          ?? WorkspaceButton(
            direction.label, symbol: direction.symbol, iconOnly: true)
        button.accessibilityHint = direction.help
        button.invoke = { [weak self] in self?.expandAction?(path, gap, direction) }
        button.isEnabled = context.isEnabled
        if buttons[direction] == nil {
          addSubview(button)
          buttons[direction] = button
        }
      }
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: limit.width ?? bounds.width, height: max(44, WorkspaceTheme.lineHeight))
    }

    override func placeContents() {
      let height = bounds.height
      var leading: CGFloat = 6
      for direction in directions {
        if let button = buttons[direction] {
          position(button, leading: leading, top: 0, width: 44, height: height)
          leading += 44
        }
      }
      if spinner.isAnimating {
        position(spinner, leading: leading, top: 0, width: 36, height: height)
        leading += 36
      }
      let available = max(0, bounds.width - leading - 8)
      let errorWidth =
        failure.value.isEmpty ? 0 : min(available / 2, failure.intrinsicContentSize.width)
      position(label, leading: leading, top: 0, width: available - errorWidth - 6, height: height)
      position(
        failure, leading: leading + available - errorWidth, top: 0, width: errorWidth,
        height: height)
    }
  }
#endif
