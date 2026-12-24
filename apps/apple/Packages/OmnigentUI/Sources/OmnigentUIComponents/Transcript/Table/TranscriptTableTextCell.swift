#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// An AppKit message cell with TextKit runs, a prompt bubble and hover actions.
  /// The row height comes from the measured runs, blocks and accessories.
  final class TranscriptTableTextCell: NSView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?

    let style: TranscriptTableTextStyle
    /// Which long prompts the reader showed whole.
    let folds: TranscriptTableFolds
    private var styleSerial = -1
    private(set) var message: TranscriptTableTextMessage?
    /// One view per run of text blocks, top to bottom.
    var runs: [TranscriptTableTextRun] = []
    var nextResizeWidth: ResizeWidth?
    /// Accessory views in display order.
    private(set) var accessoryViews: [any TranscriptTableAccessorySurface] = []
    /// The runs shown as live text views.
    var texts: [MessageTextContentView] {
      runs.compactMap {
        if case .live(let view) = $0 { return view }
        return nil
      }
    }
    let bubbleView = TranscriptTableBubbleView()
    var workedLabel: NSTextField?
    var actionsView: TranscriptMessageActionsView?
    var awaitingPrompt: TranscriptAwaitingPrompt?
    var submissionChanges: NativeObservation?
    /// Where the actions' row starts (under the text, or on the "Worked for" line) and ends.
    var actionsTop: CGFloat = 0
    var actionsLineHeight: CGFloat = 0
    var actionsTrailing: CGFloat = 0
    /// The message rectangle inside the cell.
    var contentFrame: CGRect = .zero
    /// A shared session author's initials beside their prompt, made once one shows.
    var avatarView: TranscriptTableAvatarView?
    /// A linked message's tint, the row it tints for, and the wait before it fades.
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    private var height: CGFloat = 0
    /// The column and text width the cell last laid out at.
    private var laidOut: (metrics: TranscriptTableTextMetrics, textWidth: CGFloat)?
    var isHovered = false
    var hoverArea: NSTrackingArea?
    /// The row shown, to show again once its inline math is typeset.
    private var shownRow: TranscriptTableRow?
    /// Showing or laying out now, or waiting to lay out again on the next pass.
    private var isLayingOut = false
    private var awaitsLayout = false
    /// Typesets the inline math the shown message doesn't have yet.
    private var typesetting: Task<Void, Never>?
    /// Lists the folders of the workspace paths the shown message cites, while in a window.
    var linkCheck: Task<Void, Never>?
    /// Counts reads of the links' state; only the latest read's change shows the row again.
    var linkWatch = 0

    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds = TranscriptTableFolds()) {
      self.style = style
      self.folds = folds
      super.init(frame: .zero)
      bubbleView.isHidden = true
      addSubview(bubbleView)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    // MARK: Showing

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      isLayingOut = true
      defer { isLayingOut = false }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || styleSerial != style.serial || awaitsRasters else { return }
      // Shown again as it was: its drawings come back from the cache, if all are there.
      if next == shown, styleSerial == style.serial, takeBitmapsBack() { return }
      // The same content in a new style may take another height, which the table then asks.
      let isRestyle = next == shown
      guard
        let message = style.streaming.message(for: row, style: style)
          ?? TranscriptTableTextMessage.make(
            row, ramp: style.ramp, expandsPrompt: folds.isExpanded(row.id, isLive: false),
            expandsOrigin: folds.isExpanded(SessionOrigin.disclosureKey(row.id), isLive: false),
            commands: style.promptCommands, attachmentOnlyAnswers: style.usesNativeTableGrid,
            awaitingPrompts: style.usesNativeTableGrid),
        let textStyle = style.style
      else {
        releaseContent()
        return
      }
      let isNewRow = next.id != shown?.id || next.version != shown?.version
      if isNewRow { nextResizeWidth = nil } else { prepareResize(to: width) }
      let previousMessage = self.message
      let sameStyle = styleSerial == style.serial
      shown = next
      shownRow = row
      kind = .text(row.kind)
      styleSerial = style.serial
      self.message = message
      if isNewRow { restartLinkCheck() }
      let metrics = style.metrics(width: width)
      let textWidth = message.textWidth(metrics, layoutWidth: style.layoutWidth)
      laidOut = (metrics, textWidth)
      showRuns(
        for: message, previous: previousMessage, sameStyle: sameStyle, in: textStyle,
        width: textWidth)
      adoptAccessories(message.accessories, rowID: message.row.id, width: textWidth)
      configureTextLinks()
      setAccessibilityIdentifier("message-\(message.row.id)")
      setAccessibilityLabel(message.speaker)
      if message.role == .answer {
        runs.first?.view.setAccessibilityIdentifier("message-text-\(message.row.id)")
      }
      let previous = height
      height = layOutContent(metrics: metrics, textWidth: textWidth, message: message)
      configureActions(for: message.row)
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }

    /// Each text run's document, with its cited paths linked as far as they are known and the
    /// inline math typeset so far; the rest of the math typesets for `shown` now.
    func documents(
      for message: TranscriptTableTextMessage, in textStyle: MessageTextStyle,
      shown: TranscriptTableShown
    ) -> [Int: MessageTextDocument] {
      let links = style.environment.values?.workspaceFileLinks
      let linked = linkedPaths(of: message, links: links)
      var documents: [Int: MessageTextDocument] = [:]
      var untypeset: [String] = []
      for run in message.runs {
        let math = Self.typesetMath(run.inlineMath, ramp: textStyle.ramp)
        untypeset += run.inlineMath.filter { math[$0] == nil }
        documents[run.id] = MessageTextBlocksView.document(
          source: MessageTextSource(text: message.markdown, piece: run.id), blocks: run.blocks,
          linked: linked, math: math, style: textStyle, links: links)
      }
      typeset(untypeset, ramp: textStyle.ramp, for: shown)
      return documents
    }

    /// Retains matching runs and blocks across updates. For new text, use a cached raster
    /// when available or borrow a live view from ``MessageTextViews``.
    func adopt(
      _ pieces: [MessageTextPiece], documents: [Int: MessageTextDocument], width: CGFloat
    ) {
      var kept: [UInt64: TranscriptTableTextRun] = [:]
      var keptBlocks: [Int: any TranscriptTableBlockSurface] = [:]
      for run in runs {
        if let document = run.document { kept[document.serial] = run }
        if case .block(let view) = run { keptBlocks[view.piece] = view }
      }
      var adopted: [TranscriptTableTextRun] = []
      for piece in pieces {
        guard let document = documents[piece.id] else {
          guard case .block(let block) = piece.content else { continue }
          let view = blockView(
            showing: block, piece: piece.id, width: width,
            reusing: keptBlocks.removeValue(forKey: piece.id))
          adopted.append(.block(view))
          continue
        }
        // A run whose long lines the reader set scrolling sideways shows live.
        let raster =
          style.liveDocuments.contains(document.serial)
          ? nil : style.raster(for: document, width: width)
        if let run = kept.removeValue(forKey: document.serial) {
          if run.keeps(raster, width: width, style: style) {
            adopted.append(run)
            continue
          }
          run.release()
        }
        adopted.append(makeRun(document, raster: raster, width: width))
      }
      for run in kept.values { run.release() }
      for view in keptBlocks.values { TranscriptTableTextRun.block(view).release() }
      runs = adopted
    }

    /// Shows message `rowID`'s parts beside its text, each offered `width`, in the views that
    /// show parts already, in order; views left over go.
    private func adoptAccessories(
      _ accessories: [TranscriptTableAccessory], rowID: String, width: CGFloat
    ) {
      var adopted: [any TranscriptTableAccessorySurface] = []
      for (index, accessory) in accessories.enumerated() {
        let kept = accessoryViews.indices.contains(index) ? accessoryViews[index] : nil
        let renderer = TranscriptTableAccessoryRenderer(accessory, style: style, width: width)
        let view: any TranscriptTableAccessorySurface
        if let kept, renderer.accepts(kept) {
          view = kept
        } else {
          if let kept { release(kept) }
          view = makeAccessoryView(renderer)
        }
        view.show(accessory, rowID: rowID, width: width)
        adopted.append(view)
      }
      for view in accessoryViews.dropFirst(accessories.count) { release(view) }
      accessoryViews = adopted
    }

    private func release(_ view: any TranscriptTableAccessorySurface) {
      view.sizeChanged = nil
      view.removeFromSuperview()
    }

    /// Relays a block’s height change to the table after laying the message out again.
    func blockSizeChanged() {
      guard let message, let laidOut, !isLayingOut else { return }
      isLayingOut = true
      defer { isLayingOut = false }
      let previous = height
      height = layOutContent(
        metrics: laidOut.metrics, textWidth: laidOut.textWidth, message: message)
      refreshActions()
      if abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }

    /// Coalesce wrap and disclosure changes into the next layout pass. Invalidations during
    /// layout already contribute to the current measurement.
    override func invalidateIntrinsicContentSize() {
      guard !isLayingOut, !awaitsLayout, message != nil else { return }
      awaitsLayout = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          self?.awaitsLayout = false
          self?.blockSizeChanged()
        }
      }
    }

    /// The reader showed a long prompt whole, or collapsed it again: the choice outlasts the
    /// cell, and the prompt shows again once the button's press is over.
    func togglePrompt() {
      guard let message, let fold = message.promptFold else { return }
      folds.setExpanded(fold == .collapsed, for: message.row.id)
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.showAgain() }
      }
    }

    /// Save the disclosure choice by message ID so it survives cell reuse.
    func toggleOrigin() {
      guard let message, let fold = message.originFold else { return }
      folds.setExpanded(fold == .collapsed, for: SessionOrigin.disclosureKey(message.row.id))
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.showAgain() }
      }
    }

    /// Shows the row again as if it were new: its math typeset or its links found since.
    func showAgain() {
      guard let shown, let row = shownRow else { return }
      let previous = height
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if abs(previous - height) >= 0.5 { idealSizeChanged?(self) }
    }

    /// Hands the text views back for the next cell that shows their documents.
    func releaseContent() {
      nextResizeWidth = nil
      typesetting?.cancel()
      typesetting = nil
      stopLinkCheck()
      endFlash()
      shownRow = nil
      for run in runs { run.release() }
      runs = []
      for view in accessoryViews { release(view) }
      accessoryViews = []
      shown = nil
      message = nil
    }

    var idealHeight: CGFloat { height }

    /// Whether a run shows live while runs draw ahead: its drawing may have arrived since.
    /// A drawn run that let its bitmap go off screen takes it back too.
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
    private func configureTextLinks() {
      let openURL = style.environment.values.map(Self.openURL(in:))
      let copy = style.environment.values?.copyFileCitation
      for run in runs {
        run.setOpenURL(openURL)
        run.setCopyFileCitation(copy)
      }
    }

    /// Lets the drawn runs' bitmaps go once the cell leaves the table: the rasters' cache keeps
    /// them under its memory budget, and showing the cell again takes them back from it.
    func releaseBitmaps() {
      for case .raster(let view) in runs { view.releaseBitmap() }
    }

    /// Takes the drawn runs' bitmaps back from the rasters' cache.
    /// - Returns: Whether every run shows its drawing again, with none left live.
    fileprivate func takeBitmapsBack() -> Bool {
      var shown = true
      for run in runs {
        switch run {
        case .raster(let view) where view.isReleased:
          if let raster = MessageTextRasters.shared.raster(for: view.key) {
            view.show(raster)
          } else {
            shown = false
          }
        case .live:
          shown = false
        case .raster, .block:
          break
        }
      }
      return shown
    }

    /// Typesets `math` the shown message doesn't have yet, then shows it again with it; math
    /// KaTeX rejects keeps its Unicode form, as in ``MarkdownParagraphText``.
    fileprivate func typeset(_ math: [String], ramp: TypeRamp, for shown: TranscriptTableShown) {
      typesetting?.cancel()
      typesetting = nil
      guard !math.isEmpty else { return }
      typesetting = Task { [weak self] in
        var typeset = false
        for tex in math {
          let request = Self.mathRequest(tex, ramp: ramp)
          do {
            let image = try await RichBlockRenderer.shared.render(request)
            MessageTextTypesetMath.shared.store(image, for: request)
            typeset = true
          } catch is CancellationError {
            return
          } catch {
            continue
          }
        }
        guard typeset, !Task.isCancelled, let self, self.shown == shown else { return }
        self.showAgain()
      }
    }

    /// The reader turned a drawn run's code block Wrap: long lines that scroll sideways need
    /// the live text, which shows instead of the drawing from now on.
    func showLive(_ document: MessageTextDocument, block: Int, wraps: Bool) {
      style.liveDocuments.insert(document.serial)
      guard let index = runs.firstIndex(where: { $0.document === document }),
        case .raster(let drawn) = runs[index], let laidOut
      else { return }
      let openURL = drawn.openURL
      let copy = drawn.copyFileCitation
      runs[index].release()
      let view = MessageTextViews.shared.checkOut(document)
      view.openURL = openURL
      view.copyFileCitation = copy
      addSubview(view)
      runs[index] = .live(view)
      if index == 0, message?.role == .answer, let id = message?.row.id {
        view.setAccessibilityIdentifier("message-text-\(id)")
      }
      view.setWraps(wraps, block: block)
      // The header pressed was the drawing's; the live text's own shows the same state.
      _ = view.measurement(for: laidOut.textWidth)
      (view.chromeViews[block] as? MessageCodeHeaderView)?.wrapsLines = wraps
      blockSizeChanged()
    }
  }

  // MARK: - TranscriptTableTextCellLayout

  /// Where a text cell puts what it shows, as ``TranscriptTableTextFrames`` says.
  extension TranscriptTableTextCell {
    func configureActions(for row: Row) {
      refreshActions()
      guard row.awaitingAgentSince != nil else {
        submissionChanges = nil
        return
      }
      let changes = submissionChanges ?? NativeObservation()
      submissionChanges = changes
      changes.bind { [environment = style.environment, id = row.id] in
        TranscriptAwaitingPrompt.Submission(rowID: id, values: environment.values)
      } update: { [weak self] action in
        guard let self, action != awaitingPrompt?.submission else { return }
        blockSizeChanged()
      }
    }

    /// Places the text, the parts beside it, the bubble and the footer; returns the row's
    /// height.
    func layOutContent(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      awaitingPrompt = TranscriptAwaitingPrompt(message, style: style, width: metrics.columnWidth)
      return switch message.role {
      case .answer: layOutAnswer(metrics: metrics, textWidth: textWidth, message: message)
      case .user: layOutPrompt(metrics: metrics, textWidth: textWidth, message: message)
      }
    }

    /// An answer: its runs down the column, then its footer.
    private func layOutAnswer(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      bubbleView.isHidden = true
      avatarView?.isHidden = true
      if !message.row.isStreaming, let palette = style.palette,
        textWidth >= MessageTextContentView.minimumWidth
      {
        // The answers after this one lay out (and draw) ahead at this width.
        MessageTextPrewarm.shared.note(
          palette: palette, width: textWidth, scale: style.drawsAhead ? style.scale : 0,
          raster: style.drawsAhead ? style.rasterStyle : nil)
      }
      let frames = TranscriptTableTextFrames(
        role: .answer, gaps: message.gaps,
        sizes: entrySizes(of: message, textWidth: textWidth, fillsWidth: true), metrics: metrics,
        workedHeight: message.row.isStreaming
          ? nil : message.decoration.workedFor.map { _ in Self.workedLabelHeight },
        hasFooter: !message.row.isStreaming)
      place(frames, message: message)
      if let workedFor = message.decoration.workedFor, let frame = frames.worked {
        let label = workedLabel ?? makeWorkedLabel()
        label.stringValue = TurnElapsed.worked(workedFor)
        label.toolTip = message.decoration.timestamp.map {
          "Finished \(MessageTimestamp.format($0, now: Date()))"
        }
        label.frame = frame
        label.isHidden = false
      } else {
        workedLabel?.isHidden = true
      }
      return frames.height
    }

    /// A user's prompt: its runs in a bubble that hugs them, at the column's trailing edge.
    private func layOutPrompt(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      workedLabel?.isHidden = true
      // The prompts after this one draw ahead at this width; one beside an avatar, narrower,
      // leaves the width to the reader's own.
      if let palette = style.palette, textWidth >= MessageTextContentView.minimumWidth,
        message.avatar == nil
      {
        MessageTextPrewarm.prompts.note(
          palette: palette, width: textWidth, scale: style.drawsAhead ? style.scale : 0,
          raster: style.drawsAhead ? style.rasterStyle : nil)
      }
      // The accessory below the prompt bubble comes last in display order.
      let below = message.belowBubble == nil ? nil : accessoryViews.last
      let frames = TranscriptTableTextFrames(
        role: .user, gaps: message.gaps,
        sizes: entrySizes(of: message, textWidth: textWidth, fillsWidth: false),
        metrics: metrics, workedHeight: nil, belowBubbleSize: below?.idealSize,
        hasAvatar: message.avatar != nil, awaitingHeight: awaitingPrompt?.height ?? 0)
      place(frames, message: message)
      if let below, let frame = frames.belowBubble { below.frame = frame }
      placeAvatar(message.avatar, at: frames.avatar)
      if let bubble = frames.bubble {
        bubbleView.frame = bubble
        bubbleView.color = style.bubble
        bubbleView.isHidden = false
      }
      return frames.height
    }

    /// Shows `author`'s avatar at `frame`, or none.
    private func placeAvatar(_ author: String?, at frame: CGRect?) {
      guard let author, let frame else {
        avatarView?.isHidden = true
        return
      }
      let view = avatarView ?? TranscriptTableAvatarView()
      if avatarView == nil {
        addSubview(view)
        avatarView = view
      }
      view.show(author: author)
      view.frame = frame
      view.isHidden = false
    }

    /// Each of `message`'s entries' sizes at `textWidth`: as wide as that when they fill it, else
    /// as their own.
    private func entrySizes(
      of message: TranscriptTableTextMessage, textWidth: CGFloat, fillsWidth: Bool
    ) -> [CGSize] {
      var runs = runs.makeIterator()
      var accessories = accessoryViews.makeIterator()
      return message.entries.map { entry in
        switch entry {
        case .piece:
          return runs.next()?.size(for: textWidth, fillsWidth: fillsWidth) ?? .zero
        case .accessory:
          guard let size = accessories.next()?.idealSize else { return .zero }
          return CGSize(
            width: fillsWidth ? textWidth : min(textWidth, size.width), height: size.height)
        case .empty:
          return .zero
        }
      }
    }

    /// Puts the runs and the parts beside them where `frames` says, and the actions' row.
    private func place(_ frames: TranscriptTableTextFrames, message: TranscriptTableTextMessage) {
      var runs = runs.makeIterator()
      var accessories = accessoryViews.makeIterator()
      if message.role == .user { bubbleView.alphaValue = awaitingPrompt == nil ? 1 : 0.7 }
      for (entry, frame) in zip(message.entries, frames.entries) {
        let view: NSView?
        switch entry {
        case .piece: view = runs.next()?.view
        case .accessory: view = accessories.next()
        case .empty: continue
        }
        view?.frame = frame
        if message.role == .user { view?.alphaValue = bubbleView.alphaValue }
      }
      actionsTop = frames.actionsTop
      actionsLineHeight = frames.actionsLineHeight
      actionsTrailing = frames.actionsTrailing
      if contentFrame != frames.content {
        contentFrame = frames.content
        noteFocusRingMaskChanged()
        if flashingRowID != nil { flashView?.frame = flashFrame }
      }
    }

    /// The "Worked for" line's height: its caption's.
    static let workedLabelHeight: CGFloat = {
      let label = NSTextField(labelWithString: "Worked for 1s")
      label.font = .preferredFont(forTextStyle: .caption1)
      return label.intrinsicContentSize.height.rounded(.up)
    }()

    private func makeWorkedLabel() -> NSTextField {
      let label = NSTextField(labelWithString: "")
      label.font = .preferredFont(forTextStyle: .caption1)
      label.textColor = .secondaryLabelColor
      label.setAccessibilityIdentifier("worked-for")
      addSubview(label)
      workedLabel = label
      return label
    }
  }

  // MARK: - TranscriptTableTextRuns

  extension TranscriptTableTextCell {
    /// Measurements and scrolling use drawn cells until the row is visible at rest.
    func settle() {
      guard !style.defersTableFields else { return }
      for run in runs {
        if case .block(let block) = run {
          (block as? TranscriptTableGridView)?.settle()
        }
      }
    }

    /// Runs this short draw now when none was drawn ahead: a prompt or a short answer costs
    /// less drawn once than as a live view.
    static let drawsNowBelow = 1_200

    /// One pending width per visible cell. Reversing a drag invalidates queued work.
    nonisolated final class ResizeWidth: Sendable {
      let width: CGFloat
      init(_ width: CGFloat) { self.width = width }
    }

    /// A drag crosses the same narrow band for several frames. Draw the next band off-thread
    /// while the current one is still on screen.
    func prepareResize(to width: CGFloat) {
      guard style.isLiveResizing, MessageTextPrewarm.isEnabled, style.drawsAhead,
        let rasterStyle = style.rasterStyle,
        let old = shown?.width, message?.role == .answer, message?.row.isStreaming == false,
        unsafe window != nil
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
        guard let document = run.document, document.text.length >= Self.drawsNowBelow,
          !style.liveDocuments.contains(document.serial)
        else { continue }
        let target = nextResizeWidth ?? ResizeWidth(next)
        nextResizeWidth = target
        MessageTextPrewarm.shared.draw(
          document, width: next, scale: style.scale, style: rasterStyle,
          ifNeeded: { [weak target] in target != nil })
      }
    }

    /// A new run for `document`: its raster (drawn now when the run is short), else a live view,
    /// drawn ahead for next time.
    func makeRun(
      _ document: MessageTextDocument, raster: MessageTextRaster?, width: CGFloat
    ) -> TranscriptTableTextRun {
      var raster = raster
      let canDraw = style.drawsAhead && !style.liveDocuments.contains(document.serial)
      let key = MessageTextRasterKey(document: document.serial, width: width, scale: style.scale)
      if raster == nil, canDraw, let rasterStyle = style.rasterStyle,
        document.text.length < Self.drawsNowBelow, !MessageTextRasters.shared.contains(key)
      {
        let drawn = MessageTextRaster.make(
          document.run, width: width, scale: style.scale, style: rasterStyle)
        MessageTextRasters.shared.store(drawn, for: key)
        MessageTextSizes.shared.store(drawn.size, document: document.serial, width: width)
        if !drawn.overflows { raster = drawn }
      }
      if let raster {
        let view = MessageTextRasterView(document: document, raster: raster)
        view.wrapChanged = { [weak self, weak document] block, wraps in
          guard let document else { return }
          self?.showLive(document, block: block, wraps: wraps)
        }
        addSubview(view)
        return .raster(view)
      }
      if canDraw, !style.isLiveResizing, let rasterStyle = style.rasterStyle {
        MessageTextPrewarm.shared.draw(
          document, width: width, scale: style.scale, style: rasterStyle)
      }
      let view = MessageTextViews.shared.checkOut(document)
      addSubview(view)
      return .live(view)
    }

    // Reuse a matching block view and report later size changes to the cell.
    func blockView(
      showing block: MarkdownBlock, piece: Int, width: CGFloat,
      reusing kept: (any TranscriptTableBlockSurface)?
    ) -> any TranscriptTableBlockSurface {
      let view: any TranscriptTableBlockSurface
      let math = kept as? TranscriptTableMathView
      if let equation = TranscriptTableMathView.Equation.cached(
        block, style: style, keeping: math?.equation)
      {
        let target = math ?? TranscriptTableMathView(frame: .zero)
        target.show(equation, piece: piece, width: width, tint: style.palette?.text)
        view = target
      } else if let link = MacPullRequestImage.unscoped(block, style: style),
        let values = style.environment.values
      {
        let target = kept as? MacPullRequestImage.Card ?? MacPullRequestImage.Card(frame: .zero)
        target.piece = piece
        target.offeredWidth = width
        target.show(link, in: values, ramp: style.ramp)
        view = target
      } else if let shown, let image = TranscriptTableImageView.Image(block) {
        let target = kept as? TranscriptTableImageView ?? TranscriptTableImageView(frame: .zero)
        target.show(
          image, key: .init(row: shown.id, version: shown.version, piece: piece), width: width,
          style: style)
        view = target
      } else if let shown,
        let diagram = diagramView(block, piece: piece, shown: shown, width: width, kept: kept)
      {
        view = diagram
      } else if case .table(let table) = block, style.usesNativeTableGrid,
        MacMarkdownTable.supports(table)
      {
        let grid = kept as? TranscriptTableGridView ?? TranscriptTableGridView.take(style: style)
        let deferFields = unsafe window == nil || style.defersTableFields
        grid.show(block, rowID: shown?.id, piece: piece, width: width, deferFields: deferFields)
        view = grid
      } else {
        let host =
          kept as? TranscriptTableBlockView
          ?? TranscriptTableBlockView.make(environment: style.environment)
        host.show(block, piece: piece, width: width)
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
      _ block: MarkdownBlock, piece: Int, shown: TranscriptTableShown,
      width: CGFloat, kept: (any TranscriptTableBlockSurface)?
    ) -> (any TranscriptTableBlockSurface)? {
      guard let request = MacMermaidCard.request(for: block, style: style) else { return nil }
      let key = MacMermaidCard.sourceKey(rowID: shown.id, piece: piece)
      let showsCode = folds.isExpanded(key, isLive: false)
      let refresh = { [weak self] in
        MainRunLoop.perform { [weak self] in
          MainActor.assumeIsolated {
            guard let self, self.shown?.id == shown.id, self.shown?.version == shown.version else {
              return
            }
            self.showAgain()
          }
        }
      }
      let choose = { [weak self] (showsCode: Bool) in
        guard let self, self.shown?.id == shown.id, self.shown?.version == shown.version else {
          return
        }
        self.folds.setExpanded(showsCode, for: key)
        refresh()
      }
      if !showsCode, let image = RichBlockRenderer.shared.cached(request),
        let environment = style.environment.values
      {
        let card = kept as? MacMermaidCard.Card ?? MacMermaidCard.Card(frame: .zero)
        card.piece = piece
        card.offeredWidth = width
        card.show(
          MacMermaidCard(diagram: image, source: request.source) { choose(true) }, in: environment)
        return card
      }
      let host =
        kept as? TranscriptTableBlockView
        ?? TranscriptTableBlockView.make(environment: style.environment)
      let state = MermaidBlockView.Presentation(
        key: key, showsCode: showsCode, setShowsCode: choose, rendered: refresh)
      host.show(
        block, piece: piece, width: width,
        mermaid: MermaidBlockView(source: request.source, presentation: state))
      return host
    }

    func makeAccessoryView(_ renderer: TranscriptTableAccessoryRenderer)
      -> any TranscriptTableAccessorySurface
    {
      let view = renderer.make(style: style)
      view.sizeChanged = { [weak self] in self?.invalidateIntrinsicContentSize() }
      view.onToggle = { [weak self, weak view] in
        if view?.accessory?.togglesOrigin == true {
          self?.toggleOrigin()
        } else {
          self?.togglePrompt()
        }
      }
      addSubview(view)
      return view
    }
  }

  // MARK: - TranscriptTableStreamingText

  extension TranscriptTableStreamingText {
    func message(for row: TranscriptTableRow, style: TranscriptTableTextStyle)
      -> TranscriptTableTextMessage?
    {
      guard style.isEnabled, style.usesNativeTableGrid else { return nil }
      return message(for: row, ramp: style.ramp, serial: style.serial)
    }
  }

  extension TranscriptTableTextCell {
    func showRuns(
      for message: TranscriptTableTextMessage,
      previous previousMessage: TranscriptTableTextMessage?,
      sameStyle: Bool, in textStyle: MessageTextStyle, width textWidth: CGFloat
    ) {
      if message.row.isStreaming, let palette = style.palette {
        showStreaming(
          message, previous: previousMessage, sameStyle: sameStyle, palette: palette,
          width: textWidth)
      } else if let shown {
        let documents = documents(for: message, in: textStyle, shown: shown)
        if previousMessage?.row.isStreaming == true, previousMessage?.row.id == message.row.id {
          for (index, run) in runs.enumerated() {
            if let document = documents[index], case .live(let view) = run {
              view.updateTranscript(document, streaming: false, appends: false)
            }
          }
        }
        adopt(message.split.pieces, documents: documents, width: textWidth)
      }
    }

    private func showStreaming(
      _ message: TranscriptTableTextMessage, previous: TranscriptTableTextMessage?,
      sameStyle: Bool, palette: MessageTextPalette, width: CGFloat
    ) {
      let continues = previous?.row.isStreaming == true && previous?.row.id == message.row.id
      if !continues {
        for run in runs { run.release() }
        runs.removeAll()
      }
      let appends =
        continues && sameStyle && previous.map { message.markdown.hasPrefix($0.markdown) } == true
      var next: [TranscriptTableTextRun] = []
      for piece in message.split.pieces {
        let old = piece.id < runs.count ? runs[piece.id] : nil
        switch piece.content {
        case .text(let blocks):
          let document = style.streaming.document(
            for: blocks, piece: piece.id, in: message, palette: palette)
          if case .live(let view) = old {
            view.updateTranscript(document, streaming: true, appends: appends)
            next.append(.live(view))
          } else {
            old?.release()
            let view = MessageTextContentView(document: document, isStreaming: true)
            addSubview(view)
            next.append(.live(view))
          }
        case .block(let block):
          let grid: (any TranscriptTableBlockSurface)?
          if case .block(let view) = old {
            grid = view
          } else {
            old?.release()
            grid = nil
          }
          next.append(
            .block(blockView(showing: block, piece: piece.id, width: width, reusing: grid)))
        }
      }
      for run in runs.dropFirst(next.count) { run.release() }
      runs = next
    }
  }

  extension MessageTextContentView {
    /// TextKit moves a selection intersecting an edited range. Keep the reader's selection
    /// when the streaming paragraph or its settled attributes replace that range.
    func updateTranscript(_ next: MessageTextDocument, streaming: Bool, appends: Bool) {
      guard next !== document else { return }
      let ranges = textView.selectedRanges
      show(next, isStreaming: streaming, continuesStream: appends)
      if ranges.contains(where: { $0.rangeValue.length > 0 }) {
        let length = next.text.length
        textView.selectedRanges = ranges.map { value in
          let range = value.rangeValue
          let start = min(range.location, length)
          return NSValue(range: NSRange(location: start, length: min(length - start, range.length)))
        }
      }
    }
  }
#endif
