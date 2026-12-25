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
    private(set) var kind: TranscriptTableCellKind?
    let style: TranscriptTableTextStyle
    let folds: TranscriptTableFolds
    private var styleSerial = -1
    private(set) var message: TranscriptTableTextMessage?
    var runs: [TranscriptTableTextRun] = []
    var nextResizeWidth: ResizeWidth?
    private(set) var accessoryViews: [any TranscriptTableAccessorySurface] = []
    var texts: [MessageTextContentView] {
      runs.compactMap { if case .live(let view) = $0 { view } else { nil } }
    }
    let bubbleView = TranscriptTableBubbleView()
    var workedLabel: NativeLabel?
    var actionsView: TranscriptMessageActionsView?
    var awaitingPrompt: TranscriptAwaitingPrompt?
    var submissionChanges: NativeObservation?
    var actionsTop: CGFloat = 0
    var actionsLineHeight: CGFloat = 0
    var actionsTrailing: CGFloat = 0
    var contentFrame: CGRect = .zero
    var avatarView: TranscriptTableAvatarView?
    private var laidOut: (metrics: TranscriptTableTextMetrics, textWidth: CGFloat)?
    var isHovered = false
    var hoverArea: NSTrackingArea?
    private var shownRow: TranscriptTableRow?
    private var isLayingOut = false
    private var awaitsLayout = false
    private var typesetting: Task<Void, Never>?
    let linkWatcher = TranscriptLinkWatcher()
    init(style: TranscriptTableTextStyle, folds: TranscriptTableFolds = TranscriptTableFolds()) {
      (self.style, self.folds) = (style, folds)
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
        let message = style.streaming.message(for: row, style: style)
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
      let (previousMessage, sameStyle) = (self.message, styleSerial == style.serial)
      (shown, shownRow, kind, styleSerial, self.message) = (
        next, row, .text(row.kind), style.serial, message
      )
      if isNewRow { restartLinkCheck() }
      let metrics = style.metrics(width: width)
      let textWidth = message.textWidth(metrics, layoutWidth: style.layoutWidth)
      laidOut = (metrics, textWidth)
      showRuns(
        for: message, previous: previousMessage, sameStyle: sameStyle, in: textStyle,
        width: textWidth)
      adoptAccessories(message.accessories, rowID: message.row.id, width: textWidth)
      configureTextLinks()
      configureAccessibility(id: "message-\(message.row.id)", label: message.speaker)
      if message.role == .answer { runs.first?.view.identify("message-text-\(message.row.id)") }
      let previous = idealHeight
      idealHeight = layOutContent(metrics: metrics, textWidth: textWidth, message: message)
      configureActions(for: message.row)
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if isRestyle, abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
    func documents(
      for message: TranscriptTableTextMessage, in textStyle: MessageTextStyle,
      shown: TranscriptTableShown
    ) -> [Int: MessageTextDocument] {
      let links = style.environment.values?.workspaceFileLinks
      let linked = linkWatcher.linkedPaths(for: message.split.cited, links: links) {
        [weak self] recheck in
        if recheck { self?.restartLinkCheck() }
        self?.showAgain()
      }
      var documents: [Int: MessageTextDocument] = [:]
      var untypeset: [String] = []
      for run in message.runs {
        let math = Self.typesetMath(run.inlineMath, ramp: textStyle.ramp)
        untypeset += run.inlineMath.filter { math[$0] == nil }
        documents[run.id] = MessageTextBlocksView.document(
          source: MessageTextSource(text: message.markdown, piece: run.id), blocks: run.blocks,
          linked: linked, math: math, style: textStyle, links: links)
      }
      typesetting?.cancel()
      typesetting = TranscriptNativeTextStyle.typesetTask(untypeset, ramp: textStyle.ramp) {
        [weak self] in if self?.shown == shown { self?.showAgain() }
      }
      return documents
    }
    func adopt(_ pieces: [MessageTextPiece], documents: [Int: MessageTextDocument], width: CGFloat)
    {
      var kept: [UInt64: TranscriptTableTextRun] = [:]
      var keptBlocks: [Int: any TranscriptTableBlockSurface] = [:]
      for run in runs {
        if let document = run.document { kept[document.serial] = run }
        if case .block(let view) = run { keptBlocks[view.piece] = view }
      }
      var adopted: [TranscriptTableTextRun] = []
      for piece in pieces {
        guard let document = documents[piece.id] else {
          if case .block(let block) = piece.content {
            adopted.append(
              .block(
                blockView(
                  showing: block, piece: piece.id, width: width,
                  reusing: keptBlocks.removeValue(forKey: piece.id))))
          }
          continue
        }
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
    func blockSizeChanged() {
      guard let message, let laidOut, !isLayingOut else { return }
      isLayingOut = true
      defer { isLayingOut = false }
      let previous = idealHeight
      idealHeight = layOutContent(
        metrics: laidOut.metrics, textWidth: laidOut.textWidth, message: message)
      refreshActions()
      if abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
    override func invalidateIntrinsicContentSize() {
      guard !isLayingOut, !awaitsLayout, message != nil else { return }
      awaitsLayout = true
      MainRunLoop.onMain { [weak self] in
        self?.awaitsLayout = false
        self?.blockSizeChanged()
      }
    }
    func togglePrompt() {
      guard let message, let fold = message.promptFold else { return }
      folds.setExpanded(fold == .collapsed, for: message.row.id)
      MainRunLoop.onMain { [weak self] in self?.showAgain() }
    }
    func toggleOrigin() {
      guard let message, let fold = message.originFold else { return }
      folds.setExpanded(fold == .collapsed, for: SessionOrigin.disclosureKey(message.row.id))
      MainRunLoop.onMain { [weak self] in self?.showAgain() }
    }
    func showAgain() {
      guard let shown, let row = shownRow else { return }
      let previous = idealHeight
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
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
    static func openURL(in values: NativeViewContext) -> @MainActor (URL) -> Void {
      TranscriptTableEnvironment.openURLAction(in: values)
    }
    private func configureTextLinks() {
      let openURL = style.environment.values.map(Self.openURL(in:))
      let copy = style.environment.values?.copyFileCitation
      for run in runs {
        run.setOpenURL(openURL)
        run.setCopyFileCitation(copy)
      }
    }
    func releaseBitmaps() { for case .raster(let view) in runs { view.releaseBitmap() } }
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
        case .live: shown = false
        case .raster, .block: break
        }
      }
      return shown
    }
    func showLive(_ document: MessageTextDocument, block: Int, wraps: Bool) {
      style.liveDocuments.insert(document.serial)
      guard let index = runs.firstIndex(where: { $0.document === document }),
        case .raster(let drawn) = runs[index], let laidOut
      else { return }
      let (openURL, copy) = (drawn.openURL, drawn.copyFileCitation)
      runs[index].release()
      let view = MessageTextViews.shared.checkOut(document)
      (view.openURL, view.copyFileCitation) = (openURL, copy)
      addSubview(view)
      runs[index] = .live(view)
      if index == 0, message?.role == .answer, let id = message?.row.id {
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
      changes.bind { [environment = style.environment, id = row.id] in
        TranscriptAwaitingPrompt.Submission(rowID: id, values: environment.values)
      } update: { [weak self] action in
        if let self, action != awaitingPrompt?.submission { blockSizeChanged() }
      }
    }
    func layOutContent(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      awaitingPrompt = TranscriptAwaitingPrompt(message, style: style, width: metrics.columnWidth)
      return message.role == .answer
        ? layOutAnswer(metrics: metrics, textWidth: textWidth, message: message)
        : layOutPrompt(metrics: metrics, textWidth: textWidth, message: message)
    }
    private func layOutAnswer(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      bubbleView.isHidden = true
      avatarView?.isHidden = true
      if !message.row.isStreaming, let palette = style.palette,
        textWidth >= MessageTextContentView.minimumWidth
      {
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
        let label = mount(&workedLabel) {
          let label = NativeLabel(
            "", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
          label.identify("worked-for")
          return label
        }
        label.value = TurnElapsed.worked(workedFor)
        label.setToolTip(
          message.decoration.timestamp.map {
            "Finished \(MessageTimestamp.format($0, now: Date()))"
          })
        (label.frame, label.isHidden) = (frame, false)
      } else {
        workedLabel?.isHidden = true
      }
      return frames.height
    }
    private func layOutPrompt(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      workedLabel?.isHidden = true
      if let palette = style.palette, textWidth >= MessageTextContentView.minimumWidth,
        message.avatar == nil
      {
        MessageTextPrewarm.prompts.note(
          palette: palette, width: textWidth, scale: style.drawsAhead ? style.scale : 0,
          raster: style.drawsAhead ? style.rasterStyle : nil)
      }
      let below = message.belowBubble == nil ? nil : accessoryViews.last
      let frames = TranscriptTableTextFrames(
        role: .user, gaps: message.gaps,
        sizes: entrySizes(of: message, textWidth: textWidth, fillsWidth: false), metrics: metrics,
        workedHeight: nil, belowBubbleSize: below?.idealSize, hasAvatar: message.avatar != nil,
        awaitingHeight: awaitingPrompt?.height ?? 0)
      place(frames, message: message)
      if let below, let frame = frames.belowBubble { below.frame = frame }
      if let author = message.avatar, let frame = frames.avatar {
        let view = mount(&avatarView) { TranscriptTableAvatarView() }
        view.show(author: author)
        (view.frame, view.isHidden) = (frame, false)
      } else {
        avatarView?.isHidden = true
      }
      if let bubble = frames.bubble {
        let values = style.environment.values ?? NativeViewContext()
        let stateTint = message.decoration.promptState?.color.resolve(in: values)
        let dark = values.colorScheme == .dark
        (bubbleView.frame, bubbleView.color, bubbleView.isHidden) = (bubble, style.bubble, false)
        bubbleView.tintFill = stateTint?.withAlphaComponent(dark ? 0.14 : 0.08)
        bubbleView.borderColor = stateTint?.withAlphaComponent(dark ? 0.6 : 0.5)
        bubbleView.borderWidth = stateTint == nil ? 0 : 1.25
      }
      return frames.height
    }
    private func entrySizes(
      of message: TranscriptTableTextMessage, textWidth: CGFloat, fillsWidth: Bool
    ) -> [CGSize] {
      var runs = runs.makeIterator()
      var accessories = accessoryViews.makeIterator()
      return message.entries.map { entry in
        switch entry {
        case .piece: return runs.next()?.size(for: textWidth, fillsWidth: fillsWidth) ?? .zero
        case .accessory:
          guard let size = accessories.next()?.idealSize else { return .zero }
          return CGSize(
            width: fillsWidth ? textWidth : min(textWidth, size.width), height: size.height)
        case .empty: return .zero
        }
      }
    }
    private func place(_ frames: TranscriptTableTextFrames, message: TranscriptTableTextMessage) {
      var runs = runs.makeIterator()
      var accessories = accessoryViews.makeIterator()
      if message.role == .user {
        bubbleView.setOpacity(message.row.awaitingAgentSince == nil ? 1 : 0.9)
      }
      for (entry, frame) in zip(message.entries, frames.entries) {
        let view: NSView? =
          switch entry {
          case .piece: runs.next()?.view
          case .accessory: accessories.next()
          case .empty: nil
          }
        guard let view else { continue }
        view.frame = frame
        if message.role == .user { view.setOpacity(bubbleView.alphaValue) }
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
      for case .block(let block) in runs { (block as? TranscriptTableGridView)?.settle() }
    }
    nonisolated final class ResizeWidth: Sendable {
      let width: CGFloat
      init(_ width: CGFloat) { self.width = width }
    }
    func prepareResize(to width: CGFloat) {
      guard style.isLiveResizing, MessageTextPrewarm.isEnabled, style.drawsAhead,
        let rasterStyle = style.rasterStyle, let old = shown?.width, message?.role == .answer,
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
    func makeRun(_ document: MessageTextDocument, raster: MessageTextRaster?, width: CGFloat)
      -> TranscriptTableTextRun
    {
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
          if let document { self?.showLive(document, block: block, wraps: wraps) }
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
        (target.piece, target.offeredWidth) = (piece, width)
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
        grid.show(
          block, rowID: shown?.id, piece: piece, width: width,
          deferFields: !isAttachedToWindow || style.defersTableFields)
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
      _ block: MarkdownBlock, piece: Int, shown: TranscriptTableShown, width: CGFloat,
      kept: (any TranscriptTableBlockSurface)?
    ) -> (any TranscriptTableBlockSurface)? {
      guard let request = MacMermaidCard.request(for: block, style: style) else { return nil }
      let key = MacMermaidCard.sourceKey(rowID: shown.id, piece: piece)
      let showsCode = folds.isExpanded(key, isLive: false)
      let refresh = { [weak self] in
        MainRunLoop.onMain { [weak self] in
          guard let self, self.shown?.id == shown.id, self.shown?.version == shown.version else {
            return
          }
          showAgain()
        }
      }
      let choose = { [weak self] (showsCode: Bool) in
        guard let self, self.shown?.id == shown.id, self.shown?.version == shown.version else {
          return
        }
        folds.setExpanded(showsCode, for: key)
        refresh()
      }
      if !showsCode, let image = RichBlockRenderer.shared.cached(request),
        let environment = style.environment.values
      {
        let card = kept as? MacMermaidCard.Card ?? MacMermaidCard.Card(frame: .zero)
        (card.piece, card.offeredWidth) = (piece, width)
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
    func showRuns(
      for message: TranscriptTableTextMessage,
      previous previousMessage: TranscriptTableTextMessage?, sameStyle: Bool,
      in textStyle: MessageTextStyle, width textWidth: CGFloat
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
      _ message: TranscriptTableTextMessage, previous: TranscriptTableTextMessage?, sameStyle: Bool,
      palette: MessageTextPalette, width: CGFloat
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

  extension TranscriptTableTextCell: TranscriptTableFlashCell {
    var flashFrame: CGRect {
      contentFrame.insetBy(dx: -Theme.Spacing.small, dy: -Theme.Spacing.small)
    }
    var revealsActions: Bool {
      awaitingPrompt != nil || isHovered || message?.decoration.showsActions == true
        || hasKeyboardFocus || Self.assistive.voiceOverIsOn()
    }
    func refreshActions(animated: Bool = false) {
      let fades = animated && !(style.environment.values?.accessibilityReduceMotion ?? false)
      guard let message, !message.row.isStreaming, revealsActions,
        let values = style.environment.values
      else {
        actionsView?.setShown(false, animated: fades)
        return
      }
      let view = mount(&actionsView) {
        let view = TranscriptMessageActionsView()
        view.focusChanged = { [weak self] in self?.focusMoved() }
        view.submitPending = { [weak self] in
          guard let self, let row = self.message?.row, row.awaitingAgentSince != nil,
            let values = style.environment.values, values.isEnabled,
            let current = values.conversationActions.pendingSubmission?(row.id), current.isEnabled
          else { return }
          current.submit()
        }
        return view
      }
      let items = MessageActionItem.items(
        for: message.row, actions: values.conversationActions, copy: values.copyWithConfirmation)
      view.show(
        items, timestamp: message.decoration.timestamp ?? message.row.awaitingAgentSince,
        hover: style.palette?.hover, awaiting: awaitingPrompt)
      let size = view.frame.size
      let top =
        actionsLineHeight > 0
        ? actionsTop + ((actionsLineHeight - size.height) / 2).rounded() : actionsTop
      view.frame = CGRect(
        x: actionsTrailing - size.width, y: top, width: size.width, height: size.height)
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
      guard let message, let values = style.environment.values else { return nil }
      let menu = NSMenu()
      menu.autoenablesItems = false
      for item in MessageActionItem.items(
        for: message.row, actions: values.conversationActions, copy: values.copyWithConfirmation)
      {
        let menuItem = NSMenuItem.action(
          title: item.menuTitle, symbol: item.systemImage, perform: item.perform)
        menuItem.isEnabled = item.unavailableReason == nil
        menuItem.image = NSImage(
          systemSymbolName: item.systemImage, accessibilityDescription: item.menuTitle)
        if let reason = item.unavailableReason {
          (menuItem.subtitle, menuItem.toolTip) = (reason, reason)
        }
        menu.addItem(menuItem)
      }
      let share = NSSharingServicePicker(items: [message.row.text]).standardShareMenuItem
      share.title = "Share"
      share.image = NSImage(
        systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")
      share.isEnabled = !message.row.text.isEmpty
      menu.addItem(share)
      menu.addItem(.separator())
      let (id, copy) = (message.row.id, values.copyWithConfirmation)
      let copyID = NSMenuItem.action(title: "Copy Message ID", symbol: "number") {
        copy(id, confirmation: "Message ID copied")
      }
      copyID.image = NSImage(
        systemSymbolName: "number", accessibilityDescription: "Copy Message ID")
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
      if responder === self { return true }
      return actionsView.map { responder.isDescendant(of: $0) } ?? false
    }
    override var focusRingMaskBounds: NSRect { contentFrame }
    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: contentFrame, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
      ).fill()
    }
    func restartLinkCheck() {
      linkWatcher.restart(
        attached: isAttachedToWindow,
        cited: message?.row.isStreaming == true ? [] : (message?.split.cited ?? []),
        links: style.environment.values?.workspaceFileLinks)
    }
    override func attachmentChanged() {
      if isAttachedToWindow {
        linkWatcher.start(
          attached: true,
          cited: message?.row.isStreaming == true ? [] : (message?.split.cited ?? []),
          links: style.environment.values?.workspaceFileLinks)
      } else {
        linkWatcher.stop()
      }
    }
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
      guard let message, let values = style.environment.values else { return nil }
      return MessageActionItem.items(
        for: message.row, actions: values.conversationActions, copy: values.copyWithConfirmation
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
    func message(for row: TranscriptTableRow, style: TranscriptTableTextStyle)
      -> TranscriptTableTextMessage?
    {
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
      let length = next.text.length
      textView.selectedRanges = ranges.map { value in
        let range = value.rangeValue
        let start = min(range.location, length)
        return NSValue(range: NSRange(location: start, length: min(length - start, range.length)))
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
      let path = NSBezierPath(
        roundedRect: bounds, xRadius: Theme.Radius.bubble, yRadius: Theme.Radius.bubble)
      color.setFill()
      path.fill()
      if let tintFill {
        tintFill.setFill()
        path.fill()
      }
      if let borderColor, borderWidth > 0 {
        let inset = borderWidth / 2
        let stroke = NSBezierPath(
          roundedRect: bounds.insetBy(dx: inset, dy: inset),
          xRadius: max(0, Theme.Radius.bubble - inset),
          yRadius: max(0, Theme.Radius.bubble - inset))
        stroke.lineWidth = borderWidth
        borderColor.setStroke()
        stroke.stroke()
      }
    }
  }

  final class TranscriptMessageActionsView: TranscriptFlippedView {
    private(set) var buttons: [TranscriptMessageActionButton] = []
    var focusChanged: (() -> Void)?
    private var performs: [@MainActor () -> Void] = []
    private let timestamp = NativeLabel("", secondary: true, lines: 1)
    var submitPending: (() -> Void)?
    private var submitButton: NSButton?
    private var awaitingLabel: NSTextField?
    private var shownAwaiting: TranscriptAwaitingPrompt?
    private let copyReset = TranscriptCopyReset()
    private var copyIndex: Int?
    private var shownItems: [ShownItem] = []
    private var shownTimestamp: String?
    private(set) var isShown = false
    private struct ShownItem: Equatable {
      var systemImage: String
      var title: String
      var identifier: String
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
        to: shown ? 1 : 0, duration: TranscriptMessageActionButton.hoverFade, animated: true
      ) { [weak self] in
        guard let self, !self.isShown else { return }
        self.isHidden = true
        self.setOpacity(1)
      }
    }
    func show(
      _ items: [MessageActionItem], timestamp date: Date?, hover: NSColor? = nil,
      awaiting: TranscriptAwaitingPrompt? = nil
    ) {
      performs = items.map(\.perform)
      for button in buttons { button.hoverColor = hover }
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
      for button in buttons { button.removeFromSuperview() }
      buttons = items.enumerated().map { index, item in
        let button = TranscriptMessageActionButton(
          image: Self.symbol(item.systemImage, title: item.title), target: self,
          action: #selector(press(_:)))
        button.focusChanged = { [weak self] in self?.focusChanged?() }
        (button.hoverColor, button.isBordered, button.contentTintColor, button.tag) = (
          hover, false, .secondaryLabel, index
        )
        button.isEnabled = item.unavailableReason == nil
        button.setToolTip(item.unavailableReason ?? item.title)
        button.configureAccessibility(id: item.identifier, label: item.title)
        addSubview(button)
        return button
      }
      (timestamp.value, timestamp.isHidden) = (stamp ?? "", stamp == nil)
      layOutControls()
    }
    private func layOutControls() {
      let target = Theme.Control.target
      var leading: CGFloat = 0
      for button in buttons {
        button.frame = CGRect(x: leading, y: 0, width: target, height: target)
        leading += target + Theme.Spacing.medium
      }
      if !timestamp.isHidden {
        let size = timestamp.intrinsicContentSize
        timestamp.frame = CGRect(
          x: leading, y: ((target - size.height) / 2).rounded(), width: size.width.rounded(.up),
          height: size.height)
        leading += size.width.rounded(.up)
      } else if !buttons.isEmpty {
        leading -= Theme.Spacing.medium
      }
      guard let awaiting = shownAwaiting else {
        awaitingLabel?.isHidden = true
        submitButton?.isHidden = true
        setFrameSize(NSSize(width: max(0, leading), height: target))
        return
      }
      let width = max(leading, awaiting.width)
      layOutAwaiting(awaiting, width: width)
      for control in (buttons as [NSView]) + [timestamp] {
        control.frame = control.frame.offsetBy(dx: width - leading, dy: awaiting.height - target)
      }
      setFrameSize(NSSize(width: width, height: awaiting.height))
    }
    private func layOutAwaiting(_ awaiting: TranscriptAwaitingPrompt, width: CGFloat) {
      let label = mount(&awaitingLabel) { TranscriptAwaitingPrompt.makeLabel() }
      let offset = width - awaiting.width
      (label.isHidden, label.attributedStringValue, label.frame) = (
        false, awaiting.attributedTitle, awaiting.labelFrame.offsetBy(dx: offset, dy: 0)
      )
      label.identify(awaiting.identifier)
      if let submission = awaiting.submission, let frame = awaiting.buttonFrame {
        let button = mount(&submitButton) {
          let control = TranscriptAwaitingPrompt.makeButton()
          control.setPrimaryAction(target: self, action: #selector(submitNow))
          return control
        }
        (button.title, button.isEnabled, button.frame, button.isHidden) = (
          submission.title, submission.isEnabled, frame.offsetBy(dx: offset, dy: 0), false
        )
        button.setToolTip(submission.unavailableReason)
        button.identify(submission.identifier)
        button.setAccessibilityHelpOptional(submission.unavailableReason)
      } else {
        submitButton?.isHidden = true
      }
    }
    private static var symbols: [String: NSImage] = [:]
    private static func symbol(_ name: String, title: String) -> NSImage {
      if let kept = symbols[name] { return kept }
      let image = NSImage(systemSymbolName: name, accessibilityDescription: title) ?? NSImage()
      symbols[name] = image
      return image
    }
    @objc private func submitNow() { submitPending?() }
    @objc private func press(_ sender: NSButton) {
      guard performs.indices.contains(sender.tag) else { return }
      performs[sender.tag]()
      guard sender.tag == copyIndex else { return }
      sender.image = NativeImage.symbol("checkmark")
      sender.configureAccessibility(label: "Copied")
      copyReset.schedule { [weak sender] in
        sender?.image = NativeImage.symbol("doc.on.doc")
        sender?.configureAccessibility(label: "Copy")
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
        MainRunLoop.onMain { self?.refreshTextCellActions() }
      }
    }
    func refreshTextCellActions() {
      tableView.enumerateAvailableRowViews { rowView, _ in
        if rowView.numberOfColumns > 0 {
          (rowView.view(atColumn: 0) as? TranscriptTableTextCell)?.refreshActions()
        }
      }
    }
  }

  final class TranscriptMessageActionButton: NSButton {
    static let hoverFade: CFTimeInterval = 0.16
    var focusChanged: (() -> Void)?
    var hoverColor: NSColor?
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
      isHovered = hovered
      wantsLayer = true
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
