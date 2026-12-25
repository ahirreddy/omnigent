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
    static let keyLine: CGFloat = 40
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
    var pendingRows: [ObjectIdentifier: any TranscriptTableCell] = [:]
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
      (scrollView.owner, clipView.owner, tableView.owner) = (self, self, self)
      (clipView.drawsBackground, scrollView.contentView, scrollView.drawsBackground) = (
        false, clipView, false
      )
      (
        scrollView.hasVerticalScroller, scrollView.hasHorizontalScroller,
        scrollView.autohidesScrollers, scrollView.automaticallyAdjustsContentInsets
      ) = (true, false, true, false)
      (
        tableView.headerView, tableView.style, tableView.selectionHighlightStyle,
        tableView.intercellSpacing, tableView.backgroundColor, tableView.gridStyleMask
      ) = (nil, .plain, .none, .zero, .clear, [])
      (
        tableView.allowsColumnReordering, tableView.allowsColumnResizing,
        tableView.allowsEmptySelection, tableView.focusRingType, tableView.refusesFirstResponder
      ) = (false, false, true, .none, true)
      (
        tableView.allowsTypeSelect, tableView.usesAutomaticRowHeights,
        tableView.columnAutoresizingStyle
      ) = (false, false, .firstColumnOnlyAutoresizingStyle)
      disclosures.changed = { [weak self] in self?.foldChanged() }
      scrollView.verticalScroller?.refusesFirstResponder = true
      scrollView.setAccessibilityLabel("Transcript")
      column.resizingMask = .autoresizingMask
      tableView.addTableColumn(column)
      (tableView.dataSource, tableView.delegate, scrollView.documentView) = (self, self, tableView)
      clipView.postsBoundsChangedNotifications = true
      let center = NotificationCenter.default
      for (action, name, object) in [
        (#selector(clipBoundsChanged), NSView.boundsDidChangeNotification, clipView as Any),
        (#selector(liveScrollStarted), NSScrollView.willStartLiveScrollNotification, scrollView),
        (#selector(liveScrollEnded), NSScrollView.didEndLiveScrollNotification, scrollView),
      ] { center.addObserver(self, selector: action, name: name, object: object) }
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
      finishUpdate(previous: previous, state: state, change: change)
      reportFooterViewport()
      if change.orderChanged, isReadByAssistiveClient { rowsChangedForAssistiveClient() }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { model.rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      model.rows.indices.contains(row) ? max(1, model.provideHeight(at: row)) : 1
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
      parkedHistoryHeight = 0
      cancelJump()
      resetSession(id)
      scrollView.setAccessibilityIdentifier("transcript-\(id)")
    }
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
        change.changed.allSatisfy({ $0 == 0 || $0 == model.rows.count - 1 }), isShown,
        !tableView.isHiddenOrHasHiddenAncestor, let window = unsafe tableView.window,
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
      if (change.orderChanged && change.inserted.lowerBound <= 1) || !hasRows {
        if parkedHistoryHeight > 0 {
          parkedHistoryHeight = 0
          model.markStale([first.id])
          if !change.changed.contains(0) { change.changed.append(0) }
        }
      } else if finishedRead, isShown, !follow.follows, previous?.header.id == sessionID,
        anchor?.id == first.id, case .header(let header) = first.content,
        header.historyControl != nil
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
    func clipWillMove(to proposed: NSPoint) -> NSPoint {
      guard !isAdjusting, resizeAnchor == nil, !model.rows.isEmpty, model.width > 0,
        !tableView.isSettingFrameSize
      else { return proposed }
      isAdjusting = true
      defer { isAdjusting = false }
      let deadline = textStyle.isLiveResizing ? 0 : CACurrentMediaTime() + Self.lookaheadBudget
      let height = clipView.bounds.height
      let upward = proposed.y < clipView.bounds.minY
      var origin = proposed
      for _ in 0..<3 {
        let visible = NSRect(x: 0, y: origin.y, width: model.width, height: height)
        let reach = height * Self.lookahead
        let ahead = NSRect(
          x: 0, y: upward ? origin.y - reach : origin.y + height, width: model.width, height: reach)
        let shown = rowsNeedingMeasure(in: visible)
        let next =
          CACurrentMediaTime() < deadline ? rowsNeedingMeasure(in: ahead, upward: upward) : []
        guard !shown.isEmpty || !next.isEmpty else { break }
        let anchorRow = tableView.row(at: NSPoint(x: 1, y: max(0, origin.y + insets.top)))
        let anchorOffset = anchorRow >= 0 ? origin.y - tableView.rect(ofRow: anchorRow).minY : 0
        var noted = IndexSet()
        for index in shown where measureKeeping(index) { noted.insert(index) }
        for index in next {
          guard CACurrentMediaTime() < deadline else { break }
          if measureAhead(index) { noted.insert(index) }
        }
        guard !noted.isEmpty else { break }
        noteHeightsInPlace(noted)
        guard anchorRow >= 0 else { break }
        origin.y = tableView.rect(ofRow: anchorRow).minY + anchorOffset
      }
      return origin
    }
    @objc func clipBoundsChanged(_ note: Notification) { clipDidMove() }
    func clipDidMove() {
      guard !isAdjusting else { return }
      if parkedHistoryHeight > 0, clipView.bounds.minY + insets.top >= parkedHistoryHeight,
        let header = model.rows.header
      {
        parkedHistoryHeight = 0
        model.markStale([header.id])
      }
      prewarmFromViewport()
      didScrollViewport()
      reportFooterViewport()
    }
    func foldChanged() {
      MainRunLoop.onMain { [weak self] in
        guard let self else { return }
        tableView.enumerateAvailableRowViews { _, row in
          if let cell = self.realizedCell(at: row) { self.scheduleRemeasure(cell) }
        }
      }
    }
    func reportFooterViewport() {
      guard let last = model.rows.indices.last, last < tableView.numberOfRows else {
        tableViewport.setFooter(nil)
        return
      }
      let row = tableView.rect(ofRow: last)
      let visible = NSRect(
        x: 0, y: clipView.bounds.minY + insets.top, width: row.width, height: visibleHeight)
      tableViewport.setFooter(visible.offsetBy(dx: 0, dy: -row.minY))
    }
    func withoutAnimation(_ body: () -> Void) {
      NSAnimationContext.runAnimationGroup { context in
        (context.duration, context.allowsImplicitAnimation) = (0, false)
        body()
      }
    }
    @objc func liveScrollStarted(_ note: Notification) {
      cancelJump()
      isLiveScrolling = true
      scrollPhaseChanged()
    }
    @objc func liveScrollEnded(_ note: Notification) {
      isLiveScrolling = false
      scrollPhaseChanged()
    }
    func readerScrolled() {
      cancelJump()
      guard !isLiveScrolling else { return }
      wheelSteps += 1
      let step = wheelSteps
      if !isWheeling {
        isWheeling = true
        scrollPhaseChanged()
      }
      MainRunLoop.onMain(after: Self.wheelEnd) { [weak self] in
        guard let self, wheelSteps == step, isWheeling else { return }
        isWheeling = false
        scrollPhaseChanged()
      }
    }
    func scrollPhaseChanged() {
      let isScrolling = isLiveScrolling || isWheeling
      textStyle.defersTableFields =
        isScrolling && !isReadByAssistiveClient && !NSWorkspace.shared.isVoiceOverEnabled
      checkGridAtScrollStart = textStyle.defersTableFields
      pauseCursorRects(isScrolling)
      finishScrollPhase(isScrolling)
    }
    var contentHeight: CGFloat {
      guard let last = model.rows.indices.last, last < tableView.numberOfRows else { return 0 }
      return tableView.rect(ofRow: last).maxY
    }
    func move(to offset: CGFloat, keeping anchor: ReadingAnchor? = nil) {
      if !isAdjusting, abs(offset - clipView.bounds.minY) > clipView.bounds.height {
        let landing = NSRect(
          x: 0, y: offset, width: model.width, height: clipView.bounds.height * 1.5)
        var noted = IndexSet()
        for index in rowsNeedingMeasure(in: landing) where measureKeeping(index) {
          noted.insert(index)
        }
        noteHeightsInPlace(noted)
      }
      let landed =
        anchor.flatMap { anchor in
          model.index(of: anchor.id).map {
            tableView.rect(ofRow: $0).minY + anchor.offset - insets.top
          }
        } ?? offset
      let target = min(max(landed, minimumOffset), maximumOffset)
      clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: target))
      scrollView.reflectScrolledClipView(clipView)
      follow.geometryChanged(isNearBottom: isNearBottom)
    }
    func readingAnchor(belowHeader: Bool = false) -> ReadingAnchor? {
      guard !model.rows.isEmpty, tableView.numberOfRows == model.rows.count else { return nil }
      let top = clipView.bounds.minY + insets.top
      var row = tableView.row(at: NSPoint(x: 1, y: max(0, top)))
      if belowHeader, row == 0, model.rows.count > 1 { row = 1 }
      guard model.rows.indices.contains(row) else { return nil }
      return ReadingAnchor(id: model.rows[row].id, offset: top - tableView.rect(ofRow: row).minY)
    }
    func restore(_ anchor: ReadingAnchor?, keepsViewport: Bool = false) {
      guard let anchor, let index = model.index(of: anchor.id) else { return }
      let offset = tableView.rect(ofRow: index).minY + anchor.offset - insets.top
      guard abs(offset - clipView.bounds.minY) >= 0.5 else { return }
      probe(
        "transcript top row kept", "\(anchor.id) \(Int(clipView.bounds.minY)) -> \(Int(offset))")
      let wasAdjusting = isAdjusting
      let skipsJumpMeasure =
        follow.isUserScrolling || (keepsViewport && isMeasuredViewport(at: offset))
      if skipsJumpMeasure { isAdjusting = true }
      move(to: offset, keeping: anchor)
      isAdjusting = wasAdjusting
      if skipsJumpMeasure { clipDidMove() }
    }
    private func isMeasuredViewport(at offset: CGFloat) -> Bool {
      let bounds = clipView.bounds
      guard bounds.height > 0 else { return false }
      let shown = tableView.rows(
        in: NSRect(x: bounds.minX, y: offset, width: model.width, height: bounds.height))
      guard shown.length > 0 else { return false }
      return (shown.location..<NSMaxRange(shown)).allSatisfy {
        model.rows.indices.contains($0) && !model.needsMeasure(at: $0)
      }
    }
    func pinBottom() {
      guard !model.rows.isEmpty else { return }
      cancelJump()
      measureEnd()
      guard abs(clipView.bounds.minY - maximumOffset) >= 0.5 else { return }
      probe("transcript layout scroll", "end, \(follow)")
      move(to: maximumOffset)
    }
    func moveToTop() {
      noteHeightsInPlace(measureSpan(from: 0, step: 1, distance: clipView.bounds.height * 1.5))
      for _ in 0..<3 where clipView.bounds.minY > minimumOffset + 0.5 { move(to: minimumOffset) }
    }
    func jumpToLatest(animated: Bool = false) {
      follow.jumpToLatest()
      guard animated, !model.rows.isEmpty else {
        pinBottom()
        return
      }
      measureEnd()
      jump(
        to: { [weak self] in self?.maximumOffset ?? 0 },
        arrived: { [weak self] in self?.pinBottom() })
    }
    func setInsets(_ edges: ContentInsets) {
      let next = NSEdgeInsets(top: edges.top, left: 0, bottom: edges.bottom, right: 0)
      guard next.top != insets.top || next.bottom != insets.bottom else { return }
      probe("transcript dock inset", "\(insets.bottom) -> \(next.bottom)")
      let grew = next.bottom > insets.bottom
      let anchor = readingAnchor()
      (insets, scrollView.contentInsets) = (next, next)
      if grew, follow.layoutGrew() { pinBottom() } else { restore(anchor) }
      reportFooterViewport()
    }
  }

  @MainActor struct TranscriptTableJump {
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
      to target: @escaping @MainActor () -> CGFloat, arrived: @escaping @MainActor () -> Void = {}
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
      MainRunLoop.onMain(after: TranscriptTableJump.duration + 0.05) { [weak self] in
        guard self?.activeJump?.startedAt == start else { return }
        self?.advanceJump(at: CACurrentMediaTime())
      }
    }
    @objc private func jumpStep(_ link: CADisplayLink) {
      if jumpLink === link { advanceJump(at: link.targetTimestamp) }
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
    func scrolls(for event: NSEvent) -> Bool {
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      guard let key = event.charactersIgnoringModifiers?.utf16.first.map(Int.init) else {
        return false
      }
      let offset = clipView.bounds.minY
      let page = max(Self.keyLine, visibleHeight - Self.keyLine)
      let target: CGFloat
      switch (key, modifiers) {
      case (NSUpArrowFunctionKey, []): target = offset - Self.keyLine
      case (NSDownArrowFunctionKey, []): target = offset + Self.keyLine
      case (NSPageUpFunctionKey, []), (0x20, .shift): target = offset - page
      case (NSPageDownFunctionKey, []), (0x20, []): target = offset + page
      case (NSHomeFunctionKey, []):
        readerScrolled()
        moveToTop()
        return true
      case (NSEndFunctionKey, []):
        measureEnd()
        target = maximumOffset
      default: return typesIntoComposer(event)
      }
      readerScrolled()
      move(to: target)
      return true
    }
    func typesIntoComposer(_ event: NSEvent) -> Bool {
      guard let type = actions.typeIntoComposer,
        event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
        let characters = event.characters, characters.count == 1, characters != " ",
        let scalar = characters.unicodeScalars.first, scalar.value < 0xF700,
        !CharacterSet.controlCharacters.contains(scalar)
      else { return false }
      type(characters)
      return true
    }
    func accessibilityRows() -> [Any] {
      if !isReadByAssistiveClient { setReadByAssistiveClient(true) }
      var mounted: [Int: [Any]] = [:]
      tableView.enumerateAvailableRowViews { row, index in
        guard let cell = row.view(atColumn: 0) as? any TranscriptTableCell else { return }
        mounted[index] = unsafe NSAccessibility.unignoredChildren(from: [cell])
      }
      return accessibleHistory.children(ids: model.ids, mounted: mounted) {
        TranscriptRowElement(controller: self, table: tableView, rowID: $0)
      }
    }
    func replaceRows(_ rows: TranscriptTableRows) -> TranscriptTableChange {
      let previousRows = model.rows
      let change = model.replaceRows(rows)
      if isReadByAssistiveClient {
        for row in previousRows[change.removed] { accessibleHistory.removed(row.id) }
      }
      return change
    }
    func accessibilityLabel(for id: String) -> String? {
      guard let index = model.index(of: id) else { return nil }
      return accessibleHistory.label(for: id, version: model.version(at: index)) {
        model.rows[index].accessibilityText
      }
    }
    func screenFrame(of id: String) -> NSRect {
      guard let index = model.index(of: id), index < tableView.numberOfRows,
        let window = unsafe tableView.window
      else { return .zero }
      return window.convertToScreen(tableView.convert(tableView.rect(ofRow: index), to: nil))
    }
    func setReadByAssistiveClient(_ isRead: Bool) {
      guard isRead != isReadByAssistiveClient else { return }
      isReadByAssistiveClient = isRead
      probe("transcript assistive client", "\(isRead)")
      if isRead {
        textStyle.defersTableFields = false
        AssistiveClientNotice.write(usesTable: true)
        let shown = tableView.rows(in: tableView.visibleRect)
        if shown.length > 0 {
          tableView.reloadData(
            forRowIndexes: IndexSet(integersIn: shown.location..<(shown.location + shown.length)),
            columnIndexes: [0])
        }
      } else {
        accessibleHistory = .init()
      }
      rowsChangedForAssistiveClient()
    }
    func rowsChangedForAssistiveClient() {
      unsafe NSAccessibility.post(element: tableView, notification: .layoutChanged)
    }
  }

  nonisolated final class TranscriptRowElement: NSAccessibilityElement {
    weak var controller: TranscriptTableController?
    weak var table: NSView?
    let rowID: String
    let sessionID: String?
    @MainActor init(controller: TranscriptTableController, table: NSView, rowID: String) {
      (self.controller, self.table, self.rowID, self.sessionID) = (
        controller, table, rowID, controller.sessionID
      )
      super.init()
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? {
      let (owner, session, id) = (controller, sessionID, rowID)
      return MainActor.assumeIsolated {
        guard let owner, session == owner.sessionID else { return nil }
        return owner.accessibilityLabel(for: id)
      }
    }
    override func accessibilityIdentifier() -> String { "transcript-row-\(rowID)" }
    override func accessibilityParent() -> Any? { table }
    override func accessibilityFrame() -> NSRect {
      let (owner, id) = (controller, rowID)
      return MainActor.assumeIsolated { owner?.screenFrame(of: id) ?? .zero }
    }
  }

  extension TranscriptTableRow {
    var accessibilityText: String? {
      switch content {
      case .header, .footer: nil
      case .segment(let entry): Self.text(of: entry.segment)
      case .block(let entry):
        switch entry.block {
        case .segment(let segment): Self.text(of: segment)
        case .footer(_, let text): text
        }
      }
    }
    private static func text(of segment: TurnSegment) -> String {
      switch segment {
      case .item(let item): text(of: item)
      case .worked(_, _, let items, _): items.map(text(of:)).joined(separator: "\n")
      }
    }
    private static func text(of item: TranscriptItem) -> String {
      switch item {
      case .message(let row): row.text
      case .activity(let row):
        [row.activity?.title, row.activity?.summary, row.text].compactMap(\.self).filter {
          !$0.isEmpty
        }.joined(separator: ", ")
      case .toolFragment(let fragment):
        fragment.entries.compactMap { $0.primary?.activity?.displayTitle }.joined(separator: "\n")
      case .tools(_, let entries):
        entries.compactMap { $0.primary?.activity.map { "\($0.title) \($0.summary)" } }.joined(
          separator: "\n")
      }
    }
  }
#endif
