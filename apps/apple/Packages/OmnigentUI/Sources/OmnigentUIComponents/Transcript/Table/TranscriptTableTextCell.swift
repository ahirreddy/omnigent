#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  import QuartzCore


  final class TranscriptTableTextCell: TranscriptNativeCellView, TranscriptTableCell {
    static let drawsNowBelow = 1_200
    static var assistive = TranscriptTableAssistive()
    static let workedLabelHeight: CGFloat = NativeLabel(
      "Worked for 1s", font: .preferredFont(forTextStyle: .caption1), lines: 1
    ).intrinsicContentSize.height.rounded(.up)
    let (style, folds, bubbleView, linkWatcher):
      (TranscriptTableTextStyle, TranscriptTableFolds, TranscriptTableBubbleView, TranscriptLinkWatcher)
    private(set) var (kind, message, accessoryViews) = (
      nil as TranscriptTableCellKind?, nil as TranscriptTableTextMessage?, [] as [any TranscriptTableAccessorySurface]
    )
    var (runs, nextResizeWidth, workedLabel, actionsView, awaitingPrompt, submissionChanges) = (
      [] as [TranscriptTableTextRun], nil as ResizeWidth?, nil as NativeLabel?, nil as TranscriptMessageActionsView?,
      nil as TranscriptAwaitingPrompt?, nil as NativeObservation?
    )
    var (actionsTop, actionsLineHeight, actionsTrailing, contentFrame) = (
      CGFloat(0), CGFloat(0), CGFloat(0), CGRect.zero
    )
    var (avatarView, isHovered, hoverArea) = (
      nil as TranscriptAvatarView?, false, nil as NSTrackingArea?
    )
    private var (styleSerial, laidOut, shownRow, isLayingOut, awaitsLayout, typesetting) = (
      -1, nil as (metrics: TranscriptTableTextMetrics, textWidth: CGFloat)?, nil as TranscriptTableRow?, false, false,
      nil as Task<Void, Never>?
    )
    var texts: [MessageTextContentView] {
      runs.compactMap { if case .live(let view) = $0 { view } else { nil } }
    }
    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds = TranscriptTableFolds()) {
      (self.style, self.folds, bubbleView, linkWatcher) = (
        style, folds, TranscriptTableBubbleView(), TranscriptLinkWatcher()
      )
      super.init(frame: .zero)
      bubbleView.isHidden = true
      addSubview(bubbleView)
      configureAccessibility(role: .group, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      isLayingOut = true
      defer { isLayingOut = false }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || styleSerial != style.serial || awaitsRasters else { return }
      if next == shown, styleSerial == style.serial, takeBitmapsBack() { return }
      let isRestyle = next == shown
      guard
        let msg = style.streaming.message(for: row, style: style)
          ?? TranscriptTableTextMessage.make(
            row, ramp: style.ramp, expandsPrompt: folds.isExpanded(row.id, isLive: false),
            expandsOrigin: folds.isExpanded(SessionOrigin.disclosureKey(row.id), isLive: false),
            commands: style.promptCommands, attachmentOnlyAnswers: style.usesNativeTableGrid,
            awaitingPrompts: style.usesNativeTableGrid), let textStyle = style.style
      else {
        releaseContent()
        return
      }
      let isNewRow = next.id != shown?.id || next.version != shown?.version
      if isNewRow { nextResizeWidth = nil } else { prepareResize(to: width) }
      let (prevMsg, sameStyle) = (message, styleSerial == style.serial)
      (shown, shownRow, kind, styleSerial, message) = (
        next, row, .text(row.kind), style.serial, msg
      )
      if isNewRow { restartLinkCheck() }
      let metrics = style.metrics(width: width)
      let textW = msg.textWidth(metrics, layoutWidth: style.layoutWidth)
      laidOut = (metrics, textW)
      showRuns(for: msg, previous: prevMsg, sameStyle: sameStyle, in: textStyle, width: textW)
      adoptAccessories(msg.accessories, rowID: msg.row.id, width: textW)
      let (openURL, copy) = (
        style.environment.values.map(Self.openURL(in:)), style.environment.values?.copyFileCitation
      )
      for run in runs {
        run.setOpenURL(openURL)
        run.setCopyFileCitation(copy)
      }
      a11y(id: "message-\(msg.row.id)", label: msg.speaker)
      if msg.role == .answer { runs.first?.view.identify("message-text-\(msg.row.id)") }
      let grew = layoutMessage(msg, metrics: metrics, textWidth: textW)
      configureActions(for: msg.row)
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, grew { notifyRowSizeChanged() }
    }
    private func layoutMessage(_ msg: TranscriptTableTextMessage, metrics: TranscriptTableTextMetrics, textWidth: CGFloat) -> Bool {
      let prev = idealHeight
      awaitingPrompt = TranscriptAwaitingPrompt(msg, style: style, width: metrics.columnWidth)
      idealHeight =
        msg.role == .answer
        ? layOutAnswer(metrics: metrics, textWidth: textWidth, message: msg)
        : layOutPrompt(metrics: metrics, textWidth: textWidth, message: msg)
      return abs(prev - idealHeight) >= 0.5
    }
    func documents(for msg: TranscriptTableTextMessage, in textStyle: MessageTextStyle, shown: TranscriptTableShown) -> [Int: MessageTextDocument] {
      let links = style.environment.values?.workspaceFileLinks
      let linked = linkWatcher.linkedPaths(
        for: msg.split.cited, links: links,
        onChange: { [weak self] recheck in
          if recheck { self?.restartLinkCheck() }
          self?.showAgain()
        })
      var (docs, untypeset) = ([:] as [Int: MessageTextDocument], [] as [String])
      for run in msg.runs {
        let math = TranscriptTableTextStyle.typesetMath(run.inlineMath, ramp: textStyle.ramp)
        untypeset += run.inlineMath.filter { math[$0] == nil }
        docs[run.id] = MessageTextBlocksView.document(
          source: MessageTextSource(text: msg.markdown, piece: run.id), blocks: run.blocks,
          linked: linked, math: math, style: textStyle, links: links)
      }
      typesetting?.cancel()
      typesetting = TranscriptTableTextStyle.typesetTask(untypeset, ramp: textStyle.ramp) { [weak self] in
        if self?.shown == shown { self?.showAgain() }
      }
      return docs
    }
    func adopt(_ pieces: [MessageTextPiece], documents: [Int: MessageTextDocument], width: CGFloat) {
      var (kept, keptBlocks) = ([:] as [UInt64: TranscriptTableTextRun], [:] as [Int: any TranscriptTableBlockSurface])
      for run in runs {
        if let doc = run.document { kept[doc.serial] = run }
        if case .block(let view) = run { keptBlocks[view.piece] = view }
      }
      var adopted: [TranscriptTableTextRun] = []
      for piece in pieces {
        guard let doc = documents[piece.id] else {
          if case .block(let blk) = piece.content {
            adopted.append(
              .block(
                blockView(
                  showing: blk, piece: piece.id, width: width,
                  reusing: keptBlocks.removeValue(forKey: piece.id))))
          }
          continue
        }
        let ras =
          style.liveDocuments.contains(doc.serial) ? nil : style.raster(for: doc, width: width)
        if let run = kept.removeValue(forKey: doc.serial) {
          if run.keeps(ras, width: width, style: style) {
            adopted.append(run)
            continue
          }
          run.release()
        }
        adopted.append(makeRun(doc, raster: ras, width: width))
      }
      for run in kept.values { run.release() }
      for view in keptBlocks.values { TranscriptTableTextRun.block(view).release() }
      runs = adopted
    }
    private func adoptAccessories(_ accessories: [TranscriptTableAccessory], rowID: String, width: CGFloat) {
      var adopted: [any TranscriptTableAccessorySurface] = []
      for (idx, acc) in accessories.enumerated() {
        let kept = accessoryViews.indices.contains(idx) ? accessoryViews[idx] : nil
        let renderer = TranscriptTableAccessoryRenderer(acc, style: style, width: width)
        let view: any TranscriptTableAccessorySurface
        if let kept, renderer.accepts(kept) {
          view = kept
        } else {
          if let kept { release(kept) }
          view = makeAccessoryView(renderer)
        }
        view.show(acc, rowID: rowID, width: width)
        adopted.append(view)
      }
      for view in accessoryViews.dropFirst(accessories.count) { release(view) }
      accessoryViews = adopted
    }
    private func release(_ view: any TranscriptTableAccessorySurface) {
      view.sizeChanged = nil
      view.removeFromSuperview()
    }
    func blockSizeChanged() {
      guard let message, let laidOut, !isLayingOut else { return }
      isLayingOut = true
      defer { isLayingOut = false }
      let grew = layoutMessage(message, metrics: laidOut.metrics, textWidth: laidOut.textWidth)
      refreshActions()
      if grew { notifyRowSizeChanged() }
    }
    override func invalidateIntrinsicContentSize() {
      guard !isLayingOut, !awaitsLayout, message != nil else { return }
      awaitsLayout = true
      MainRunLoop.onMain { [weak self] in
        self?.awaitsLayout = false
        self?.blockSizeChanged()
      }
    }
    private func toggleFold(_ fold: TranscriptTableTextMessage.PromptFold?, key: String) {
      guard let fold else { return }
      folds.setExpanded(fold == .collapsed, for: key)
      MainRunLoop.onMain { [weak self] in self?.showAgain() }
    }
    func showAgain() {
      guard let shown, let row = shownRow else { return }
      let prev = idealHeight
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if abs(prev - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
    func releaseContent() {
      typesetting?.cancel()
      linkWatcher.stop()
      endFlash()
      for run in runs { run.release() }
      for view in accessoryViews { release(view) }
      (nextResizeWidth, typesetting, shownRow, runs, accessoryViews, shown, message) = (
        nil, nil, nil, [], [], nil, nil
      )
    }
    private var awaitsRasters: Bool {
      message?.row.isStreaming != true && style.drawsAhead
        && runs.contains {
          switch $0 {
          case .live: true
          case .raster(let view): view.isReleased
          case .block: false
          }
        }
    }
  }
  extension TranscriptTableTextCell {
    static func openURL(in ctx: TabCtx) -> @MainActor (URL) -> Void {
      TranscriptTableEnvironment.openURLAction(in: ctx)
    }
    func releaseBitmaps() { for case .raster(let view) in runs { view.releaseBitmap() } }
    fileprivate func takeBitmapsBack() -> Bool {
      var restored = true
      for run in runs {
        switch run {
        case .raster(let view) where view.isReleased:
          if let ras = MessageTextRasters.shared.raster(for: view.key) {
            view.show(ras)
          } else {
            restored = false
          }
        case .live: restored = false
        case .raster, .block: break
        }
      }
      return restored
    }
    func showLive(_ doc: MessageTextDocument, block: Int, wraps: Bool) {
      style.liveDocuments.insert(doc.serial)
      guard let idx = runs.firstIndex(where: { $0.document === doc }),
        case .raster(let drawn) = runs[idx], let laidOut
      else { return }
      let (openURL, copy) = (drawn.openURL, drawn.copyFileCitation)
      runs[idx].release()
      let view = MessageTextViews.shared.checkOut(doc)
      (view.openURL, view.copyFileCitation) = (openURL, copy)
      addSubview(view)
      runs[idx] = .live(view)
      if idx == 0, message?.role == .answer, let id = message?.row.id {
        view.identify("message-text-\(id)")
      }
      view.setWraps(wraps, block: block)
      _ = view.measurement(for: laidOut.textWidth)
      (view.chromeViews[block] as? MessageCodeHeaderView)?.wrapsLines = wraps
      blockSizeChanged()
    }
    func configureActions(for row: Row) {
      refreshActions()
      guard row.awaitingAgentSince != nil else {
        submissionChanges = nil
        return
      }
      let changes = submissionChanges ?? NativeObservation()
      submissionChanges = changes
      changes.bind(
        { [env = style.environment, id = row.id] in
          TranscriptAwaitingPrompt.Submission(rowID: id, values: env.values)
        },
        update: { [weak self] act in
          if let self, act != awaitingPrompt?.submission { blockSizeChanged() }
        })
    }
    private func notePrewarm(_ prewarm: MessageTextPrewarm, width: CGFloat) {
      guard let palette = style.palette, width >= MessageTextContentView.minimumWidth else {
        return
      }
      prewarm.note(
        palette: palette, width: width, scale: style.drawsAhead ? style.scale : 0,
        raster: style.drawsAhead ? style.rasterStyle : nil)
    }
    private func layOutAnswer(metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message msg: TranscriptTableTextMessage)
      -> CGFloat
    {
      bubbleView.isHidden = true
      avatarView?.isHidden = true
      if !msg.row.isStreaming { notePrewarm(.shared, width: textWidth) }
      let frames = TranscriptTableTextFrames(
        role: .answer, gaps: msg.gaps,
        sizes: entrySizes(of: msg, textWidth: textWidth, fillsWidth: true), metrics: metrics,
        workedHeight: msg.row.isStreaming
          ? nil : msg.decoration.workedFor.map { _ in Self.workedLabelHeight },
        hasFooter: !msg.row.isStreaming)
      place(frames, message: msg)
      if let worked = msg.decoration.workedFor, let frame = frames.worked {
        let lbl = mount(&workedLabel) {
          let lbl = NativeLabel(
            "", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
          lbl.identify("worked-for")
          return lbl
        }
        (lbl.value, lbl.frame, lbl.isHidden) = (TurnElapsed.worked(worked), frame, false)
        lbl.setToolTip(
          msg.decoration.timestamp.map { "Finished \(MessageTimestamp.format($0, now: Date()))" })
      } else {
        workedLabel?.isHidden = true
      }
      return frames.height
    }
    private func layOutPrompt(metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message msg: TranscriptTableTextMessage)
      -> CGFloat
    {
      workedLabel?.isHidden = true
      if msg.avatar == nil { notePrewarm(.prompts, width: textWidth) }
      let below = msg.belowBubble == nil ? nil : accessoryViews.last
      let frames = TranscriptTableTextFrames(
        role: .user, gaps: msg.gaps,
        sizes: entrySizes(of: msg, textWidth: textWidth, fillsWidth: false), metrics: metrics,
        workedHeight: nil, belowBubbleSize: below?.idealSize, hasAvatar: msg.avatar != nil,
        awaitingHeight: awaitingPrompt?.height ?? 0)
      place(frames, message: msg)
      if let below, let frame = frames.belowBubble { below.frame = frame }
      if let author = msg.avatar, let frame = frames.avatar {
        let view = mount(&avatarView) { TranscriptAvatarView() }
        view.show(author: author)
        (view.frame, view.isHidden) = (frame, false)
      } else {
        avatarView?.isHidden = true
      }
      let state = msg.promptBubbleAppearance(in: style.environment.values ?? TabCtx())
      if let bubble = frames.bubble {
        (bubbleView.frame, bubbleView.color, bubbleView.isHidden) = (bubble, style.bubble, false)
        (bubbleView.tintFill, bubbleView.borderColor, bubbleView.borderWidth) = (
          state.tintFill, state.border, state.borderWidth
        )
      }
      return frames.height
    }
    private func entrySizes(of msg: TranscriptTableTextMessage, textWidth: CGFloat, fillsWidth: Bool) -> [CGSize] {
      var (runIter, accIter) = (runs.makeIterator(), accessoryViews.makeIterator())
      return msg.entries.map { entry in
        switch entry {
        case .piece: runIter.next()?.size(for: textWidth, fillsWidth: fillsWidth) ?? .zero
        case .accessory:
          accIter.next().map {
            cgSize(fillsWidth ? textWidth : min(textWidth, $0.idealSize.width), $0.idealSize.height)
          } ?? .zero
        case .empty: .zero
        }
      }
    }
    private func place(_ frames: TranscriptTableTextFrames, message msg: TranscriptTableTextMessage) {
      var (runIter, accIter) = (runs.makeIterator(), accessoryViews.makeIterator())
      if msg.role == .user { bubbleView.setOpacity(msg.row.awaitingAgentSince == nil ? 1 : 0.9) }
      for (entry, frame) in zip(msg.entries, frames.entries) {
        let view: NSView? =
          switch entry {
          case .piece: runIter.next()?.view
          case .accessory: accIter.next()
          case .empty: nil
          }
        guard let view else { continue }
        view.frame = frame
        if msg.role == .user { view.setOpacity(bubbleView.alphaValue) }
      }
      (actionsTop, actionsLineHeight, actionsTrailing) = (
        frames.actionsTop, frames.actionsLineHeight, frames.actionsTrailing
      )
      if contentFrame != frames.content {
        contentFrame = frames.content
        noteFocusRingMaskChanged()
        if flashingRowID != nil { flashView?.frame = flashFrame }
      }
    }
    override func settle() {
      guard !style.defersTableFields else { return }
      for case .block(let blk) in runs { (blk as? TranscriptTableGridView)?.settle() }
    }
    nonisolated final class ResizeWidth: Sendable {
      let width: CGFloat
      init(_ width: CGFloat) { self.width = width }
    }
    func prepareResize(to width: CGFloat) {
      guard style.isLiveResizing, MessageTextPrewarm.isEnabled, style.drawsAhead,
        let rasStyle = style.rasterStyle, let old = shown?.width, message?.role == .answer,
        message?.row.isStreaming == false, isAttachedToWindow
      else {
        nextResizeWidth = nil
        return
      }
      guard old != width else { return }
      let step = TranscriptTableTextStyle.liveResizeSnap
      let next = style.metrics(width: width + (old < width ? step : -step)).columnWidth
      guard next != nextResizeWidth?.width else { return }
      nextResizeWidth = nil
      guard next > 0, next != style.metrics(width: width).columnWidth else { return }
      for run in runs {
        guard let doc = run.document, doc.text.length >= Self.drawsNowBelow,
          !style.liveDocuments.contains(doc.serial)
        else { continue }
        let target = nextResizeWidth ?? ResizeWidth(next)
        nextResizeWidth = target
        MessageTextPrewarm.shared.draw(
          doc, width: next, scale: style.scale, style: rasStyle,
          ifNeeded: { [weak target] in target != nil })
      }
    }
    func makeRun(_ doc: MessageTextDocument, raster: MessageTextRaster?, width: CGFloat) -> TranscriptTableTextRun {
      var ras = raster
      let canDraw = style.drawsAhead && !style.liveDocuments.contains(doc.serial)
      let key = MessageTextRasterKey(document: doc.serial, width: width, scale: style.scale)
      if ras == nil, canDraw, let rasStyle = style.rasterStyle,
        doc.text.length < Self.drawsNowBelow,
        !MessageTextRasters.shared.contains(key)
      {
        let drawn = MessageTextRaster.make(doc.run, width: width, scale: style.scale, style: rasStyle)
        MessageTextRasters.shared.store(drawn, for: key)
        MessageTextSizes.shared.store(drawn.size, document: doc.serial, width: width)
        if !drawn.overflows { ras = drawn }
      }
      if let ras {
        let view = MessageTextRasterView(document: doc, raster: ras)
        view.wrapChanged = { [weak self, weak doc] blk, wraps in
          if let doc { self?.showLive(doc, block: blk, wraps: wraps) }
        }
        addSubview(view)
        return .raster(view)
      }
      if canDraw, !style.isLiveResizing, let rasStyle = style.rasterStyle {
        MessageTextPrewarm.shared.draw(doc, width: width, scale: style.scale, style: rasStyle)
      }
      let view = MessageTextViews.shared.checkOut(doc)
      addSubview(view)
      return .live(view)
    }
    func blockView(
      showing blk: MarkdownBlock, piece: Int, width: CGFloat, reusing kept: (any TranscriptTableBlockSurface)?
    ) -> any TranscriptTableBlockSurface {
      func reuse<View: TranscriptTableBlockSurface>(_ make: () -> View) -> View { kept as? View ?? make() }
      let view: any TranscriptTableBlockSurface
      let math = kept as? TranscriptTableMathView
      if let eqn = TranscriptTableMathView.Equation.cached(
        blk, style: style, keeping: math?.equation)
      {
        let target = math ?? TranscriptTableMathView(frame: .zero)
        target.show(eqn, piece: piece, width: width, tint: style.palette?.text)
        view = target
      } else if let lnk = MacPullRequestImage.unscoped(blk, style: style),
        let ctx = style.environment.values
      {
        let target = reuse { MacPullRequestImage.Card(frame: .zero) }
        (target.piece, target.offeredWidth) = (piece, width)
        target.show(lnk, in: ctx, ramp: style.ramp)
        view = target
      } else if let shown, let img = TranscriptTableImageView.Image(blk) {
        let target = reuse { TranscriptTableImageView(frame: .zero) }
        target.show(
          img, key: .init(row: shown.id, version: shown.version, piece: piece), width: width,
          style: style)
        view = target
      } else if let shown,
        let diag = diagramView(blk, piece: piece, shown: shown, width: width, kept: kept)
      {
        view = diag
      } else if case .table(let tbl) = blk, style.usesNativeTableGrid,
        MacMarkdownTable.supports(tbl)
      {
        let grid = reuse { TranscriptTableGridView.take(style: style) }
        grid.show(
          blk, rowID: shown?.id, piece: piece, width: width,
          deferFields: !isAttachedToWindow || style.defersTableFields)
        view = grid
      } else {
        let host = reuse { TranscriptTableBlockView.make(environment: style.environment) }
        host.show(blk, piece: piece, width: width)
        view = host
      }
      if kept !== view {
        if let kept { TranscriptTableTextRun.block(kept).release() }
        view.sizeChanged = { [weak self] in self?.invalidateIntrinsicContentSize() }
        addSubview(view)
      }
      return view
    }
    private func diagramView(
      _ blk: MarkdownBlock, piece: Int, shown: TranscriptTableShown, width: CGFloat, kept: (any TranscriptTableBlockSurface)?
    ) -> (any TranscriptTableBlockSurface)? {
      guard let req = MacMermaidCard.request(for: blk, style: style) else { return nil }
      let key = MacMermaidCard.sourceKey(rowID: shown.id, piece: piece)
      let showsCode = folds.isExpanded(key, isLive: false)
      let matches: @MainActor (TranscriptTableTextCell) -> Bool = {
        $0.shown?.id == shown.id && $0.shown?.version == shown.version
      }
      let refresh = { [weak self] in
        MainRunLoop.onMain { [weak self] in if let self, matches(self) { showAgain() } }
      }
      let choose = { [weak self] (code: Bool) in
        guard let self, matches(self) else { return }
        folds.setExpanded(code, for: key)
        refresh()
      }
      if !showsCode, let img = RichBlockRenderer.shared.cached(req),
        let ctx = style.environment.values
      {
        let card = kept as? MacMermaidCard.Card ?? MacMermaidCard.Card(frame: .zero)
        (card.piece, card.offeredWidth) = (piece, width)
        card.show(MacMermaidCard(diagram: img, source: req.source) { choose(true) }, in: ctx)
        return card
      }
      let host =
        kept as? TranscriptTableBlockView
        ?? TranscriptTableBlockView.make(environment: style.environment)
      let state = MermaidBlockView.Presentation(
        key: key, showsCode: showsCode, setShowsCode: choose, rendered: refresh)
      host.show(
        blk, piece: piece, width: width,
        mermaid: MermaidBlockView(source: req.source, presentation: state))
      return host
    }
    func makeAccessoryView(_ renderer: TranscriptTableAccessoryRenderer) -> any TranscriptTableAccessorySurface {
      let view = renderer.make(style: style)
      view.sizeChanged = { [weak self] in self?.invalidateIntrinsicContentSize() }
      view.onToggle = { [weak self, weak view] in
        guard let self, let message else { return }
        if view?.accessory?.togglesOrigin == true {
          toggleFold(message.originFold, key: SessionOrigin.disclosureKey(message.row.id))
        } else {
          toggleFold(message.promptFold, key: message.row.id)
        }
      }
      addSubview(view)
      return view
    }
    func showRuns(
      for msg: TranscriptTableTextMessage, previous: TranscriptTableTextMessage?, sameStyle: Bool, in textStyle: MessageTextStyle,
      width textW: CGFloat
    ) {
      if msg.row.isStreaming, let palette = style.palette {
        showStreaming(msg, previous: previous, sameStyle: sameStyle, palette: palette, width: textW)
      } else if let shown {
        let docs = documents(for: msg, in: textStyle, shown: shown)
        if previous?.row.isStreaming == true, previous?.row.id == msg.row.id {
          for (idx, run) in runs.enumerated() {
            if let doc = docs[idx], case .live(let view) = run {
              view.updateTranscript(doc, streaming: false, appends: false)
            }
          }
        }
        adopt(msg.split.pieces, documents: docs, width: textW)
      }
    }
    private func showStreaming(
      _ msg: TranscriptTableTextMessage, previous: TranscriptTableTextMessage?, sameStyle: Bool, palette: MessageTextPalette,
      width: CGFloat
    ) {
      let continues = previous?.row.isStreaming == true && previous?.row.id == msg.row.id
      if !continues {
        for run in runs { run.release() }
        runs.removeAll()
      }
      let appends =
        continues && sameStyle && previous.map { msg.markdown.hasPrefix($0.markdown) } == true
      var next: [TranscriptTableTextRun] = []
      for piece in msg.split.pieces {
        let old = piece.id < runs.count ? runs[piece.id] : nil
        switch piece.content {
        case .text(let blocks):
          let doc = style.streaming.document(
            for: blocks, piece: piece.id, in: msg, palette: palette)
          if case .live(let view) = old {
            view.updateTranscript(doc, streaming: true, appends: appends)
            next.append(.live(view))
          } else {
            old?.release()
            let view = MessageTextContentView(document: doc, isStreaming: true)
            addSubview(view)
            next.append(.live(view))
          }
        case .block(let blk):
          let grid: (any TranscriptTableBlockSurface)? = if case .block(let view) = old { view } else { nil }
          if grid == nil { old?.release() }
          next.append(.block(blockView(showing: blk, piece: piece.id, width: width, reusing: grid)))
        }
      }
      for run in runs.dropFirst(next.count) { run.release() }
      runs = next
    }
  }
  extension TranscriptTableTextCell: TranscriptFlashRow {
    var flashFrame: CGRect { contentFrame.insetBy(dx: -Gap.small, dy: -Gap.small) }
    var revealsActions: Bool {
      awaitingPrompt != nil || isHovered || message?.decoration.showsActions == true
        || hasKeyboardFocus || Self.assistive.voiceOverIsOn()
    }
    func refreshActions(animated: Bool = false) {
      let fades = animated && !(style.environment.values?.accessibilityReduceMotion ?? false)
      guard let msg = message, !msg.row.isStreaming, revealsActions,
        let ctx = style.environment.values
      else {
        actionsView?.setShown(false, animated: fades)
        return
      }
      let view = mount(&actionsView) {
        let view = TranscriptMessageActionsView()
        view.focusChanged = { [weak self] in self?.focusMoved() }
        view.submitPending = { [weak self] in
          self?.message?.submitPendingIfEnabled(in: self?.style.environment.values)
        }
        return view
      }
      let items = MessageActionItem.items(
        for: msg.row, actions: ctx.conversationActions, copy: ctx.copyWithConfirmation)
      view.show(
        items, timestamp: msg.decoration.timestamp ?? msg.row.awaitingAgentSince,
        hover: style.palette?.hover, awaiting: awaitingPrompt)
      let size = view.frame.size
      let top =
        actionsLineHeight > 0
        ? actionsTop + ((actionsLineHeight - size.height) / 2).rounded() : actionsTop
      view.frame = cgRect(actionsTrailing - size.width, top, size.width, size.height)
      view.setShown(true, animated: fades)
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      ensureHoverTracking(&hoverArea)
    }
    override func mouseEntered(with event: NSEvent) {
      isHovered = true
      refreshActions(animated: true)
    }
    override func mouseExited(with event: NSEvent) {
      isHovered = false
      refreshActions(animated: true)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      guard let msg = message, let ctx = style.environment.values else { return nil }
      func icon(_ name: String, _ desc: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: desc)
      }
      let menu = NSMenu()
      menu.autoenablesItems = false
      for item in MessageActionItem.items(
        for: msg.row, actions: ctx.conversationActions, copy: ctx.copyWithConfirmation)
      {
        let entry = NSMenuItem.action(
          title: item.menuTitle, symbol: item.systemImage, perform: item.perform)
        (entry.isEnabled, entry.image) = (
          item.unavailableReason == nil, icon(item.systemImage, item.menuTitle)
        )
        if let reason = item.unavailableReason {
          (entry.subtitle, entry.toolTip) = (reason, reason)
        }
        menu.addItem(entry)
      }
      let share = NSSharingServicePicker(items: [msg.row.text]).standardShareMenuItem
      (share.title, share.image, share.isEnabled) = (
        "Share", icon("square.and.arrow.up", "Share"), !msg.row.text.isEmpty
      )
      menu.addItem(share)
      menu.addItem(.separator())
      let (id, copy) = (msg.row.id, ctx.copyWithConfirmation)
      let copyID = NSMenuItem.action(title: "Copy Message ID", symbol: "number") {
        copy(id, confirmation: "Message ID copied")
      }
      copyID.image = icon("number", "Copy Message ID")
      menu.addItem(copyID)
      return menu
    }
    override var acceptsFirstResponder: Bool {
      message != nil && Self.assistive.keyboardNavigates()
    }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }
    override func becomeFirstResponder() -> Bool {
      let became = super.becomeFirstResponder()
      if became { refreshActions(animated: true) }
      return became
    }
    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned { focusMoved() }
      return resigned
    }
    func focusMoved() { MainRunLoop.onMain { [weak self] in self?.refreshActions(animated: true) } }
    var hasKeyboardFocus: Bool {
      guard let responder = unsafe window?.firstResponder as? NSView else { return false }
      return responder === self || (actionsView.map { responder.isDescendant(of: $0) } ?? false)
    }
    override var focusRingMaskBounds: NSRect { contentFrame }
    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: contentFrame, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
      ).fill()
    }
    private var watchedCited: [CitedPath] {
      message?.row.isStreaming == true ? [] : (message?.split.cited ?? [])
    }
    func restartLinkCheck() {
      linkWatcher.restart(
        attached: isAttachedToWindow, cited: watchedCited,
        links: style.environment.values?.workspaceFileLinks)
    }
    override func attachmentChanged() {
      linkWatcher.syncAttachment(
        isAttachedToWindow, cited: watchedCited, links: style.environment.values?.workspaceFileLinks
      )
    }
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
      guard let msg = message, let ctx = style.environment.values else { return nil }
      return MessageActionItem.items(
        for: msg.row, actions: ctx.conversationActions, copy: ctx.copyWithConfirmation
      ).filter { $0.unavailableReason == nil }.map { item in
        let perform = item.perform
        return NSAccessibilityCustomAction(name: item.title) {
          MainActor.assumeIsolated { perform() }
          return true
        }
      }
    }
  }
  extension TranscriptTableStreamingText {
    func message(for row: TranscriptTableRow, style: TranscriptTableTextStyle) -> TranscriptTableTextMessage? {
      style.isEnabled && style.usesNativeTableGrid
        ? message(for: row, ramp: style.ramp, serial: style.serial) : nil
    }
  }
  extension MessageTextContentView {
    func updateTranscript(_ next: MessageTextDocument, streaming: Bool, appends: Bool) {
      guard next !== document else { return }
      let ranges = textView.selectedRanges
      show(next, isStreaming: streaming, continuesStream: appends)
      guard ranges.contains(where: { $0.rangeValue.length > 0 }) else { return }
      let len = next.text.length
      textView.selectedRanges = ranges.map { val in
        let rng = val.rangeValue
        let start = min(rng.location, len)
        return NSValue(range: nsRange(start, min(len - start, rng.length)))
      }
    }
  }
  final class TranscriptTableBubbleView: TranscriptFlippedView {
    var color = NSColor.clear { didSet { if color != oldValue { setNeedsRedraw() } } }
    var tintFill: NSColor? { didSet { if tintFill != oldValue { setNeedsRedraw() } } }
    var borderColor: NSColor? { didSet { if borderColor != oldValue { setNeedsRedraw() } } }
    var borderWidth: CGFloat = 0 { didSet { if borderWidth != oldValue { setNeedsRedraw() } } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
      bounds.fillRounded(radius: Theme.Radius.bubble, color: color)
      if let tintFill { bounds.fillRounded(radius: Theme.Radius.bubble, color: tintFill) }
      guard let borderColor, borderWidth > 0 else { return }
      let (inset, rad) = (borderWidth / 2, max(0, Theme.Radius.bubble - borderWidth / 2))
      let stroke = NSBezierPath(
        roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: rad, yRadius: rad)
      stroke.lineWidth = borderWidth
      borderColor.setStroke()
      stroke.stroke()
    }
  }
  final class TranscriptMessageActionsView: TranscriptFlippedView {
    private(set) var (buttons, isShown) = ([] as [TranscriptMessageActionButton], false)
    var (focusChanged, submitPending): ((() -> Void)?, (() -> Void)?) = (nil, nil)
    private let (timestamp, copyReset) = (
      NativeLabel("", secondary: true, lines: 1), TranscriptCopyReset()
    )
    private var (performs, submitButton, awaitingLabel, shownAwaiting) = (
      [] as [@MainActor () -> Void], nil as NSButton?, nil as NSTextField?, nil as TranscriptAwaitingPrompt?
    )
    private var (copyIndex, shownItems, shownTimestamp) = (
      nil as Int?, [] as [ShownItem], nil as String?
    )
    private struct ShownItem: Equatable {
      var systemImage, title, identifier: String
      var unavailableReason: String?
    }
    init() {
      super.init(frame: .zero)
      timestamp.font = .preferredFont(forTextStyle: .caption1)
      addSubview(timestamp)
    }
    required init?(coder: NSCoder) { nil }
    func setShown(_ shown: Bool, animated: Bool) {
      guard shown != isShown || (shown && (isHidden || alphaValue < 1)) else { return }
      isShown = shown
      if !shown, shownAwaiting != nil {
        shownAwaiting = nil
        layOutControls()
      }
      guard animated, Theme.Motion.isEnabled else {
        setOpacity(1)
        isHidden = !shown
        return
      }
      if shown, isHidden {
        setOpacity(0)
        isHidden = false
      }
      fadeOpacity(
        to: shown ? 1 : 0, duration: TranscriptMessageActionButton.hoverFade, animated: true,
        completion: { [weak self] in
          guard let self, !isShown else { return }
          isHidden = true
          setOpacity(1)
        })
    }
    func show(
      _ items: [MessageActionItem], timestamp date: Date?, hover: NSColor? = nil, awaiting: TranscriptAwaitingPrompt? = nil
    ) {
      performs = items.map(\.perform)
      for btn in buttons { btn.hoverColor = hover }
      copyIndex = items.firstIndex { $0.kind == .copy }
      let looks = items.map {
        ShownItem(
          systemImage: $0.systemImage, title: $0.title, identifier: $0.identifier,
          unavailableReason: $0.unavailableReason)
      }
      let stamp = date.map { MessageTimestamp.format($0, now: Date()) }
      let captionChanged = shownAwaiting != awaiting
      shownAwaiting = awaiting
      guard looks != shownItems || stamp != shownTimestamp else {
        if captionChanged { layOutControls() }
        return
      }
      (shownItems, shownTimestamp) = (looks, stamp)
      copyReset.cancel()
      for btn in buttons { btn.removeFromSuperview() }
      buttons = items.enumerated().map { idx, item in
        let btn = TranscriptMessageActionButton(
          image: Self.symbol(item.systemImage, title: item.title), target: self,
          action: #selector(press(_:)))
        btn.focusChanged = { [weak self] in self?.focusChanged?() }
        (btn.hoverColor, btn.isBordered, btn.contentTintColor, btn.tag, btn.isEnabled) = (
          hover, false, .secondaryLabel, idx, item.unavailableReason == nil
        )
        btn.setToolTip(item.unavailableReason ?? item.title)
        btn.a11y(id: item.identifier, label: item.title)
        addSubview(btn)
        return btn
      }
      (timestamp.value, timestamp.isHidden) = (stamp ?? "", stamp == nil)
      layOutControls()
    }
    private func layOutControls() {
      let target = Theme.Control.target
      var leading: CGFloat = 0
      for btn in buttons {
        btn.frame = cgRect(leading, 0, target, target)
        leading += target + Gap.medium
      }
      if !timestamp.isHidden {
        let size = timestamp.intrinsicContentSize
        let wid = size.width.rounded(.up)
        timestamp.frame = cgRect(leading, ((target - size.height) / 2).rounded(), wid, size.height)
        leading += wid
      } else if !buttons.isEmpty {
        leading -= Gap.medium
      }
      guard let awaiting = shownAwaiting else {
        awaitingLabel?.isHidden = true
        submitButton?.isHidden = true
        setFrameSize(cgSize(max(0, leading), target))
        return
      }
      let wid = max(leading, awaiting.width)
      layOutAwaiting(awaiting, width: wid)
      for ctrl in (buttons as [NSView]) + [timestamp] {
        ctrl.frame = ctrl.frame.offsetBy(dx: wid - leading, dy: awaiting.height - target)
      }
      setFrameSize(cgSize(wid, awaiting.height))
    }
    private func layOutAwaiting(_ awaiting: TranscriptAwaitingPrompt, width: CGFloat) {
      let lbl = mount(&awaitingLabel) { TranscriptAwaitingPrompt.makeLabel() }
      let offset = width - awaiting.width
      (lbl.isHidden, lbl.attributedStringValue, lbl.frame) = (
        false, awaiting.attributedTitle, awaiting.labelFrame.offsetBy(dx: offset, dy: 0)
      )
      lbl.identify(awaiting.identifier)
      if let sub = awaiting.submission, let frame = awaiting.buttonFrame {
        let btn = mount(&submitButton) {
          let ctrl = TranscriptAwaitingPrompt.makeButton()
          ctrl.setPrimaryAction(target: self, action: #selector(submitNow))
          return ctrl
        }
        (btn.title, btn.isEnabled, btn.frame, btn.isHidden) = (
          sub.title, sub.isEnabled, frame.offsetBy(dx: offset, dy: 0), false
        )
        btn.setToolTip(sub.unavailableReason)
        btn.identify(sub.identifier)
        btn.setAccessibilityHelpOptional(sub.unavailableReason)
      } else {
        submitButton?.isHidden = true
      }
    }
    private static var symbols: [String: NSImage] = [:]
    private static func symbol(_ name: String, title: String) -> NSImage {
      if let kept = symbols[name] { return kept }
      let img = NSImage(systemSymbolName: name, accessibilityDescription: title) ?? NSImage()
      symbols[name] = img
      return img
    }
    @objc private func submitNow() { submitPending?() }
    @objc private func press(_ sender: NSButton) {
      guard performs.indices.contains(sender.tag) else { return }
      performs[sender.tag]()
      guard sender.tag == copyIndex else { return }
      sender.image = NativeImage.symbol("checkmark")
      sender.a11y(label: "Copied")
      copyReset.schedule { [weak sender] in
        sender?.image = NativeImage.symbol("doc.on.doc")
        sender?.a11y(label: "Copy")
      }
    }
  }
  @MainActor struct TranscriptTableAssistive {
    var keyboardNavigates: @MainActor () -> Bool = {
      NSApplication.shared.isFullKeyboardAccessEnabled
    }
    var voiceOverIsOn: @MainActor () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled }
  }
  extension TranscriptTableController {
    func watchVoiceOver() {
      guard voiceOverWatch == nil else { return }
      voiceOverWatch = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
        MainRunLoop.onMain {
          self?.tableView.enumerateAvailableRowViews { rowView, _ in
            if rowView.numberOfColumns > 0 {
              (rowView.view(atColumn: 0) as? TranscriptTableTextCell)?.refreshActions()
            }
          }
        }
      }
    }
  }
  final class TranscriptMessageActionButton: NSButton {
    static let hoverFade: CFTimeInterval = 0.16
    var (focusChanged, hoverColor): ((() -> Void)?, NSColor?) = (nil, nil)
    private var hoverArea: NSTrackingArea?
    private(set) var isHovered = false
    override func accessibilityPerformPress() -> Bool {
      isEnabled && sendAction(action, to: target)
    }
    override func becomeFirstResponder() -> Bool {
      let became = super.becomeFirstResponder()
      if became { focusChanged?() }
      return became
    }
    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned { focusChanged?() }
      return resigned
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      ensureHoverTracking(&hoverArea)
    }
    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      setHovered(true)
    }
    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      setHovered(false)
    }
    func setHovered(_ hovered: Bool) {
      (isHovered, wantsLayer) = (hovered, true)
      guard let layer else { return }
      (layer.cornerRadius, layer.cornerCurve) = (Theme.Radius.small, .continuous)
      CATransaction.begin()
      CATransaction.setDisableActions(
        !Theme.Motion.isEnabled || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
      CATransaction.setAnimationDuration(Self.hoverFade)
      CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
      layer.backgroundColor = ((hovered && isEnabled ? hoverColor : nil) ?? .clear).cgColor
      CATransaction.commit()
    }
  }
#endif
