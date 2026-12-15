#if os(macOS)
  import AppKit
  import Observation

  extension TranscriptTableController {
    // MARK: Cells

    /// The row's text-cell message, cached by content version and disclosure state.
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

    /// The kind of cell row `index` shows in.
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
      // Tool headers use the fitted row layout for custom text sizes and right-to-left text.
      if row.kind == .tools, environment.values != nil, !textStyle.usesNativeTableGrid {
        return .hosted(row.kind)
      }
      if row.kind == .tools {
        return row.nativeToolKind ?? .hosted(.tools)
      }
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

    /// A cell for row `index` that the table keeps: from the pool, else a new one.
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

    /// The cell showing row `index` in the table, if the row is laid out.
    func realizedCell(at index: Int) -> (any TranscriptTableCell)? {
      guard model.rows.indices.contains(index), index < tableView.numberOfRows else { return nil }
      return tableView.view(atColumn: 0, row: index, makeIfNecessary: false)
        as? any TranscriptTableCell
    }

    // MARK: Measuring

    func measuredHeight(of cell: any TranscriptTableCell, at index: Int) -> CGFloat {
      let height = cell.idealHeight
      if index == 0, parkedHistoryHeight > 0, cell is TranscriptTableHistoryCell,
        case .header(let header) = model.rows[index].content, header.plan == nil
      {
        return max(height, parkedHistoryHeight)
      }
      return height
    }

    /// The table may ask for the same cell after scrolling it out of view and back.
    func showRow(at index: Int, in cell: any TranscriptTableCell) {
      #if DEBUG
        let previous = cell.shown
      #endif
      cell.show(model.rows[index], version: model.version(at: index), width: model.width)
      #if DEBUG
        if cell.shown != previous { _ = cell.countsRenders("row") }
      #endif
    }

    /// Shows row at `index` in `cell` and records its measured height.
    /// - Returns: Whether the table has another height for it.
    @discardableResult
    func measure(_ index: Int, with cell: any TranscriptTableCell) -> Bool {
      // Before the viewport has a width there is nothing to measure at.
      guard model.width > 0 else { return false }
      showRow(at: index, in: cell)
      isMeasuring = true
      let height = measuredHeight(of: cell, at: index)
      isMeasuring = false
      measurements += 1
      if textStyle.isLiveResizing { measuredWhileResizing.insert(model.rows[index].id) }
      return model.record(height, at: index)
    }

    /// Measures the visible cell or parks a reusable cell under this row’s ID.
    func measureKeeping(_ index: Int) -> Bool {
      if let cell = realizedCell(at: index), cell.kind == cellKind(at: index) {
        return measure(index, with: cell)
      }
      let cell = keptCell(at: index)
      let changed = measure(index, with: cell)
      pool.park(cell)
      return changed
    }

    /// Remeasure visible rows and replace their cells when content needs a different renderer.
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

    /// A distant history spinner can keep its last height until lookahead reaches it.
    private var shouldMeasureHeaderNow: Bool {
      guard !isReadByAssistiveClient, visibleHeight > 0,
        case .header(let header) = model.rows[0].content, header.historyControl != nil
      else { return true }
      return clipView.bounds.minY + insets.top <= model.height(at: 0) + visibleHeight
    }

    /// Measure text from its runs and keep the measured grid cell for first display.
    func measureAhead(_ index: Int) -> Bool {
      switch cellKind(at: index) {
      case .text, .cliText: return measureAway(index)
      default: return measureKeeping(index)
      }
    }

    /// Distant rows share measuring cells unless the row can reuse a grid or measured text.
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
          blockHeight: measuredBlockHeight,
          accessorySize: measuredAccessorySize)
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

    /// Measures a block at `width` in a reusable offscreen view.
    func measuredBlockHeight(_ block: MarkdownBlock, piece: Int, width: CGFloat) -> CGFloat {
      let view = measuringBlock ?? TranscriptTableBlockView.make(environment: environment)
      measuringBlock = view
      view.show(block, piece: piece, width: width)
      return view.idealHeight
    }

    /// Measures a message accessory at `width` with its renderer’s reusable view.
    func measuredAccessorySize(
      _ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat
    ) -> CGSize {
      let renderer = TranscriptTableAccessoryRenderer(accessory, style: textStyle, width: width)
      let view = measuringAccessories[renderer] ?? renderer.make(style: textStyle)
      measuringAccessories[renderer] = view
      view.show(accessory, rowID: rowID, width: width)
      return view.idealSize
    }

    /// Preserves the top reading anchor, or the bottom when following, as row heights change.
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

    /// Place visible rows immediately after height changes. AppKit would otherwise move them
    /// one frame later.
    func placeRowViews() {
      tableView.enumerateAvailableRowViews { rowView, row in
        let rect = tableView.rect(ofRow: row)
        if rowView.frame != rect { rowView.frame = rect }
        rowView.layoutSubtreeIfNeeded()
      }
    }

    /// A cell's content changed size by itself: measured again on the next pass.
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

    /// The rows of `rect` that need measuring, top to bottom, or bottom to top for `upward`.
    func rowsNeedingMeasure(in rect: NSRect, upward: Bool = false) -> [Int] {
      let range = tableView.rows(in: rect)
      guard range.length > 0 else { return [] }
      let rows = (range.location..<(range.location + range.length)).filter {
        model.rows.indices.contains($0) && model.needsMeasure(at: $0)
      }
      return upward ? rows.reversed() : rows
    }

    // MARK: Text style

    /// Follows the environment and the window's scale for the text cells.
    func syncTextStyle() {
      watchEnvironment()
      let scale = unsafe scrollView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor
      if let scale { textStyleChanged(textStyle.setScale(scale)) }
    }

    /// Follows the transcript's environment: a new text style lays the text cells out again.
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

    /// Reevaluate the renderer and measure visible rows after a text style change.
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
#endif
