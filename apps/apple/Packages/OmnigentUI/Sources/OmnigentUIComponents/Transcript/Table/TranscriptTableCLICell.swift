import Foundation
import OmnigentCoreFFI
import OmnigentPlatform


extension TranscriptTableCLIText {
  fileprivate var promptLabel: String? {
    kind == .prompt
      ? (decoration.showsAvatar ? "\(message?.author ?? "Someone") said" : "You said") : nil
  }
  fileprivate var markerGlyph: String { kind == .prompt ? "\u{203A}" : CLIBullet.glyph }
  fileprivate var verticalPadding: CGFloat { kind == .prompt ? CLIMetrics.bandPadding : 0 }
}
#if os(macOS)
  import AppKit

  final class TranscriptTableCLICell: TranscriptNativeCellView, TranscriptTableCell {
    let (style, expansions): (TranscriptTableCLIStyle, CLIWorkExpansions)
    private var (styleSerial, contentSerial) = (-1, -1)
    private(set) var (kind, shownRow, block, document, run) = (
      nil as TranscriptTableCellKind?, nil as TranscriptTableRow?, nil as TranscriptTableCLIText?,
      nil as CLITextDocument?, nil as TranscriptTableTextRun?
    )
    let (band, decorations) = (TranscriptTableCLIFillView(), TranscriptTableCLIDecorationsView())
    private let marker = TranscriptTableCLIDecorationsView()
    private var (cluster, clusterActions) = (
      nil as TranscriptFlippedView?, nil as TranscriptMessageActionsView?
    )
    var overflowViews: [MessageTextOverflowView] = []
    weak var overflowsDocument: CLITextDocument?
    var workElements: (document: CLITextDocument?, elements: [TranscriptTableCLIRegionElement]) = (nil, [])
    private(set) var (textFrame, actionsTrailing) = (CGRect.zero, CGFloat(0))
    var isHovered = false
    init(style: TranscriptTableCLIStyle, expansions: CLIWorkExpansions = CLIWorkExpansions()) {
      (self.style, self.expansions) = (style, expansions)
      super.init(frame: .zero)
      band.isHidden = true
      addSubviews([band, decorations, marker])
      configureAccessibility(role: .group, isElement: true)
      onHover { [weak self] inside in
        self?.isHovered = inside
        self?.refreshActions()
      }
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || styleSerial != style.serial || awaitsRaster else { return }
      if next == shown, styleSerial == style.serial, takeBitmapBack() { return }
      let (isRestyle, col) = (next == shown, style.column(width: width))
      guard let palette = style.text?.palette,
        let blk = TranscriptTableCLIText.make(
          row, rendering: style.rendering, palette: palette, expansions: expansions),
        let doc = document(for: blk, shown: next, width: col.width)
      else {
        releaseContent()
        return
      }
      (shown, shownRow, kind, styleSerial, contentSerial, block, document) = (
        next, row, .cliText(row.kind), style.serial, style.contentSerial, blk, doc
      )
      if let ctx = style.prewarmContext(width: col.width) { CLITextPrewarm.shared.note(ctx) }
      adopt(doc)
      run?.setOpenURL(style.environment.values?.openURL)
      let prev = idealHeight
      idealHeight = layOut(blk, doc: doc, col: col, width: width)
      identify(blk)
      refreshActions()
      if isRestyle, abs(prev - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
    private func document(for blk: TranscriptTableCLIText, shown next: TranscriptTableShown, width: CGFloat) -> CLITextDocument? {
      if next.id == shown?.id, next.version == shown?.version, contentSerial == style.contentSerial,
        blk.spec == block?.spec, let document, let minW = document.unwrappedWidth, width >= minW
      {
        return document
      }
      return style.document(for: blk.spec, width: width)
    }
    private func adopt(_ doc: CLITextDocument) {
      var ras = style.raster(for: doc)
      if let run, run.document === doc.text,
        run.keeps(ras, width: doc.width, style: style.textStyle)
      {
        return
      }
      run?.release()
      let scale = style.textStyle.scale
      if ras == nil, style.drawsAhead, let rStyle = style.rasterStyle,
        doc.text.text.length < TranscriptTableTextCell.drawsNowBelow
      {
        let drawn = MessageTextRaster.make(
          doc.text.run, width: doc.width, scale: scale, style: rStyle)
        MessageTextRasters.shared.store(
          drawn, for: MessageTextRasterKey(document: doc.text.serial, width: doc.width, scale: scale))
        ras = drawn
      }
      let nextRun: TranscriptTableTextRun
      if let ras {
        nextRun = .raster(MessageTextRasterView(document: doc.text, raster: ras))
      } else {
        if style.drawsAhead, let rStyle = style.rasterStyle {
          MessageTextPrewarm.shared.draw(doc.text, width: doc.width, scale: scale, style: rStyle)
        }
        nextRun = .live(MessageTextViews.shared.checkOut(doc.text))
      }
      insert(nextRun.view, below: decorations)
      run = nextRun
    }
    private var awaitsRaster: Bool {
      guard style.drawsAhead, let run else { return false }
      return switch run {
      case .live: true
      case .raster(let view): view.isReleased
      case .block: false
      }
    }
    func releaseContent() {
      run?.release()
      removeOverflows()
      (run, shown, shownRow, block, document) = (nil, nil, nil, nil, nil)
      cluster?.isHidden = true
    }
    private func layOut(_ blk: TranscriptTableCLIText, doc: CLITextDocument, col: TranscriptTableCLIColumn, width: CGFloat)
      -> CGFloat
    {
      let cli = style.text?.palette ?? .fallback
      let (lineH, top) = (style.text?.metrics.lineHeight ?? 16, blk.verticalPadding)
      textFrame = cgRect(col.leading, top, col.width, doc.height)
      run?.view.frame = textFrame
      decorations.frame = textFrame
      decorations.show(doc.decorations, style: style)
      placeOverflows(doc)
      actionsTrailing = col.leading + col.width
      let markerW =
        (style.text?.points ?? 13) * CLIFontSize.characterRatio * CGFloat(CLIMetrics.markerColumns)
      marker.frame = cgRect(col.leading - markerW, top, markerW, doc.height)
      let isPrompt = blk.kind == .prompt
      band.isHidden = !isPrompt
      if isPrompt {
        band.frame = cgRect(0, 0, width, doc.height + 2 * top)
        band.color = cli.band.platformColor
      }
      let decs: [CLITextDecoration] =
        isPrompt || blk.kind == .answer
        ? [
          .markers(
            blk.markerGlyph, cgRect(0, 0, markerW, lineH), isPrompt ? cli.prompt : cli.bullet)
        ]
        : []
      marker.show(decs, style: style)
      return (doc.height + 2 * top + CLIMetrics.blockGap).rounded(.up)
    }
    private func identify(_ blk: TranscriptTableCLIText) {
      guard let msg = blk.message else {
        configureAccessibility(isElement: false)
        identify(nil)
        setAccessibilityLabelOptional(nil)
        return
      }
      configureAccessibility(id: "message-\(msg.id)", isElement: true)
      setAccessibilityLabelOptional(blk.promptLabel)
      if blk.kind == .answer { run?.view.identify("message-text-\(msg.id)") }
    }
    func toggle(_ id: String, collapsing: Bool = false) {
      guard let row = shownRow, let shown else { return }
      if collapsing { expansions.toggleCollapsed(id) } else { expansions.toggle(id) }
      resizeIfHeightChanged(tolerance: 0.5) {
        self.shown = nil
        show(row, version: shown.version, width: shown.width)
      }
    }
    func releaseBitmaps() { if case .raster(let view)? = run { view.releaseBitmap() } }
    private func takeBitmapBack() -> Bool {
      guard case .raster(let view)? = run else { return false }
      guard view.isReleased else { return true }
      guard let ras = MessageTextRasters.shared.raster(for: view.key) else { return false }
      view.show(ras)
      return true
    }
    static func measuredHeight(of blk: TranscriptTableCLIText, style: TranscriptTableCLIStyle, width: CGFloat) -> CGFloat? {
      let col = style.column(width: width)
      guard let doc = style.document(for: blk.spec, width: col.width) else { return nil }
      return (doc.height + 2 * blk.verticalPadding + CLIMetrics.blockGap).rounded(.up)
    }
    func refreshActions() {
      guard isHovered, let block, let msg = block.message, let ctx = style.environment.values else {
        cluster?.isHidden = true
        return
      }
      let pad = Gap.extraSmall
      let actions = clusterActions ?? TranscriptMessageActionsView()
      clusterActions = actions
      let view = mount(&cluster) {
        let box = TranscriptFlippedView(frame: .zero)
        box.addSubview(actions)
        return box
      }
      let items = MessageActionItem.items(
        for: msg, actions: ctx.conversationActions, copy: ctx.copyWithConfirmation)
      actions.show(items, timestamp: block.decoration.timestamp)
      let pal = style.text?.palette ?? .fallback
      view.setSurface(
        background: pal.composerBand.platformColor, border: pal.rule.platformColor, borderWidth: 1,
        cornerRadius: 6)
      let size = cgSize(actions.frame.width + 2 * pad, actions.frame.height)
      actions.frame.origin = cgPoint(pad, 0)
      view.frame = cgRect(
        actionsTrailing - size.width, -(size.height / 2).rounded(), size.width, size.height)
      view.isHidden = false
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      if block?.kind == .work { return workMenu(at: convert(event.locationInWindow, from: nil)) }
      guard let msg = block?.message, let ctx = style.environment.values else { return nil }
      let (copy, id) = (ctx.copyWithConfirmation, msg.id)
      let items = MessageActionItem.items(for: msg, actions: ctx.conversationActions, copy: copy)
        .map {
          NativeMenuItem(
            title: $0.menuTitle, isEnabled: $0.unavailableReason == nil, perform: $0.perform)
        }
      let copyID = NativeMenuItem(title: "Copy Message ID", separatorBefore: true) {
        copy(id, confirmation: "Message ID copied")
      }
      return NativeMenu.makeNSMenu(items + [copyID])
    }
    func workRegion(at point: CGPoint) -> String? {
      guard block?.kind == .work, let document else { return nil }
      let local = cgPoint(point.x - textFrame.minX, point.y - textFrame.minY)
      for case .region(let rect, let id) in document.decorations where rect.contains(local) {
        return id
      }
      return nil
    }
    private func moreAction(at point: CGPoint) -> String? {
      guard let id = workRegion(at: point), id.hasPrefix(CLITextDecoration.morePrefix) else {
        return nil
      }
      return String(id.dropFirst(CLITextDecoration.morePrefix.count))
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
      let local = convert(point, from: unsafe superview)
      return bounds.contains(local) && moreAction(at: local) != nil ? self : super.hitTest(point)
    }
    override func mouseDown(with event: NSEvent) {
      guard let act = moreAction(at: convert(event.locationInWindow, from: nil)) else {
        super.mouseDown(with: event)
        return
      }
      toggle(act)
    }
    private func workMenu(at point: CGPoint) -> NSMenu? {
      guard let block else { return nil }
      let actions: [CLIAction] =
        if let id = workRegion(at: point), let target = block.work?.targets[id] {
          switch target {
          case .steps(let steps):
            CLIToolStep.actions(for: steps, isExpanded: expansions.isOpen(id)) { [weak self] in
              self?.toggle(id)
            }
          case .activity(let row):
            CLIActivityLine.actions(
              for: row, isExpanded: expansions.isOpen(id), in: style.environment.values
            ) { [weak self] in self?.toggle(row.id) }
          }
        } else if let group = block.group {
          [
            CLIAction(
              title: expansions.isCollapsed(group) ? "Expand work" : "Collapse work",
              systemImage: expansions.isCollapsed(group) ? "chevron.down" : "chevron.up",
              identifier: "worked-fold-\(group)",
              perform: { [weak self] in self?.toggle(group, collapsing: true) })
          ]
        } else { [] }
      return actions.isEmpty
        ? nil
        : NativeMenu.makeNSMenu(
          actions.map { NativeMenuItem(title: $0.title, perform: $0.perform) })
    }
    func placeOverflows(_ doc: CLITextDocument) {
      if overflowsDocument !== doc {
        removeOverflows()
        overflowViews = doc.overflows.map { item in
          let view = MessageTextOverflowView(
            text: item.text, palette: doc.text.palette, trailingPadding: 0,
            minimumWidth: item.contentWidth)
          let rules = TranscriptTableCLIDecorationsView()
          rules.frame = cgRect(0, 0, view.contentWidth, item.frame.height)
          rules.show(item.rules, style: style)
          view.textView.addSubview(rules)
          addSubview(view, positioned: .above, relativeTo: run?.view)
          return view
        }
        overflowsDocument = doc
      }
      for (view, item) in zip(overflowViews, doc.overflows) {
        view.frame = item.frame.offsetBy(dx: textFrame.minX, dy: textFrame.minY)
        view.fit()
      }
    }
    func removeOverflows() {
      for view in overflowViews { view.removeFromSuperview() }
      (overflowViews, overflowsDocument) = ([], nil)
    }
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? {
      let children = super.accessibilityChildren() ?? []
      guard block?.kind == .work, let document else { return children }
      if workElements.document !== document { workElements = (document, regionElements(document)) }
      return children + workElements.elements
    }
    private func regionElements(_ doc: CLITextDocument) -> [TranscriptTableCLIRegionElement] {
      doc.decorations.compactMap { dec in
        guard case .region(let rect, let id) = dec else { return nil }
        let role: TranscriptTableCLIRegionElement.Role
        if id.hasPrefix(CLITextDecoration.morePrefix) {
          role = .button(String(id.dropFirst(CLITextDecoration.morePrefix.count)))
        } else {
          let ident: String? =
            switch block?.work?.targets[id] {
            case .steps: "tool-\(id)"
            case .activity(let row): "reasoning-\(row.id)"
            case nil: nil
            }
          guard let ident else { return nil }
          role = .line(ident)
        }
        return TranscriptTableCLIRegionElement(cell: self, rect: rect, role: role, label: doc.regionLabels[id] ?? "")
      }
    }
    func screenFrame(ofTextRect rect: CGRect) -> NSRect {
      guard let win = unsafe window else { return .zero }
      return win.convertToScreen(
        convert(rect.offsetBy(dx: textFrame.minX, dy: textFrame.minY), to: nil))
    }
  }
  final class TranscriptTableCLIFillView: TranscriptFlippedView {
    var color = NSColor.clear { didSet { if color != oldValue { setSurface(background: color) } } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  final class TranscriptTableCLIDecorationsView: TranscriptFlippedView {
    private let root = CALayer()
    private(set) var shown: [CLITextDecoration] = []
    private var shownSerial = -1
    init() {
      super.init(frame: .zero)
      root.isGeometryFlipped = true
      (layer, wantsLayer) = (root, true)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(_ decorations: [CLITextDecoration], style: TranscriptTableCLIStyle) {
      guard decorations != shown || style.serial != shownSerial else { return }
      (shown, shownSerial) = (decorations, style.serial)
      CATransaction.withoutActions {
        root.sublayers = decorations.compactMap { layer(for: $0, style: style) }
      }
    }
    private func layer(for dec: CLITextDecoration, style: TranscriptTableCLIStyle) -> CALayer? {
      switch dec {
      case .fill(let rect, let color, let opacity):
        let layer = CALayer()
        (layer.frame, layer.backgroundColor) = (
          rect, color.platformColor.withAlphaComponent(opacity).cgColor
        )
        return layer
      case .region: return nil
      case .markers(let glyph, let rect, let color):
        guard let text = style.text else { return nil }
        let metrics = text.metrics
        let lines = max(1, Int((rect.height / metrics.pitch).rounded(.up)))
        let scale = style.textStyle.scale > 0 ? style.textStyle.scale : 2
        let key = CLIGlyphDrawings.Key(
          glyph: glyph, lines: lines, color: color, style: text, width: rect.width, scale: scale)
        let drawing = CLIGlyphDrawings.shared.drawing(key)
        let (clip, img) = (CALayer(), CALayer())
        clip.frame = cgRect(rect.minX, rect.minY, rect.width, max(rect.height, metrics.lineHeight))
        clip.masksToBounds = true
        img.frame = cgRect(
          0, drawing.topInset, drawing.width, max(0, drawing.size.height - drawing.topInset))
        (img.contents, img.contentsScale) = (drawing.surface, drawing.scale)
        clip.addSublayer(img)
        return clip
      }
    }
  }
  extension MessageTextRasterStyle {
    fileprivate static func clear(link: CGColor = CGColor(gray: 0, alpha: 0)) -> Self {
      let none = CGColor(gray: 0, alpha: 0)
      return Self(
        codeSurface: none, codeHeader: none, separator: none, border: none, quoteBar: none,
        link: link, codeRadius: 0)
    }
  }
  @MainActor final class CLIGlyphDrawings {
    static let shared = CLIGlyphDrawings()
    struct Key: Hashable {
      var glyph: String
      var lines: Int
      var color: SRGB
      var style: CLITextStyle
      var width: CGFloat
      var scale: CGFloat
    }
    private var drawings = BoundedCache<Key, MessageTextRaster>(limit: 256)
    func drawing(_ key: Key) -> MessageTextRaster {
      drawings.value(for: key) {
        let text = CLITextBuilder.glyphs(
          key.glyph, lines: key.lines, color: key.color, style: key.style)
        return MessageTextRaster.make(
          MessageTextRun(text: text, topInset: 0, links: []), width: max(key.width, 1),
          scale: key.scale, style: .clear())
      }
    }
  }
  @MainActor final class TranscriptTableCLIStyle {
    let (environment, textStyle): (TranscriptTableEnvironment, TranscriptTableTextStyle)
    private(set) var (text, palette, rasterStyle) = (
      nil as CLITextStyle?, nil as MessageTextPalette?, nil as MessageTextRasterStyle?
    )
    private(set) var (rendering, isEnabled, layoutWidth, maxWidth, contentSerial) = (
      OutputRendering.styled, false, LayoutWidth.regular, CGFloat.infinity, 0
    )
    var contentCeiling: CGFloat?
    init(environment: TranscriptTableEnvironment, textStyle: TranscriptTableTextStyle) {
      (self.environment, self.textStyle) = (environment, textStyle)
    }
    var serial: Int { contentSerial &* 1_000_003 &+ textStyle.serial }
    @discardableResult func refresh() -> Bool {
      guard let ctx = environment.values else { return false }
      let app = ctx.transcriptAppearance
      let enabled = app.isCLI && app.outputRendering != .rich
      let nextText = CLITextStyle(resolved: ctx, points: CGFloat(app.fontSize))
      let nextMax = app.contentWidth.maxWidth
      guard
        nextText != text || enabled != isEnabled || app.outputRendering != rendering
          || ctx.layoutWidth != layoutWidth || nextMax != maxWidth
      else { return false }
      if nextText != text || palette == nil {
        var style = MessageTextStyle(environment: ctx, code: MessageCodeFont())
        style.link = nextText.palette.link.color.resolved(in: ctx)
        (palette, rasterStyle) = (
          MessageTextPalette(style), .clear(link: nextText.palette.link.platformColor.cgColor)
        )
      }
      (text, isEnabled, rendering, layoutWidth, maxWidth, contentSerial) = (
        nextText, enabled, app.outputRendering, ctx.layoutWidth, nextMax, contentSerial + 1
      )
      return true
    }
    func column(width: CGFloat, exact: Bool = false) -> TranscriptTableCLIColumn {
      let pts = text?.points ?? CGFloat(TranscriptAppearance.defaultFontSize)
      let snap = textStyle.isLiveResizing && !exact ? TranscriptTableTextStyle.liveResizeSnap : nil
      return TranscriptTableCLIColumn(
        rowWidth: width, points: pts, layoutWidth: layoutWidth, maxWidth: maxWidth,
        scale: textStyle.scale, snap: snap, contentCeiling: contentCeiling)
    }
    var drawsAhead: Bool { textStyle.drawsAhead && rasterStyle != nil }
    func document(for spec: CLITextSpec, width: CGFloat) -> CLITextDocument? {
      guard let text, let palette, width > 0 else { return nil }
      return CLITextDocuments.shared.document(
        for: CLITextKey(spec: spec, style: text, width: width), palette: palette)
    }
    func builtDocument(for spec: CLITextSpec, width: CGFloat) -> CLITextDocument? {
      text.flatMap { CLITextDocuments.shared.cached(.init(spec: spec, style: $0, width: width)) }
    }
    func raster(for doc: CLITextDocument) -> MessageTextRaster? {
      guard drawsAhead else { return nil }
      return MessageTextRasters.shared.raster(
        for: MessageTextRasterKey(document: doc.text.serial, width: doc.width, scale: textStyle.scale))
    }
    func prewarmContext(width: CGFloat) -> CLITextPrewarm.Context? {
      guard let text, let palette else { return nil }
      return CLITextPrewarm.Context(
        style: text, width: width, palette: palette, scale: drawsAhead ? textStyle.scale : 0,
        raster: drawsAhead ? rasterStyle : nil)
    }
  }
  nonisolated final class TranscriptTableCLIRegionElement: NSAccessibilityElement {
    enum Role {
      case line(String)
      case button(String)
    }
    weak var cell: TranscriptTableCLICell?
    let rect: CGRect
    let role: Role
    let label: String
    init(cell: TranscriptTableCLICell, rect: CGRect, role: Role, label: String) {
      (self.cell, self.rect, self.role, self.label) = (cell, rect, role, label)
      super.init()
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? {
      if case .line = role { .group } else { .button }
    }
    override func accessibilityLabel() -> String? { label }
    override func accessibilityIdentifier() -> String {
      if case .line(let ident) = role { ident } else { "" }
    }
    override func accessibilityParent() -> Any? { cell }
    override func accessibilityFrame() -> NSRect {
      let (cell, rect) = (cell, rect)
      return MainActor.assumeIsolated { cell?.screenFrame(ofTextRect: rect) ?? .zero }
    }
    override func accessibilityPerformPress() -> Bool {
      guard case .button(let action) = role else { return false }
      let cell = cell
      MainActor.assumeIsolated { cell?.toggle(action) }
      return true
    }
  }
  final class TranscriptCLIWorkingCell: TranscriptNativeCellView, TranscriptTableCell {
    private let style: TranscriptTableCLIStyle
    private let (caption, indicator) = (NSTextView(), LoopingLayerHost())
    private var working: TranscriptTableFooter.Working?
    private let (clock, observer) = (TranscriptSecondClock(), TranscriptObservation())
    var kind: TranscriptTableCellKind? { .cliText(.footer) }
    init(style: TranscriptTableCLIStyle) {
      self.style = style
      super.init(frame: .zero)
      (caption.drawsBackground, caption.isEditable, caption.isSelectable) = (false, false, true)
      (caption.isVerticallyResizable, caption.textContainerInset) = (false, .zero)
      unsafe caption.textContainer?.lineFragmentPadding = 0
      unsafe caption.textContainer?.widthTracksTextView = false
      caption.identify(WorkingIndicator.identifier)
      indicator.configureAccessibility(isElement: false)
      addSubviews([caption, indicator])
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .footer(let ftr) = row.content, let working = ftr.standaloneCLIWorking else {
        return
      }
      (shown, self.working) = (.init(id: row.id, version: version, width: width), working)
      refresh()
      updateClock()
    }
    override func attachmentChanged() {
      if isAttachedToWindow { refresh() }
      updateClock()
    }
    private func updateClock() {
      clock.update(running: isAttachedToWindow && working?.startedAt != nil) { [weak self] in
        self?.resizeIfHeightChanged { self?.refresh() }
      }
    }
    private func refresh() {
      guard let working, let shown, let text = style.text else { return }
      let ctx = observer.track(
        when: isAttachedToWindow, { style.environment.values },
        onChange: { [weak self] in
          if let self, isAttachedToWindow { resizeIfHeightChanged { self.refresh() } }
        })
      guard let ctx else { return }
      let line = CLIWorkingLine.line(
        isBlocked: false, startedAt: working.startedAt, now: Date(),
        layout: ctx.composerLayoutStyle, palette: text.palette)
      let shape = LoopingShape.glyph(CLIBullet.glyph, size: text.points)
      indicator.configure(
        shape: shape, motion: .fade(low: 0.25, duration: 0.6),
        colors: LoopingColors(.system(text.palette.marker.color), for: shape, in: ctx),
        isAnimating: ctx.isLiveAnimating)
      let (metrics, col) = (text.metrics, style.column(width: shown.width))
      let value = MutAttrStr(attributedString: CLITextBuilder(style: text).text(line))
      let para = NSMutableParagraphStyle()
      para.lineSpacing = metrics.textKitSpacing
      value.addAttribute(.paragraphStyle, value: para, range: nsRange(0, value.length))
      if let storage = unsafe caption.textStorage, !storage.isEqual(to: value) {
        let sel = caption.selectedRange()
        storage.setAttributedString(value)
        let start = min(sel.location, value.length)
        caption.setSelectedRange(nsRange(start, min(sel.length, value.length - start)))
      }
      guard let box = unsafe caption.textContainer, let layout = unsafe caption.layoutManager else {
        return
      }
      box.containerSize = cgSize(max(1, col.width), .greatestFiniteMagnitude)
      layout.ensureLayout(for: box)
      var count = 0
      unsafe layout.enumerateLineFragments(forGlyphRange: nsRange(0, layout.numberOfGlyphs)) {
        _, _, _, _, _ in count += 1
      }
      let hgt = metrics.ceiled(metrics.lineHeight + CGFloat(max(1, count) - 1) * metrics.pitch)
      caption.frame = cgRect(col.leading, 0, col.width, hgt)
      indicator.frame = cgRect(
        col.leading - metrics.character * CGFloat(CLIMetrics.markerColumns), 0, metrics.character,
        metrics.lineHeight)
      idealHeight = hgt + TranscriptTableFooterView.bottomPadding(isCLI: true, hasContent: true)
    }
  }
#else
  import UIKit

  final class TranscriptCollectionCLIMessage: TranscriptNativeCellView, TranscriptFlashRow,
    TranscriptCollectionMessageActions, UITextViewDelegate, UIContextMenuInteractionDelegate
  {
    let style: TranscriptCollectionTextStyle
    let (textView, band, marker) = (
      MessageTextSelectionView(usingTextLayoutManager: true), UIView(), NativeLabel("", lines: 1)
    )
    private(set) var (kind, actionRow) = (nil as TranscriptTableCellKind?, nil as Row?)
    private var (document, styleSerial) = (nil as CLITextDocument?, -1)
    var selectionDocument: AttrStr? { document?.text.text }
    var flashFrame: CGRect { band.frame }
    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      configureSemanticGroup()
      band.setInteractionEnabled(false)
      marker.configureAccessibility(isElement: false)
      textView.configureForTranscript(delegate: self)
      addSubviews([band, marker, textView])
      addInteraction(UIContextMenuInteraction(delegate: self))
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != styleSerial, let cli = style.cli,
        let blk = style.cliMessage(row, version: version), let msg = blk.message,
        let layout = style.cliLayout(for: blk, width: width)
      else { return }
      let (col, nextDoc) = (layout.column, layout.document)
      let sameText = shown?.id == row.id && actionRow?.text == msg.text
      let sel = textView.selectedRange
      if !sameText { endMessageSelection() }
      if document !== nextDoc {
        textView.attributedText = nextDoc.text.text
        if sameText, sel.length > 0, NSMaxRange(sel) <= textView.textStorage.length {
          textView.selectedRange = sel
        }
        document = nextDoc
      }
      (shown, styleSerial, kind, actionRow) = (next, style.serial, .cliText(row.kind), msg)
      identify("message-\(row.id)")
      textView.identify("message-text-\(row.id)")
      setAccessibilityLabelOptional(blk.promptLabel)
      textView.accessibilityCustomActions = messageAccessibilityActions()
      let (prompt, top) = (blk.kind == .prompt, layout.verticalPadding)
      let textX = cli.rtl ? width - col.leading - col.width : col.leading
      textView.textContainerInset = UIEdgeInsets(
        top: nextDoc.text.topInset, left: 0, bottom: 0, right: 0)
      textView.frame = cgRect(textX, top, col.width, nextDoc.height)
      let markerW = cli.text.metrics.character * CGFloat(CLIMetrics.markerColumns)
      let color = prompt ? cli.text.palette.prompt : cli.text.palette.bullet
      marker.attributedText = CLITextBuilder.glyphs(
        blk.markerGlyph, lines: 1, color: color, style: cli.text)
      marker.align(cli.rtl ? .right : .left)
      marker.frame = cgRect(
        cli.rtl ? textView.frame.maxX : textX - markerW, top, markerW, cli.text.metrics.lineHeight)
      band.backgroundColor = prompt ? cli.text.palette.band.platformColor : .clear
      band.frame = cgRect(0, 0, width, nextDoc.height + 2 * top)
      idealHeight = layout.height
      if flashingRowID != nil { flashView?.frame = flashFrame }
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if let flashView { insertSubview(flashView, aboveSubview: band) }
    }
    func endMessageSelection() { textView.clearSelection() }
    override func didLeaveScreen() {
      super.didLeaveScreen()
      endMessageSelection()
    }
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation loc: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard actionRow != nil, !textView.frame.contains(loc) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        UIMenu(children: self?.messageMenu() ?? [])
      }
    }
    func textView(
      _ textView: UITextView, primaryActionFor item: UITextItem, defaultAction: UIAction
    ) -> UIAction? { linkPrimaryAction(for: item, defaultAction: defaultAction) }
    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      selectionEditMenu(for: range, in: selectionDocument, suggestedActions: suggestedActions)
    }
  }
  struct TranscriptCollectionCLIStyle: Equatable {
    struct Version: Hashable {
      let id: String
      let version: Int
    }
    let text: CLITextStyle
    let rendering: OutputRendering
    let (showsVoiceOverActions, rtl): (Bool, Bool)
    init?(_ ctx: TabCtx, bodyScale: CGFloat) {
      let app = ctx.transcriptAppearance
      guard app.isCLI else { return nil }
      (rendering, showsVoiceOverActions, rtl, text) = (
        app.outputRendering, ctx.accessibilityVoiceOverEnabled, ctx.isRightToLeft,
        CLITextStyle(resolved: ctx, points: CGFloat(app.fontSize) * bodyScale)
      )
    }
    func message(_ row: Row, decoration: MessageDecoration) -> TranscriptTableCLIText? {
      guard !decoration.showsActions,
        let blk = TranscriptTableCLIText.settledMessage(row, decoration: decoration, rendering: rendering)
      else { return nil }
      switch blk.spec {
      case .prompt(let text):
        let runs = UserPrompt.runs(text)
        guard runs.count == 1, let run = runs.first, !run.isQuote, !run.isNote, !run.isQuestion
        else { return nil }
      case .styled(let text):
        let simple = MarkdownCache.shared.blocks(for: text).allSatisfy {
          if case .paragraph = $0 { true } else if case .heading = $0 { true } else { false }
        }
        guard simple else { return nil }
      case .plain, .linkedPlain: break
      case .blocks, .source, .footer, .work, .detail: return nil
      }
      return blk
    }
  }
  struct TranscriptCollectionCLIMessageLayout {
    let column: TranscriptTableCLIColumn
    let document: CLITextDocument
    let verticalPadding: CGFloat
    var height: CGFloat { ceil(document.height + 2 * verticalPadding + CLIMetrics.blockGap) }
  }
  extension TranscriptCollectionTextStyle {
    func cliMessage(_ row: TranscriptTableRow, version: Int) -> TranscriptTableCLIText? {
      guard let cli, !cli.showsVoiceOverActions, case .block(let entry) = row.content,
        case .segment(.item(.message(let msg))) = entry.block
      else { return nil }
      let key = TranscriptCollectionCLIStyle.Version(id: row.id, version: version)
      if let cached = cliMessages.cached(key) { return cached }
      let blk = cli.message(msg, decoration: entry.decorations[msg.id] ?? MessageDecoration())
      cliMessages.store(blk, for: key)
      return blk
    }
    func cliColumn(width: CGFloat) -> TranscriptTableCLIColumn? {
      cli.map {
        TranscriptTableCLIColumn(
          rowWidth: width, points: $0.text.points, layoutWidth: layoutWidth, maxWidth: maxWidth,
          scale: $0.text.scale, hasHinge: hasHinge)
      }
    }
    func cliLayout(for blk: TranscriptTableCLIText, width: CGFloat) -> TranscriptCollectionCLIMessageLayout? {
      guard let cli, let palette, width > 0, let col = cliColumn(width: width) else { return nil }
      let doc = CLITextDocuments.shared.document(
        for: CLITextKey(spec: blk.spec, style: cli.text, width: max(1, col.width)), palette: palette
      )
      return TranscriptCollectionCLIMessageLayout(column: col, document: doc, verticalPadding: blk.verticalPadding)
    }
  }
  final class TranscriptCollectionCLIFooter: TranscriptNativeCellView, TranscriptFlashRow {
    let style: TranscriptCollectionTextStyle
    private let label = NativeLabel()
    private var styleSerial = -1
    var kind: TranscriptTableCellKind? { .native(.cliFooter) }
    var flashFrame: CGRect { cgRect(0, 0, shown?.width ?? 0, label.frame.height) }
    init(style: TranscriptCollectionTextStyle) {
      self.style = style
      super.init(frame: .zero)
      addSubview(label)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .block(let entry) = row.content, case .footer(_, let text) = entry.block,
        let cli = style.cli
      else { return }
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || style.serial != styleSerial else { return }
      if next.id != shown?.id || next.version != shown?.version || style.serial != styleSerial {
        label.attributedText = CLITextBuilder.build(.footer(text), style: cli.text).text
        label.align(cli.rtl ? .right : .left)
      }
      (styleSerial, shown) = (style.serial, next)
      guard let col = style.cliColumn(width: width) else { return }
      let size = label.sizeThatFits(cgSize(col.width, .greatestFiniteMagnitude))
      label.frame = cgRect(
        cli.rtl ? width - col.leading - col.width : col.leading, 0, col.width, ceil(size.height))
      idealHeight = label.frame.height + CLIMetrics.blockGap
      if flashingRowID != nil { flashView?.frame = flashFrame }
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
    }
  }
#endif
