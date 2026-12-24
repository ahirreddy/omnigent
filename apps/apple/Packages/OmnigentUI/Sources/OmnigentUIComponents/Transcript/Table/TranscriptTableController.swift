#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore

  /// The transcript’s AppKit table reuses cells and caches measured heights by row, version
  /// and width. Until measured, a row uses its estimated height.
  @MainActor
  final class TranscriptTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// Where a shown row lands.
    enum Placement {
      case top
      case center
    }

    /// The row under the viewport's top and how far into it the top is.
    struct ReadingAnchor: Equatable {
      var id: String
      var offset: CGFloat
    }

    /// How close to the end counts as at the bottom.
    static let bottomReach: CGFloat = Theme.Spacing.extraLarge + 16
    /// Of a viewport, how far ahead of a scroll rows are measured before they show.
    static let lookahead: CGFloat = 0.75
    /// The main thread time one scroll frame may spend measuring rows not yet in view.
    static let lookaheadBudget: CFTimeInterval = 0.003
    /// The main thread time one idle pass may spend measuring rows away from the viewport.
    static let prefetchBudget: CFTimeInterval = 0.004
    /// How many viewports above and below idle measuring reaches.
    static let prefetchReach: CGFloat = 5
    /// How many viewports away idle measuring keeps the cells it measured in.
    static let keptReach: CGFloat = 1.5
    /// How long after the last move idle measuring starts.
    static let prefetchDelay: TimeInterval = 0.3
    /// How long after its last step a wheel scroll counts as ended.
    static let wheelEnd: TimeInterval = 0.2

    /// Build the scroll view and table on first use.
    private(set) lazy var scrollView = makeScrollView()
    private(set) lazy var tableView = TranscriptTableNSView()
    let environment = TranscriptTableEnvironment()
    lazy var clipView = TranscriptTableClipView()
    lazy var column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("transcript"))
    var model = TranscriptTableModel()
    var pool = TranscriptTableCellPool<any TranscriptTableCell>()
    /// One cell per kind measures rows away from the viewport, whose cells are not kept.
    var measuringCells: [TranscriptTableCellKind: any TranscriptTableCell] = [:]
    /// Reuses one block view to measure Markdown blocks outside the viewport.
    var measuringBlock: TranscriptTableBlockView?
    /// Offscreen message accessories share one measuring view per renderer.
    var measuringAccessories:
      [TranscriptTableAccessoryRenderer: any TranscriptTableAccessorySurface] = [:]
    /// The style settled messages draw in as text cells.
    lazy var textStyle = TranscriptTableTextStyle(environment: environment)
    /// Each content version records a message or nil when it needs another cell type.
    var textMessages: [String: (version: Int, message: TranscriptTableTextMessage?)] = [:]
    var prewarmed = TranscriptPrewarmWindow()
    var checkGridAtScrollStart = false
    var prewarmTop: CGFloat?
    /// The CLI rows drawn as text cells.
    lazy var cli = TranscriptTableCLIState(environment: environment, textStyle: textStyle)
    /// The Worked folds and long prompts the reader opened or closed, in ``disclosures``.
    lazy var folds = TranscriptTableFolds(disclosures: disclosures)
    var awaitsEnvironment = false
    /// Follows VoiceOver turning on or off, which shows or hides the text cells' actions.
    var voiceOverWatch: NSKeyValueObservation?
    /// Follows the window's linked-message flash for the text cells (``watchFlash()``).
    var awaitsFlash = false

    /// The follow rules (``TranscriptFollow``).
    var follow = TranscriptFollow() {
      didSet { if follow.pill != oldValue.pill { schedulePill() } }
    }
    /// Defers pill changes to the run loop so updating rows cannot reenter the transcript.
    var showPill: (TranscriptFollow.Pill) -> Void = { _ in }
    /// The row ids in order and those on screen, when the rows on screen change; called back
    /// at the run loop.
    var visibleRowsChanged: (TranscriptRowIndex, Range<Int>) -> Void = { _, _ in }
    var awaitsPill = false
    var awaitsVisibleReport = false

    var state: ConversationViewState?
    var actions = ConversationActions()
    var isCLI = false
    var insets = NSEdgeInsets()
    var sessionID: String?
    var needsFraming = false
    var pendingShow: (id: String, placement: Placement)?
    var historyPrefetch = TranscriptHistoryPrefetch()
    /// A visible loading header's space until the older rows land or it scrolls out of view.
    var parkedHistoryHeight: CGFloat = 0
    var linkedMessageID: () -> String? = { nil }
    var locateMessage: (String) -> String? = { _ in nil }
    var readingPlace: TranscriptReadingPlace?
    var isShown = true
    /// The window whose cursor rects a reader's scroll paused (``pauseCursorRects(_:)``).
    weak var cursorRectsWindow: NSWindow?
    /// The answer idle measuring waits for the prewarm to lay out, and since when.
    var prewarmAwaited: (id: String, since: CFTimeInterval)?
    /// Where a width change under way keeps the reader, taken before the viewport resized.
    var resizeAnchor: WidthAnchor?
    var awaitsScrollbarResize = false
    /// Where the reader was when the tab hid, for the width it takes when it shows.
    var hiddenAnchor: WidthAnchor?
    /// A short number for this transcript in loop reports.
    private(set) lazy var probeTag = Int(
      UInt(bitPattern: ObjectIdentifier(self).hashValue) % 10_000)

    /// Jumps animate (motion on, not reduced); the transcript sets it.
    var animatesJumps = false
    var activeJump: TranscriptTableJump?
    var jumpLink: CADisplayLink?
    /// Where Jump to top's paging stands.
    let position = TranscriptReadingPosition()
    /// The first row the source has read, ahead of the rows the list shows; the transcript sets
    /// it, with the rows' pacing that Jump to top holds and releases.
    var sourceTopRow: () -> String? = { nil }
    var holdRows: () -> Void = {}
    var releaseRows: () -> Void = {}
    /// The scrolls the pills and the selection popup over the table follow.
    let scrollFeed = TranscriptScrollFeed()
    /// The viewport over the last row, for its inline request cards.
    let tableViewport = TranscriptTableViewport()
    /// The folds' open choices, which outlive the cells that show them.
    let disclosures = TranscriptDisclosures()
    /// An assistive client reads the window: rows not laid out are read through stand-ins.
    var isReadByAssistiveClient = false
    var accessibleHistory = TranscriptAccessibleHistory<Any>()

    var isAdjusting = false
    var isMeasuring = false
    var isLiveScrolling = false
    var isWheeling = false
    var wheelSteps = 0
    var visibleRange = 0..<0
    var pendingCells: [ObjectIdentifier: any TranscriptTableCell] = [:]
    var awaitsRemeasure = false
    var prefetchGeneration = 0
    var prefetchCursor: (above: Int, below: Int)?

    /// Rows measured during a live resize, at a snapped text width.
    var measuredWhileResizing: Set<String> = []
    /// What lays text out at snapped widths now (``WidthHold``).
    var widthHolds: Set<WidthHold> = []
    /// Whether a width taken during the holds laid text out other than the exact width would.
    var heldTextDiffered = false
    /// The split view columns around the transcript, watched for a collapse.
    var columnWatches: [NSKeyValueObservation] = []
    /// Counts width steps of a column's slide; only the latest step's wait ends it.
    var columnMotionGeneration = 0

    /// Counts for tests and the performance log.
    var measurements = 0
    var cellsMade = 0

    func makeScrollView() -> NSScrollView {
      let scrollView = TranscriptTableScrollView()
      scrollView.owner = self
      clipView.owner = self
      clipView.drawsBackground = false
      scrollView.contentView = clipView
      scrollView.drawsBackground = false
      scrollView.hasVerticalScroller = true
      scrollView.hasHorizontalScroller = false
      scrollView.autohidesScrollers = true
      scrollView.automaticallyAdjustsContentInsets = false
      tableView.headerView = nil
      tableView.style = .plain
      tableView.selectionHighlightStyle = .none
      tableView.intercellSpacing = .zero
      tableView.backgroundColor = .clear
      tableView.gridStyleMask = []
      tableView.allowsColumnReordering = false
      tableView.allowsColumnResizing = false
      tableView.allowsEmptySelection = true
      tableView.focusRingType = .none
      tableView.refusesFirstResponder = true
      // Holding the keyboard for a row that left, the table takes no typing for its rows.
      tableView.allowsTypeSelect = false
      tableView.owner = self
      disclosures.changed = { [weak self] in self?.foldChanged() }
      // The keyboard goes through the rows' controls, not the scroll bar.
      scrollView.verticalScroller?.refusesFirstResponder = true
      scrollView.setAccessibilityLabel("Transcript")
      tableView.usesAutomaticRowHeights = false
      tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
      column.resizingMask = .autoresizingMask
      tableView.addTableColumn(column)
      tableView.dataSource = self
      tableView.delegate = self
      scrollView.documentView = tableView
      let center = NotificationCenter.default
      clipView.postsBoundsChangedNotifications = true
      center.addObserver(
        self, selector: #selector(clipBoundsChanged),
        name: NSView.boundsDidChangeNotification, object: clipView)
      center.addObserver(
        self, selector: #selector(liveScrollStarted),
        name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
      center.addObserver(
        self, selector: #selector(liveScrollEnded),
        name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
      return scrollView
    }

    // MARK: Updates

    /// Applies the current rows and conversation, seeding the cell environment on first use.
    func update(
      rows: TranscriptTableRows, state: ConversationViewState, actions: ConversationActions,
      isCLI: Bool, environment values: NativeViewContext
    ) {
      if environment.values == nil { environment.values = values }
      syncTextStyle()
      watchVoiceOver()
      watchFlash()
      self.actions = actions
      self.isCLI = isCLI
      let previous = self.state
      self.state = state
      if state.header.id != sessionID { sessionOpened(state.header.id) }
      _ = scrollView
      // A hidden tab's rows keep their width until it shows.
      if isShown { syncWidth() }
      let topAnchor = readingAnchor()
      let pageAnchor = readingAnchor(belowHeader: true)
      let keepsHistory =
        rows.history?.retained.map { $0.identity === model.rows.history?.identity } ?? false
      var change = replaceRows(rows)
      updateParkedHistoryHeight(previous: previous, anchor: topAnchor, change: &change)
      // A page landing under the header keeps the reader on the rows they were reading.
      let anchor =
        change.inserted.lowerBound == 1 && !change.inserted.isEmpty ? pageAnchor : topAnchor
      if !change.isEmpty {
        probe("transcript rows changed", "\(change.removed) -> \(change.inserted), \(follow)")
        apply(change)
      }
      if frameIfReady() {
        // Opened: framed at its latest turn.
      } else if !change.isEmpty {
        keepReader(
          anchor, isNewOutput: previous?.revision != state.revision,
          keepsViewport: keepsHistory && canDeferPrependViewport(change))
      }
      if previous?.header.id == state.header.id, previous?.rows.first?.id != state.rows.first?.id {
        firstRowChanged()
      }
      if let pendingShow, model.index(of: pendingShow.id) != nil {
        show(pendingShow.id, at: pendingShow.placement)
      }
      checkOlderHistory()
      reportVisibleRows(force: change.orderChanged)
      reportFooterViewport()
      if !change.inserted.isEmpty || !change.removed.isEmpty {
        schedulePrefetch()
        if isReadByAssistiveClient { rowsChangedForAssistiveClient() }
      }
    }

    func schedulePill() {
      guard !awaitsPill else { return }
      awaitsPill = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.awaitsPill = false
          self.showPill(self.follow.pill)
        }
      }
    }

    /// Whether the transcript has rows besides its header and footer.
    var hasRows: Bool { model.rows.count > 2 }

    /// Frames a session's latest turn once its rows are there and the viewport has its size.
    /// - Returns: Whether it framed now.
    func frameIfReady() -> Bool {
      guard needsFraming, hasRows, state?.isHydrating == false, model.width > 0,
        clipView.bounds.height > 0
      else { return false }
      needsFraming = false
      frameOpening()
      checkOlderHistory()
      return true
    }

    // MARK: Data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      guard model.rows.indices.contains(row) else { return 1 }
      return max(1, model.provideHeight(at: row))
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      guard model.rows.indices.contains(row) else { return nil }
      let cell = keptCell(at: row)
      if model.needsMeasure(at: row) {
        // A row the lookahead missed: measured now, its height given to the table next pass.
        if measure(row, with: cell) { scheduleRemeasure(cell) }
      } else {
        showRow(at: row, in: cell)
        // An AppKit cell knows its height without a layout: one that differs from what the
        // row was measured at (in another cell, from sizes) is told to the table next pass.
        if cell.kind?.isHosted == false,
          abs(measuredHeight(of: cell, at: row) - model.height(at: row)) >= 0.5
        {
          scheduleRemeasure(cell)
        }
      }
      // Its row's height is known: going into the window and laying out there changes nothing.
      cell.settle()
      return cell
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
      guard rowView.numberOfColumns > 0,
        let cell = rowView.view(atColumn: 0) as? any TranscriptTableCell
      else { return }
      // Off screen, a drawn run's bitmap counts only against the rasters' cache.
      (cell as? TranscriptTableTextCell)?.releaseBitmaps()
      (cell as? TranscriptTableCLICell)?.releaseBitmaps()
      pool.park(cell)
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    /// Row views that chain the rows' key view loops, so Tab reaches every row's controls.
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
      tableView.makeView(withIdentifier: TranscriptTableRowView.identifier, owner: nil)
        as? TranscriptTableRowView ?? TranscriptTableRowView()
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
      // A cell measured away from the window lays out its views now, so the frame that shows
      // it has its text.
      rowView.layoutSubtreeIfNeeded()
    }
  }

  extension TranscriptTableController {
    // MARK: Sessions and history

    /// Another session's rows are coming: it opens at its latest turn.
    func sessionOpened(_ id: String) {
      accessibleHistory = .init()
      sessionID = id
      follow.reset()
      needsFraming = true
      pendingShow = nil
      historyPrefetch = TranscriptHistoryPrefetch()
      parkedHistoryHeight = 0
      position.reset()
      cancelJump()
      disclosures.reset()
      scrollView.setAccessibilityIdentifier("transcript-\(id)")
    }

    /// Rows changed: a follower goes to the end, and another reader stays on their row.
    func keepReader(_ anchor: ReadingAnchor?, isNewOutput: Bool, keepsViewport: Bool) {
      if isNewOutput ? follow.contentChanged() : follow.layoutGrew() {
        pinBottom()
      } else if activeJump == nil {
        // A jump under way goes on to its row, wherever the rows put it.
        restore(anchor, keepsViewport: keepsViewport)
      }
    }
  }

  // MARK: - Rows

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

  // MARK: - Jumps

  /// The viewport eases toward a target that may move as rows are measured.
  @MainActor
  struct TranscriptTableJump {
    static let duration: CFTimeInterval = 0.25

    let start: CGFloat
    let startedAt: CFTimeInterval
    let target: @MainActor () -> CGFloat
    /// Runs once the jump arrives.
    let arrived: @MainActor () -> Void

    /// The origin at `now`, and whether the jump has arrived.
    func origin(at now: CFTimeInterval) -> (offset: CGFloat, isDone: Bool) {
      let progress = min(1, max(0, (now - startedAt) / Self.duration))
      let eased = 1 - pow(1 - progress, 3)
      return (start + (target() - start) * CGFloat(eased), progress >= 1)
    }
  }

  extension TranscriptTableController {
    // MARK: Animated jumps

    /// Moves to `target`, animated unless motion is off or reduced; `arrived` runs at the end.
    func jump(
      to target: @escaping @MainActor () -> CGFloat,
      arrived: @escaping @MainActor () -> Void = {}
    ) {
      cancelJump()
      probe("transcript jump", "\(target()), \(follow)")
      guard animatesJumps, isShown, let window = unsafe clipView.window,
        let screen = window.screen ?? NSScreen.main
      else {
        move(to: target())
        arrived()
        return
      }
      let start = CACurrentMediaTime()
      activeJump = TranscriptTableJump(
        start: clipView.bounds.minY, startedAt: start, target: target, arrived: arrived)
      let link = screen.displayLink(target: self, selector: #selector(jumpStep(_:)))
      link.preferredFrameRateRange = DisplayCadence.interactive
      jumpLink = link
      link.add(to: .main, forMode: .common)
      // A display can disconnect mid-jump and stop delivering callbacks.
      MainRunLoop.perform(after: TranscriptTableJump.duration + 0.05) { [weak self] in
        MainActor.assumeIsolated {
          guard self?.activeJump?.startedAt == start else { return }
          self?.advanceJump(at: CACurrentMediaTime())
        }
      }
    }

    @objc private func jumpStep(_ link: CADisplayLink) {
      guard jumpLink === link else { return }
      advanceJump(at: link.targetTimestamp)
    }

    private func advanceJump(at time: CFTimeInterval) {
      guard let jump = activeJump else { return }
      let (offset, isDone) = jump.origin(at: time)
      move(to: offset)
      guard isDone, activeJump?.startedAt == jump.startedAt else { return }
      cancelJump()
      jump.arrived()
    }

    /// Stops a jump under way where it is: the reader scrolled, or another jump began.
    func cancelJump() {
      jumpLink?.invalidate()
      jumpLink = nil
      activeJump = nil
      if position.seeksTop {
        position.endSeekingTop()
        releaseRows()
      }
    }

    // MARK: Previous and next message

    /// Moves to the previous or next user message, from the rows on screen. With none above,
    /// older history loads; with none below, the newest row shows.
    func step(_ direction: TranscriptNavigation.Direction) {
      let target = model.rows.userMessage(direction, from: visibleRange)
      guard let target else {
        if direction == .previous { loadOlderPage() } else { jumpToLatest(animated: true) }
        return
      }
      show(target, at: .top, animated: true)
    }
  }
#endif
