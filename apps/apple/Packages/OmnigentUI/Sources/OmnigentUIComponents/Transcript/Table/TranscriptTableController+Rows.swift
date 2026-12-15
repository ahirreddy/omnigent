#if os(macOS)
  import AppKit

  extension TranscriptTableController {
    /// Puts a change into the table without animation; kept rows on screen show their new
    /// content and are measured now, in this pass.
    func apply(_ change: TranscriptTableChange) {
      textStyle.streaming.removeFinished(in: model)
      if change.orderChanged {
        // AppKit constrains a provisional viewport during insertion. Measure only where the
        // reader actually lands after their anchor is restored.
        let wasAdjusting = isAdjusting
        if change.inserted.lowerBound == 1, change.inserted.count > change.removed.count {
          isAdjusting = true
        }
        defer { isAdjusting = wasAdjusting }
        let deferredViewport = tableView.defersPrependViewport
        if canDeferPrependViewport(change) { tableView.defersPrependViewport = true }
        defer { tableView.defersPrependViewport = deferredViewport }
        withoutAnimation {
          tableView.beginUpdates()
          if !change.removed.isEmpty {
            tableView.removeRows(at: IndexSet(integersIn: change.removed), withAnimation: [])
          }
          if !change.inserted.isEmpty {
            tableView.insertRows(at: IndexSet(integersIn: change.inserted), withAnimation: [])
          }
          tableView.endUpdates()
          // Cache the model's inexpensive height estimates before restoring the reader. An
          // offscreen rect query during a scroll can otherwise shift already visible rows.
          if visiblePrependWindow(change) != nil {
            for row in change.inserted { _ = tableView.rect(ofRow: row) }
          }
        }
        if !change.removed.isEmpty { pool.keep { model.index(of: $0) != nil } }
        prefetchCursor = nil
      }
      showChanged(change.changed)
    }

    /// A visible retained page with no edits to message content can settle its row rectangles.
    private func visiblePrependWindow(_ change: TranscriptTableChange) -> NSWindow? {
      guard change.removed.isEmpty, change.inserted.lowerBound == 1, !change.inserted.isEmpty,
        change.changed.allSatisfy({ $0 == 0 || $0 == model.rows.count - 1 }),
        isShown, !tableView.isHiddenOrHasHiddenAncestor, let window = unsafe tableView.window,
        window.isVisible, !window.isMiniaturized
      else { return nil }
      return window
    }

    /// Keep the ordinary AppKit update when a row is focused or queried by accessibility.
    func canDeferPrependViewport(_ change: TranscriptTableChange) -> Bool {
      guard !isReadByAssistiveClient, let window = visiblePrependWindow(change) else {
        return false
      }
      guard let focused = window.firstResponder as? NSView else { return true }
      return focused !== tableView && !focused.isDescendant(of: tableView)
    }

    // MARK: Older history

    /// A completed read can publish its button before its older rows. At the top the clip
    /// cannot scroll farther back to compensate for a shorter header.
    func updateParkedHistoryHeight(
      previous: ConversationViewState?, anchor: ReadingAnchor?, change: inout TranscriptTableChange
    ) {
      let finishedRead = previous?.isLoadingHistory == true && state?.isLoadingHistory == false
      guard parkedHistoryHeight > 0 || finishedRead, let first = model.rows.header else { return }
      let changedFirstMessage = change.orderChanged && change.inserted.lowerBound <= 1
      if changedFirstMessage || !hasRows {
        if parkedHistoryHeight > 0 {
          parkedHistoryHeight = 0
          model.markStale([first.id])
          if !change.changed.contains(0) { change.changed.append(0) }
        }
      } else if finishedRead, isShown, !follow.follows,
        previous?.header.id == sessionID, anchor?.id == first.id,
        case .header(let header) = first.content, header.historyControl != nil
      {
        parkedHistoryHeight = tableView.rect(ofRow: 0).height
      }
    }

    func checkOlderHistory() {
      guard let state, state.hasMoreHistory else {
        historyPrefetch.requestedTop = nil
        return
      }
      guard isShown, !needsFraming, linkedMessageID() == nil, !state.isHydrating,
        !state.isLoadingHistory,
        actions.loadOlder != nil, !position.seeksTop
      else { return }
      let near = TranscriptHistoryPrefetch.needsPage(
        distanceToStart: clipView.bounds.minY + insets.top, viewportHeight: clipView.bounds.height)
      if historyPrefetch.shouldRead(nearStart: near, firstRow: state.rows.first?.id) {
        actions.loadOlder?()
      }
    }

    /// Explicit navigation can retry the same page after a failed read.
    func requestOlder() {
      guard let state, state.hasMoreHistory, !state.isLoadingHistory else { return }
      historyPrefetch.requestedTop = state.rows.first?.id
      actions.loadOlder?()
    }

    // MARK: Rows on screen

    func reportVisibleRows(force: Bool = false) {
      guard !model.rows.isEmpty, tableView.numberOfRows == model.rows.count else { return }
      let visible = NSRect(
        x: 0, y: clipView.bounds.minY + insets.top, width: model.width, height: visibleHeight)
      let rows = tableView.rows(in: visible)
      let range = rows.location..<(rows.location + rows.length)
      guard force || range != visibleRange else { return }
      visibleRange = range
      guard !awaitsVisibleReport else { return }
      awaitsVisibleReport = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.awaitsVisibleReport = false
          self.visibleRowsChanged(self.model.rowIndex, self.visibleRange)
        }
      }
    }

    /// The ids of the rows on screen, top to bottom.
    var visibleRowIDs: [String] {
      visibleRange.filter { model.ids.indices.contains($0) }.map { model.ids[$0] }
    }

    // MARK: Idle measuring

    /// Measures rows around the viewport while the reader is still, nearest first, a few
    /// milliseconds a pass, so the next scrolls find their heights known: out to
    /// ``prefetchReach`` viewports either way, and the nearest in cells kept for them, so they
    /// show without rendering again. It starts a while after rows change or the reader stops
    /// scrolling; the transcript's own moves leave it running.
    func schedulePrefetch() {
      prefetchGeneration += 1
      let generation = prefetchGeneration
      MainRunLoop.perform(after: Self.prefetchDelay) { [weak self] in
        MainActor.assumeIsolated { self?.prefetch(generation) }
      }
    }

    func prefetch(_ generation: Int) {
      guard generation == prefetchGeneration, isShown, !follow.isUserScrolling,
        model.width > 0, tableView.numberOfRows == model.rows.count
      else { return }
      var cursor = prefetchCursor ?? startingCursor()
      let shown = clipView.bounds
      let reach = shown.insetBy(dx: 0, dy: -shown.height * Self.prefetchReach)
      let kept = shown.insetBy(dx: 0, dy: -shown.height * Self.keptReach)
      let deadline = CACurrentMediaTime() + Self.prefetchBudget
      var noted = IndexSet()
      var awaited: [String] = []
      var awaitedAt: [Double] = []
      // Measures row `index` if it needs it: `.next` to go on, `.stop` once rows are out of
      // reach, `.wait` for an answer the prewarm is still laying out.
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
        // The reader is still. Prioritize answers nearest the viewport in either direction.
        focusPrewarms(at: Double(shown.midY), direction: 0)
        prewarmAnswers(in: kept)
        offerCLI(in: reach, around: shown.midY)
        prioritizeAwaited(awaited, at: awaitedAt)
      }
      prefetchCursor = cursor
      noteHeights(noted)
      guard cursor.above >= 0 || cursor.below < model.rows.count else { return }
      // An answer being laid out ahead is measured once it is, a moment later.
      MainRunLoop.perform(after: awaited.isEmpty ? 0 : Self.prewarmWait) { [weak self] in
        MainActor.assumeIsolated { self?.prefetch(generation) }
      }
    }

    /// Visits the row at one side of the idle measuring's cursor and moves that side on.
    /// - Returns: Whether it waits there for the prewarm.
    func step(
      _ position: inout Int, by delta: Int, end: Int, _ visit: (Int) -> PrefetchStep
    ) -> Bool {
      switch visit(position) {
      case .next:
        position += delta
        return false
      case .stop:
        position = end
        return false
      case .wait:
        return true
      }
    }

    /// What measuring a row while idle does next.
    enum PrefetchStep {
      case next
      case stop
      case wait
    }

    /// How often idle measuring looks again for an answer the prewarm is laying out, and how
    /// long it waits for one before laying it out itself.
    static let prewarmWait: TimeInterval = 0.03
    static let prewarmPatience: CFTimeInterval = 0.5

    /// The text of row `index` when it is an answer the prewarm lays out and its first run is
    /// not built yet: idle measuring leaves it to the prewarm rather than lay it out here, for
    /// a while.
    func answerLaidOutAhead(at index: Int) -> String? {
      if isCLI { return cliLaidOutAhead(at: index) }
      guard MessageTextPrewarm.isEnabled, MessageTextPrewarm.shared.hasContext,
        let message = textMessage(at: index), message.role == .answer,
        let run = message.runs.first, let style = textStyle.style
      else { return nil }
      let math = TranscriptTableTextCell.typesetMath(run.inlineMath, ramp: style.ramp)
      let key = MessageTextDocumentKey(
        text: message.markdown, piece: run.id, style: style, linked: [],
        math: math.keys.sorted())
      let id = model.rows[index].id
      let now = CACurrentMediaTime()
      guard MessageTextDocuments.shared.cached(key) == nil else {
        prewarmAwaited = nil
        return nil
      }
      if let awaited = prewarmAwaited, awaited.id == id {
        guard now - awaited.since < Self.prewarmPatience else { return nil }
      } else {
        prewarmAwaited = (id, now)
      }
      return message.markdown
    }

    // MARK: Cursor rects

    /// Pausing cursor rects is opt-in: enabling them after a scroll synchronously asks the
    /// window server which window is under the pointer.
    static let pausesCursorRects = pausesCursorRects(in: .standard)

    static func pausesCursorRects(in defaults: UserDefaults) -> Bool {
      defaults.string(forKey: "omnigent:transcript-cursor-rects") == "paused"
    }

    /// Pauses the window's cursor rects while the reader scrolls, or gives them back.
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

    /// Gives the window whose cursor rects a scroll paused them back, rebuilt: the scroll ended,
    /// or the transcript hid or left the window before it did.
    func resumeCursorRects() {
      guard let window = cursorRectsWindow else { return }
      cursorRectsWindow = nil
      window.enableCursorRects()
      window.resetCursorRects()
    }

    // MARK: Prewarm

    /// How many viewports past the measured lookahead a scroll lays answers out ahead.
    static let prewarmReach: CGFloat = 2

    /// A distant rect query can replace a page of AppKit height estimates and clamp the clip
    /// to the new bottom. Keep that temporary position out of the follow and history callbacks.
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

    /// AppKit can move the clip without asking it to constrain the proposed origin.
    func prewarmFromViewport() {
      let top = clipView.bounds.minY
      let height = clipView.bounds.height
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

    /// Request drawings nearest the reader first. Idle measurement can extend the window.
    func prewarmAnswers(in rect: NSRect, upward: Bool = false, scrolling: Bool = false) {
      if isCLI {
        prewarmCLI(in: rect, upward: upward)
        return
      }
      guard textStyle.isEnabled, MessageTextPrewarm.isEnabled, tableView.numberOfRows > 0 else {
        return
      }
      let range = tableView.rows(in: rect)
      let rows = range.location..<(range.location + range.length)
      if scrolling { prewarmed.move(to: rows, in: model) }
      let indexes = upward ? Array(rows.reversed()) : Array(rows)
      var answers: (texts: [String], positions: [Double]) = ([], [])
      var prompts: (texts: [String], positions: [Double]) = ([], [])
      var prepareGrid =
        scrolling && textStyle.defersTableFields && textStyle.usesNativeTableGrid
        && !textStyle.isLiveResizing
      for index in indexes where model.rows.indices.contains(index) {
        guard let message = prewarmMessage(at: index, prepareGrid: &prepareGrid),
          !message.runs.isEmpty
        else { continue }
        let position = Double(tableView.rect(ofRow: index).midY)
        switch message.role {
        case .answer:
          answers.texts.append(message.markdown)
          answers.positions.append(position)
        case .user:
          // A prompt beside an avatar lays out narrower than the prompts drawn ahead.
          guard message.avatar == nil else { continue }
          prompts.texts.append(message.markdown)
          prompts.positions.append(position)
        }
      }
      if scrolling { checkGridAtScrollStart = false }
      MessageTextPrewarm.shared.prioritize(answers.texts, at: answers.positions)
      MessageTextPrewarm.prompts.prioritize(prompts.texts, at: prompts.positions)
    }

    /// Opening can request text before scrolling enables detached table layout. Revisit
    /// those rows once for the first grid without asking the workers to redraw their text.
    private func prewarmMessage(at index: Int, prepareGrid: inout Bool)
      -> TranscriptTableTextMessage?
    {
      let id = model.rows[index].id
      let version = model.version(at: index)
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

    func startingCursor() -> (above: Int, below: Int) {
      let range = visibleRange.isEmpty ? (model.rows.count..<model.rows.count) : visibleRange
      return (range.lowerBound - 1, range.upperBound)
    }
  }
#endif
