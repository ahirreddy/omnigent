#if os(macOS)
  import AppKit

  extension TranscriptTableController {
    // MARK: Resizing

    /// The row under the middle of what the reader sees, and how far down that row the middle
    /// is. Resizing keeps that point in the middle as the rows above it reflow.
    struct MiddleAnchor: Equatable {
      var id: String
      /// 0 at the row's top, 1 at its bottom.
      var fraction: CGFloat
    }

    /// What lays the rows' text out at snapped widths until it ends.
    enum WidthHold: Hashable {
      /// The window is being resized live.
      case liveResize
      /// A split view column beside the transcript is sliding in or out (`columnMotionBegan()`).
      case columnMotion
    }

    /// Where a reader is kept through a change of the rows' width.
    enum WidthAnchor: Equatable {
      /// At the top, where no row lies above.
      case top
      case middle(MiddleAnchor)
    }

    /// The middle of the viewport the bars leave the rows, in the table's coordinates.
    var readingMiddle: CGFloat { clipView.bounds.minY + insets.top + visibleHeight / 2 }

    /// The row under ``readingMiddle`` and how far into it the middle is.
    func middleAnchor() -> MiddleAnchor? {
      guard !model.rows.isEmpty, tableView.numberOfRows == model.rows.count else { return nil }
      let middle = readingMiddle
      let row = tableView.row(at: NSPoint(x: 1, y: max(0, middle)))
      guard model.rows.indices.contains(row) else { return nil }
      let rect = tableView.rect(ofRow: row)
      guard rect.height > 0 else { return nil }
      return MiddleAnchor(id: model.rows[row].id, fraction: (middle - rect.minY) / rect.height)
    }

    /// Where the reader is now, for a width change to keep.
    func widthAnchor() -> WidthAnchor? {
      if clipView.bounds.minY <= minimumOffset + 0.5 { return .top }
      return middleAnchor().map(WidthAnchor.middle)
    }

    /// Puts `anchor`'s point of its row back under the middle. A move measures the rows it
    /// brings into view, which can move the row again, so it moves until the point stays.
    func restore(_ anchor: WidthAnchor?) {
      switch anchor {
      case .top:
        moveToTop()
      case .middle(let middle):
        probe("transcript restore", middle.id)
        measureAround(middle.id, centeredAt: middle.fraction)
        for _ in 0..<6 {
          guard let index = model.index(of: middle.id) else { return }
          let rect = tableView.rect(ofRow: index)
          let offset = rect.minY + middle.fraction * rect.height - insets.top - visibleHeight / 2
          guard abs(offset - clipView.bounds.minY) >= 0.5 else { return }
          move(to: offset)
          // Held at an end: nothing nearer to go to.
          if offset < minimumOffset || offset > maximumOffset { return }
        }
      case nil:
        break
      }
    }

    /// Measure the landing viewport. A tall answer can already cover either side of the anchor.
    func measureAround(_ id: String, centeredAt fraction: CGFloat? = nil) {
      guard let index = model.index(of: id) else { return }
      var noted = IndexSet()
      if model.needsMeasure(at: index), measureKeeping(index) { noted.insert(index) }
      let height = model.height(at: index)
      let above =
        fraction.map { visibleHeight / 2 + insets.top - $0 * height }
        ?? (visibleHeight - height)
      let below =
        fraction.map { visibleHeight / 2 + insets.bottom - (1 - $0) * height }
        ?? visibleHeight
      var remaining = above
      var row = index - 1
      while row >= 0, remaining > 0 {
        if model.needsMeasure(at: row), measureKeeping(row) { noted.insert(row) }
        remaining -= model.height(at: row)
        row -= 1
      }
      remaining = below
      row = index + 1
      while row < model.rows.count, remaining > 0 {
        if model.needsMeasure(at: row), measureKeeping(row) { noted.insert(row) }
        remaining -= model.height(at: row)
        row += 1
      }
      noteHeightsInPlace(noted)
    }

    /// The viewport is about to take `size`: a new width keeps the reader where they are now.
    func viewportWillResize(to size: NSSize) {
      guard isShown, !tableView.isSettingFrameSize, abs(size.width - clipView.bounds.width) >= 0.5
      else { return }
      resizeAnchor = resizeAnchor ?? widthAnchor()
    }

    /// The viewport changed size: rows take a new width, and a follower stays at the end. A
    /// hidden tab's rows keep the width they were shown at until it shows again.
    func viewportResized() {
      guard isShown else { return }
      if tableView.isSettingFrameSize, abs(clipView.bounds.width - model.width) >= 0.5 {
        // A row-height update can reveal or hide the scroller while AppKit is updating row spans.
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

    /// The window started or ended a live resize.
    func liveResizeChanged(_ isResizing: Bool) {
      holdWidths(.liveResize, isResizing)
    }

    /// Starts or ends `hold`. While one lasts, text lays out at snapped widths, so a drag or an
    /// animated column lays each message out every few points, not at each; once the last
    /// ends, the rows measured meanwhile are measured again at the exact width, those on screen
    /// now, unless every width they took laid them out as the exact one does.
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

    /// While reading history keep offscreen estimates stable. A follower needs the new total
    /// height immediately so the end stays pinned in the very first frame.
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
      // The frame that shows the new width has the rows' views where their new heights put
      // them, laid out at it.
      defer { placeRowViews() }
      if frameIfReady() { return }
      if follow.layoutGrew() { pinBottom() } else { restore(anchor) }
    }

    /// Lays rows out at the viewport's width.
    /// - Returns: Whether the width changed.
    @discardableResult
    func syncWidth() -> Bool {
      let width = clipView.bounds.width
      guard width > 0, model.setWidth(width) else { return false }
      column.width = width
      prefetchCursor = nil
      probe("transcript width", "\(width), \(follow)")
      return true
    }

    /// The tab hid or shows. Hidden, the transcript takes no width and measures nothing;
    /// shown, it takes the viewport's width in the pass that shows it, keeping the reader
    /// where it hid them.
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

    /// Records a geometry change for ``LoopProbe``, counted for this transcript alone. `detail`
    /// must hold nothing a conversation says: a loop's line reaches the unified log.
    func probe(_ name: String, _ detail: @autoclosure () -> String) {
      LoopProbe.record(name, tag: probeTag, detail())
    }

    /// Records rows the table was told changed height, in Debug builds, so a loop names them
    /// as the stack's row height probe does.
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
#endif
