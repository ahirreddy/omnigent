#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  @MainActor
  final class TranscriptCollectionController: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
    static let jumpLanding: TimeInterval = 0.6
    private(set) lazy var collectionView: UICollectionView = makeCollectionView()
    private var cellRegs: [TrCellKind: UICollectionView.CellRegistration<TranscriptCollectionCell, Int>] = [:]
    private func cellRegistration(for kind: TrCellKind) -> UICollectionView.CellRegistration<TranscriptCollectionCell, Int> {
      if let reg = cellRegs[kind] { return reg }
      let reg = UICollectionView.CellRegistration<TranscriptCollectionCell, Int> { [weak self] cell, _, idx in
        self?.configure(cell, at: idx)
      }
      cellRegs[kind] = reg
      return reg
    }
    lazy var textStyle = TranscriptCollectionTextStyle(environment: environment, disclosures: disclosures)
    let (layout, environment, disclosures, flashObs, position, scrollFeed) = (
      TranscriptCollectionLayout(), TrEnv(), TranscriptDisclosures(), TranscriptObservation(),
      TranscriptReadingPosition(), TranscriptScrollFeed()
    )
    var pool = TranscriptTableCellPool<any TrRowView>(
      shownID: { if case .cliText = $0.kind { nil } else { $0.shownID } }, kind: { $0.kind })
    var (model, offsets, prewarmed, historyPrefetch) = (
      TranscriptTableModel(), TranscriptRowOffsets(), TranscriptPrewarmWindow(), TranscriptHistoryPrefetch()
    )
    var (measHosts, prewarmDef, pendingRows, notes, passes) = (
      [:] as [TrCellKind: any TrRowView], [:] as [String: CFTimeInterval],
      [:] as [ObjectIdentifier: any TrRowView], Set<String>(), Set<TrPass>()
    )
    var (state, actions, insets, metrics, sessionID, pendShow, readingPlace) = (
      nil as ConvState?, TrActs(), UIEdgeInsets.zero, nil as TranscriptTableMetrics?,
      nil as String?, nil as (id: String, placement: Placement)?, nil as TranscriptReadingPlace?
    )
    var (itemCount, prefetchGen, measurements) = (0, 0, 0)
    var (loaded, configuring, kindsChanged, isCLI, needsFraming, isShown, isAdjusting, isUserScrolling, isJumpingToEnd) = (
      false, false, false, false, false, true, false, false, false
    )
    var (laidSize, laidOutOffset, visibleRange, prefetchCur, kbdAnim) = (
      CGSize.zero, CGFloat(0), 0..<0, nil as (above: Int, below: Int)?, nil as (curve: UInt, ends: CFTimeInterval)?
    )
    private weak var quoteSheet: UINavigationController?
    var follow = TrFollow() { didSet { if follow.pill != oldValue.pill { schedulePill() } } }
    var (showPill, visibleRowsChanged): ((TrFollow.Pill) -> Void, (TrIndex, Range<Int>) -> Void) = ({ _ in }, { _, _ in })
    var (sourceTopRow, holdRows, releaseRows, linkedMessageID, locateMessage):
      (() -> String?, () -> Void, () -> Void, () -> String?, (String) -> String?) = ({ nil }, {}, {}, { nil }, { _ in nil })
    private func path(_ idx: Int) -> IndexPath { IndexPath(item: idx, section: 0) }
    private func curIdx(of shown: TranscriptTableShown?) -> Int? {
      guard let shown, let idx = rowOf(shown.id), shown.version == rowVer(idx), abs(shown.width - wid) < 0.5 else { return nil }
      return idx
    }
    private func setEnv(_ vals: TabCtx, session: String?, isCLI: Bool) {
      var env = vals
      env.selectAcrossMessages = isCLI ? nil : session.map { SelectTranscriptMessages(controller: self, session: $0) }
      environment.values = env
    }
    private func makeCollectionView() -> UICollectionView {
      layout.owner = self
      let cvw = TranscriptCollectionView(frame: .zero, collectionViewLayout: layout)
      (
        cvw.owner, cvw.backgroundColor, cvw.contentInsetAdjustmentBehavior,
        cvw.automaticallyAdjustsScrollIndicatorInsets, cvw.alwaysBounceVertical,
        cvw.showsHorizontalScrollIndicator, cvw.keyboardDismissMode, cvw.isPrefetchingEnabled,
        cvw.allowsSelection, cvw.selfSizingInvalidation, cvw.dataSource, cvw.delegate
      ) = (self, .clear, .never, false, true, false, .interactive, false, false, .disabled, self, self)
      NotificationCenter.default.addObserver(
        self, selector: #selector(keyboardWillChangeFrame),
        name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
      return cvw
    }
    func update(rows: TrRows, state: ConvState, actions: TrActs, isCLI: Bool, environment values: TabCtx) {
      _ = collectionView
      let (switched, prev) = (state.header.id != sessionID, self.state)
      if switched { textStyle.cliMessages = BoundedCache(limit: 256) }
      if environment.values == nil || switched || self.isCLI != isCLI {
        setEnv(environment.values ?? values, session: state.header.id, isCLI: isCLI)
        metrics = TranscriptTableMetrics(values)
        syncTextStyle(values, wrapsCode: textStyle.wrapsCode)
      }
      (self.actions, self.isCLI, self.state) = (actions, isCLI, state)
      if switched {
        dismissQuote()
        stopSeekingTop()
        resetSession(state.header.id)
      }
      watchFlash()
      let widAnc = readingAnchor(atOffset: laidOutOffset)
      if syncWidth() { widthChanged(keeping: widAnc) }
      let (anc, pageAnc) = (readingAnchor(), readingAnchor(belowHeader: true))
      let chg = model.replaceRows(rows)
      if !chg.isEmpty { apply(chg) }
      if !frameIfReady(), !chg.isEmpty {
        let tgt = chg.inserted.lowerBound == 1 && !chg.inserted.isEmpty ? pageAnc : anc
        keepReader(tgt, isNew: prev?.revision != state.revision)
      }
      finishUpdate(prev: prev, state: state, chg: chg)
    }
    func environmentChanged(_ values: TabCtx, wrapsCode: Bool = true) {
      setEnv(values, session: sessionID, isCLI: isCLI)
      syncTextStyle(values, wrapsCode: wrapsCode)
      let next = TranscriptTableMetrics(values)
      guard next != metrics else { return }
      metrics = next
      deferOnce(.met) { ctrl in
        guard ctrl.hasRows, ctrl.isSynced else { return }
        let anc = ctrl.readingAnchor()
        ctrl.model.invalidateHeights()
        ctrl.rebuildAndAnchor(keeping: anc)
      }
    }
    private func rebuildAndAnchor(keeping anchor: ReadingAnchor?, framing: Bool = false) {
      for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
        guard let host = cell.host, let id = host.shownID, let idx = rowOf(id), needsMeas(idx) else { continue }
        if host.kind == cellKind(at: idx) { measure(idx, with: host) } else { reconfig(idx) }
      }
      rebuildOffsets()
      queuePrefetch()
      if framing, frameIfReady() { return }
      if follow.layoutGrew() { pinBottom() } else { restore(anchor, prop: true) }
    }
    func apply(_ chg: TrChange) {
      textStyle.streaming.removeFinished(in: model)
      if chg.orderChanged {
        let (rem, ins) = (chg.removed, chg.inserted)
        func applyOrder() {
          itemCount = rowCnt
          offsets.replace(rem, with: ins) { model.givenHeight(at: $0) }
          layout.invalidateLayout()
        }
        if !loaded || rem.count + ins.count > 200 {
          for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
            if let host = cell.host {
              cell.setMounted(false)
              host.didLeaveScreen()
            }
          }
          applyOrder()
          loaded = false
          collectionView.reloadData()
        } else {
          let (del, add) = (rem.map(path), ins.map(path))
          UIView.performWithoutAnimation {
            collectionView.performBatchUpdates(
              { [self] in
                applyOrder()
                collectionView.deleteItems(at: del)
                collectionView.insertItems(at: add)
              }, completion: nil)
          }
        }
        if !rem.isEmpty { pool.keep { rowOf($0) != nil } }
        prefetchCur = nil
      }
      let noted = IndexSet(
        chg.changed.filter { idx in
          guard let host = realizedHost(at: idx) else { return false }
          if host.kind != cellKind(at: idx) {
            reconfig(idx)
            return false
          }
          return measure(idx, with: host)
        })
      noteHeights(noted)
    }
    func rebuildOffsets() {
      offsets.rebuild(count: itemCount) { model.provideHeight(at: $0) }
      layout.invalidateLayout()
    }
    func frame(ofRow idx: Int) -> CGRect { cgRect(insets.left, offsets.top(of: idx), wid, max(1, offsets.height(of: idx))) }
    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int {
      loaded = true
      return itemCount
    }
    func collectionView(_ cvw: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
      let kind = hasRow(path.item) ? cellKind(at: path.item) : .hosted(.answer)
      return cvw.dequeueConfiguredReusableCell(using: cellRegistration(for: kind), for: path, item: path.item)
    }
    func configure(_ cell: TranscriptCollectionCell, at idx: Int) {
      guard hasRow(idx) else { return }
      configuring = true
      defer { configuring = false }
      let (id, kind) = (rowID(idx), cellKind(at: idx))
      var host: any TrRowView
      if let exact = pool.takeExact(id: id, kind: kind) {
        if let held = cell.host, held !== exact, let old = cell.detach() { pool.park(old) }
        host = exact
      } else if let held = cell.host, held.kind == kind {
        host = held
      } else {
        if let old = cell.detach() { pool.park(old) }
        host = keptView(at: idx)
      }
      if cell.host === host { cell.setMounted(true) }
      present(idx, in: host)
      if host.shownID != id {
        if cell.host === host, let old = cell.detach() { pool.park(old) } else { pool.park(host) }
        host = keptView(at: idx)
        present(idx, in: host)
      }
      cell.attach(host)
    }
    func collectionView(_: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt _: IndexPath) {
      guard let cell = cell as? TranscriptCollectionCell, let host = cell.host else { return }
      cell.setMounted(false)
      host.didLeaveScreen()
    }
    func collectionView(_: UICollectionView, canFocusItemAt _: IndexPath) -> Bool { false }
    func keptView(at idx: Int) -> any TrRowView {
      let kind = cellKind(at: idx)
      return pool.take(id: rowID(idx), kind: kind) ?? makeRowView(kind)
    }
    private func makeRowView(_ kind: TrCellKind) -> any TrRowView {
      let view: any TranscriptNativeCellView & TranscriptCollectionRowView
      switch kind {
      case .cliText: return TranscriptCollectionCLIMessage(style: textStyle)
      case .native(.cliFooter): return TranscriptCollectionCLIFooter(style: textStyle)
      case .smartRouting, .sentMessage, .toolSummary, .native(.tools): return makeToolHost(kind)
      case .text(.activity): view = TranscriptCollectionSideQuestion(style: textStyle)
      case .text:
        let txt = TranscriptCollectionTextView(style: textStyle)
        (txt.sizeChanged, txt.drawingLanded, txt.redrawPosition, txt.cannotDraw) = (
          { [weak self] in self?.scheduleRemeasure($0) }, { [weak self] in self?.drawingLanded($0) },
          { [weak self] in self?.redrawPosition(ofRow: $0) },
          { [weak self] id in if let self, !configuring, let idx = rowOf(id) { reconfig(idx) } }
        )
        return txt
      case .native(.header): view = TranscriptHistoryCell(style: textStyle) { [weak self] in self?.requestOlder() }
      case .native(.footer): view = TranscriptWorkingFooterView(style: textStyle)
      case .native(.activity): view = TranscriptSystemNoticeCell(style: textStyle, disclosures: disclosures)
      case .native(.worked): view = TranscriptFoldCell(style: textStyle, disclosures: disclosures)
      case .native(.answer): view = TranscriptCollectionImageCell(style: textStyle)
      default:
        let host = TranscriptCollectionRowHost(environment: environment)
        host.heightChanged = { [weak self] host, hgt in
          guard let self, let shown = host.shown, curIdx(of: shown) != nil,
            model.heights.isCurrent(shown.id, version: shown.version, width: wid),
            let meas = model.heights.measurement(of: shown.id),
            abs(hgt.rounded(.up) - meas.height) >= 1, host.remeasures < 2
          else { return }
          host.remeasures += 1
          scheduleRemeasure(host)
        }
        return host
      }
      view.sizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
      return view
    }
    func present(_ idx: Int, in host: any TrRowView) {
      if needsMeas(idx) {
        if measure(idx, with: host) { noteNextPass(idx) }
      } else {
        host.show(model.rows[idx], version: rowVer(idx), width: wid)
      }
    }
    func realizedHost(at idx: Int) -> (any TrRowView)? {
      guard hasRow(idx), idx < itemCount,
        let host = (collectionView.cellForItem(at: path(idx)) as? TranscriptCollectionCell)?.host,
        host.shownID == rowID(idx)
      else { return nil }
      return host
    }
    @discardableResult func measure(_ idx: Int, with host: any TrRowView) -> Bool {
      guard wid > 0 else { return false }
      let row = model.rows[idx]
      host.show(row, version: rowVer(idx), width: wid)
      guard host.shownID == row.id else {
        if !configuring { reconfig(idx) }
        return measureAway(idx)
      }
      return record(host.idealHeight(at: wid), at: idx)
    }
    private func quickHeight(_ idx: Int, draws: Bool) -> CGFloat? {
      if let cli = textStyle.cliMessage(model.rows[idx], version: rowVer(idx)),
        let hgt = textStyle.cliLayout(for: cli, width: wid)?.height
      { return hgt }
      guard let msg = txtMsg(idx), msg.usesDrawingHeight else { return nil }
      if let hgt = textStyle.measuredHeight(of: msg, width: wid, draws: draws) { return hgt }
      textStyle.keepHosted(rowID(idx), version: rowVer(idx))
      return nil
    }
    func measureKeeping(_ idx: Int) -> Bool {
      let kind = cellKind(at: idx)
      if let host = realizedHost(at: idx), host.kind == kind { return measure(idx, with: host) }
      if let msg = txtMsg(idx), msg.usesDrawingHeight {
        let id = rowID(idx)
        if let mWid = model.heights.measurement(of: id)?.width, abs(mWid - wid) >= 0.5,
          !textStyle.readyToMeasure(msg, width: wid), let view = pool.take(id: id, kind: kind)
        {
          defer { pool.park(view) }
          if view.shownID == id { return measure(idx, with: view) }
        }
      }
      if let hgt = quickHeight(idx, draws: true) { return record(hgt, at: idx) }
      let host = keptView(at: idx)
      let chg = measure(idx, with: host)
      pool.park(host)
      return chg
    }
    func measureAway(_ idx: Int) -> Bool {
      if let hgt = quickHeight(idx, draws: false) { return record(hgt, at: idx) }
      let kind = cellKind(at: idx)
      let host = measHosts[kind] ?? makeRowView(kind)
      measHosts[kind] = host
      return measure(idx, with: host)
    }
    func noteInPlace(_ indexes: IndexSet) {
      guard !indexes.isEmpty, isSynced else { return }
      offsets.update(indexes) { model.provideHeight(at: $0) }
      layout.invalidateLayout()
    }
    func noteNextPass(_ idx: Int) {
      notes.insert(rowID(idx))
      deferOnce(.note) { ctrl in
        let noted = IndexSet(ctrl.notes.compactMap { ctrl.rowOf($0) })
        ctrl.notes = []
        ctrl.noteHeights(noted)
      }
    }
    func drawingLanded(_ view: TranscriptCollectionTextView) {
      guard let idx = curIdx(of: view.shown), record(view.idealHeight(at: wid), at: idx) else { return }
      noteHeights([idx], prop: true)
    }
    func prefetch(_ gen: Int, from offset: CGFloat) {
      guard canPrefetch(gen) else { return }
      let now = offY
      if abs(now - offset) >= 0.5 {
        after(Self.prefetchDelay) { $0.prefetch(gen, from: now) }
        return
      }
      var (cur, noted) = (prefetchCur ?? startingCursor(), IndexSet())
      let ((_, reach, kept), stop) = (prefetchRegions(), nowTime() + 0.002)
      if cur.above >= 0 || cur.below < rowCnt { prewarmAround() }
      func visit(_ idx: Int) -> PrefetchStep {
        let res = visitPrefetch(idx, reach, kept) { rowIdx, _, isNear in
          if awaitsPrewarm(rowIdx, near: isNear) { return .next }
          prewarmDef[rowID(rowIdx)] = nil
          return nil
        }
        if res.changed { noted.insert(idx) }
        return res.step
      }
      cur = runPrefetch(cur, until: stop, visit)
      prefetchCur = cur
      for id in Array(prewarmDef.keys) where nowTime() < stop {
        if let idx = rowOf(id), needsMeas(idx), visit(idx) != .stop { continue }
        prewarmDef[id] = nil
      }
      noteHeights(noted)
      let isDone = cur.above < 0 && cur.below >= rowCnt
      if isDone, prewarmDef.isEmpty {
        let finished = offsets.rows(from: kept.minY, to: kept.maxY).allSatisfy { idx in
          guard let figs = pendingTable(at: idx) else { return true }
          guard nowTime() < stop else { return false }
          figs.layoutIfNeeded()
          return true
        }
        if finished { return }
      }
      let settled = offY
      after(isDone ? 0.1 : 0.008) { $0.prefetch(gen, from: settled) }
    }
    func scrollViewShouldScrollToTop(_: UIScrollView) -> Bool {
      follow.readEarlier()
      return true
    }
    func scrollViewDidScrollToTop(_: UIScrollView) { checkOlderHistory() }
    func moveToTop() { if let first = model.rows.first { show(first.id, at: .top) } }
  }
  extension TranscriptCollectionController {
    func willLayout() -> Bool {
      guard !isAdjusting, isShown else { return false }
      let resized = bnd.size != laidSize
      if resized {
        laidSize = bnd.size
        viewportResized()
      }
      if itemCount > 0, itemCount == rowCnt, wid > 0 {
        adjusting {
          var (top, moved) = (offY, false)
          let (hgt, upward, stop, keepsEnd) = (
            bnd.height, top < laidOutOffset, nowTime() + 0.0015, follow.layoutGrew() && isNearBottom
          )
          if top != laidOutOffset, textStyle.isEnabled {
            let reach = hgt * (Self.lookahead + 2)
            focusPrewarms(at: upward ? top : top + hgt, dir: upward ? -1 : 1)
            prewarmRows(from: upward ? top - reach : top + hgt, to: upward ? top : top + hgt + reach, upward: upward, scroll: true)
          }
          for _ in 0..<2 {
            let (anc, noted) = (readingAnchor(atOffset: top), measureWin(top, hgt, upward, stop))
            guard !noted.isEmpty else { break }
            noteInPlace(noted)
            moved = true
            if keepsEnd {
              top = maximumOffset
            } else if let anc, let idx = rowOf(anc.id) {
              top = offsets.top(of: idx) + anc.offset - insets.top
            } else {
              break
            }
          }
          if moved, !isJumpingToEnd, abs(top - offY) >= 0.5 { collectionView.contentOffset.y = top }
          laidOutOffset = top
        }
      }
      return resized
    }
    func viewportResized() {
      let anc = readingAnchor(atOffset: laidOutOffset)
      if syncWidth() { widthChanged(keeping: anc) } else if !frameIfReady(), follow.layoutGrew() { pinBottom() }
    }
    func widthChanged(keeping anchor: ReadingAnchor?) {
      guard itemCount == rowCnt else { return }
      if textStyle.isEnabled { textStyle.redraws.focus(at: Double(midY)) }
      defer { prewarmAround() }
      rebuildAndAnchor(keeping: anchor, framing: true)
    }
    func scrollViewDidScroll(_: UIScrollView) { if !isAdjusting { didScrollViewport() } }
    func scrollViewWillBeginDragging(_: UIScrollView) { scrollPhaseChanged(isScrolling: true) }
    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate dec: Bool) { if !dec { scrollPhaseChanged(isScrolling: false) } }
    func scrollViewDidEndDecelerating(_: UIScrollView) { scrollPhaseChanged(isScrolling: false) }
    func scrollViewDidEndScrollingAnimation(_: UIScrollView) {
      isJumpingToEnd = false
      landAtEnd()
    }
    func landAtEnd() {
      guard follow.layoutGrew(), !collectionView.isDragging, !collectionView.isDecelerating, maximumOffset - offY >= 0.5 else { return }
      pinBottom()
    }
    func scrollPhaseChanged(isScrolling: Bool) {
      guard isScrolling != isUserScrolling else { return }
      isUserScrolling = isScrolling
      if isScrolling {
        stopSeekingTop()
        scrollFeed.moved(to: offY + insets.top)
        isJumpingToEnd = false
      }
      finishScrollPhase(isScrolling)
    }
    func move(to offset: CGFloat, animated: Bool = false) {
      let tgt = min(max(offset, minimumOffset), maximumOffset)
      let pos = cgPoint(collectionView.contentOffset.x, tgt)
      if animated {
        collectionView.setContentOffset(pos, animated: true)
      } else if collectionView.isDragging || collectionView.isDecelerating {
        (collectionView.contentOffset, laidOutOffset) = (pos, tgt)
      } else {
        collectionView.setContentOffset(pos, animated: false)
        (isJumpingToEnd, laidOutOffset) = (false, tgt)
      }
      follow.geometryChanged(isNearBottom: isNearBottom)
    }
    func restore(_ anchor: ReadingAnchor?, prop: Bool = false) {
      guard let anchor, let idx = rowOf(anchor.id), idx < offsets.count else { return }
      let into = prop ? anchor.fraction * offsets.height(of: idx) : anchor.offset
      let off = offsets.top(of: idx) + into - insets.top
      if abs(off - offY) >= 0.5 { move(to: off) }
    }
    func pinBottom(animated: Bool = false) {
      guard rowCnt > 0, isSynced else { return }
      measureEnd()
      if animated { isJumpingToEnd = true }
      move(to: maximumOffset, animated: animated)
    }
    func jumpToLatest() {
      stopSeekingTop()
      follow.jumpToLatest()
      let anim = maximumOffset - offY < visibleHeight * 1.5 && !(environment.values?.accessibilityReduceMotion ?? false)
      pinBottom(animated: anim)
      if anim { after(Self.jumpLanding) { $0.landAtEnd() } }
    }
    func setInsets(_ edges: ContentInsets) {
      let rtl = collectionView.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let next = UIEdgeInsets(top: edges.top, left: rtl ? edges.trailing : edges.leading, bottom: edges.bottom, right: rtl ? edges.leading : edges.trailing)
      guard next != insets else { return }
      let (anc, sides, cvw) = (readingAnchor(), next.left != insets.left || next.right != insets.right, collectionView)
      let apply = { [self] in
        insets = next
        cvw.contentInset = .init(top: next.top, left: 0, bottom: next.bottom, right: 0)
        cvw.verticalScrollIndicatorInsets = .init(top: next.top, left: 0, bottom: next.bottom, right: next.right)
        if sides, syncWidth() { widthChanged(keeping: anc) }
        else if follow.layoutGrew() { pinBottom() }
        else { restore(anc) }
      }
      let now = nowTime()
      if let kbd = kbdAnim, now < kbd.ends {
        UIView.animate(
          withDuration: kbd.ends - now, delay: 0,
          options: [.init(rawValue: kbd.curve << 16), .beginFromCurrentState, .allowUserInteraction], animations: apply)
      } else {
        apply()
      }
    }
    @objc func keyboardWillChangeFrame(_ note: Notification) {
      let info = note.userInfo
      let dur = info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double
      let crv = info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt
      kbdAnim = dur.flatMap { secs in secs > 0 ? crv.map { ($0, nowTime() + secs) } : nil }
    }
    func setShown(_ isShown: Bool) {
      guard isShown != self.isShown else { return }
      if !isShown { savePlace() }
      self.isShown = isShown
      guard isShown else { return }
      collectionView.setNeedsLayout()
      if !needsFraming { frameLinked() }
      checkOlderHistory()
      queuePrefetch()
    }
    func txtMsg(_ idx: Int) -> TrMsg? { hasRow(idx) ? textStyle.message(for: model.rows[idx], version: rowVer(idx)) : nil }
    func cellKind(at idx: Int) -> TrCellKind {
      let row = model.rows[idx]
      if textStyle.cliMessage(row, version: rowVer(idx)) != nil { return .cliText(row.kind) }
      if row.kind == .cliFooter, textStyle.cli != nil { return .native(.cliFooter) }
      switch row.content {
      case .header(let hdr) where hdr.usesNativeCollectionHeader: return .native(.header)
      case .footer(let ftr) where ftr.usesNativeWorkingLine: return .native(.footer)
      case .segment where row.kind == .worked: return .native(.worked)
      default: break
      }
      if row.systemNotice != nil { return .native(.activity) }
      if row.sideQuestion != nil { return .text(.activity) }
      if let kind = row.nativeToolKind { return kind }
      guard let msg = txtMsg(idx) else { return .hosted(row.kind) }
      return msg.collectionImage == nil ? .text(row.kind) : .native(.answer)
    }
    func redrawPosition(ofRow id: String) -> Double? {
      guard let idx = rowOf(id), idx < offsets.count else { return nil }
      prewarmed[id] = rowVer(idx)
      return Double(frame(ofRow: idx).midY)
    }
    func reconfig(_ idx: Int) {
      guard idx < itemCount, let cell = collectionView.cellForItem(at: path(idx)) as? TranscriptCollectionCell else { return }
      configure(cell, at: idx)
      noteNextPass(idx)
    }
    func awaitsPrewarm(_ idx: Int, near: Bool = false, track: Bool = true) -> Bool {
      guard let msg = txtMsg(idx), textStyle.hasPrewarms, textStyle.canPrewarm(msg, width: wid), msg.split.cited.isEmpty else { return false }
      let draws = !track || near || !msg.usesDrawingHeight
      if draws ? textStyle.readyToMeasure(msg, width: wid) : textStyle.isBuilt(msg) { return false }
      if track {
        let (id, now) = (rowID(idx), nowTime())
        if let since = prewarmDef[id] { return now - since < 0.5 }
        prewarmDef[id] = now
      }
      if draws {
        let rect = frame(ofRow: idx)
        prewarmRows(from: rect.minY, to: rect.maxY)
      }
      return true
    }
    func syncTextStyle(_ values: TabCtx, wrapsCode: Bool) {
      let prev = (textStyle.cli, textStyle.isEnabled, textStyle.wrapsCode, textStyle.images.generation)
      let previews = textStyle.images.previews
      guard textStyle.refresh(from: values, wrapsCode: wrapsCode) else { return }
      prewarmed = .init()
      textStyle.notePrewarms(width: wid)
      let cur = (textStyle.cli, textStyle.isEnabled, textStyle.wrapsCode, textStyle.images.generation)
      if cur != prev || previews !== textStyle.images.previews { kindsChanged = true }
      deferOnce(.sty) { $0.textStyleChanged() }
    }
    func textStyleChanged() {
      let chg = kindsChanged
      kindsChanged = false
      guard itemCount == rowCnt, wid > 0 else { return }
      let anc = readingAnchor()
      if chg { model.invalidateHeights() }
      var noted = IndexSet()
      for case let cell as TranscriptCollectionCell in collectionView.visibleCells {
        guard let idx = collectionView.indexPath(for: cell)?.item, hasRow(idx) else { continue }
        if cell.host?.kind != cellKind(at: idx) {
          configure(cell, at: idx)
          noted.insert(idx)
        } else if let host = cell.host, host.kind?.isHosted == false, measure(idx, with: host) {
          noted.insert(idx)
        }
      }
      if chg { rebuildAndAnchor(keeping: anc) } else { noteHeights(noted) }
    }
    func prewarmRows(from minY: CGFloat, to maxY: CGFloat, upward: Bool = false, scroll: Bool = false) {
      guard textStyle.isEnabled, isSynced, minY < maxY else { return }
      prewarmMessages(offsets.rows(from: minY, to: maxY), upward: upward, scroll: scroll) { idx in
        let (id, ver) = (rowID(idx), rowVer(idx))
        guard prewarmed[id] != ver, let msg = txtMsg(idx), textStyle.canPrewarm(msg, width: wid) else { return nil }
        prewarmed[id] = ver
        return msg
      }
    }
    func prepareNextTable(above: Bool, until deadline: CFTimeInterval) {
      guard !isAdjusting, isShown, textStyle.isEnabled, itemCount == rowCnt, offsets.count == itemCount, nowTime() < deadline else { return }
      let reach = bnd.height * Self.lookahead
      let rows = offsets.rows(from: above ? bnd.minY - reach : bnd.maxY, to: (above ? bnd.minY - reach : bnd.maxY) + reach)
      for dist in 0..<rows.count {
        let idx = above ? rows.upperBound - 1 - dist : rows.lowerBound + dist
        guard nowTime() < deadline else { return }
        guard model.rows[idx].kind == .answer, !needsMeas(idx), !frame(ofRow: idx).intersects(bnd),
          let msg = txtMsg(idx), msg.split.separatesTable, msg.tableForLookahead != nil
        else { continue }
        let row = model.rows[idx]
        if pool.parkedCell(for: row.id) != nil {
          guard let grid = pendingTable(at: idx) else { continue }
          grid.layoutIfNeeded()
        } else {
          guard msg.split.cited.isEmpty, realizedHost(at: idx) == nil, textStyle.readyToMeasure(msg, width: wid),
            cellKind(at: idx) == .text(.answer), nowTime() < deadline
          else { continue }
          let host = keptView(at: idx)
          host.show(row, version: rowVer(idx), width: wid)
          pool.park(host)
        }
        return
      }
    }
    private func pendingTable(at idx: Int) -> TranscriptCollectionFigures? {
      guard let view = pool.parkedCell(for: rowID(idx)) as? TranscriptCollectionTextView,
        view.message?.split.separatesTable == true, let figs = view.figures, figs.height <= bnd.height, figs.layer.needsLayout()
      else { return nil }
      return figs
    }
    func prewarmAround() {
      guard textStyle.isEnabled else { return }
      let (shown, _, kept) = prefetchRegions()
      focusPrewarms(at: shown.midY, dir: 0)
      prewarmRows(from: kept.minY, to: kept.maxY)
    }
    func focusPrewarms(at pos: CGFloat, dir: Int) {
      guard textStyle.isEnabled else { return }
      for pwr in [MessageTextRunPrewarm.answers, .prompts] { pwr.focus(at: Double(pos), direction: dir) }
    }
    func selectAcrossMessages(_ rowID: String, selection: TranscriptQuoteAnchor?) {
      guard let idx = rowOf(rowID), let sessionID, quoteSheet == nil, collectionView.window != nil,
        let start = selection.map({ TranscriptQuotePicker.Message(id: rowID, text: $0.text) }) ?? quoteMessage(at: idx)
      else { return }
      let picker = TranscriptQuotePicker(start: start, selection: selection?.selection)
      picker.neighbor = { [weak self] id, earlier in
        guard let self, self.sessionID == sessionID, let pos = rowOf(id) else { return nil }
        let (step, end) = earlier ? (-1, 0) : (1, rowCnt - 1)
        return stride(from: pos + step, through: end, by: step).lazy.compactMap(quoteMessage).first
      }
      @MainActor func guarded(_ act: (@MainActor (String) -> Void)?) -> ((String) -> Void)? {
        guard let act else { return nil }
        return { [weak self] text in
          if self?.sessionID == sessionID { act(text) }
        }
      }
      (picker.reply, picker.ask) = (guarded(actions.replyWithSelection), guarded(actions.askInSideChat))
      let nav = UINavigationController(rootViewController: picker)
      nav.setToolbarHidden(false, animated: false)
      quoteSheet = nav
      collectionView.presentFromFront(nav)
    }
    private func quoteMessage(at idx: Int) -> TranscriptQuotePicker.Message? {
      let row = model.rows[idx]
      guard let pal = textStyle.palette, let msg = TrMsg.make(row, ramp: textStyle.ramp, commands: textStyle.promptCommands) else { return nil }
      let text = msg.entries.compactMap { entry -> String? in
        switch entry {
        case .accessory(.collapsedOrigin(_, let preview)): return preview
        case .piece(let piece):
          switch piece.content {
          case .text(let blocks):
            var bld = MessageTextBuilder(palette: pal)
            let doc = bld.document(blocks).text
            return doc.messageCopyText(in: nsRange(0, doc.length))
          case .block(.table(let tbl)): return String(MarkdownTableText.tsv(tbl).dropLast())
          case .block: return nil
          }
        default: return nil
        }
      }.filter { !$0.isEmpty }.nlJoined
      return text.isEmpty ? nil : TranscriptQuotePicker.Message(id: row.id, text: text)
    }
    func dismissQuote() {
      quoteSheet?.dismiss(animated: false)
      quoteSheet = nil
    }
  }
  extension TranscriptCollectionTextStyle {
    func readyToMeasure(_ msg: TrMsg, width: CGFloat) -> Bool {
      guard let key = documentKey(for: msg), let doc = MessageTextDocuments.shared.cached(key) else { return false }
      let txtW = textWidth(of: msg, width: width)
      return MessageTextSizes.shared.size(document: doc.serial, width: txtW) != nil
        && (msg.usesDrawingHeight || !canDraw(doc, width: txtW) || MessageTextRasters.shared.contains(rasterKey(for: doc, width: txtW)))
    }
    func canPrewarm(_ msg: TrMsg, width: CGFloat) -> Bool {
      guard msg.canPrewarmDrawing else { return false }
      guard msg.avatar != nil else { return true }
      let met = metrics(width: width)
      return met.promptWidth(layoutWidth) == msg.textWidth(met, layoutWidth: layoutWidth)
    }
  }
  struct TranscriptQuoteAnchor {
    let (text, selection): (String, NSRange)
    init(document: AttrStr, range: NSRange) {
      let pre = document.messageCopyText(in: nsRange(0, range.location)).utf16.count
      let pick = document.messageCopyText(in: range).utf16.count
      (text, selection) = (document.messageCopyText(in: nsRange(0, document.length)), nsRange(pre, pick))
    }
  }
  struct SelectTranscriptMessages: Equatable {
    weak var controller: TranscriptCollectionController?
    let session: String
    func callAsFunction(_ rowID: String, _ anchor: TranscriptQuoteAnchor?) {
      if let ctrl = controller, ctrl.sessionID == session { ctrl.selectAcrossMessages(rowID, selection: anchor) }
    }
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.controller === rhs.controller && lhs.session == rhs.session }
  }
  extension NativeViewContext {
    var selectAcrossMessages: SelectTranscriptMessages? {
      get { self[TypeKey<SelectTranscriptMessages>.self] }
      set { self[TypeKey<SelectTranscriptMessages>.self] = newValue }
    }
  }
#endif
