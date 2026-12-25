#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore

  private typealias TxtCell = TranscriptTableTextCell
  private typealias CLICell = TranscriptTableCLICell
  @MainActor
  final class TranscriptTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private(set) lazy var scrollView = makeScrollView()
    lazy var textStyle = TranscriptTableTextStyle(environment: environment)
    lazy var cli = TranscriptTableCLIState(environment: environment, textStyle: textStyle)
    lazy var folds = TranscriptTableFolds(disclosures: disclosures)
    let (
      tableView, clipView, column, environment, envObs, flashObs, position, scrollFeed,
      tableViewport, disclosures
    ) = (
      TranscriptTableNSView(), TranscriptTableClipView(),
      NSTableColumn(identifier: .init("transcript")), TrEnv(), TranscriptObservation(),
      TranscriptObservation(), TranscriptReadingPosition(), TranscriptScrollFeed(),
      TranscriptTableViewport(), TranscriptDisclosures()
    )
    var (model, pool, prewarmed, historyPrefetch, a11yHist) = (
      TranscriptTableModel(), TranscriptTableCellPool<any TrRowView>(), TranscriptPrewarmWindow(),
      TranscriptHistoryPrefetch(), TranscriptAccessibleHistory<Any>()
    )
    var (
      measCells, measBlock, measAcc, textMsgs, pendingRows, resizeMeas, widHolds, passes, colWatch
    ) = (
      [:] as [TrCellKind: any TrRowView], nil as TranscriptTableBlockView?,
      [:] as [TranscriptTableAccessoryRenderer: any TranscriptTableAccessorySurface],
      [:] as [String: (version: Int, message: TrMsg?)], [:] as [ObjectIdentifier: any TrRowView],
      Set<String>(), Set<WidthHold>(), Set<TrPass>(), [] as [NSKeyValueObservation]
    )
    var (voiceOverWatch, state, actions, insets, sessionID, pendShow, readingPlace) = (
      nil as NSKeyValueObservation?, nil as ConvState?, TrActs(), NSEdgeInsets(), nil as String?,
      nil as (id: String, placement: Placement)?, nil as TranscriptReadingPlace?
    )
    var (
      checkGrid, isCLI, needsFraming, isShown, animatesJumps, isAssistive, isAdjusting, isMeasuring,
      liveScroll, wheeling, heldDiff
    ) = (
      false, false, false, true, false, false, false, false, false, false, false
    )
    var (prewarmTop, parkedHeight, visibleRange, wheelStep, prefetchGen, columnGen, measurements) =
      (
        nil as CGFloat?, CGFloat(0), 0..<0, 0, 0, 0, 0
      )
    var (prewarmWait, resizeAnc, hiddenAnc, curJump, jumpLink, prefetchCur) = (
      nil as (id: String, since: CFTimeInterval)?, nil as WidthAnchor?, nil as WidthAnchor?,
      nil as TableJump?, nil as CADisplayLink?, nil as (above: Int, below: Int)?
    )
    weak var cursorWin: NSWindow?
    var probeTag: Int { Int(UInt(bitPattern: ObjectIdentifier(self).hashValue) % 10_000) }
    var follow = TrFollow() { didSet { if follow.pill != oldValue.pill { schedulePill() } } }
    var (showPill, visibleRowsChanged): ((TrFollow.Pill) -> Void, (TrIndex, Range<Int>) -> Void) =
      ({ _ in }, { _, _ in })
    var (linkedMessageID, locateMessage, sourceTopRow, holdRows, releaseRows):
      (() -> String?, (String) -> String?, () -> String?, () -> Void, () -> Void) =
        ({ nil }, { _ in nil }, { nil }, {}, {})
    private func makeScrollView() -> NSScrollView {
      let (scr, tbl, clp) = (TranscriptTableScrollView(), tableView, clipView)
      (
        scr.owner, clp.owner, tbl.owner, clp.drawsBackground, scr.contentView, scr.drawsBackground,
        scr.hasVerticalScroller, scr.hasHorizontalScroller, scr.autohidesScrollers,
        scr.automaticallyAdjustsContentInsets, tbl.dataSource, tbl.delegate, scr.documentView,
        clp.postsBoundsChangedNotifications, column.resizingMask
      ) = (
        self, self, self, false, clp, false, true, false, true, false, self, self, tbl, true,
        .autoresizingMask
      )
      (
        tbl.headerView, tbl.style, tbl.selectionHighlightStyle, tbl.intercellSpacing,
        tbl.backgroundColor, tbl.gridStyleMask, tbl.allowsColumnReordering,
        tbl.allowsColumnResizing, tbl.allowsEmptySelection, tbl.focusRingType,
        tbl.refusesFirstResponder, tbl.allowsTypeSelect, tbl.usesAutomaticRowHeights,
        tbl.columnAutoresizingStyle
      ) = (
        nil, .plain, .none, .zero, .clear, [], false, false, true, .none, true, false, false,
        .firstColumnOnlyAutoresizingStyle
      )
      disclosures.changed = { [weak self] in
        MainRunLoop.onMain { [weak self] in
          self?.eachCell(valid: true) { _, cell in self?.scheduleRemeasure(cell) }
        }
      }
      scr.verticalScroller?.refusesFirstResponder = true
      scr.setAccessibilityLabel("Transcript")
      tbl.addTableColumn(column)
      for (act, name, obj) in [
        (#selector(clipBoundsChanged), NSView.boundsDidChangeNotification, clp as Any),
        (#selector(liveScrollChanged), NSScrollView.willStartLiveScrollNotification, scr),
        (#selector(liveScrollChanged), NSScrollView.didEndLiveScrollNotification, scr),
      ] { NotificationCenter.default.addObserver(self, selector: act, name: name, object: obj) }
      return scr
    }
    func update(
      rows: TrRows, state: ConvState, actions: TrActs, isCLI: Bool, environment values: TabCtx
    ) {
      if environment.values == nil { environment.values = values }
      syncTextStyle()
      watchVoiceOver()
      watchFlash()
      let prev = self.state
      (self.actions, self.isCLI, self.state) = (actions, isCLI, state)
      if state.header.id != sessionID {
        (a11yHist, parkedHeight) = (.init(), 0)
        cancelJump()
        resetSession(state.header.id)
        scrollView.setAccessibilityIdentifier("transcript-\(state.header.id)")
      }
      _ = scrollView
      if isShown { syncWidth() }
      let (topAnc, pageAnc, prevRows) = (
        readingAnchor(), readingAnchor(belowHeader: true), model.rows
      )
      let keepsHist =
        rows.history?.retained.map { $0.identity === prevRows.history?.identity } ?? false
      var chg = model.replaceRows(rows)
      if isAssistive { for row in prevRows[chg.removed] { a11yHist.removed(row.id) } }
      let done = prev?.isLoadingHistory == true && !state.isLoadingHistory
      if let first = model.rows.header, parkedHeight > 0 || done {
        if (chg.orderChanged && chg.inserted.lowerBound <= 1) || !hasRows {
          if parkedHeight > 0 {
            parkedHeight = 0
            model.markStale([first.id])
            if !chg.changed.contains(0) { chg.changed.append(0) }
          }
        } else if done, isShown, !follow.follows, prev?.header.id == sessionID,
          topAnc?.id == first.id, hasHistoryHeader
        {
          parkedHeight = rowRect(0).height
        }
      }
      if !chg.isEmpty {
        probe("transcript rows changed", "\(chg.removed) -> \(chg.inserted), \(follow)")
        apply(chg)
      }
      if !frameIfReady(), !chg.isEmpty {
        let anc = chg.inserted.lowerBound == 1 && !chg.inserted.isEmpty ? pageAnc : topAnc
        keepReader(
          anc, isNew: prev?.revision != state.revision,
          keepVP: keepsHist && canDeferPrependViewport(chg))
      }
      finishUpdate(prev: prev, state: state, chg: chg)
      reportFooter()
      if chg.orderChanged, isAssistive {
        unsafe NSAccessibility.post(element: tableView, notification: .layoutChanged)
      }
    }
    func numberOfRows(in _: NSTableView) -> Int { rowCnt }
    func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
      hasRow(row) ? max(1, model.provideHeight(at: row)) : 1
    }
    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
      guard hasRow(row) else { return nil }
      let cell = keptCell(at: row)
      if needsMeas(row) {
        if measure(row, with: cell) { scheduleRemeasure(cell) }
      } else {
        showRow(at: row, in: cell)
        if cell.kind?.isHosted == false, abs(measuredHeight(of: cell, at: row) - rowH(row)) >= 0.5 {
          scheduleRemeasure(cell)
        }
      }
      cell.settle()
      return cell
    }
    func tableView(_: NSTableView, didRemove rowView: NSTableRowView, forRow _: Int) {
      guard rowView.numberOfColumns > 0, let cell = rowView.view(atColumn: 0) as? any TrRowView
      else { return }
      (cell as? TxtCell)?.releaseBitmaps()
      (cell as? CLICell)?.releaseBitmaps()
      pool.park(cell)
    }
    func tableView(_: NSTableView, shouldSelectRow _: Int) -> Bool { false }
    func tableView(_ tbl: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
      tbl.makeView(withIdentifier: TranscriptTableRowView.identifier, owner: nil)
        as? TranscriptTableRowView ?? TranscriptTableRowView()
    }
    func tableView(_: NSTableView, didAdd rowView: NSTableRowView, forRow _: Int) {
      rowView.layoutSubtreeIfNeeded()
    }
  }
  extension TranscriptTableController {
    private var hasHistoryHeader: Bool {
      if case .header(let hdr)? = model.rows.header?.content {
        hdr.historyControl != nil
      } else {
        false
      }
    }
    func eachCell(valid: Bool = false, _ body: (Int, any TrRowView) -> Void) {
      tableView.enumerateAvailableRowViews { view, row in
        if valid, !hasRow(row) || row >= tableView.numberOfRows { return }
        if view.numberOfColumns > 0, let cell = view.view(atColumn: 0) as? any TrRowView {
          body(row, cell)
        }
      }
    }
    func apply(_ chg: TrChange) {
      textStyle.streaming.removeFinished(in: model)
      if chg.orderChanged {
        let (rem, ins) = (chg.removed, chg.inserted)
        let (wasAdj, deferred) = (isAdjusting, tableView.defersPrependViewport)
        if ins.lowerBound == 1, ins.count > rem.count { isAdjusting = true }
        if canDeferPrependViewport(chg) { tableView.defersPrependViewport = true }
        defer { (isAdjusting, tableView.defersPrependViewport) = (wasAdj, deferred) }
        withoutAnimation {
          tableView.beginUpdates()
          if !rem.isEmpty { tableView.removeRows(at: .init(integersIn: rem), withAnimation: []) }
          if !ins.isEmpty { tableView.insertRows(at: .init(integersIn: ins), withAnimation: []) }
          tableView.endUpdates()
          if visiblePrependWindow(chg) != nil { for row in ins { _ = rowRect(row) } }
        }
        if !rem.isEmpty { pool.keep { rowOf($0) != nil } }
        prefetchCur = nil
      }
      var (noted, reloaded) = (IndexSet(), IndexSet())
      for idx in chg.changed {
        guard let cell = realizedCell(at: idx) else {
          let near =
            isAssistive || visibleHeight <= 0 || !hasHistoryHeader
            || offY + insets.top <= rowH(0) + visibleHeight
          if idx == 0, near, measureKeeping(0) { noted.insert(0) }
          continue
        }
        let kind = model.rows[idx].kind
        if idx == 0 || cell.kind?.isHosted == false
          || (kind != .header && kind != .worked && kind != .cliFooter),
          cell.kind != cellKind(at: idx)
        {
          if measureKeeping(idx) { noted.insert(idx) }
          reloaded.insert(idx)
        } else if measure(idx, with: cell) {
          noted.insert(idx)
        }
      }
      reloadAndNote(reloaded, noted)
    }
    private func visiblePrependWindow(_ chg: TrChange) -> NSWindow? {
      guard chg.removed.isEmpty, chg.inserted.lowerBound == 1, !chg.inserted.isEmpty,
        chg.changed.allSatisfy({ $0 == 0 || $0 == rowCnt - 1 }), isShown,
        !tableView.isHiddenOrHasHiddenAncestor, let win = unsafe tableView.window,
        win.isVisible, !win.isMiniaturized
      else { return nil }
      return win
    }
    func canDeferPrependViewport(_ chg: TrChange) -> Bool {
      guard !isAssistive, let win = visiblePrependWindow(chg) else { return false }
      return (win.firstResponder as? NSView).map {
        $0 !== tableView && !$0.isDescendant(of: tableView)
      } ?? true
    }
    func clipWillMove(to proposed: NSPoint) -> NSPoint {
      guard !isAdjusting, resizeAnc == nil, rowCnt > 0, wid > 0, !tableView.isSettingFrameSize
      else { return proposed }
      return adjusting {
        let (stop, hgt, upward) = (
          textStyle.isLiveResizing ? 0 : nowTime() + 0.003, bnd.height, proposed.y < offY
        )
        var origin = proposed
        for _ in 0..<3 {
          let noted = measureWin(origin.y, hgt, upward, stop)
          guard !noted.isEmpty else { break }
          let ancRow = tableView.row(at: cgPoint(1, max(0, origin.y + insets.top)))
          let ancOff = ancRow >= 0 ? origin.y - rowRect(ancRow).minY : 0
          noteInPlace(noted)
          guard ancRow >= 0 else { break }
          origin.y = rowRect(ancRow).minY + ancOff
        }
        return origin
      }
    }
    @objc func clipBoundsChanged(_: Notification) { clipDidMove() }
    func clipDidMove() {
      guard !isAdjusting else { return }
      if parkedHeight > 0, offY + insets.top >= parkedHeight, let hdr = model.rows.header {
        parkedHeight = 0
        model.markStale([hdr.id])
      }
      prewarmFromViewport()
      didScrollViewport()
      reportFooter()
    }
    func reportFooter() {
      let row = model.rows.indices.last.flatMap { $0 < tableView.numberOfRows ? rowRect($0) : nil }
      tableViewport.setFooter(
        row.map { cgRect(0, offY + insets.top - $0.minY, $0.width, visibleHeight) })
    }
    func withoutAnimation(_ body: () -> Void) {
      NSAnimationContext.runAnimationGroup { ctx in
        (ctx.duration, ctx.allowsImplicitAnimation) = (0, false)
        body()
      }
    }
    @objc func liveScrollChanged(_ note: Notification) {
      liveScroll = note.name == NSScrollView.willStartLiveScrollNotification
      if liveScroll { cancelJump() }
      scrollPhaseChanged()
    }
    func readerScrolled() {
      cancelJump()
      guard !liveScroll else { return }
      wheelStep += 1
      let step = wheelStep
      if !wheeling {
        wheeling = true
        scrollPhaseChanged()
      }
      after(0.2) { ctrl in
        guard ctrl.wheelStep == step, ctrl.wheeling else { return }
        ctrl.wheeling = false
        ctrl.scrollPhaseChanged()
      }
    }
    func scrollPhaseChanged() {
      let scrolling = liveScroll || wheeling
      textStyle.defersTableFields =
        scrolling && !isAssistive && !NSWorkspace.shared.isVoiceOverEnabled
      checkGrid = textStyle.defersTableFields
      if !scrolling {
        resumeCursorRects()
      } else if Self.pausesCursorRects, isShown, cursorWin == nil,
        let win = unsafe scrollView.window
      {
        cursorWin = win
        win.disableCursorRects()
      }
      finishScrollPhase(scrolling)
    }
    var contentHeight: CGFloat {
      model.rows.indices.last.flatMap { $0 < tableView.numberOfRows ? rowRect($0).maxY : nil } ?? 0
    }
    func move(to offset: CGFloat, keeping anchor: ReadingAnchor? = nil) {
      if !isAdjusting, abs(offset - offY) > bnd.height {
        noteInPlace(IndexSet(unmeasured(offset, offset + bnd.height * 1.5).filter(measureKeeping)))
      }
      let landed =
        anchor.flatMap { anc in rowOf(anc.id).map { rowRect($0).minY + anc.offset - insets.top } }
        ?? offset
      clipView.scroll(to: cgPoint(bnd.minX, min(max(landed, minimumOffset), maximumOffset)))
      scrollView.reflectScrolledClipView(clipView)
      follow.geometryChanged(isNearBottom: isNearBottom)
    }
    func restore(_ anchor: ReadingAnchor?, keepsViewport: Bool = false) {
      guard let anchor, let idx = rowOf(anchor.id) else { return }
      let off = rowRect(idx).minY + anchor.offset - insets.top
      guard abs(off - offY) >= 0.5 else { return }
      probe("transcript top row kept", "\(anchor.id) \(Int(offY)) -> \(Int(off))")
      let shown =
        keepsViewport && bnd.height > 0
        ? tableView.rows(in: cgRect(bnd.minX, off, wid, bnd.height)) : nsRange(0, 0)
      let allMeas =
        shown.length > 0
        && (shown.location..<NSMaxRange(shown)).allSatisfy { hasRow($0) && !needsMeas($0) }
      let (wasAdj, skip) = (isAdjusting, follow.isUserScrolling || allMeas)
      if skip { isAdjusting = true }
      move(to: off, keeping: anchor)
      isAdjusting = wasAdj
      if skip { clipDidMove() }
    }
    func pinBottom() {
      guard rowCnt > 0 else { return }
      cancelJump()
      measureEnd()
      guard abs(offY - maximumOffset) >= 0.5 else { return }
      probe("transcript layout scroll", "end, \(follow)")
      move(to: maximumOffset)
    }
    func moveToTop() {
      noteInPlace(measureSpan(0, step: 1, dist: bnd.height * 1.5))
      for _ in 0..<3 where offY > minimumOffset + 0.5 { move(to: minimumOffset) }
    }
    func jumpToLatest(animated: Bool = false) {
      follow.jumpToLatest()
      guard animated, rowCnt > 0 else {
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
      let (grew, anc) = (next.bottom > insets.bottom, readingAnchor())
      (insets, scrollView.contentInsets) = (next, next)
      if grew, follow.layoutGrew() { pinBottom() } else { restore(anc) }
      reportFooter()
    }
    func jump(
      to target: @escaping @MainActor () -> CGFloat, arrived: @escaping @MainActor () -> Void = {}
    ) {
      cancelJump()
      probe("transcript jump", "\(target()), \(follow)")
      guard animatesJumps, isShown, let win = unsafe clipView.window,
        let scr = win.screen ?? NSScreen.main
      else {
        move(to: target())
        arrived()
        return
      }
      let start = nowTime()
      curJump = TableJump(start: offY, startedAt: start, target: target, arrived: arrived)
      let link = scr.displayLink(target: self, selector: #selector(jumpStep(_:)))
      link.preferredFrameRateRange = DisplayCadence.interactive
      jumpLink = link
      link.add(to: .main, forMode: .common)
      after(0.3) { if $0.curJump?.startedAt == start { $0.advanceJump(at: nowTime()) } }
    }
    @objc private func jumpStep(_ link: CADisplayLink) {
      if jumpLink === link { advanceJump(at: link.targetTimestamp) }
    }
    private func advanceJump(at time: CFTimeInterval) {
      guard let jump = curJump else { return }
      let (off, done) = jump.origin(at: time)
      move(to: off)
      guard done, curJump?.startedAt == jump.startedAt else { return }
      cancelJump()
      jump.arrived()
    }
    func cancelJump() {
      jumpLink?.invalidate()
      (jumpLink, curJump) = (nil, nil)
      stopSeekingTop()
    }
    func scrolls(for event: NSEvent) -> Bool {
      let (mods, page) = (
        event.modifierFlags.intersection([.command, .option, .control, .shift]),
        max(40, visibleHeight - 40)
      )
      guard let key = event.charactersIgnoringModifiers?.utf16.first.map(Int.init) else {
        return false
      }
      let target: CGFloat
      switch (key, mods) {
      case (NSUpArrowFunctionKey, []): target = offY - 40
      case (NSDownArrowFunctionKey, []): target = offY + 40
      case (NSPageUpFunctionKey, []), (0x20, .shift): target = offY - page
      case (NSPageDownFunctionKey, []), (0x20, []): target = offY + page
      case (NSHomeFunctionKey, []):
        readerScrolled()
        moveToTop()
        return true
      case (NSEndFunctionKey, []):
        measureEnd()
        target = maximumOffset
      default:
        guard let type = actions.typeIntoComposer,
          event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
          let chars = event.characters, chars.count == 1, chars != " ",
          let scalar = chars.unicodeScalars.first, scalar.value < 0xF700,
          !CharacterSet.controlCharacters.contains(scalar)
        else { return false }
        type(chars)
        return true
      }
      readerScrolled()
      move(to: target)
      return true
    }
    func accessibilityRows() -> [Any] {
      if !isAssistive { setReadByAssistiveClient(true) }
      var mounted: [Int: [Any]] = [:]
      eachCell { idx, cell in
        mounted[idx] = unsafe NSAccessibility.unignoredChildren(from: [cell])
      }
      return a11yHist.children(ids: model.ids, mounted: mounted) {
        TranscriptRowElement(controller: self, table: tableView, rowID: $0)
      }
    }
    func accessibilityLabel(for id: String) -> String? {
      rowOf(id).flatMap { idx in
        a11yHist.label(for: id, version: rowVer(idx)) { model.rows[idx].accessibilityText }
      }
    }
    func screenFrame(of id: String) -> NSRect {
      guard let idx = rowOf(id), idx < tableView.numberOfRows, let win = unsafe tableView.window
      else { return .zero }
      return win.convertToScreen(tableView.convert(rowRect(idx), to: nil))
    }
    func setReadByAssistiveClient(_ isRead: Bool) {
      guard isRead != isAssistive else { return }
      isAssistive = isRead
      probe("transcript assistive client", "\(isRead)")
      if isRead {
        textStyle.defersTableFields = false
        AssistiveClientNotice.write(usesTable: true)
        let rng = tableView.rows(in: tableView.visibleRect)
        if rng.length > 0 {
          tableView.reloadData(
            forRowIndexes: .init(integersIn: rng.location..<(rng.location + rng.length)),
            columnIndexes: [0])
        }
      } else {
        a11yHist = .init()
      }
      unsafe NSAccessibility.post(element: tableView, notification: .layoutChanged)
    }
  }
  @MainActor struct TableJump {
    let (start, startedAt, target, arrived):
      (CGFloat, CFTimeInterval, @MainActor () -> CGFloat, @MainActor () -> Void)
    func origin(at now: CFTimeInterval) -> (offset: CGFloat, isDone: Bool) {
      let prog = min(1, max(0, (now - startedAt) / 0.25))
      return (start + (target() - start) * CGFloat(1 - pow(1 - prog, 3)), prog >= 1)
    }
  }
  nonisolated final class TranscriptRowElement: NSAccessibilityElement {
    weak var controller: TranscriptTableController?
    weak var table: NSView?
    let (rowID, sessionID): (String, String?)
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
        owner.flatMap { session == $0.sessionID ? $0.accessibilityLabel(for: id) : nil }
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
      if let seg = segment { return Self.text(seg) }
      if case .block(let ent) = content, case .footer(_, let txt) = ent.block { return txt }
      return nil
    }
    private static func text(_ seg: TurnSegment) -> String {
      switch seg {
      case .item(let item): text(item)
      case .worked(_, _, let items, _): items.map(text).nlJoined
      }
    }
    private static func text(_ item: TranscriptItem) -> String {
      switch item {
      case .message(let row): row.text
      case .activity(let row):
        [row.activity?.title, row.activity?.summary, row.text].compactMap(\.self)
          .filter { !$0.isEmpty }.csvJoined
      case .toolFragment(let frg):
        frg.entries.compactMap { $0.primary?.activity?.displayTitle }.nlJoined
      case .tools(_, let ents):
        ents.compactMap { $0.primary?.activity.map { "\($0.title) \($0.summary)" } }.nlJoined
      }
    }
  }
#endif
