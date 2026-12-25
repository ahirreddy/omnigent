#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore

  @MainActor
  final class TranscriptTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct ReadingAnchor: Equatable {
      var id: String
      var offset: CGFloat
    }
    static let wheelEnd: TimeInterval = 0.2
    private(set) lazy var scrollView = makeScrollView()
    private(set) lazy var tableView = TranscriptTableNSView()
    let environment = TranscriptTableEnvironment()
    lazy var clipView = TranscriptTableClipView()
    lazy var column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("transcript"))
    var model = TranscriptTableModel()
    var pool = TranscriptTableCellPool<any TranscriptTableCell>()
    var measuringCells: [TranscriptTableCellKind: any TranscriptTableCell] = [:]
    var measuringBlock: TranscriptTableBlockView?
    var measuringAccessories:
      [TranscriptTableAccessoryRenderer: any TranscriptTableAccessorySurface] = [:]
    lazy var textStyle = TranscriptTableTextStyle(environment: environment)
    var textMessages: [String: (version: Int, message: TranscriptTableTextMessage?)] = [:]
    var prewarmed = TranscriptPrewarmWindow()
    var checkGridAtScrollStart = false
    var prewarmTop: CGFloat?
    lazy var cli = TranscriptTableCLIState(environment: environment, textStyle: textStyle)
    lazy var folds = TranscriptTableFolds(disclosures: disclosures)
    var awaitsEnvironment = false
    var voiceOverWatch: NSKeyValueObservation?
    var awaitsFlash = false
    var follow = TranscriptFollow() {
      didSet { if follow.pill != oldValue.pill { schedulePill() } }
    }
    var showPill: (TranscriptFollow.Pill) -> Void = { _ in }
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
    var parkedHistoryHeight: CGFloat = 0
    var linkedMessageID: () -> String? = { nil }
    var locateMessage: (String) -> String? = { _ in nil }
    var readingPlace: TranscriptReadingPlace?
    var isShown = true
    weak var cursorRectsWindow: NSWindow?
    var prewarmAwaited: (id: String, since: CFTimeInterval)?
    var resizeAnchor: WidthAnchor?
    var awaitsScrollbarResize = false
    var hiddenAnchor: WidthAnchor?
    private(set) lazy var probeTag = Int(
      UInt(bitPattern: ObjectIdentifier(self).hashValue) % 10_000)
    var animatesJumps = false
    var activeJump: TranscriptTableJump?
    var jumpLink: CADisplayLink?
    let position = TranscriptReadingPosition()
    var sourceTopRow: () -> String? = { nil }
    var holdRows: () -> Void = {}
    var releaseRows: () -> Void = {}
    let scrollFeed = TranscriptScrollFeed()
    let tableViewport = TranscriptTableViewport()
    let disclosures = TranscriptDisclosures()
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
    var measuredWhileResizing: Set<String> = []
    var widthHolds: Set<WidthHold> = []
    var heldTextDiffered = false
    var columnWatches: [NSKeyValueObservation] = []
    var columnMotionGeneration = 0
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
      tableView.allowsTypeSelect = false
      tableView.owner = self
      disclosures.changed = { [weak self] in self?.foldChanged() }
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
    func update(
      rows: TranscriptTableRows, state: ConversationViewState, actions: ConversationActions,
      isCLI: Bool, environment values: NativeViewContext
    ) {
      if environment.values == nil { environment.values = values }
      syncTextStyle()
      watchVoiceOver()
      watchFlash()
      (self.actions, self.isCLI) = (actions, isCLI)
      let previous = self.state
      self.state = state
      if state.header.id != sessionID { sessionOpened(state.header.id) }
      _ = scrollView
      if isShown { syncWidth() }
      let topAnchor = readingAnchor()
      let pageAnchor = readingAnchor(belowHeader: true)
      let keepsHistory =
        rows.history?.retained.map { $0.identity === model.rows.history?.identity } ?? false
      var change = replaceRows(rows)
      updateParkedHistoryHeight(previous: previous, anchor: topAnchor, change: &change)
      let anchor =
        change.inserted.lowerBound == 1 && !change.inserted.isEmpty ? pageAnchor : topAnchor
      if !change.isEmpty {
        probe("transcript rows changed", "\(change.removed) -> \(change.inserted), \(follow)")
        apply(change)
      }
      if frameIfReady() {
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
        if measure(row, with: cell) { scheduleRemeasure(cell) }
      } else {
        showRow(at: row, in: cell)
        if cell.kind?.isHosted == false,
          abs(measuredHeight(of: cell, at: row) - model.height(at: row)) >= 0.5
        {
          scheduleRemeasure(cell)
        }
      }
      cell.settle()
      return cell
    }
    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
      guard rowView.numberOfColumns > 0,
        let cell = rowView.view(atColumn: 0) as? any TranscriptTableCell
      else { return }
      (cell as? TranscriptTableTextCell)?.releaseBitmaps()
      (cell as? TranscriptTableCLICell)?.releaseBitmaps()
      pool.park(cell)
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
      tableView.makeView(withIdentifier: TranscriptTableRowView.identifier, owner: nil)
        as? TranscriptTableRowView ?? TranscriptTableRowView()
    }
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
      rowView.layoutSubtreeIfNeeded()
    }
  }

  extension TranscriptTableController {
    func sessionOpened(_ id: String) {
      accessibleHistory = .init()
      sessionID = id
      follow.reset()
      (needsFraming, pendingShow) = (true, nil)
      historyPrefetch = TranscriptHistoryPrefetch()
      parkedHistoryHeight = 0
      position.reset()
      cancelJump()
      disclosures.reset()
      scrollView.setAccessibilityIdentifier("transcript-\(id)")
    }
    func keepReader(_ anchor: ReadingAnchor?, isNewOutput: Bool, keepsViewport: Bool) {
      if isNewOutput ? follow.contentChanged() : follow.layoutGrew() {
        pinBottom()
      } else if activeJump == nil {
        restore(anchor, keepsViewport: keepsViewport)
      }
    }
  }

  extension TranscriptTableController {
    func apply(_ change: TranscriptTableChange) {
      textStyle.streaming.removeFinished(in: model)
      if change.orderChanged {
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
          if visiblePrependWindow(change) != nil {
            for row in change.inserted { _ = tableView.rect(ofRow: row) }
          }
        }
        if !change.removed.isEmpty { pool.keep { model.index(of: $0) != nil } }
        prefetchCursor = nil
      }
      showChanged(change.changed)
    }
    private func visiblePrependWindow(_ change: TranscriptTableChange) -> NSWindow? {
      guard change.removed.isEmpty, change.inserted.lowerBound == 1, !change.inserted.isEmpty,
        change.changed.allSatisfy({ $0 == 0 || $0 == model.rows.count - 1 }),
        isShown, !tableView.isHiddenOrHasHiddenAncestor, let window = unsafe tableView.window,
        window.isVisible, !window.isMiniaturized
      else { return nil }
      return window
    }
    func canDeferPrependViewport(_ change: TranscriptTableChange) -> Bool {
      guard !isReadByAssistiveClient, let window = visiblePrependWindow(change) else {
        return false
      }
      guard let focused = window.firstResponder as? NSView else { return true }
      return focused !== tableView && !focused.isDescendant(of: tableView)
    }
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
    func reportVisibleRows(force: Bool = false) {
      guard !model.rows.isEmpty, tableView.numberOfRows == model.rows.count else { return }
      let visible = NSRect(
        x: 0, y: clipView.bounds.minY + insets.top, width: model.width, height: visibleHeight)
      let rows = tableView.rows(in: visible)
      publishVisibleRange(rows.location..<(rows.location + rows.length), force: force)
    }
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
      MainRunLoop.perform(after: awaited.isEmpty ? 0 : Self.prewarmWait) { [weak self] in
        MainActor.assumeIsolated { self?.prefetch(generation) }
      }
    }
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
      case .wait: return true
      }
    }

    enum PrefetchStep {
      case next
      case stop
      case wait
    }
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
    static let pausesCursorRects = pausesCursorRects(in: .standard)
    static func pausesCursorRects(in defaults: UserDefaults) -> Bool {
      defaults.string(forKey: "omnigent:transcript-cursor-rects") == "paused"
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
          guard message.avatar == nil else { continue }
          prompts.texts.append(message.markdown)
          prompts.positions.append(position)
        }
      }
      if scrolling { checkGridAtScrollStart = false }
      MessageTextPrewarm.shared.prioritize(answers.texts, at: answers.positions)
      MessageTextPrewarm.prompts.prioritize(prompts.texts, at: prompts.positions)
    }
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
  }
  @MainActor
  struct TranscriptTableJump {
    static let duration: CFTimeInterval = 0.25
    let start: CGFloat
    let startedAt: CFTimeInterval
    let target: @MainActor () -> CGFloat
    let arrived: @MainActor () -> Void
    func origin(at now: CFTimeInterval) -> (offset: CGFloat, isDone: Bool) {
      let progress = min(1, max(0, (now - startedAt) / Self.duration))
      let eased = 1 - pow(1 - progress, 3)
      return (start + (target() - start) * CGFloat(eased), progress >= 1)
    }
  }

  extension TranscriptTableController {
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
    func cancelJump() {
      jumpLink?.invalidate()
      (jumpLink, activeJump) = (nil, nil)
      if position.seeksTop {
        position.endSeekingTop()
        releaseRows()
      }
    }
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
