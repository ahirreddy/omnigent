#if os(macOS)
  import AppKit

  extension TranscriptTableTextCell {
    /// Measurements and scrolling use drawn cells until the row is visible at rest.
    func settle() {
      guard !style.defersTableFields else { return }
      for run in runs {
        if case .block(let block) = run {
          (block as? TranscriptTableGridView)?.grid.cells.mountFields()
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
#endif
