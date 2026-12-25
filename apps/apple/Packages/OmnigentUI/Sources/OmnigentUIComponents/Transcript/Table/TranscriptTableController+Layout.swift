#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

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
        commands: textStyle.promptCommands, attachmentOnlyAnswers: textStyle.usesNativeTableGrid,
        awaitingPrompts: textStyle.usesNativeTableGrid)
      textMessages[row.id] = (version, message)
      return message
    }
    func cellKind(at index: Int) -> TranscriptTableCellKind {
      let row = model.rows[index]
      if cli.style.isEnabled, textStyle.usesNativeTableGrid {
        if case .footer(let footer) = row.content, footer.standaloneCLIWorking != nil {
          return .cliText(.footer)
        }
        if case .header(let header) = row.content, header.isCLI, header.plan != nil,
          header.superseded == nil, header.empty == nil
        {
          return .native(.header)
        }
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
      return row.usesNativeCell ? .native(row.kind) : .hosted(row.kind)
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
      case .cliText(let row):
        row == .footer
          ? TranscriptCLIWorkingCell(style: cli.style)
          : TranscriptTableCLICell(style: cli.style, expansions: cli.expansions)
      case .smartRouting, .sentMessage, .toolSummary, .native(.tools): makeToolHost(kind)
      case .systemNotice: MacSystemNoticeCell(style: textStyle, folds: folds)
      case .retry: MacRetryCell(style: textStyle)
      case .disclosure(let kind): MacActivityDisclosureCell(kind, style: textStyle, folds: folds)
      case .activityMarker: MacActivityMarkerCell(style: textStyle)
      case .native(.header):
        TranscriptTableHistoryCell(style: textStyle, cli: cli.style, folds: folds) { [weak self] in
          self?.requestOlder()
        }
      case .native(.footer): TranscriptWorkingFooterView(style: textStyle)
      case .native(.activity): MacAnsweredDecisionCell(style: textStyle, folds: folds)
      case .native(.worked): TranscriptTableFoldCell(style: textStyle, folds: folds)
      case .native: TranscriptTableSpacerCell()
      }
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
    @discardableResult func measure(_ index: Int, with cell: any TranscriptTableCell) -> Bool {
      guard model.width > 0 else { return false }
      showRow(at: index, in: cell)
      isMeasuring = true
      let height = measuredHeight(of: cell, at: index)
      isMeasuring = false
      if textStyle.isLiveResizing { measuredWhileResizing.insert(model.rows[index].id) }
      return record(height, at: index)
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
          || kind == .userMessage || kind == .activity || cell.kind?.isHosted == false,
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
      case .text, .cliText: measureAway(index)
      default: measureKeeping(index)
      }
    }
    func measureAway(_ index: Int) -> Bool {
      guard model.width > 0 else { return false }
      if let height = cliMeasuredHeight(at: index) { return record(height, at: index) }
      let kind = cellKind(at: index)
      if case .text = kind {
        if textStyle.streaming.message(for: model.rows[index], style: textStyle) != nil {
          return measureKeeping(index)
        }
        if let message = textMessage(at: index) {
          let needsLiveMeasure = message.split.pieces.contains { piece in
            guard case .block(let block) = piece.content else { return false }
            if case .table = block { return true }
            return MacMermaidCard.request(for: block, style: textStyle) != nil
              && folds.isExpanded(
                MacMermaidCard.sourceKey(rowID: message.row.id, piece: piece.id), isLive: false)
          }
          if needsLiveMeasure { return measureKeeping(index) }
          if let height = TranscriptTableTextCell.measuredHeight(
            of: message, style: textStyle, width: model.width, version: model.version(at: index),
            blockHeight: measuredBlockHeight, accessorySize: measuredAccessorySize)
          {
            return record(height, at: index)
          }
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
    func measuredAccessorySize(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat)
      -> CGSize
    {
      let renderer = TranscriptTableAccessoryRenderer(accessory, style: textStyle, width: width)
      let view = measuringAccessories[renderer] ?? renderer.make(style: textStyle)
      measuringAccessories[renderer] = view
      view.show(accessory, rowID: rowID, width: width)
      return view.idealSize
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
    func rowsNeedingMeasure(in rect: NSRect, upward: Bool = false) -> [Int] {
      let range = tableView.rows(in: rect)
      return range.length > 0
        ? rowsNeedingMeasure(in: range.location..<(range.location + range.length), upward: upward)
        : []
    }
    func syncTextStyle() {
      watchEnvironment()
      if let scale = unsafe scrollView.window?.backingScaleFactor
        ?? NSScreen.main?.backingScaleFactor
      {
        textStyleChanged(textStyle.setScale(scale))
      }
    }
    func watchEnvironment() {
      guard !awaitsEnvironment else { return }
      awaitsEnvironment = true
      withObservationTracking {
        _ = environment.values
      } onChange: { [weak self] in
        MainRunLoop.onMain { self?.environmentChanged() }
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
      return rect.height > 0
        ? MiddleAnchor(id: model.rows[row].id, fraction: (middle - rect.minY) / rect.height) : nil
    }
    func widthAnchor() -> WidthAnchor? {
      clipView.bounds.minY <= minimumOffset + 0.5 ? .top : middleAnchor().map(WidthAnchor.middle)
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
        MainRunLoop.onMain { [weak self] in self?.takeScrollbarResize() }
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
        if let cell = realizedCell(at: row), model.needsMeasure(at: row), measure(row, with: cell) {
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
      defer {
        placeRowViews()
        reportFooterViewport()
      }
      if frameIfReady() { return }
      if follow.layoutGrew() { pinBottom() } else { restore(anchor) }
    }
    @discardableResult func syncWidth() -> Bool {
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
    static let columnMotionQuiet: TimeInterval = 0.15
    static let columnMotionLimit: TimeInterval = 0.4
    static let holdsColumnMotion = holdsColumnMotion(in: .standard)
    static func holdsColumnMotion(in defaults: UserDefaults) -> Bool {
      defaults.string(forKey: "omnigent:transcript-column-motion") != "exact"
    }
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
                guard change.oldValue != change.newValue, !SidebarSlide.collapsesAtOnce(item) else {
                  return
                }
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
      if widthHolds.contains(.columnMotion) {
        scheduleColumnMotionEnd(after: Self.columnMotionQuiet)
      }
    }
    func heldTextDiffers(at width: CGFloat) -> Bool {
      isCLI
        ? cli.style.column(width: width) != cli.style.column(width: width, exact: true)
        : textStyle.metrics(width: width) != textStyle.exactMetrics(width: width)
    }
    private func scheduleColumnMotionEnd(after delay: TimeInterval) {
      columnMotionGeneration += 1
      let generation = columnMotionGeneration
      MainRunLoop.onMain(after: delay) { [weak self] in
        guard let self, generation == columnMotionGeneration else { return }
        probe("transcript column motion", "ended")
        (textStyle.columnCeiling, cli.style.contentCeiling) = (nil, nil)
        holdWidths(.columnMotion, false)
      }
    }
  }

  extension TranscriptTableController {
    enum PrefetchStep {
      case next
      case stop
      case wait
    }
    static let pausesCursorRects = pausesCursorRects(in: .standard)
    static func pausesCursorRects(in defaults: UserDefaults) -> Bool {
      defaults.string(forKey: "omnigent:transcript-cursor-rects") == "paused"
    }
    static let offerBudget: CFTimeInterval = 0.002
    func schedulePrefetch() {
      prefetchGeneration += 1
      let generation = prefetchGeneration
      MainRunLoop.onMain(after: Self.prefetchDelay) { [weak self] in self?.prefetch(generation) }
    }
    func prefetch(_ generation: Int) {
      guard generation == prefetchGeneration, isShown, !follow.isUserScrolling, model.width > 0,
        tableView.numberOfRows == model.rows.count
      else { return }
      var cursor = prefetchCursor ?? startingCursor()
      let shown = clipView.bounds
      let reach = shown.insetBy(dx: 0, dy: -shown.height * Self.prefetchReach)
      let kept = shown.insetBy(dx: 0, dy: -shown.height * Self.keptReach)
      let deadline = CACurrentMediaTime() + Self.prefetchBudget
      var noted = IndexSet()
      var awaited: [String] = []
      var awaitedAt: [Double] = []
      func visit(_ index: Int) -> PrefetchStep {
        let rect = tableView.rect(ofRow: index)
        guard rect.maxY >= reach.minY, rect.minY <= reach.maxY else { return .stop }
        guard model.needsMeasure(at: index) else { return .next }
        if let text = answerLaidOutAhead(at: index) {
          awaited.append(text)
          awaitedAt.append(Double(rect.midY))
          return .wait
        }
        let isNear = rect.maxY >= kept.minY && rect.minY <= kept.maxY
        if isNear ? measureKeeping(index) : measureAway(index) { noted.insert(index) }
        return .next
      }
      let count = model.rows.count
      var waits = false
      preservingReadingPosition {
        while CACurrentMediaTime() < deadline, !waits, cursor.above >= 0 || cursor.below < count {
          if cursor.below < count { waits = step(&cursor.below, by: 1, end: count, visit) }
          if !waits, cursor.above >= 0 { waits = step(&cursor.above, by: -1, end: -1, visit) }
        }
        focusPrewarms(at: Double(shown.midY), direction: 0)
        prewarmAnswers(in: kept)
        offerCLI(in: reach, around: shown.midY)
        prioritizeAwaited(awaited, at: awaitedAt)
      }
      prefetchCursor = cursor
      noteHeights(noted)
      guard cursor.above >= 0 || cursor.below < model.rows.count else { return }
      MainRunLoop.onMain(after: awaited.isEmpty ? 0 : Self.prewarmWait) { [weak self] in
        self?.prefetch(generation)
      }
    }
    func step(_ position: inout Int, by delta: Int, end: Int, _ visit: (Int) -> PrefetchStep)
      -> Bool
    {
      switch visit(position) {
      case .next:
        position += delta
        return false
      case .stop:
        position = end
        return false
      case .wait: return true
      }
    }
    func answerLaidOutAhead(at index: Int) -> String? {
      if isCLI { return cliLaidOutAhead(at: index) }
      guard MessageTextPrewarm.isEnabled, MessageTextPrewarm.shared.hasContext,
        let message = textMessage(at: index), message.role == .answer, let run = message.runs.first,
        let style = textStyle.style
      else { return nil }
      let math = TranscriptTableTextCell.typesetMath(run.inlineMath, ramp: style.ramp)
      let key = MessageTextDocumentKey(
        text: message.markdown, piece: run.id, style: style, linked: [], math: math.keys.sorted())
      guard MessageTextDocuments.shared.cached(key) == nil else {
        prewarmAwaited = nil
        return nil
      }
      let (id, now) = (model.rows[index].id, CACurrentMediaTime())
      if let awaited = prewarmAwaited, awaited.id == id {
        guard now - awaited.since < Self.prewarmPatience else { return nil }
      } else {
        prewarmAwaited = (id, now)
      }
      return message.markdown
    }
    func pauseCursorRects(_ paused: Bool) {
      guard paused else {
        resumeCursorRects()
        return
      }
      guard Self.pausesCursorRects, isShown, cursorRectsWindow == nil,
        let window = unsafe scrollView.window
      else { return }
      cursorRectsWindow = window
      window.disableCursorRects()
    }
    func resumeCursorRects() {
      guard let window = cursorRectsWindow else { return }
      cursorRectsWindow = nil
      window.enableCursorRects()
      window.resetCursorRects()
    }
    private func preservingReadingPosition(_ warm: () -> Void) {
      let wasAdjusting = isAdjusting
      isAdjusting = true
      defer { isAdjusting = wasAdjusting }
      let top = clipView.bounds.minY
      let anchor = readingAnchor()
      let oldHeight = tableView.frame.height
      warm()
      if tableView.frame.height != oldHeight, let anchor {
        move(to: top, keeping: anchor)
        prewarmTop = clipView.bounds.minY
      }
    }
    func prewarmFromViewport() {
      let (top, height) = (clipView.bounds.minY, clipView.bounds.height)
      guard top != prewarmTop, height > 0, model.width > 0, !model.rows.isEmpty else { return }
      let upward = prewarmTop.map { top < $0 } ?? true
      prewarmTop = top
      let edge = upward ? top : top + height
      let reach = height * (Self.lookahead + Self.prewarmReach)
      preservingReadingPosition {
        focusPrewarms(at: Double(edge), direction: upward ? -1 : 1)
        prewarmAnswers(
          in: NSRect(x: 0, y: upward ? edge - reach : edge, width: model.width, height: reach),
          upward: upward, scrolling: true)
      }
    }
    func prewarmAnswers(in rect: NSRect, upward: Bool = false, scrolling: Bool = false) {
      if isCLI {
        prewarmCLI(in: rect, upward: upward)
        return
      }
      guard textStyle.isEnabled, MessageTextPrewarm.isEnabled, tableView.numberOfRows > 0 else {
        return
      }
      let range = tableView.rows(in: rect)
      var prepareGrid =
        scrolling && textStyle.defersTableFields && textStyle.usesNativeTableGrid
        && !textStyle.isLiveResizing
      let (answers, prompts) = prewarmBuckets(
        in: range.location..<(range.location + range.length), upward: upward, scrolling: scrolling,
        message: { index in
          guard let message = prewarmMessage(at: index, prepareGrid: &prepareGrid),
            !message.runs.isEmpty, message.role == .answer || message.avatar == nil
          else { return nil }
          return message
        }, position: { Double(tableView.rect(ofRow: $0).midY) })
      if scrolling { checkGridAtScrollStart = false }
      MessageTextPrewarm.shared.prioritize(answers.texts, at: answers.positions)
      MessageTextPrewarm.prompts.prioritize(prompts.texts, at: prompts.positions)
    }
    private func prewarmMessage(at index: Int, prepareGrid: inout Bool)
      -> TranscriptTableTextMessage?
    {
      let (id, version) = (model.rows[index].id, model.version(at: index))
      let needsText = prewarmed[id] != version
      guard needsText || (checkGridAtScrollStart && prepareGrid),
        let message = textMessage(at: index)
      else { return nil }
      if prepareGrid, pool.parkedCell(for: id) == nil, realizedCell(at: index) == nil,
        TranscriptTableGridView.prepare(message, style: textStyle, width: model.width)
      {
        prepareGrid = false
      }
      guard needsText else { return nil }
      prewarmed[id] = version
      return message
    }
    func cliText(at index: Int) -> TranscriptTableCLIText? {
      guard isCLI, cli.style.isEnabled else { return nil }
      let (row, version, opened) = (
        model.rows[index], model.version(at: index), cli.expansions.serial
      )
      if let known = cli.texts[row.id], known.version == version, known.opened == opened {
        return known.text
      }
      let text = cli.style.text.flatMap {
        TranscriptTableCLIText.make(
          row, rendering: cli.style.rendering, palette: $0.palette, expansions: cli.expansions)
      }
      cli.texts[row.id] = TranscriptTableCLIState.Known(
        version: version, opened: opened, text: text)
      return text
    }
    func cliMeasuredHeight(at index: Int) -> CGFloat? {
      cliText(at: index).flatMap {
        TranscriptTableCLICell.measuredHeight(of: $0, style: cli.style, width: model.width)
      }
    }
    func prewarmCLI(in rect: NSRect, upward: Bool) {
      guard cli.style.isEnabled, tableView.numberOfRows > 0 else { return }
      let range = tableView.rows(in: rect)
      guard range.length > 0 else { return }
      var indexes = Array(range.location..<(range.location + range.length))
      if upward { indexes.reverse() }
      var (specs, positions): ([CLITextSpec], [Double]) = ([], [])
      for index in indexes where model.rows.indices.contains(index) {
        let (id, version) = (model.rows[index].id, model.version(at: index))
        guard cli.prewarmed[id] != version, let text = cliText(at: index) else { continue }
        cli.prewarmed[id] = version
        specs.append(text.spec)
        positions.append(Double(tableView.rect(ofRow: index).midY))
      }
      CLITextPrewarm.shared.prioritize(specs, at: positions)
    }
    func offerCLI(in rect: NSRect, around position: CGFloat) {
      guard isCLI, cli.style.isEnabled, CLITextPrewarm.shared.context != nil,
        tableView.numberOfRows > 0
      else { return }
      let range = tableView.rows(in: rect)
      guard range.length > 0 else { return }
      let center = max(range.location, tableView.row(at: NSPoint(x: 1, y: position)))
      let indexes = (range.location..<(range.location + range.length)).sorted {
        abs($0 - center) < abs($1 - center)
      }
      let width = cli.style.column(width: model.width).width
      let deadline = CACurrentMediaTime() + Self.offerBudget
      var specs: [CLITextSpec] = []
      for index in indexes where model.rows.indices.contains(index) {
        guard CACurrentMediaTime() < deadline else { break }
        let (id, version) = (model.rows[index].id, model.version(at: index))
        guard cli.offered[id] != version else { continue }
        cli.offered[id] = version
        guard let text = cliText(at: index),
          cli.style.builtDocument(for: text.spec, width: width) == nil
        else { continue }
        specs.append(text.spec)
      }
      CLITextPrewarm.shared.offer(specs)
    }
    func cliLaidOutAhead(at index: Int) -> String? {
      guard let context = CLITextPrewarm.shared.context, let text = cliText(at: index) else {
        return nil
      }
      let column = cli.style.column(width: model.width)
      guard context.width == column.width,
        cli.style.builtDocument(for: text.spec, width: column.width) == nil
      else {
        cli.awaited = nil
        return nil
      }
      let (id, now) = (model.rows[index].id, CACurrentMediaTime())
      if let awaited = cli.awaited, awaited.id == id {
        guard now - awaited.since < Self.prewarmPatience else { return nil }
      } else {
        cli.awaited = (id, now)
      }
      cli.awaitedSpecs[text.spec.key] = text.spec
      return text.spec.key
    }
    func focusPrewarms(at position: Double, direction: Int) {
      for prewarm in [MessageTextPrewarm.shared, .prompts] {
        prewarm.focus(at: position, direction: direction)
      }
      CLITextPrewarm.shared.focus(at: position, direction: direction)
    }
    func prioritizeAwaited(_ texts: [String], at positions: [Double]) {
      guard isCLI else {
        MessageTextPrewarm.shared.prioritize(texts, at: positions)
        return
      }
      var (specs, places): ([CLITextSpec], [Double]) = ([], [])
      for (key, position) in zip(texts, positions) {
        guard let spec = cli.awaitedSpecs[key] else { continue }
        specs.append(spec)
        places.append(position)
      }
      cli.awaitedSpecs = [:]
      CLITextPrewarm.shared.prioritize(specs, at: places)
    }
  }

  @MainActor final class TranscriptTableCLIState {
    let style: TranscriptTableCLIStyle
    let expansions = CLIWorkExpansions()
    var texts: [String: Known] = [:]
    struct Known {
      var version: Int
      var opened: Int
      var text: TranscriptTableCLIText?
    }
    var prewarmed: [String: Int] = [:]
    var offered: [String: Int] = [:]
    var awaited: (id: String, since: CFTimeInterval)?
    var awaitedSpecs: [String: CLITextSpec] = [:]
    init(environment: TranscriptTableEnvironment, textStyle: TranscriptTableTextStyle) {
      style = TranscriptTableCLIStyle(environment: environment, textStyle: textStyle)
    }
    func forget() { (texts, prewarmed, offered) = ([:], [:], [:]) }
  }
#endif
