#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  private typealias TxtCell = TranscriptTableTextCell
  private typealias CLICell = TranscriptTableCLICell
  private typealias MsgPw = MessageTextPrewarm
  private typealias CLIPw = CLITextPrewarm
  extension TranscriptTableController {
    enum WidthHold: Hashable { case liveResize, columnMotion }
    enum WidthAnchor: Equatable {
      case top
      case middle(id: String, fraction: CGFloat)
    }
    static let holdsColumnMotion =
      UserDefaults.standard.string(forKey: "omnigent:transcript-column-motion") != "exact"
    static let pausesCursorRects =
      UserDefaults.standard.string(forKey: "omnigent:transcript-cursor-rects") == "paused"
    func txtMsg(_ idx: Int) -> TrMsg? {
      guard textStyle.isEnabled else { return nil }
      let (row, ver) = (model.rows[idx], rowVer(idx))
      let (exp, org) = (
        folds.isExpanded(row.id, isLive: false),
        folds.isExpanded(SessionOrigin.disclosureKey(row.id), isLive: false)
      )
      if let hit = textMsgs[row.id], hit.version == ver,
        hit.message?.promptFold.map({ ($0 == .expanded) == exp }) ?? true,
        hit.message?.originFold.map({ ($0 == .expanded) == org }) ?? true
      {
        return hit.message
      }
      let msg = TrMsg.make(
        row, ramp: textStyle.ramp, expandsPrompt: exp, expandsOrigin: org,
        commands: textStyle.promptCommands, attachmentOnlyAnswers: textStyle.usesNativeTableGrid,
        awaitingPrompts: textStyle.usesNativeTableGrid)
      textMsgs[row.id] = (ver, msg)
      return msg
    }
    func cellKind(at idx: Int) -> TrCellKind {
      let row = model.rows[idx]
      if cli.style.isEnabled, textStyle.usesNativeTableGrid {
        switch row.content {
        case .footer(let ftr) where ftr.standaloneCLIWorking != nil: return .cliText(.footer)
        case .header(let hdr)
        where hdr.isCLI && hdr.plan != nil && hdr.superseded == nil && hdr.empty == nil:
          return .native(.header)
        default: break
        }
      }
      if cliText(at: idx) != nil { return .cliText(row.kind) }
      if txtMsg(idx) != nil || textStyle.streaming.message(for: row, style: textStyle) != nil {
        return .text(row.kind)
      }
      switch row.kind {
      case .activity:
        if let kind = row.disclosureKind(style: textStyle) { return .disclosure(kind) }
        if row.systemNotice != nil { return .systemNotice }
        if row.retryActivity != nil { return .retry }
        if row.activityMarker != nil { return .activityMarker }
        return textStyle.usesNativeTableGrid && row.answeredDecision != nil
          ? .native(.activity) : .hosted(.activity)
      case .tools:
        return environment.values != nil && !textStyle.usesNativeTableGrid
          ? .hosted(.tools) : (row.nativeToolKind ?? .hosted(.tools))
      default: return row.usesNativeCell ? .native(row.kind) : .hosted(row.kind)
      }
    }
    func keptCell(at idx: Int) -> any TrRowView {
      let kind = cellKind(at: idx)
      if let cell = pool.take(id: rowID(idx), kind: kind) { return cell }
      let cell = makeCell(kind)
      cell.idealSizeChanged = { [weak self] in self?.scheduleRemeasure($0) }
      return cell
    }
    func makeCell(_ kind: TrCellKind) -> any TrRowView {
      switch kind {
      case .hosted: TranscriptTableFittedCell(environment: environment)
      case .text: TxtCell(style: textStyle, folds: folds)
      case .cliText(let row):
        row == .footer
          ? TranscriptCLIWorkingCell(style: cli.style)
          : CLICell(style: cli.style, expansions: cli.expansions)
      case .smartRouting, .sentMessage, .toolSummary, .native(.tools): makeToolHost(kind)
      case .systemNotice: MacSystemNoticeCell(style: textStyle, folds: folds)
      case .retry: MacRetryCell(style: textStyle)
      case .disclosure(let kind): MacActivityDisclosureCell(kind, style: textStyle, folds: folds)
      case .activityMarker: MacActivityMarkerCell(style: textStyle)
      case .native(.header):
        TranscriptHistoryCell(style: textStyle, cli: cli.style, folds: folds) { [weak self] in
          self?.requestOlder()
        }
      case .native(.footer): TranscriptWorkingFooterView(style: textStyle)
      case .native(.activity): MacAnsweredDecisionCell(style: textStyle, folds: folds)
      case .native(.worked): TranscriptTableFoldCell(style: textStyle, folds: folds)
      case .native: TranscriptTableSpacerCell()
      }
    }
    func realizedCell(at idx: Int) -> (any TrRowView)? {
      guard hasRow(idx), idx < tableView.numberOfRows else { return nil }
      return tableView.view(atColumn: 0, row: idx, makeIfNecessary: false) as? any TrRowView
    }
    func measuredHeight(of cell: any TrRowView, at idx: Int) -> CGFloat {
      guard idx == 0, parkedHeight > 0, cell is TranscriptHistoryCell,
        case .header(let hdr) = model.rows[idx].content, hdr.plan == nil
      else { return cell.idealHeight }
      return max(cell.idealHeight, parkedHeight)
    }
    func measuringHeight(of cell: any TrRowView, at idx: Int) -> CGFloat {
      isMeasuring = true
      defer { isMeasuring = false }
      return measuredHeight(of: cell, at: idx)
    }
    func showRow(at idx: Int, in cell: any TrRowView) {
      #if DEBUG
        let prev = cell.shown
      #endif
      cell.show(model.rows[idx], version: rowVer(idx), width: wid)
      #if DEBUG
        if cell.shown != prev { _ = cell.countsRenders("row") }
      #endif
    }
    @discardableResult func measure(_ idx: Int, with cell: any TrRowView) -> Bool {
      guard wid > 0 else { return false }
      showRow(at: idx, in: cell)
      let hgt = measuringHeight(of: cell, at: idx)
      if textStyle.isLiveResizing { resizeMeas.insert(rowID(idx)) }
      return record(hgt, at: idx)
    }
    func measureKeeping(_ idx: Int) -> Bool {
      let kind = cellKind(at: idx)
      if let cell = realizedCell(at: idx), cell.kind == kind { return measure(idx, with: cell) }
      let cell = keptCell(at: idx)
      let chg = measure(idx, with: cell)
      pool.park(cell)
      return chg
    }
    func reloadAndNote(_ reloaded: IndexSet, _ noted: IndexSet) {
      if !reloaded.isEmpty {
        withoutAnimation { tableView.reloadData(forRowIndexes: reloaded, columnIndexes: [0]) }
      }
      noteHeights(noted)
    }
    func measureAhead(_ idx: Int) -> Bool {
      switch cellKind(at: idx) {
      case .text, .cliText: measureAway(idx)
      default: measureKeeping(idx)
      }
    }
    func measureAway(_ idx: Int) -> Bool {
      guard wid > 0 else { return false }
      if let text = cliText(at: idx),
        let hgt = CLICell.measuredHeight(of: text, style: cli.style, width: wid)
      {
        return record(hgt, at: idx)
      }
      let kind = cellKind(at: idx)
      if case .text = kind {
        if textStyle.streaming.message(for: model.rows[idx], style: textStyle) != nil {
          return measureKeeping(idx)
        }
        if let msg = txtMsg(idx) {
          let live = msg.split.pieces.contains { piece in
            guard case .block(let blk) = piece.content else { return false }
            if case .table = blk { return true }
            let key = MacMermaidCard.sourceKey(rowID: msg.row.id, piece: piece.id)
            return MacMermaidCard.request(for: blk, style: textStyle) != nil
              && folds.isExpanded(key, isLive: false)
          }
          if live { return measureKeeping(idx) }
          if let hgt = TxtCell.measuredHeight(
            of: msg, style: textStyle, width: wid, version: rowVer(idx),
            blockHeight: { blk, piece, wdt in
              let view = measBlock ?? TranscriptTableBlockView.make(environment: environment)
              measBlock = view
              view.show(blk, piece: piece, width: wdt)
              return view.idealHeight
            },
            accessorySize: { acc, id, wdt in
              let ren = TranscriptTableAccessoryRenderer(acc, style: self.textStyle, width: wdt)
              let view = self.measAcc[ren] ?? ren.make(style: self.textStyle)
              self.measAcc[ren] = view
              view.show(acc, rowID: id, width: wdt)
              return view.idealSize
            })
          {
            return record(hgt, at: idx)
          }
        }
      }
      let cell = measCells[kind] ?? makeCell(kind)
      measCells[kind] = cell
      let chg = measure(idx, with: cell)
      (cell as? TxtCell)?.releaseContent()
      return chg
    }
    func noteInPlace(_ indexes: IndexSet) {
      guard !indexes.isEmpty else { return }
      probeHeights(indexes)
      withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: indexes) }
      placeRows()
    }
    func placeRows() {
      tableView.enumerateAvailableRowViews { view, row in
        view.place(in: rowRect(row))
        view.layoutSubtreeIfNeeded()
      }
    }
    func syncTextStyle() {
      watchEnv()
      let scl = unsafe scrollView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor
      if let scl { textStyleChanged(textStyle.setScale(scl)) }
    }
    func watchEnv() {
      guard !envObs.isActive else { return }
      envObs.track({ _ = environment.values }, onChange: { [weak self] in self?.watchEnv() })
      textStyleChanged(textStyle.refresh() || cli.style.refresh())
    }
    func textStyleChanged(_ changed: Bool) {
      guard changed else { return }
      (textMsgs, prewarmed, prewarmTop) = ([:], .init(), nil)
      cli.forget()
      guard isSynced, wid > 0 else { return }
      var (reloaded, noted) = (IndexSet(), IndexSet())
      eachCell(valid: true) { row, cell in
        if cell.kind != cellKind(at: row) {
          reloaded.insert(row)
        } else if cell is TxtCell || cell is TranscriptTableFoldCell || cell is CLICell
          || cell is TranscriptCLIWorkingCell || cell is TranscriptTableShellCell
          || cell is MacAnsweredDecisionCell || cell is MacSystemNoticeCell
          || cell is MacRetryCell || cell is MacActivityMarkerCell,
          measure(row, with: cell)
        {
          noted.insert(row)
        }
      }
      reloadAndNote(reloaded, noted)
    }
    func widthAnchor() -> WidthAnchor? {
      if offY <= minimumOffset + 0.5 { return .top }
      guard isSynced, let row = rowIndex(at: max(0, midY)) else { return nil }
      let rect = rowRect(row)
      return rect.height > 0
        ? .middle(id: rowID(row), fraction: (midY - rect.minY) / rect.height) : nil
    }
    func restore(_ anchor: WidthAnchor?) {
      switch anchor {
      case .top: moveToTop()
      case .middle(let id, let frac):
        probe("transcript restore", id)
        measureAround(id, centeredAt: frac)
        for _ in 0..<6 {
          guard let idx = rowOf(id) else { return }
          let rect = rowRect(idx)
          let off = rect.minY + frac * rect.height - insets.top - visibleHeight / 2
          guard abs(off - offY) >= 0.5 else { return }
          move(to: off)
          if off < minimumOffset || off > maximumOffset { return }
        }
      case nil: break
      }
    }
    func measureAround(_ id: String, centeredAt frac: CGFloat? = nil) {
      guard let idx = rowOf(id) else { return }
      let (hgt, half) = (rowH(idx), visibleHeight / 2)
      let above = frac.map { half + insets.top - $0 * hgt } ?? (visibleHeight - hgt)
      let below = frac.map { half + insets.bottom - (1 - $0) * hgt } ?? visibleHeight
      var noted: IndexSet = needsMeas(idx) && measureKeeping(idx) ? [idx] : []
      noted.formUnion(measureSpan(idx - 1, step: -1, dist: above))
      noted.formUnion(measureSpan(idx + 1, step: 1, dist: below))
      noteInPlace(noted)
    }
    func viewportWillResize(to size: NSSize) {
      if isShown, !tableView.isSettingFrameSize, abs(size.width - bnd.width) >= 0.5 {
        resizeAnc = resizeAnc ?? widthAnchor()
      }
    }
    func viewportResized() {
      guard isShown else { return }
      if tableView.isSettingFrameSize, abs(bnd.width - wid) >= 0.5 {
        deferOnce(.scr) { ctrl in
          guard ctrl.isShown else { return }
          if !ctrl.tableView.isSettingFrameSize {
            ctrl.resizeAnc = ctrl.resizeAnc ?? ctrl.widthAnchor()
          }
          ctrl.viewportResized()
        }
        return
      }
      passes.remove(.scr)
      let anchor = resizeAnc
      resizeAnc = nil
      guard syncWidth() else {
        if !frameIfReady(), follow.layoutGrew() { pinBottom() }
        return
      }
      if widHolds.isEmpty, Self.holdsColumnMotion, let win = unsafe scrollView.window,
        (win.firstResponder as? WorkspaceDividerGrip)?.isDraggingColumn == true
          || (!colWatch.isEmpty && win.currentEvent?.type == .leftMouseDragged)
      {
        holdWidths(.columnMotion, true)
      }
      if widHolds.contains(.columnMotion) { scheduleColumnMotionEnd(after: 0.15) }
      if textStyle.isLiveResizing,
        isCLI
          ? cli.style.column(width: wid) != cli.style.column(width: wid, exact: true)
          : textStyle.metrics(width: wid) != textStyle.exactMetrics(width: wid)
      {
        heldDiff = true
      }
      takeWidth(keeping: anchor)
    }
    func liveResizeChanged(_ isResizing: Bool) { holdWidths(.liveResize, isResizing) }
    func holdWidths(_ hold: WidthHold, _ isHeld: Bool) {
      widHolds.setMember(hold, present: isHeld)
      let (holding, restyles) = (!widHolds.isEmpty, !widHolds.isEmpty || heldDiff)
      guard textStyle.setLiveResizing(holding, restyles: restyles), !holding else { return }
      heldDiff = false
      guard restyles else {
        resizeMeas = []
        return
      }
      let (anchor, stale) = (widthAnchor(), resizeMeas)
      resizeMeas = []
      model.markStale(stale)
      var noted = IndexSet()
      eachCell(valid: true) { row, cell in
        if needsMeas(row), measure(row, with: cell) { noted.insert(row) }
      }
      noteInPlace(noted)
      queuePrefetch()
      if follow.layoutGrew() { pinBottom() } else { restore(anchor) }
    }
    func takeWidth(keeping anchor: WidthAnchor?) {
      var measured = IndexSet()
      eachCell(valid: true) { row, cell in if measure(row, with: cell) { measured.insert(row) } }
      probeHeights(measured)
      let chg = follow.follows ? IndexSet(integersIn: 0..<rowCnt) : measured
      if !chg.isEmpty { withoutAnimation { tableView.noteHeightOfRows(withIndexesChanged: chg) } }
      queuePrefetch()
      defer {
        placeRows()
        reportFooter()
      }
      if frameIfReady() { return }
      if follow.layoutGrew() { pinBottom() } else { restore(anchor) }
    }
    func setShown(_ isShown: Bool) {
      guard isShown != self.isShown else {
        if isShown { queuePrefetch() }
        return
      }
      probe("transcript tab", isShown ? "shown, \(follow)" : "hidden")
      if !isShown {
        if curJump != nil { cancelJump() }
        savePlace()
        (hiddenAnc, self.isShown) = (widthAnchor(), false)
        resumeCursorRects()
        return
      }
      let anchor = hiddenAnc
      (self.isShown, hiddenAnc) = (true, nil)
      defer {
        if !needsFraming { frameLinked() }
        checkOlderHistory()
      }
      if syncWidth() {
        takeWidth(keeping: anchor)
      } else {
        if follow.layoutGrew(), !isNearBottom { pinBottom() }
        queuePrefetch()
      }
    }
    func probe(_ name: String, _ detail: @autoclosure () -> String) {
      LoopProbe.record(name, tag: probeTag, detail())
    }
    func probeHeights(_ indexes: IndexSet) {
      #if DEBUG
        for idx in indexes where hasRow(idx) {
          let id = rowID(idx)
          HangTrace.pass("row \(id)")
          probe("transcript row height", "\(id) \(wid)x\(rowH(idx))")
        }
      #endif
    }
    func watchColumns() {
      colWatch = []
      guard unsafe scrollView.window != nil else { return }
      var anc = unsafe scrollView.superview
      while let view = anc {
        if let split = view as? NSSplitView, let ctrl = split.delegate as? NSSplitViewController {
          for item in ctrl.splitViewItems
          where
            !(item.viewController.isViewLoaded
            && scrollView.isDescendant(of: item.viewController.view))
          {
            colWatch.append(
              item.observe(\.isCollapsed, options: [.old, .new]) { [weak self] item, chg in
                guard chg.oldValue != chg.newValue, !SidebarSlide.collapsesAtOnce(item) else {
                  return
                }
                MainActor.assumeIsolated {
                  guard let self, Self.holdsColumnMotion, self.isShown else { return }
                  self.probe("transcript column motion", "began")
                  if !self.widHolds.contains(.columnMotion), self.wid > 0 {
                    (self.textStyle.columnCeiling, self.cli.style.contentCeiling) = (
                      self.textStyle.metrics(width: self.wid).columnWidth,
                      self.cli.style.column(width: self.wid).width
                    )
                  }
                  self.holdWidths(.columnMotion, true)
                  self.scheduleColumnMotionEnd(after: 0.4)
                }
              })
          }
        }
        anc = unsafe view.superview
      }
    }
    private func scheduleColumnMotionEnd(after delay: TimeInterval) {
      columnGen += 1
      let gen = columnGen
      after(delay) { ctrl in
        guard gen == ctrl.columnGen else { return }
        ctrl.probe("transcript column motion", "ended")
        (ctrl.textStyle.columnCeiling, ctrl.cli.style.contentCeiling) = (nil, nil)
        ctrl.holdWidths(.columnMotion, false)
      }
    }
    func prefetch(_ gen: Int) {
      guard canPrefetch(gen) else { return }
      var cur = prefetchCur ?? startingCursor()
      let ((shown, reach, kept), stop) = (prefetchRegions(), nowTime() + 0.004)
      var (noted, awaited, awaitedAt) = (IndexSet(), [] as [String], [] as [Double])
      preservingReadingPosition {
        cur = runPrefetch(cur, until: stop) { idx in
          let res = visitPrefetch(idx, reach, kept) { rowIdx, rect, _ in
            guard let text = answerLaidOutAhead(at: rowIdx) else { return nil }
            awaited.append(text)
            awaitedAt.append(Double(rect.midY))
            return .wait
          }
          if res.changed { noted.insert(idx) }
          return res.step
        }
        focusPrewarms(at: Double(shown.midY), dir: 0)
        prewarmRows(in: kept)
        if isCLI, cli.style.isEnabled, CLIPw.shared.context != nil, tableView.numberOfRows > 0 {
          let span = rowRange(reach.minY, reach.maxY)
          if !span.isEmpty {
            let (ctr, colW, end) = (
              max(span.lowerBound, tableView.row(at: cgPoint(1, shown.midY))),
              cli.style.column(width: wid).width, nowTime() + 0.002
            )
            var specs: [CLITextSpec] = []
            for idx in span.sorted(by: { abs($0 - ctr) < abs($1 - ctr) }) where hasRow(idx) {
              guard nowTime() < end else { break }
              let (id, ver) = (rowID(idx), rowVer(idx))
              guard cli.offered[id] != ver else { continue }
              cli.offered[id] = ver
              if let text = cliText(at: idx),
                cli.style.builtDocument(for: text.spec, width: colW) == nil
              {
                specs.append(text.spec)
              }
            }
            CLIPw.shared.offer(specs)
          }
        }
        if isCLI {
          let pairs = zip(awaited, awaitedAt).compactMap { key, pos in
            cli.awaitedSpecs[key].map { ($0, pos) }
          }
          cli.awaitedSpecs = [:]
          CLIPw.shared.prioritize(pairs.map(\.0), at: pairs.map(\.1))
        } else {
          MsgPw.shared.prioritize(awaited, at: awaitedAt)
        }
      }
      prefetchCur = cur
      noteHeights(noted)
      if cur.above >= 0 || cur.below < rowCnt {
        after(awaited.isEmpty ? 0 : 0.03) { $0.prefetch(gen) }
      }
    }
    private func awaitsToken(_ slot: inout (id: String, since: CFTimeInterval)?, _ id: String)
      -> Bool
    {
      let now = nowTime()
      if let hit = slot, hit.id == id { return now - hit.since < 0.5 }
      slot = (id, now)
      return true
    }
    private func answerLaidOutAhead(at idx: Int) -> String? {
      if isCLI {
        guard let ctx = CLIPw.shared.context, let text = cliText(at: idx) else { return nil }
        let col = cli.style.column(width: wid)
        guard ctx.width == col.width,
          cli.style.builtDocument(for: text.spec, width: col.width) == nil
        else {
          cli.awaited = nil
          return nil
        }
        guard awaitsToken(&cli.awaited, rowID(idx)) else { return nil }
        cli.awaitedSpecs[text.spec.key] = text.spec
        return text.spec.key
      }
      guard MsgPw.isEnabled, MsgPw.shared.hasContext, let msg = txtMsg(idx), msg.role == .answer,
        let run = msg.runs.first, let style = textStyle.style
      else { return nil }
      let math = TranscriptNativeTextStyle.typesetMath(run.inlineMath, ramp: style.ramp)
      let key = MessageTextDocumentKey(
        text: msg.markdown, piece: run.id, style: style, linked: [], math: math.keys.sorted())
      guard MessageTextDocuments.shared.cached(key) == nil else {
        prewarmWait = nil
        return nil
      }
      return awaitsToken(&prewarmWait, rowID(idx)) ? msg.markdown : nil
    }
    func resumeCursorRects() {
      guard let win = cursorWin else { return }
      cursorWin = nil
      win.enableCursorRects()
      win.resetCursorRects()
    }
    private func preservingReadingPosition(_ warm: () -> Void) {
      adjusting {
        let (top, anc, oldH) = (offY, readingAnchor(), tableView.frame.height)
        warm()
        if tableView.frame.height != oldH, let anc {
          move(to: top, keeping: anc)
          prewarmTop = offY
        }
      }
    }
    func prewarmFromViewport() {
      let (top, hgt) = (offY, bnd.height)
      guard top != prewarmTop, hgt > 0, wid > 0, rowCnt > 0 else { return }
      let upward = prewarmTop.map { top < $0 } ?? true
      prewarmTop = top
      let (edge, reach) = (upward ? top : top + hgt, hgt * (Self.lookahead + 2))
      preservingReadingPosition {
        focusPrewarms(at: Double(edge), dir: upward ? -1 : 1)
        prewarmRows(
          in: cgRect(0, upward ? edge - reach : edge, wid, reach), upward: upward, scroll: true)
      }
    }
    func prewarmRows(in rect: NSRect, upward: Bool = false, scroll: Bool = false) {
      let span = rowRange(rect.minY, rect.maxY)
      if isCLI {
        guard cli.style.isEnabled, tableView.numberOfRows > 0, !span.isEmpty else { return }
        var (specs, places) = ([] as [CLITextSpec], [] as [Double])
        for idx in upward ? Array(span.reversed()) : Array(span) where hasRow(idx) {
          let (id, ver) = (rowID(idx), rowVer(idx))
          guard cli.prewarmed[id] != ver, let text = cliText(at: idx) else { continue }
          cli.prewarmed[id] = ver
          specs.append(text.spec)
          places.append(Double(rowRect(idx).midY))
        }
        CLIPw.shared.prioritize(specs, at: places)
        return
      }
      guard textStyle.isEnabled, MsgPw.isEnabled, tableView.numberOfRows > 0 else { return }
      var prepGrid =
        scroll && textStyle.defersTableFields && textStyle.usesNativeTableGrid
        && !textStyle.isLiveResizing
      prewarmMessages(span, upward: upward, scroll: scroll) { idx in
        let (id, ver) = (rowID(idx), rowVer(idx))
        let needsText = prewarmed[id] != ver
        guard needsText || (checkGrid && prepGrid), let msg = txtMsg(idx) else { return nil }
        if prepGrid, pool.parkedCell(for: id) == nil, realizedCell(at: idx) == nil,
          TranscriptTableGridView.prepare(msg, style: textStyle, width: wid)
        {
          prepGrid = false
        }
        guard needsText else { return nil }
        prewarmed[id] = ver
        return !msg.runs.isEmpty && (msg.role == .answer || msg.avatar == nil) ? msg : nil
      }
      if scroll { checkGrid = false }
    }
    func cliText(at idx: Int) -> TranscriptTableCLIText? {
      guard isCLI, cli.style.isEnabled else { return nil }
      let (row, ver, opened) = (model.rows[idx], rowVer(idx), cli.expansions.serial)
      if let hit = cli.texts[row.id], hit.version == ver, hit.opened == opened { return hit.text }
      let text = cli.style.text.flatMap {
        TranscriptTableCLIText.make(
          row, rendering: cli.style.rendering, palette: $0.palette, expansions: cli.expansions)
      }
      cli.texts[row.id] = (ver, opened, text)
      return text
    }
    func focusPrewarms(at pos: Double, dir: Int) {
      for pwr in [MsgPw.shared, .prompts] { pwr.focus(at: pos, direction: dir) }
      CLIPw.shared.focus(at: pos, direction: dir)
    }
  }
  @MainActor final class TranscriptTableCLIState {
    let (style, expansions): (TranscriptTableCLIStyle, CLIWorkExpansions)
    var (texts, prewarmed, offered, awaited, awaitedSpecs) = (
      [:] as [String: (version: Int, opened: Int, text: TranscriptTableCLIText?)],
      [:] as [String: Int], [:] as [String: Int],
      nil as (id: String, since: CFTimeInterval)?, [:] as [String: CLITextSpec]
    )
    init(environment: TrEnv, textStyle: TranscriptTableTextStyle) {
      (style, expansions) = (.init(environment: environment, textStyle: textStyle), .init())
    }
    func forget() { (texts, prewarmed, offered) = ([:], [:], [:]) }
  }
#endif
