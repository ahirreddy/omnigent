#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  final class TranscriptTableTextCell: TranscriptNativeCellView, TranscriptTableCell {
    private(set) var shown: TranscriptTableShown?
    private(set) var kind: TranscriptTableCellKind?
    let style: TranscriptTableTextStyle
    let folds: TranscriptTableFolds
    private var styleSerial = -1
    private(set) var message: TranscriptTableTextMessage?
    var runs: [TranscriptTableTextRun] = []
    var nextResizeWidth: ResizeWidth?
    private(set) var accessoryViews: [any TranscriptTableAccessorySurface] = []
    var texts: [MessageTextContentView] {
      runs.compactMap {
        if case .live(let view) = $0 { return view }
        return nil
      }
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
    var flashView: NSView?
    var flashingRowID: String?
    var flashFading: Task<Void, Never>?
    private var laidOut: (metrics: TranscriptTableTextMetrics, textWidth: CGFloat)?
    var isHovered = false
    var hoverArea: NSTrackingArea?
    private var shownRow: TranscriptTableRow?
    private var isLayingOut = false
    private var awaitsLayout = false
    private var typesetting: Task<Void, Never>?
    var linkCheck: Task<Void, Never>?
    var linkWatch = 0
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
      (shown, shownRow) = (next, row)
      kind = .text(row.kind)
      (styleSerial, self.message) = (style.serial, message)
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
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          self?.awaitsLayout = false
          self?.blockSizeChanged()
        }
      }
    }
    func togglePrompt() {
      guard let message, let fold = message.promptFold else { return }
      folds.setExpanded(fold == .collapsed, for: message.row.id)
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.showAgain() }
      }
    }
    func toggleOrigin() {
      guard let message, let fold = message.originFold else { return }
      folds.setExpanded(fold == .collapsed, for: SessionOrigin.disclosureKey(message.row.id))
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.showAgain() }
      }
    }
    func showAgain() {
      guard let shown, let row = shownRow else { return }
      let previous = idealHeight
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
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
      (accessoryViews, shown, message) = ([], nil, nil)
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
    private func configureTextLinks() {
      let openURL = style.environment.values.map(Self.openURL(in:))
      let copy = style.environment.values?.copyFileCitation
      for run in runs {
        run.setOpenURL(openURL)
        run.setCopyFileCitation(copy)
      }
    }
    func releaseBitmaps() {
      for case .raster(let view) in runs { view.releaseBitmap() }
    }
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
          } catch { continue }
        }
        guard typeset, !Task.isCancelled, let self, self.shown == shown else { return }
        self.showAgain()
      }
    }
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
        view.identify("message-text-\(id)")
      }
      view.setWraps(wraps, block: block)
      _ = view.measurement(for: laidOut.textWidth)
      (view.chromeViews[block] as? MessageCodeHeaderView)?.wrapsLines = wraps
      blockSizeChanged()
    }
  }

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
    func layOutContent(
      metrics: TranscriptTableTextMetrics, textWidth: CGFloat, message: TranscriptTableTextMessage
    ) -> CGFloat {
      awaitingPrompt = TranscriptAwaitingPrompt(message, style: style, width: metrics.columnWidth)
      return switch message.role {
      case .answer: layOutAnswer(metrics: metrics, textWidth: textWidth, message: message)
      case .user: layOutPrompt(metrics: metrics, textWidth: textWidth, message: message)
      }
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
        let label = workedLabel ?? makeWorkedLabel()
        label.value = TurnElapsed.worked(workedFor)
        label.setToolTip(
          message.decoration.timestamp.map {
            "Finished \(MessageTimestamp.format($0, now: Date()))"
          }
        )
        label.frame = frame
        label.isHidden = false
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
      if message.role == .user { bubbleView.setOpacity(awaitingPrompt == nil ? 1 : 0.7) }
      for (entry, frame) in zip(message.entries, frames.entries) {
        let view: NSView?
        switch entry {
        case .piece: view = runs.next()?.view
        case .accessory: view = accessories.next()
        case .empty: continue
        }
        view?.frame = frame
        if message.role == .user { view?.setOpacity(bubbleView.alphaValue) }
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
    static let workedLabelHeight: CGFloat = {
      let label = NativeLabel(
        "Worked for 1s", font: .preferredFont(forTextStyle: .caption1), lines: 1)
      return label.intrinsicContentSize.height.rounded(.up)
    }()
    private func makeWorkedLabel() -> NativeLabel {
      let label = NativeLabel(
        "", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
      label.identify("worked-for")
      addSubview(label)
      workedLabel = label
      return label
    }
  }

  extension TranscriptTableTextCell {
    override func settle() {
      guard !style.defersTableFields else { return }
      for case .block(let block) in runs { (block as? TranscriptTableGridView)?.settle() }
    }
    static let drawsNowBelow = 1_200

    nonisolated final class ResizeWidth: Sendable {
      let width: CGFloat
      init(_ width: CGFloat) { self.width = width }
    }
    func prepareResize(to width: CGFloat) {
      guard style.isLiveResizing, MessageTextPrewarm.isEnabled, style.drawsAhead,
        let rasterStyle = style.rasterStyle,
        let old = shown?.width, message?.role == .answer, message?.row.isStreaming == false,
        isAttachedToWindow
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
        let deferFields = !isAttachedToWindow || style.defersTableFields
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
