#if os(macOS)
  import AppKit

  extension TranscriptTableTextCell {
    /// Runs this short draw now when none was drawn ahead: a prompt or a short answer costs
    /// less drawn once than as a live view.
    static let drawsNowBelow = 1_200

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
      if canDraw, let rasterStyle = style.rasterStyle {
        MessageTextPrewarm.shared.draw(
          document, width: width, scale: style.scale, style: rasterStyle)
      }
      let view = MessageTextViews.shared.checkOut(document)
      addSubview(view)
      return .live(view)
    }

    // A hosted piece reports a change before SwiftUI has its new size: the cell lays out
    // again on the next pass, as for a live text view (``invalidateIntrinsicContentSize()``).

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
      } else if case .table(let table) = block, style.usesNativeTableGrid,
        MacMarkdownTable.supports(table)
      {
        let grid = kept as? TranscriptTableGridView ?? TranscriptTableGridView(style: style)
        grid.show(block, piece: piece, width: width)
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
