#if os(iOS)
  import Observation
  import OmnigentPlatform
  import UIKit

  extension TranscriptCollectionTextStyle {
    /// A row with native controls mounts its text during measurement, so a size alone
    /// would still make it draw on the main thread. Hosted rows never need a bitmap.
    func readyToMeasure(_ message: TranscriptTableTextMessage, width: CGFloat) -> Bool {
      guard let key = documentKey(for: message),
        let document = MessageTextDocuments.shared.cached(key)
      else { return false }
      let textWidth = textWidth(of: message, width: width)
      guard MessageTextSizes.shared.size(document: document.serial, width: textWidth) != nil
      else { return false }
      if message.usesDrawingHeight || !canDraw(document, width: textWidth) { return true }
      return MessageTextRasters.shared.contains(rasterKey(for: document, width: textWidth))
    }

    /// Prompts prewarm at a single width. An avatar can narrow the bubble on smaller screens.
    func canPrewarm(_ message: TranscriptTableTextMessage, width: CGFloat) -> Bool {
      guard message.canPrewarmDrawing else { return false }
      guard message.avatar != nil else { return true }
      let metrics = metrics(width: width)
      return metrics.promptWidth(layoutWidth)
        == message.textWidth(metrics, layoutWidth: layoutWidth)
    }
  }

  extension TranscriptCollectionController {
    // MARK: Text rows

    /// The message for a text cell, or nil for a row composed from native views.
    func textMessage(at index: Int) -> TranscriptTableTextMessage? {
      guard model.rows.indices.contains(index) else { return nil }
      return textStyle.message(for: model.rows[index], version: model.version(at: index))
    }

    /// The kind of view row `index` shows in.
    func cellKind(at index: Int) -> TranscriptTableCellKind {
      let row = model.rows[index]
      if textStyle.cliMessage(row, version: model.version(at: index)) != nil {
        return .cliText(row.kind)
      }
      if row.kind == .cliFooter, textStyle.cli != nil { return .native(.cliFooter) }
      if case .header(let header) = row.content, header.usesNativeCollectionHeader {
        return .native(.header)
      }
      if case .footer(let footer) = row.content, footer.usesNativeWorkingLine {
        return .native(.footer)
      }
      if case .segment(let entry) = row.content, case .worked = entry.segment {
        return .native(.worked)
      }
      if row.systemNotice != nil { return .native(.activity) }
      if row.sideQuestion != nil { return .text(.activity) }
      if let kind = row.nativeToolKind { return kind }
      guard let message = textMessage(at: index) else { return .hosted(row.kind) }
      return message.collectionImage == nil ? .text(row.kind) : .native(.answer)
    }

    func makeTextRow(_ kind: TranscriptTableRowKind) -> any TranscriptCollectionRowView {
      guard kind == .activity else { return makeTextView() }
      let view = TranscriptCollectionSideQuestion(style: textStyle)
      view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
      return view
    }

    func makeTextView() -> TranscriptCollectionTextView {
      textViewsMade += 1
      let view = TranscriptCollectionTextView(style: textStyle)
      view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
      view.drawingLanded = { [weak self] in self?.drawingLanded($0) }
      view.cannotDraw = { [weak self] in self?.textCannotDraw(rowID: $0) }
      view.redrawPosition = { [weak self] in self?.redrawPosition(ofRow: $0) }
      return view
    }

    /// Where row `id`'s middle is in the content, for a drawing of its run at a new width,
    /// which the prewarm then leaves to that drawing.
    func redrawPosition(ofRow id: String) -> Double? {
      guard let index = model.index(of: id), index < offsets.count else { return nil }
      prewarmed[id] = model.version(at: index)
      return Double(frame(ofRow: index).midY)
    }

    /// Tells the drawing of runs at a new width where the reader is: the nearest go first.
    func focusRedraws() {
      guard textStyle.isEnabled else { return }
      let middle = collectionView.contentOffset.y + insets.top + visibleHeight / 2
      textStyle.redraws.focus(at: Double(middle))
    }

    /// Measure from a text run without creating a view. Oversized rows use the block layout.
    /// - Parameters:
    ///   - index: The row.
    ///   - message: The message it shows.
    ///   - draws: The row is about to show: a run not laid out yet is drawn now.
    /// - Returns: The height, or nil to measure in the caller's block view.
    func textHeight(_ index: Int, _ message: TranscriptTableTextMessage, draws: Bool) -> CGFloat? {
      guard
        let height = textStyle.measuredHeight(of: message, width: model.width, draws: draws)
      else {
        textStyle.keepHosted(model.rows[index].id, version: model.version(at: index))
        return nil
      }
      return height
    }

    /// A text row found it can't draw row `rowID`'s text: the row's cell shows it hosted.
    func textCannotDraw(rowID: String) {
      guard !isConfiguring, let index = model.index(of: rowID) else { return }
      reconfigureRealized(index)
    }

    /// Gives the cell showing row `index`, if one does, the view for the row's kind now, and
    /// lays out its height.
    func reconfigureRealized(_ index: Int) {
      guard index < itemCount,
        let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0))
          as? TranscriptCollectionCell
      else { return }
      configure(cell, at: index)
      noteNextPass(index)
    }

    /// How often idle measuring looks again for messages the prewarm is building, once only
    /// they are left, and how long it leaves one to the prewarm before building it itself.
    static let prewarmWait: TimeInterval = 0.03
    static let prewarmPatience: CFTimeInterval = 0.5

    /// Let background work finish before measuring. Rows with controls need their drawing
    /// even outside the viewport because they mount the run to measure the rest.
    func awaitsPrewarm(_ index: Int, near: Bool = false) -> Bool {
      guard let message = textMessage(at: index), textStyle.hasPrewarms,
        textStyle.canPrewarm(message, width: model.width),
        message.split.cited.isEmpty
      else { return false }
      let requestsDrawing = near || !message.usesDrawingHeight
      let ready =
        requestsDrawing
        ? textStyle.readyToMeasure(message, width: model.width) : textStyle.isBuilt(message)
      if ready { return false }
      let id = model.rows[index].id
      let now = CACurrentMediaTime()
      if let since = prewarmDeferred[id] { return now - since < Self.prewarmPatience }
      prewarmDeferred[id] = now
      if requestsDrawing {
        let rect = frame(ofRow: index)
        prewarmTexts(from: rect.minY, to: rect.maxY)
      }
      return true
    }

    /// Whether the lookahead leaves row `index` to the prewarm: a message drawn as text that
    /// the prewarm builds and draws off the main thread and hasn't laid out at the width yet.
    /// It is asked for, if it wasn't, and measured once it scrolls into view, by when its
    /// drawing has likely landed, rather than drawn on the main thread before it shows.
    func leavesToPrewarm(_ index: Int) -> Bool {
      guard let message = textMessage(at: index), textStyle.hasPrewarms,
        textStyle.canPrewarm(message, width: model.width),
        message.split.cited.isEmpty, !textStyle.readyToMeasure(message, width: model.width)
      else { return false }
      let rect = frame(ofRow: index)
      prewarmTexts(from: rect.minY, to: rect.maxY)
      return true
    }

    // MARK: Text style

    /// When styles change, reselect each row’s renderer and refresh the visible cells.
    func syncTextStyle(_ values: NativeViewContext, wrapsCode: Bool) {
      let previousCLI = textStyle.cli
      let wasEnabled = textStyle.isEnabled
      let imageGeneration = textStyle.images.generation
      let previews = textStyle.images.previews
      let wasWrapped = textStyle.wrapsCode
      guard textStyle.refresh(from: values, wrapsCode: wrapsCode) else { return }
      prewarmed = TranscriptPrewarmWindow()
      textStyle.notePrewarms(width: model.width)
      if textStyle.isEnabled != wasEnabled || textStyle.wrapsCode != wasWrapped
        || previousCLI != textStyle.cli || imageGeneration != textStyle.images.generation
        || previews !== textStyle.images.previews
      {
        textKindsChanged = true
      }
      guard !awaitsTextStyle else { return }
      awaitsTextStyle = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.textStyleChanged() }
      }
    }

    func textStyleChanged() {
      awaitsTextStyle = false
      let kindsChanged = textKindsChanged
      textKindsChanged = false
      guard itemCount == model.rows.count, model.width > 0 else { return }
      let anchor = readingAnchor()
      // Rows that change kind may take another height; those on screen are measured now.
      if kindsChanged { model.invalidateHeights() }
      var noted = IndexSet()
      for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
        guard let index = collectionView.indexPath(for: cell)?.item,
          model.rows.indices.contains(index)
        else { continue }
        if cell.host?.kind != cellKind(at: index) {
          configure(cell, at: index)
          noted.insert(index)
        } else if let host = cell.host, host.kind?.isHosted == false, measure(index, with: host) {
          noted.insert(index)
        }
      }
      if kindsChanged {
        measureShownRows()
        rebuildOffsets()
        schedulePrefetch()
        // Every row took its kind's height: a follower stays at the end, a reader on their row.
        if follow.layoutGrew() { pinBottom() } else { restore(anchor, proportionally: true) }
        return
      }
      noteHeights(noted)
    }

    // MARK: Prewarm

    /// How many viewports past the measured lookahead a scroll builds and draws messages ahead.
    static let prewarmReach: CGFloat = 2

    /// Hands the settled messages from `minY` to `maxY` that text rows draw to the prewarms,
    /// nearest the reader first. When a row comes back, its drawing may have been evicted.
    func prewarmTexts(
      from minY: CGFloat, to maxY: CGFloat, upward: Bool = false, scrolling: Bool = false
    ) {
      guard textStyle.isEnabled, offsets.count == model.rows.count, minY < maxY else { return }
      let range = offsets.rows(from: minY, to: maxY)
      if scrolling { prewarmed.move(to: range, in: model) }
      var indexes = Array(range)
      if upward { indexes.reverse() }
      var answers: (texts: [String], positions: [Double]) = ([], [])
      var prompts: (texts: [String], positions: [Double]) = ([], [])
      for index in indexes where model.rows.indices.contains(index) {
        let id = model.rows[index].id
        let version = model.version(at: index)
        guard prewarmed[id] != version, let message = textMessage(at: index),
          textStyle.canPrewarm(message, width: model.width)
        else { continue }
        prewarmed[id] = version
        let position = Double(frame(ofRow: index).midY)
        switch message.role {
        case .answer:
          answers.texts.append(message.markdown)
          answers.positions.append(position)
        case .user:
          prompts.texts.append(message.markdown)
          prompts.positions.append(position)
        }
      }
      MessageTextRunPrewarm.answers.prioritize(answers.texts, at: answers.positions)
      MessageTextRunPrewarm.prompts.prioritize(prompts.texts, at: prompts.positions)
    }

    /// Use a light scroll pass to recover a recycled row or lay out its grid, never both.
    func prepareNextTable(above: Bool, until deadline: CFTimeInterval) {
      guard !isAdjusting, isShown, textStyle.isEnabled, itemCount == model.rows.count,
        offsets.count == itemCount, CACurrentMediaTime() < deadline
      else { return }
      let shown = collectionView.bounds
      let reach = shown.height * Self.lookahead
      let start = above ? shown.minY - reach : shown.maxY
      let rows = offsets.rows(from: start, to: start + reach)
      for distance in 0..<rows.count {
        let index = above ? rows.upperBound - 1 - distance : rows.lowerBound + distance
        guard CACurrentMediaTime() < deadline else { return }
        guard model.rows[index].kind == .answer, !model.needsMeasure(at: index),
          !frame(ofRow: index).intersects(shown),
          let message = textMessage(at: index), message.split.separatesTable,
          message.tableForLookahead != nil
        else { continue }
        let row = model.rows[index]
        if pool.parkedCell(for: row.id) != nil {
          guard let grid = pendingTable(at: index) else { continue }
          grid.layoutIfNeeded()
        } else {
          guard message.split.cited.isEmpty, realizedHost(at: index) == nil,
            textStyle.readyToMeasure(message, width: model.width),
            cellKind(at: index) == .text(.answer), CACurrentMediaTime() < deadline
          else { continue }
          let host = keptView(at: index)
          host.show(row, version: model.version(at: index), width: model.width)
          pool.park(host)
        }
        return
      }
    }

    private func pendingTable(at index: Int) -> TranscriptCollectionFigures? {
      guard
        let view = pool.parkedCell(for: model.rows[index].id) as? TranscriptCollectionTextView,
        view.message?.split.separatesTable == true, let figures = view.figures,
        figures.height <= collectionView.bounds.height, figures.layer.needsLayout()
      else { return nil }
      return figures
    }

    /// Once nearby heights have settled, mount small grids in the remaining idle time.
    func prepareParkedTables(in area: CGRect, until deadline: CFTimeInterval) -> Bool {
      for index in offsets.rows(from: area.minY, to: area.maxY) {
        guard let figures = pendingTable(at: index) else { continue }
        guard CACurrentMediaTime() < deadline else { return false }
        figures.layoutIfNeeded()
      }
      return true
    }

    /// The reader is still: the messages within ``keptReach`` viewports either way build and
    /// draw first, nearest the viewport first.
    func prewarmAroundViewport() {
      guard textStyle.isEnabled else { return }
      let shown = collectionView.bounds
      let kept = shown.insetBy(dx: 0, dy: -shown.height * Self.keptReach)
      focusPrewarms(at: shown.midY, direction: 0)
      prewarmTexts(from: kept.minY, to: kept.maxY)
    }

    /// Tells the prewarms where the reader is and which way they scroll.
    func focusPrewarms(at position: CGFloat, direction: Int) {
      guard textStyle.isEnabled else { return }
      for prewarm in [MessageTextRunPrewarm.answers, .prompts] {
        prewarm.focus(at: Double(position), direction: direction)
      }
    }

    /// Asks for the messages a scroll reaches next: past the viewport's edge it moves toward,
    /// through the lookahead and ``prewarmReach`` viewports more.
    func prewarmAhead(top: CGFloat, height: CGFloat, upward: Bool) {
      guard textStyle.isEnabled else { return }
      let reach = height * (Self.lookahead + Self.prewarmReach)
      focusPrewarms(at: upward ? top : top + height, direction: upward ? -1 : 1)
      if upward {
        prewarmTexts(from: top - reach, to: top, upward: true, scrolling: true)
      } else {
        prewarmTexts(from: top + height, to: top + height + reach, scrolling: true)
      }
    }

    // MARK: Flash

    /// Tint a visible text row while a linked message is highlighted.
    func watchFlash() {
      guard !awaitsFlash, let focus = environment.values?.transcriptFocus else { return }
      awaitsFlash = true
      let flashed = withObservationTracking {
        focus.flashedRowID
      } onChange: { [weak self] in
        MainRunLoop.perform {
          MainActor.assumeIsolated {
            self?.awaitsFlash = false
            self?.watchFlash()
          }
        }
      }
      for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
        (cell.host as? any TranscriptCollectionFlashRow)?.showFlash(flashed)
      }
    }
  }
#endif
