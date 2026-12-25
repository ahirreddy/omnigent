#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI

  extension TranscriptTableController {
    func textMessage(at index: Int) -> TranscriptTableTextMessage? {
      guard textStyle.isEnabled else { return nil }
      let row = model.rows[index]
      let version = model.version(at: index)
      let expands = folds.isExpanded(row.id, isLive: false)
      let expandsOrigin = folds.isExpanded(SessionOrigin.disclosureKey(row.id), isLive: false)
      if let known = textMessages[row.id], known.version == version,
        known.message?.promptFold.map({ ($0 == .expanded) == expands }) ?? true,
        known.message?.originFold.map({ ($0 == .expanded) == expandsOrigin }) ?? true
      {
        return known.message
      }
      let message = TranscriptTableTextMessage.make(
        row, ramp: textStyle.ramp, expandsPrompt: expands, expandsOrigin: expandsOrigin,
        commands: textStyle.promptCommands,
        attachmentOnlyAnswers: textStyle.usesNativeTableGrid,
        awaitingPrompts: textStyle.usesNativeTableGrid)
      textMessages[row.id] = (version, message)
      return message
    }
    func cellKind(at index: Int) -> TranscriptTableCellKind {
      let row = model.rows[index]
      if cli.style.isEnabled, textStyle.usesNativeTableGrid,
        case .footer(let footer) = row.content, footer.standaloneCLIWorking != nil
      {
        return .cliText(.footer)
      }
      if cli.style.isEnabled, textStyle.usesNativeTableGrid,
        case .header(let header) = row.content, header.isCLI, header.plan != nil,
        header.superseded == nil, header.empty == nil
      {
        return .native(.header)
      }
      if cliText(at: index) != nil { return .cliText(row.kind) }
      if textMessage(at: index) != nil
        || textStyle.streaming.message(for: row, style: textStyle) != nil
      {
        return .text(row.kind)
      }
      if row.kind == .activity { return activityKind(row) }
      if row.kind == .tools, environment.values != nil, !textStyle.usesNativeTableGrid {
        return .hosted(row.kind)
      }
      if row.kind == .tools { return row.nativeToolKind ?? .hosted(.tools) }
      guard row.usesNativeCell else { return .hosted(row.kind) }
      return .native(row.kind)
    }
    private func activityKind(_ row: TranscriptTableRow) -> TranscriptTableCellKind {
      if let kind = row.disclosureKind(style: textStyle) { return .disclosure(kind) }
      if row.systemNotice != nil { return .systemNotice }
      if row.retryActivity != nil { return .retry }
      if row.activityMarker != nil { return .activityMarker }
      if textStyle.usesNativeTableGrid, row.answeredDecision != nil { return .native(.activity) }
      return .hosted(.activity)
    }
    func keptCell(at index: Int) -> any TranscriptTableCell {
      let kind = cellKind(at: index)
      if let cell = pool.take(id: model.rows[index].id, kind: kind) { return cell }
      cellsMade += 1
      let cell = makeCell(kind)
      cell.idealSizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
      return cell
    }
    func makeCell(_ kind: TranscriptTableCellKind) -> any TranscriptTableCell {
      switch kind {
      case .hosted: TranscriptTableFittedCell(environment: environment)
      case .text: TranscriptTableTextCell(style: textStyle, folds: folds)
      case .cliText(let row): makeCLICell(for: row)
      case .smartRouting, .sentMessage, .toolSummary, .native(.tools): makeToolHost(kind)
      case .systemNotice: MacSystemNoticeCell(style: textStyle, folds: folds)
      case .retry: MacRetryCell(style: textStyle)
      case .disclosure(let kind): MacActivityDisclosureCell(kind, style: textStyle, folds: folds)
      case .activityMarker: MacActivityMarkerCell(style: textStyle)
      case .native(let row): makeNativeCell(for: row)
      }
    }
    private func makeNativeCell(for row: TranscriptTableRowKind) -> any TranscriptTableCell {
      switch row {
      case .header:
        TranscriptTableHistoryCell(style: textStyle, cli: cli.style, folds: folds) { [weak self] in
          self?.requestOlder()
        }
      case .footer: TranscriptWorkingFooterView(style: textStyle)
      case .activity: MacAnsweredDecisionCell(style: textStyle, folds: folds)
      case .worked: TranscriptTableFoldCell(style: textStyle, folds: folds)
      default: TranscriptTableSpacerCell()
      }
    }
    private func makeCLICell(for row: TranscriptTableRowKind) -> any TranscriptTableCell {
      if row == .footer { return TranscriptCLIWorkingCell(style: cli.style) }
      return TranscriptTableCLICell(style: cli.style, expansions: cli.expansions)
    }
    func realizedCell(at index: Int) -> (any TranscriptTableCell)? {
      guard model.rows.indices.contains(index), index < tableView.numberOfRows else { return nil }
      return tableView.view(atColumn: 0, row: index, makeIfNecessary: false)
        as? any TranscriptTableCell
    }
    func measuredHeight(of cell: any TranscriptTableCell, at index: Int) -> CGFloat {
      let height = cell.idealHeight
      if index == 0, parkedHistoryHeight > 0, cell is TranscriptTableHistoryCell,
        case .header(let header) = model.rows[index].content, header.plan == nil
      {
        return max(height, parkedHistoryHeight)
      }
      return height
    }
    func showRow(at index: Int, in cell: any TranscriptTableCell) {
      #if DEBUG
        let previous = cell.shown
      #endif
      cell.show(model.rows[index], version: model.version(at: index), width: model.width)
      #if DEBUG
        if cell.shown != previous { _ = cell.countsRenders("row") }
      #endif
    }
    @discardableResult
    func measure(_ index: Int, with cell: any TranscriptTableCell) -> Bool {
      guard model.width > 0 else { return false }
      showRow(at: index, in: cell)
      isMeasuring = true
      let height = measuredHeight(of: cell, at: index)
      isMeasuring = false
      measurements += 1
      if textStyle.isLiveResizing { measuredWhileResizing.insert(model.rows[index].id) }
      return model.record(height, at: index)
    }
    func measureKeeping(_ index: Int) -> Bool {
      if let cell = realizedCell(at: index), cell.kind == cellKind(at: index) {
        return measure(index, with: cell)
      }
      let cell = keptCell(at: index)
      let changed = measure(index, with: cell)
      pool.park(cell)
      return changed
    }
    func showChanged(_ indexes: [Int]) {
      var noted = IndexSet()
      var reloaded = IndexSet()
      for index in indexes {
        guard let cell = realizedCell(at: index) else {
          if index == 0, shouldMeasureHeaderNow, measureKeeping(index) { noted.insert(index) }
          continue
        }
        let kind = model.rows[index].kind
        if index == 0 || kind == .footer || kind == .tools || kind == .answer
          || kind == .userMessage || kind == .activity
          || cell.kind?.isHosted == false,
          cell.kind != cellKind(at: index)
        {
          if measureKeeping(index) { noted.insert(index) }
          reloaded.insert(index)
        } else if measure(index, with: cell) {
          noted.insert(index)
        }
      }
      if !reloaded.isEmpty {
        withoutAnimation {
          tableView.reloadData(forRowIndexes: reloaded, columnIndexes: IndexSet(integer: 0))
        }
      }
      noteHeights(noted)
    }
    private var shouldMeasureHeaderNow: Bool {
      guard !isReadByAssistiveClient, visibleHeight > 0,
        case .header(let header) = model.rows[0].content, header.historyControl != nil
      else { return true }
      return clipView.bounds.minY + insets.top <= model.height(at: 0) + visibleHeight
    }
    func measureAhead(_ index: Int) -> Bool {
      switch cellKind(at: index) {
      case .text, .cliText: return measureAway(index)
      default: return measureKeeping(index)
      }
    }
    func measureAway(_ index: Int) -> Bool {
      guard model.width > 0 else { return false }
      if let height = cliMeasuredHeight(at: index) {
        measurements += 1
        return model.record(height, at: index)
      }
      let kind = cellKind(at: index)
      if case .text = kind,
        textStyle.streaming.message(for: model.rows[index], style: textStyle) != nil
      {
        return measureKeeping(index)
      }
      if case .text = kind, let message = textMessage(at: index) {
        if message.split.pieces.contains(where: {
          guard case .block(let block) = $0.content else { return false }
          if case .table = block { return true }
          return MacMermaidCard.request(for: block, style: textStyle) != nil
            && folds.isExpanded(
              MacMermaidCard.sourceKey(rowID: message.row.id, piece: $0.id), isLive: false)
        }) {
          return measureKeeping(index)
        }
        if let height = TranscriptTableTextCell.measuredHeight(
          of: message, style: textStyle, width: model.width, version: model.version(at: index),
          blockHeight: measuredBlockHeight, accessorySize: measuredAccessorySize)
        {
          measurements += 1
          return model.record(height, at: index)
        }
      }
      let cell = measuringCells[kind] ?? makeCell(kind)
      measuringCells[kind] = cell
      let changed = measure(index, with: cell)
      (cell as? TranscriptTableTextCell)?.releaseContent()
      return changed
    }
    func measuredBlockHeight(_ block: MarkdownBlock, piece: Int, width: CGFloat) -> CGFloat {
      let view = measuringBlock ?? TranscriptTableBlockView.make(environment: environment)
      measuringBlock = view
      view.show(block, piece: piece, width: width)
      return view.idealHeight
    }
    func measuredAccessorySize(
      _ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat
    ) -> CGSize {
      let renderer = TranscriptTableAccessoryRenderer(accessory, style: textStyle, width: width)
      let view = measuringAccessories[renderer] ?? renderer.make(style: textStyle)
      measuringAccessories[renderer] = view
      view.show(accessory, rowID: rowID, width: width)
      return view.idealSize
    }
    func noteHeights(_ indexes: IndexSet) {
      guard !indexes.isEmpty else { return }
      let anchor = readingAnchor()
      noteHeightsInPlace(indexes)
      if follow.layoutGrew() { pinBottom() } else { restore(anchor) }
    }
    func noteHeightsInPlace(_ indexes: IndexSet) {
      guard !indexes.isEmpty else { return }
      probeRowHeights(indexes)
      withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: indexes) }
      placeRowViews()
    }
    func placeRowViews() {
      tableView.enumerateAvailableRowViews { rowView, row in
        let rect = tableView.rect(ofRow: row)
        if rowView.frame != rect { rowView.frame = rect }
        rowView.layoutSubtreeIfNeeded()
      }
    }
    func scheduleRemeasure(_ cell: any TranscriptTableCell) {
      guard !isMeasuring else { return }
      pendingCells[ObjectIdentifier(cell)] = cell
      guard !awaitsRemeasure else { return }
      awaitsRemeasure = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.remeasurePending() }
      }
    }
    func remeasurePending() {
      awaitsRemeasure = false
      let cells = pendingCells.values
      pendingCells = [:]
      var noted = IndexSet()
      for cell in cells {
        guard let shown = cell.shown, let index = model.index(of: shown.id),
          shown.version == model.version(at: index), abs(shown.width - model.width) < 0.5
        else { continue }
        isMeasuring = true
        let height = measuredHeight(of: cell, at: index)
        isMeasuring = false
        measurements += 1
        if model.record(height, at: index) { noted.insert(index) }
      }
      noteHeights(noted)
    }
    func rowsNeedingMeasure(in rect: NSRect, upward: Bool = false) -> [Int] {
      let range = tableView.rows(in: rect)
      guard range.length > 0 else { return [] }
      let rows = (range.location..<(range.location + range.length)).filter {
        model.rows.indices.contains($0) && model.needsMeasure(at: $0)
      }
      return upward ? rows.reversed() : rows
    }
    func syncTextStyle() {
      watchEnvironment()
      let scale = unsafe scrollView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor
      if let scale { textStyleChanged(textStyle.setScale(scale)) }
    }
    func watchEnvironment() {
      guard !awaitsEnvironment else { return }
      awaitsEnvironment = true
      withObservationTracking {
        _ = environment.values
      } onChange: { [weak self] in
        MainRunLoop.perform {
          MainActor.assumeIsolated { self?.environmentChanged() }
        }
      }
      let chat = textStyle.refresh()
      let cliChanged = cli.style.refresh()
      textStyleChanged(chat || cliChanged)
    }
    func environmentChanged() {
      awaitsEnvironment = false
      watchEnvironment()
    }
    func textStyleChanged(_ changed: Bool) {
      guard changed else { return }
      textMessages = [:]
      prewarmed = TranscriptPrewarmWindow()
      prewarmTop = nil
      cli.forget()
      guard tableView.numberOfRows == model.rows.count, model.width > 0 else { return }
      var reloaded = IndexSet()
      var noted = IndexSet()
      tableView.enumerateAvailableRowViews { _, row in
        guard let cell = realizedCell(at: row) else { return }
        if cell.kind != cellKind(at: row) {
          reloaded.insert(row)
        } else if cell is TranscriptTableTextCell || cell is TranscriptTableFoldCell
          || cell is TranscriptTableCLICell || cell is TranscriptCLIWorkingCell
          || cell is TranscriptTableShellCell || cell is MacAnsweredDecisionCell
          || cell is MacSystemNoticeCell || cell is MacRetryCell || cell is MacActivityMarkerCell,
          measure(row, with: cell)
        {
          noted.insert(row)
        }
      }
      if !reloaded.isEmpty {
        withoutAnimation {
          tableView.reloadData(forRowIndexes: reloaded, columnIndexes: IndexSet(integer: 0))
        }
      }
      noteHeights(noted)
    }
  }

  extension TranscriptTableController {
    struct MiddleAnchor: Equatable {
      var id: String
      var fraction: CGFloat
    }

    enum WidthHold: Hashable {
      case liveResize
      case columnMotion
    }

    enum WidthAnchor: Equatable {
      case top
      case middle(MiddleAnchor)
    }
    var readingMiddle: CGFloat { clipView.bounds.minY + insets.top + visibleHeight / 2 }
    func middleAnchor() -> MiddleAnchor? {
      guard !model.rows.isEmpty, tableView.numberOfRows == model.rows.count else { return nil }
      let middle = readingMiddle
      let row = tableView.row(at: NSPoint(x: 1, y: max(0, middle)))
      guard model.rows.indices.contains(row) else { return nil }
      let rect = tableView.rect(ofRow: row)
      guard rect.height > 0 else { return nil }
      return MiddleAnchor(id: model.rows[row].id, fraction: (middle - rect.minY) / rect.height)
    }
    func widthAnchor() -> WidthAnchor? {
      if clipView.bounds.minY <= minimumOffset + 0.5 { return .top }
      return middleAnchor().map(WidthAnchor.middle)
    }
    func restore(_ anchor: WidthAnchor?) {
      switch anchor {
      case .top: moveToTop()
      case .middle(let middle):
        probe("transcript restore", middle.id)
        measureAround(middle.id, centeredAt: middle.fraction)
        for _ in 0..<6 {
          guard let index = model.index(of: middle.id) else { return }
          let rect = tableView.rect(ofRow: index)
          let offset = rect.minY + middle.fraction * rect.height - insets.top - visibleHeight / 2
          guard abs(offset - clipView.bounds.minY) >= 0.5 else { return }
          move(to: offset)
          if offset < minimumOffset || offset > maximumOffset { return }
        }
      case nil: break
      }
    }
    func measureAround(_ id: String, centeredAt fraction: CGFloat? = nil) {
      guard let index = model.index(of: id) else { return }
      var noted = IndexSet()
      if model.needsMeasure(at: index), measureKeeping(index) { noted.insert(index) }
      let height = model.height(at: index)
      let above =
        fraction.map { visibleHeight / 2 + insets.top - $0 * height } ?? (visibleHeight - height)
      let below =
        fraction.map { visibleHeight / 2 + insets.bottom - (1 - $0) * height } ?? visibleHeight
      noted.formUnion(measureSpan(from: index - 1, step: -1, distance: above))
      noted.formUnion(measureSpan(from: index + 1, step: 1, distance: below))
      noteHeightsInPlace(noted)
    }
    func viewportWillResize(to size: NSSize) {
      guard isShown, !tableView.isSettingFrameSize, abs(size.width - clipView.bounds.width) >= 0.5
      else { return }
      resizeAnchor = resizeAnchor ?? widthAnchor()
    }
    func viewportResized() {
      guard isShown else { return }
      if tableView.isSettingFrameSize, abs(clipView.bounds.width - model.width) >= 0.5 {
        guard !awaitsScrollbarResize else { return }
        awaitsScrollbarResize = true
        MainRunLoop.perform { [weak self] in
          MainActor.assumeIsolated { self?.takeScrollbarResize() }
        }
        return
      }
      awaitsScrollbarResize = false
      let anchor = resizeAnchor
      resizeAnchor = nil
      guard syncWidth() else {
        if !frameIfReady(), follow.layoutGrew() { pinBottom() }
        return
      }
      columnMotionStepped()
      if textStyle.isLiveResizing, heldTextDiffers(at: model.width) { heldTextDiffered = true }
      takeWidth(keeping: anchor)
    }
    private func takeScrollbarResize() {
      guard awaitsScrollbarResize else { return }
      awaitsScrollbarResize = false
      guard isShown else { return }
      if !tableView.isSettingFrameSize { resizeAnchor = resizeAnchor ?? widthAnchor() }
      viewportResized()
    }
    func liveResizeChanged(_ isResizing: Bool) { holdWidths(.liveResize, isResizing) }
    func holdWidths(_ hold: WidthHold, _ isHeld: Bool) {
      if isHeld { widthHolds.insert(hold) } else { widthHolds.remove(hold) }
      let isHolding = !widthHolds.isEmpty
      let restyles = isHolding || heldTextDiffered
      guard textStyle.setLiveResizing(isHolding, restyles: restyles), !isHolding else { return }
      heldTextDiffered = false
      guard restyles else {
        measuredWhileResizing = []
        return
      }
      let anchor = widthAnchor()
      model.markStale(measuredWhileResizing)
      measuredWhileResizing = []
      var noted = IndexSet()
      tableView.enumerateAvailableRowViews { _, row in
        if let cell = realizedCell(at: row), model.needsMeasure(at: row),
          measure(row, with: cell)
        {
          noted.insert(row)
        }
      }
      noteHeightsInPlace(noted)
      schedulePrefetch()
      if follow.layoutGrew() { pinBottom() } else { restore(anchor) }
    }
    func takeWidth(keeping anchor: WidthAnchor?) {
      var measured = IndexSet()
      tableView.enumerateAvailableRowViews { _, row in
        if let cell = realizedCell(at: row), measure(row, with: cell) { measured.insert(row) }
      }
      probeRowHeights(measured)
      let changed = follow.follows ? IndexSet(integersIn: 0..<model.rows.count) : measured
      if !changed.isEmpty {
        withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: changed) }
      }
      schedulePrefetch()
      defer { reportFooterViewport() }
      defer { placeRowViews() }
      if frameIfReady() { return }
      if follow.layoutGrew() { pinBottom() } else { restore(anchor) }
    }
    @discardableResult
    func syncWidth() -> Bool {
      let width = clipView.bounds.width
      guard width > 0, model.setWidth(width) else { return false }
      column.width = width
      prefetchCursor = nil
      probe("transcript width", "\(width), \(follow)")
      return true
    }
    func setShown(_ isShown: Bool) {
      guard isShown != self.isShown else {
        if isShown { schedulePrefetch() }
        return
      }
      probe("transcript tab", isShown ? "shown, \(follow)" : "hidden")
      if !isShown {
        if activeJump != nil { cancelJump() }
        saveReadingPlace()
        hiddenAnchor = widthAnchor()
        self.isShown = false
        resumeCursorRects()
        return
      }
      self.isShown = true
      defer {
        if !needsFraming { frameLinkedMessage() }
        checkOlderHistory()
      }
      let anchor = hiddenAnchor
      hiddenAnchor = nil
      if syncWidth() {
        takeWidth(keeping: anchor)
      } else {
        if follow.layoutGrew(), !isNearBottom { pinBottom() }
        schedulePrefetch()
      }
    }
    func probe(_ name: String, _ detail: @autoclosure () -> String) {
      LoopProbe.record(name, tag: probeTag, detail())
    }
    func probeRowHeights(_ indexes: IndexSet) {
      #if DEBUG
        for index in indexes where model.rows.indices.contains(index) {
          let id = model.rows[index].id
          HangTrace.pass("row \(id)")
          probe("transcript row height", "\(id) \(model.width)x\(model.height(at: index))")
        }
      #endif
    }
  }

  extension TranscriptTableController {
    static let columnMotionQuiet: TimeInterval = 0.15
    static let columnMotionLimit: TimeInterval = 0.4
    func watchColumns() {
      columnWatches = []
      guard unsafe scrollView.window != nil else { return }
      var ancestor = unsafe scrollView.superview
      while let view = ancestor {
        if let split = view as? NSSplitView,
          let controller = split.delegate as? NSSplitViewController
        {
          for item in controller.splitViewItems
          where
            !(item.viewController.isViewLoaded
            && scrollView.isDescendant(of: item.viewController.view))
          {
            columnWatches.append(
              item.observe(\.isCollapsed, options: [.old, .new]) { [weak self] item, change in
                guard change.oldValue != change.newValue else { return }
                guard !SidebarSlide.collapsesAtOnce(item) else { return }
                MainActor.assumeIsolated { self?.columnMotionBegan() }
              })
          }
        }
        ancestor = unsafe view.superview
      }
    }
    func columnMotionBegan() {
      guard Self.holdsColumnMotion, isShown else { return }
      probe("transcript column motion", "began")
      if !widthHolds.contains(.columnMotion), model.width > 0 {
        textStyle.columnCeiling = textStyle.metrics(width: model.width).columnWidth
        cli.style.contentCeiling = cli.style.column(width: model.width).width
      }
      holdWidths(.columnMotion, true)
      scheduleColumnMotionEnd(after: Self.columnMotionLimit)
    }
    func columnMotionStepped() {
      if widthHolds.isEmpty, Self.holdsColumnMotion, let window = unsafe scrollView.window,
        (window.firstResponder as? WorkspaceDividerGrip)?.isDraggingColumn == true
          || (!columnWatches.isEmpty && window.currentEvent?.type == .leftMouseDragged)
      {
        holdWidths(.columnMotion, true)
      }
      guard widthHolds.contains(.columnMotion) else { return }
      scheduleColumnMotionEnd(after: Self.columnMotionQuiet)
    }
    func heldTextDiffers(at width: CGFloat) -> Bool {
      if isCLI {
        return cli.style.column(width: width) != cli.style.column(width: width, exact: true)
      }
      return textStyle.metrics(width: width) != textStyle.exactMetrics(width: width)
    }
    private func scheduleColumnMotionEnd(after delay: TimeInterval) {
      columnMotionGeneration += 1
      let generation = columnMotionGeneration
      MainRunLoop.perform(after: delay) { [weak self] in
        MainActor.assumeIsolated {
          guard let self, generation == self.columnMotionGeneration else { return }
          self.probe("transcript column motion", "ended")
          self.textStyle.columnCeiling = nil
          self.cli.style.contentCeiling = nil
          self.holdWidths(.columnMotion, false)
        }
      }
    }
    static let holdsColumnMotion = holdsColumnMotion(in: .standard)
    static func holdsColumnMotion(in defaults: UserDefaults) -> Bool {
      defaults.string(forKey: "omnigent:transcript-column-motion") != "exact"
    }
  }
#endif
