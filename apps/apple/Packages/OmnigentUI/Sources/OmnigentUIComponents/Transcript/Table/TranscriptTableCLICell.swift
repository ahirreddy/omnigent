import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  import Observation

  final class TranscriptTableCLICell: TranscriptNativeCellView, TranscriptTableCell {
    private(set) var kind: TranscriptTableCellKind?
    let style: TranscriptTableCLIStyle
    let expansions: CLIWorkExpansions
    private var styleSerial = -1
    private var contentSerial = -1
    private(set) var shownRow: TranscriptTableRow?
    private(set) var block: TranscriptTableCLIText?
    private(set) var document: CLITextDocument?
    private(set) var run: TranscriptTableTextRun?
    let band = TranscriptTableCLIFillView()
    let decorations = TranscriptTableCLIDecorationsView()
    private let marker = TranscriptTableCLIDecorationsView()
    var cluster: TranscriptTableCLIClusterView?
    var overflowViews: [MessageTextOverflowView] = []
    weak var overflowsDocument: CLITextDocument?
    var workElements: (document: CLITextDocument?, elements: [TranscriptTableCLIRegionElement]) = (
      nil, []
    )
    private(set) var textFrame = CGRect.zero
    private(set) var actionsTrailing: CGFloat = 0
    var isHovered = false
    var hoverArea: NSTrackingArea?
    init(style: TranscriptTableCLIStyle, expansions: CLIWorkExpansions = CLIWorkExpansions()) {
      (self.style, self.expansions) = (style, expansions)
      super.init(frame: .zero)
      band.isHidden = true
      addSubviews([band, decorations, marker])
      configureAccessibility(role: .group, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      let next = TranscriptTableShown(id: row.id, version: version, width: width)
      guard next != shown || styleSerial != style.serial || awaitsRaster else { return }
      if next == shown, styleSerial == style.serial, takeBitmapBack() { return }
      let isRestyle = next == shown
      let column = style.column(width: width)
      guard let palette = style.text?.palette,
        let block = TranscriptTableCLIText.make(
          row, rendering: style.rendering, palette: palette, expansions: expansions),
        let document = document(for: block, shown: next, width: column.width)
      else {
        releaseContent()
        return
      }
      (shown, shownRow, kind, styleSerial, contentSerial, self.block, self.document) = (
        next, row, .cliText(row.kind), style.serial, style.contentSerial, block, document
      )
      if let context = style.prewarmContext(width: column.width) {
        CLITextPrewarm.shared.note(context)
      }
      adopt(document)
      run?.setOpenURL(style.environment.values?.openURL)
      let previous = idealHeight
      idealHeight = layOut(block, document: document, column: column, width: width)
      identify(block)
      refreshActions()
      if isRestyle, abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
    private func document(
      for block: TranscriptTableCLIText, shown next: TranscriptTableShown, width: CGFloat
    ) -> CLITextDocument? {
      if next.id == shown?.id, next.version == shown?.version, contentSerial == style.contentSerial,
        block.spec == self.block?.spec, let document, let minimum = document.unwrappedWidth,
        width >= minimum
      {
        return document
      }
      return style.document(for: block.spec, width: width)
    }
    private func adopt(_ document: CLITextDocument) {
      let raster = style.raster(for: document)
      if let run, run.document === document.text {
        if run.keeps(raster, width: document.width, style: style.textStyle) { return }
      }
      run?.release()
      run = makeRun(document, raster: raster)
    }
    private func makeRun(_ document: CLITextDocument, raster: MessageTextRaster?)
      -> TranscriptTableTextRun
    {
      var raster = raster
      let scale = style.textStyle.scale
      if raster == nil, style.drawsAhead, let rasterStyle = style.rasterStyle,
        document.text.text.length < TranscriptTableTextCell.drawsNowBelow
      {
        let drawn = MessageTextRaster.make(
          document.text.run, width: document.width, scale: scale, style: rasterStyle)
        MessageTextRasters.shared.store(
          drawn,
          for: MessageTextRasterKey(
            document: document.text.serial, width: document.width, scale: scale))
        raster = drawn
      }
      if let raster {
        let view = MessageTextRasterView(document: document.text, raster: raster)
        insert(view, below: decorations)
        return .raster(view)
      }
      if style.drawsAhead, let rasterStyle = style.rasterStyle {
        MessageTextPrewarm.shared.draw(
          document.text, width: document.width, scale: scale, style: rasterStyle)
      }
      let view = MessageTextViews.shared.checkOut(document.text)
      insert(view, below: decorations)
      return .live(view)
    }
    private var awaitsRaster: Bool {
      guard style.drawsAhead, let run else { return false }
      switch run {
      case .live: return true
      case .raster(let view): return view.isReleased
      case .block: return false
      }
    }
    func releaseContent() {
      run?.release()
      run = nil
      removeOverflows()
      (shown, shownRow, block, document) = (nil, nil, nil, nil)
      cluster?.isHidden = true
    }
    private func layOut(
      _ block: TranscriptTableCLIText, document: CLITextDocument, column: TranscriptTableCLIColumn,
      width: CGFloat
    ) -> CGFloat {
      let cli = style.text?.palette ?? .fallback
      let lineHeight = style.text?.metrics.lineHeight ?? 16
      let top: CGFloat = block.kind == .prompt ? CLIMetrics.bandPadding : 0
      textFrame = CGRect(x: column.leading, y: top, width: column.width, height: document.height)
      run?.view.frame = textFrame
      decorations.frame = textFrame
      decorations.show(document.decorations, style: style)
      placeOverflows(document)
      actionsTrailing = column.leading + column.width
      let character = (style.text?.points ?? 13) * CLIFontSize.characterRatio
      let markerWidth = character * CGFloat(CLIMetrics.markerColumns)
      marker.frame = CGRect(
        x: column.leading - markerWidth, y: top, width: markerWidth, height: document.height)
      switch block.kind {
      case .answer:
        band.isHidden = true
        marker.show(
          [
            .markers(
              CLIBullet.glyph, CGRect(x: 0, y: 0, width: markerWidth, height: lineHeight),
              cli.bullet)
          ], style: style)
        return (document.height + CLIMetrics.blockGap).rounded(.up)
      case .prompt:
        let bandHeight = document.height + 2 * CLIMetrics.bandPadding
        band.frame = CGRect(x: 0, y: 0, width: width, height: bandHeight)
        band.color = cli.band.platformColor
        band.isHidden = false
        marker.show(
          [
            .markers(
              "\u{203A}", CGRect(x: 0, y: 0, width: markerWidth, height: lineHeight), cli.prompt)
          ], style: style)
        return (bandHeight + CLIMetrics.blockGap).rounded(.up)
      case .footer, .work:
        band.isHidden = true
        marker.show([], style: style)
        return (document.height + CLIMetrics.blockGap).rounded(.up)
      }
    }
    private func identify(_ block: TranscriptTableCLIText) {
      guard let message = block.message else {
        configureAccessibility(isElement: false)
        identify(nil)
        setAccessibilityLabelOptional(nil)
        return
      }
      configureAccessibility(id: "message-\(message.id)", isElement: true)
      switch block.kind {
      case .prompt:
        setAccessibilityLabelOptional(
          block.decoration.showsAvatar ? "\(message.author ?? "Someone") said" : "You said")
      case .answer:
        setAccessibilityLabelOptional(nil)
        run?.view.identify("message-text-\(message.id)")
      case .footer, .work: setAccessibilityLabelOptional(nil)
      }
    }
    func toggle(_ id: String, collapsing: Bool = false) {
      guard let row = shownRow, let shown else { return }
      if collapsing { expansions.toggleCollapsed(id) } else { expansions.toggle(id) }
      let previous = idealHeight
      self.shown = nil
      show(row, version: shown.version, width: shown.width)
      if abs(previous - idealHeight) >= 0.5 { notifyRowSizeChanged() }
    }
    func releaseBitmaps() { if case .raster(let view)? = run { view.releaseBitmap() } }
    private func takeBitmapBack() -> Bool {
      guard case .raster(let view)? = run else { return false }
      guard view.isReleased else { return true }
      guard let raster = MessageTextRasters.shared.raster(for: view.key) else { return false }
      view.show(raster)
      return true
    }
    static func measuredHeight(
      of block: TranscriptTableCLIText, style: TranscriptTableCLIStyle, width: CGFloat
    ) -> CGFloat? {
      let column = style.column(width: width)
      guard let document = style.document(for: block.spec, width: column.width) else { return nil }
      let bandPadding = block.kind == .prompt ? 2 * CLIMetrics.bandPadding : 0
      return (document.height + bandPadding + CLIMetrics.blockGap).rounded(.up)
    }
  }

  extension TranscriptTableCLICell {
    func refreshActions() {
      guard isHovered, let block, let message = block.message, let values = style.environment.values
      else {
        cluster?.isHidden = true
        return
      }
      let view = cluster ?? makeCluster()
      let items = MessageActionItem.items(
        for: message, actions: values.conversationActions, copy: values.copyWithConfirmation)
      let palette = style.text?.palette ?? .fallback
      view.show(
        items, timestamp: block.decoration.timestamp, fill: palette.composerBand.platformColor,
        border: palette.rule.platformColor)
      let size = view.frame.size
      view.frame = CGRect(
        x: actionsTrailing - size.width, y: -(size.height / 2).rounded(), width: size.width,
        height: size.height)
      view.isHidden = false
    }
    private func makeCluster() -> TranscriptTableCLIClusterView {
      let view = TranscriptTableCLIClusterView()
      addSubview(view)
      cluster = view
      return view
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      ensureHoverTracking(&hoverArea)
    }
    override func mouseEntered(with event: NSEvent) {
      isHovered = true
      refreshActions()
    }
    override func mouseExited(with event: NSEvent) {
      isHovered = false
      refreshActions()
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      if block?.kind == .work { return workMenu(at: convert(event.locationInWindow, from: nil)) }
      guard let message = block?.message, let values = style.environment.values else { return nil }
      let copy = values.copyWithConfirmation
      let id = message.id
      let items = MessageActionItem.items(
        for: message, actions: values.conversationActions, copy: copy
      ).map {
        NativeMenuItem(
          title: $0.menuTitle, isEnabled: $0.unavailableReason == nil, perform: $0.perform)
      }
      return NativeMenu.makeNSMenu(
        items + [
          NativeMenuItem(title: "Copy Message ID", separatorBefore: true) {
            copy(id, confirmation: "Message ID copied")
          }
        ])
    }
    func workRegion(at point: CGPoint) -> String? {
      guard block?.kind == .work, let document else { return nil }
      let local = CGPoint(x: point.x - textFrame.minX, y: point.y - textFrame.minY)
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
      if bounds.contains(local), moreAction(at: local) != nil { return self }
      return super.hitTest(point)
    }
    override func mouseDown(with event: NSEvent) {
      guard let action = moreAction(at: convert(event.locationInWindow, from: nil)) else {
        super.mouseDown(with: event)
        return
      }
      toggle(action)
    }
    private func workMenu(at point: CGPoint) -> NSMenu? {
      guard let block else { return nil }
      var actions: [CLIAction] = []
      if let id = workRegion(at: point), let target = block.work?.targets[id] {
        let isOpen = expansions.isOpen(id)
        switch target {
        case .steps(let steps):
          actions = CLIToolStep.actions(for: steps, isExpanded: isOpen) { [weak self] in
            self?.toggle(id)
          }
        case .activity(let row):
          actions = CLIActivityLine.actions(
            for: row, isExpanded: isOpen, in: style.environment.values
          ) { [weak self] in self?.toggle(row.id) }
        }
      } else if let group = block.group {
        let isCollapsed = expansions.isCollapsed(group)
        actions = [
          CLIAction(
            title: isCollapsed ? "Expand work" : "Collapse work",
            systemImage: isCollapsed ? "chevron.down" : "chevron.up",
            identifier: "worked-fold-\(group)",
            perform: { [weak self] in self?.toggle(group, collapsing: true) })
        ]
      }
      guard !actions.isEmpty else { return nil }
      return NativeMenu.makeNSMenu(
        actions.map { NativeMenuItem(title: $0.title, perform: $0.perform) })
    }
  }

  final class TranscriptTableCLIClusterView: TranscriptFlippedView {
    let actions = TranscriptMessageActionsView()
    private var fill = NSColor.clear
    private var border = NSColor.clear
    static let padding = Theme.Spacing.extraSmall
    static let radius: CGFloat = 6
    init() {
      super.init(frame: .zero)
      addSubview(actions)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ items: [MessageActionItem], timestamp: Date?, fill: NSColor, border: NSColor) {
      actions.show(items, timestamp: timestamp)
      actions.frame.origin = CGPoint(x: Self.padding, y: 0)
      setFrameSize(
        NSSize(width: actions.frame.width + 2 * Self.padding, height: actions.frame.height))
      if fill != self.fill || border != self.border {
        (self.fill, self.border) = (fill, border)
        setSurface(background: fill, border: border, borderWidth: 1, cornerRadius: Self.radius)
      }
    }
  }

  extension TranscriptTableCLICell {
    func placeOverflows(_ document: CLITextDocument) {
      if overflowsDocument !== document {
        removeOverflows()
        overflowViews = document.overflows.map { makeOverflow($0, palette: document.text.palette) }
        overflowsDocument = document
      }
      for (view, overflow) in zip(overflowViews, document.overflows) {
        view.frame = overflow.frame.offsetBy(dx: textFrame.minX, dy: textFrame.minY)
        view.fit()
      }
    }
    private func makeOverflow(_ overflow: CLITextOverflow, palette: MessageTextPalette)
      -> MessageTextOverflowView
    {
      let view = MessageTextOverflowView(
        text: overflow.text, palette: palette, trailingPadding: 0,
        minimumWidth: overflow.contentWidth)
      let rules = TranscriptTableCLIDecorationsView()
      rules.frame = CGRect(x: 0, y: 0, width: view.contentWidth, height: overflow.frame.height)
      rules.show(overflow.rules, style: style)
      view.textView.addSubview(rules)
      addSubview(view, positioned: .above, relativeTo: run?.view)
      return view
    }
    func removeOverflows() {
      for view in overflowViews { view.removeFromSuperview() }
      overflowViews = []
      overflowsDocument = nil
    }
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? {
      let children = super.accessibilityChildren() ?? []
      guard block?.kind == .work, let document else { return children }
      if workElements.document !== document { workElements = (document, regionElements(document)) }
      return children + workElements.elements
    }
    private func regionElements(_ document: CLITextDocument) -> [TranscriptTableCLIRegionElement] {
      document.decorations.compactMap { decoration in
        guard case .region(let rect, let id) = decoration else { return nil }
        let label = document.regionLabels[id] ?? ""
        let role: TranscriptTableCLIRegionElement.Role
        if id.hasPrefix(CLITextDecoration.morePrefix) {
          role = .button(String(id.dropFirst(CLITextDecoration.morePrefix.count)))
        } else if let identifier = workIdentifier(of: id) {
          role = .line(identifier)
        } else {
          return nil
        }
        return TranscriptTableCLIRegionElement(cell: self, rect: rect, role: role, label: label)
      }
    }
    private func workIdentifier(of id: String) -> String? {
      switch block?.work?.targets[id] {
      case .steps: "tool-\(id)"
      case .activity(let row): "reasoning-\(row.id)"
      case nil: nil
      }
    }
    func screenFrame(ofTextRect rect: CGRect) -> NSRect {
      guard let window = unsafe window else { return .zero }
      return window.convertToScreen(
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
      layer = root
      wantsLayer = true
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
    private func layer(for decoration: CLITextDecoration, style: TranscriptTableCLIStyle)
      -> CALayer?
    {
      switch decoration {
      case .fill(let rect, let color, let opacity):
        let layer = CALayer()
        layer.frame = rect
        layer.backgroundColor = color.platformColor.withAlphaComponent(opacity).cgColor
        return layer
      case .region: return nil
      case .markers(let glyph, let rect, let color):
        guard let text = style.text else { return nil }
        let metrics = text.metrics
        let lines = max(1, Int((rect.height / metrics.pitch).rounded(.up)))
        let scale = style.textStyle.scale > 0 ? style.textStyle.scale : 2
        let drawing = CLIGlyphDrawings.shared.drawing(
          CLIGlyphDrawings.Key(
            glyph: glyph, lines: lines, color: color, style: text, width: rect.width, scale: scale))
        let clip = CALayer()
        clip.frame = CGRect(
          x: rect.minX, y: rect.minY, width: rect.width,
          height: max(rect.height, metrics.lineHeight))
        clip.masksToBounds = true
        let image = CALayer()
        image.frame = CGRect(
          x: 0, y: drawing.topInset, width: drawing.width,
          height: max(0, drawing.size.height - drawing.topInset))
        image.contents = drawing.surface
        image.contentsScale = drawing.scale
        clip.addSublayer(image)
        return clip
      }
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
        let clear = CGColor(gray: 0, alpha: 0)
        return MessageTextRaster.make(
          MessageTextRun(text: text, topInset: 0, links: []), width: max(key.width, 1),
          scale: key.scale,
          style: MessageTextRasterStyle(
            codeSurface: clear, codeHeader: clear, separator: clear, border: clear, quoteBar: clear,
            link: clear, codeRadius: 0))
      }
    }
  }

  @MainActor final class TranscriptTableCLIStyle {
    let environment: TranscriptTableEnvironment
    let textStyle: TranscriptTableTextStyle
    private(set) var text: CLITextStyle?
    private(set) var rendering = OutputRendering.styled
    private(set) var isEnabled = false
    private(set) var layoutWidth = LayoutWidth.regular
    private(set) var maxWidth = CGFloat.infinity
    private(set) var palette: MessageTextPalette?
    private(set) var rasterStyle: MessageTextRasterStyle?
    private(set) var contentSerial = 0
    var contentCeiling: CGFloat?
    init(environment: TranscriptTableEnvironment, textStyle: TranscriptTableTextStyle) {
      (self.environment, self.textStyle) = (environment, textStyle)
    }
    var serial: Int { contentSerial &* 1_000_003 &+ textStyle.serial }
    @discardableResult func refresh() -> Bool {
      guard let values = environment.values else { return false }
      let appearance = values.transcriptAppearance
      let isEnabled = appearance.isCLI && appearance.outputRendering != .rich
      let text = CLITextStyle(resolved: values, points: CGFloat(appearance.fontSize))
      let maxWidth = appearance.contentWidth.maxWidth
      guard
        text != self.text || isEnabled != self.isEnabled || appearance.outputRendering != rendering
          || values.layoutWidth != layoutWidth || maxWidth != self.maxWidth
      else { return false }
      if text != self.text || palette == nil {
        var style = MessageTextStyle(environment: values, code: MessageCodeFont())
        style.link = text.palette.link.color.resolved(in: values)
        palette = MessageTextPalette(style)
        let clear = CGColor(gray: 0, alpha: 0)
        rasterStyle = MessageTextRasterStyle(
          codeSurface: clear, codeHeader: clear, separator: clear, border: clear, quoteBar: clear,
          link: text.palette.link.platformColor.cgColor, codeRadius: 0)
      }
      (self.text, self.isEnabled, rendering, layoutWidth, self.maxWidth) = (
        text, isEnabled, appearance.outputRendering, values.layoutWidth, maxWidth
      )
      contentSerial += 1
      return true
    }
    func column(width: CGFloat, exact: Bool = false) -> TranscriptTableCLIColumn {
      TranscriptTableCLIColumn(
        rowWidth: width, points: text?.points ?? CGFloat(TranscriptAppearance.defaultFontSize),
        layoutWidth: layoutWidth, maxWidth: maxWidth, scale: textStyle.scale,
        snap: textStyle.isLiveResizing && !exact ? TranscriptTableTextStyle.liveResizeSnap : nil,
        contentCeiling: contentCeiling)
    }
    var drawsAhead: Bool { textStyle.drawsAhead && rasterStyle != nil }
    func document(for spec: CLITextSpec, width: CGFloat) -> CLITextDocument? {
      guard let text, let palette, width > 0 else { return nil }
      return CLITextDocuments.shared.document(
        for: CLITextKey(spec: spec, style: text, width: width), palette: palette)
    }
    func builtDocument(for spec: CLITextSpec, width: CGFloat) -> CLITextDocument? {
      text.flatMap {
        CLITextDocuments.shared.cached(CLITextKey(spec: spec, style: $0, width: width))
      }
    }
    func raster(for document: CLITextDocument) -> MessageTextRaster? {
      guard drawsAhead else { return nil }
      return MessageTextRasters.shared.raster(
        for: MessageTextRasterKey(
          document: document.text.serial, width: document.width, scale: textStyle.scale))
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
      self.cell = cell
      (self.rect, self.role, self.label) = (rect, role, label)
      super.init()
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? {
      switch role {
      case .line: .group
      case .button: .button
      }
    }
    override func accessibilityLabel() -> String? { label }
    override func accessibilityIdentifier() -> String {
      switch role {
      case .line(let identifier): identifier
      case .button: ""
      }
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
    private let caption = NSTextView()
    private let indicator = LoopingLayerHost()
    private var working: TranscriptTableFooter.Working?
    private let clock = TranscriptSecondClock()
    private var observing = false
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
      guard case .footer(let footer) = row.content, let working = footer.standaloneCLIWorking else {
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
        self?.refreshReportingHeight()
      }
    }
    private func refreshReportingHeight() {
      let previous = idealHeight
      refresh()
      if idealHeight != previous { notifyRowSizeChanged() }
    }
    private func refresh() {
      guard let working, let shown, let text = style.text else { return }
      let values: NativeViewContext?
      if isAttachedToWindow, !observing {
        observing = true
        values = withObservationTracking {
          style.environment.values
        } onChange: { [weak self] in
          Task { @MainActor in
            guard let self else { return }
            self.observing = false
            if self.isAttachedToWindow { self.refreshReportingHeight() }
          }
        }
      } else {
        values = style.environment.values
      }
      guard let values else { return }
      let line = CLIWorkingLine.line(
        isBlocked: false, startedAt: working.startedAt, now: Date(),
        layout: values.composerLayoutStyle, palette: text.palette)
      let shape = LoopingShape.glyph(CLIBullet.glyph, size: text.points)
      indicator.configure(
        shape: shape, motion: .fade(low: 0.25, duration: 0.6),
        colors: LoopingColors(.system(text.palette.marker.color), for: shape, in: values),
        isAnimating: !values.accessibilityReduceMotion && values.appearsActive
          && values.windowIsActive)
      configureCaption(line, style: text, column: style.column(width: shown.width))
    }
    private func configureCaption(
      _ line: CLILineText, style text: CLITextStyle, column: TranscriptTableCLIColumn
    ) {
      let metrics = text.metrics
      let value = NSMutableAttributedString(
        attributedString: CLITextBuilder(style: text).text(line))
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = metrics.textKitSpacing
      value.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: value.length))
      if let storage = unsafe caption.textStorage, !storage.isEqual(to: value) {
        let selection = caption.selectedRange()
        storage.setAttributedString(value)
        let start = min(selection.location, value.length)
        caption.setSelectedRange(
          NSRange(location: start, length: min(selection.length, value.length - start)))
      }
      guard let container = unsafe caption.textContainer, let layout = unsafe caption.layoutManager
      else { return }
      container.containerSize = CGSize(
        width: max(1, column.width), height: .greatestFiniteMagnitude)
      layout.ensureLayout(for: container)
      var count = 0
      unsafe layout.enumerateLineFragments(
        forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)
      ) { _, _, _, _, _ in count += 1 }
      let height = metrics.ceiled(metrics.lineHeight + CGFloat(max(1, count) - 1) * metrics.pitch)
      caption.frame = CGRect(x: column.leading, y: 0, width: column.width, height: height)
      indicator.frame = CGRect(
        x: column.leading - metrics.character * CGFloat(CLIMetrics.markerColumns), y: 0,
        width: metrics.character, height: metrics.lineHeight)
      idealHeight = height + TranscriptTableFooterView.bottomPadding(isCLI: true, hasContent: true)
    }
  }
#else
  import UIKit

  final class TranscriptCollectionCLIMessage: TranscriptNativeCellView,
    TranscriptCollectionFlashRow, TranscriptCollectionMessageActions, UITextViewDelegate,
    UIContextMenuInteractionDelegate
  {
    let style: TranscriptCollectionTextStyle
    let textView = MessageTextSelectionView(usingTextLayoutManager: true)
    let band = UIView()
    let marker = NativeLabel("", lines: 1)
    private(set) var kind: TranscriptTableCellKind?
    private(set) var actionRow: Row?
    private var document: CLITextDocument?
    var selectionDocument: NSAttributedString? { document?.text.text }
    private var styleSerial = -1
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
        let block = style.cliMessage(row, version: version), let message = block.message,
        let layout = style.cliLayout(for: block, width: width)
      else { return }
      let (column, nextDocument) = (layout.column, layout.document)
      let sameText = shown?.id == row.id && actionRow?.text == message.text
      let selection = textView.selectedRange
      if !sameText { endMessageSelection() }
      if document !== nextDocument {
        textView.attributedText = nextDocument.text.text
        if sameText, selection.length > 0, NSMaxRange(selection) <= textView.textStorage.length {
          textView.selectedRange = selection
        }
        document = nextDocument
      }
      (shown, styleSerial, kind, actionRow) = (next, style.serial, .cliText(row.kind), message)
      identify("message-\(row.id)")
      textView.identify("message-text-\(row.id)")
      let prompt = block.kind == .prompt
      setAccessibilityLabelOptional(
        prompt
          ? (block.decoration.showsAvatar ? "\(message.author ?? "Someone") said" : "You said")
          : nil)
      textView.accessibilityCustomActions = messageAccessibilityActions()
      let top = layout.verticalPadding
      let textX = cli.rtl ? width - column.leading - column.width : column.leading
      textView.textContainerInset = UIEdgeInsets(
        top: nextDocument.text.topInset, left: 0, bottom: 0, right: 0)
      textView.frame = CGRect(x: textX, y: top, width: column.width, height: nextDocument.height)
      let markerWidth = cli.text.metrics.character * CGFloat(CLIMetrics.markerColumns)
      marker.attributedText = CLITextBuilder.glyphs(
        prompt ? "\u{203A}" : CLIBullet.glyph, lines: 1,
        color: prompt ? cli.text.palette.prompt : cli.text.palette.bullet, style: cli.text)
      marker.align(cli.rtl ? .right : .left)
      marker.frame = CGRect(
        x: cli.rtl ? textView.frame.maxX : textX - markerWidth, y: top, width: markerWidth,
        height: cli.text.metrics.lineHeight)
      band.backgroundColor = prompt ? cli.text.palette.band.platformColor : .clear
      band.frame = CGRect(x: 0, y: 0, width: width, height: nextDocument.height + 2 * top)
      idealHeight = layout.height
      if flashingRowID != nil { flashView?.frame = flashFrame }
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
      if let flashView { insertSubview(flashView, aboveSubview: band) }
    }
    func endMessageSelection() {
      textView.selectedRange = NSRange(location: 0, length: 0)
      if textView.isFirstResponder { textView.resignFirstResponder() }
    }
    override func didLeaveScreen() {
      super.didLeaveScreen()
      endMessageSelection()
    }
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard actionRow != nil, !textView.frame.contains(location) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        UIMenu(children: self?.messageMenu() ?? [])
      }
    }
    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.openLink(url) }
    }
    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let selectionDocument, range.length > 0 else { return nil }
      let custom = selectionMenu(for: selectionDocument.messageCopyText(in: range), range: range)
      guard !custom.isEmpty else { return nil }
      return UIMenu(
        children: Array(suggestedActions.prefix(1)) + [
          UIMenu(options: .displayInline, children: custom)
        ] + suggestedActions.dropFirst())
    }
  }

  struct TranscriptCollectionCLIStyle: Equatable {
    struct Version: Hashable {
      let id: String
      let version: Int
    }
    let text: CLITextStyle
    let rendering: OutputRendering
    let showsVoiceOverActions: Bool
    let rtl: Bool
    init?(_ values: NativeViewContext, bodyScale: CGFloat) {
      let appearance = values.transcriptAppearance
      guard appearance.isCLI else { return nil }
      (rendering, showsVoiceOverActions, rtl) = (
        appearance.outputRendering, values.accessibilityVoiceOverEnabled,
        values.layoutDirection == .rightToLeft
      )
      text = CLITextStyle(resolved: values, points: CGFloat(appearance.fontSize) * bodyScale)
    }
    func message(_ row: Row, decoration: MessageDecoration) -> TranscriptTableCLIText? {
      guard !decoration.showsActions,
        let block = TranscriptTableCLIText.settledMessage(
          row, decoration: decoration, rendering: rendering)
      else { return nil }
      switch block.spec {
      case .prompt(let text):
        let runs = UserPrompt.runs(text)
        guard runs.count == 1, let run = runs.first, !run.isQuote, !run.isNote, !run.isQuestion
        else { return nil }
      case .styled(let text):
        guard
          MarkdownCache.shared.blocks(for: text).allSatisfy({ block in
            switch block {
            case .paragraph, .heading: true
            default: false
            }
          })
        else { return nil }
      case .plain, .linkedPlain: break
      case .blocks, .source, .footer, .work, .detail: return nil
      }
      return block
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
        case .segment(.item(.message(let message))) = entry.block
      else { return nil }
      let key = TranscriptCollectionCLIStyle.Version(id: row.id, version: version)
      if let cached = cliMessages.cached(key) { return cached }
      let block = cli.message(
        message, decoration: entry.decorations[message.id] ?? MessageDecoration())
      cliMessages.store(block, for: key)
      return block
    }
    func cliColumn(width: CGFloat) -> TranscriptTableCLIColumn? {
      cli.map {
        TranscriptTableCLIColumn(
          rowWidth: width, points: $0.text.points, layoutWidth: layoutWidth, maxWidth: maxWidth,
          scale: $0.text.scale, hasHinge: hasHinge)
      }
    }
    func cliLayout(for block: TranscriptTableCLIText, width: CGFloat)
      -> TranscriptCollectionCLIMessageLayout?
    {
      guard let cli, let palette, width > 0, let column = cliColumn(width: width) else {
        return nil
      }
      let key = CLITextKey(spec: block.spec, style: cli.text, width: max(1, column.width))
      return TranscriptCollectionCLIMessageLayout(
        column: column, document: CLITextDocuments.shared.document(for: key, palette: palette),
        verticalPadding: block.kind == .prompt ? CLIMetrics.bandPadding : 0)
    }
  }

  final class TranscriptCollectionCLIFooter: TranscriptNativeCellView, TranscriptCollectionFlashRow
  {
    let style: TranscriptCollectionTextStyle
    private let label = NativeLabel()
    private var styleSerial = -1
    var kind: TranscriptTableCellKind? { .native(.cliFooter) }
    var flashFrame: CGRect {
      CGRect(x: 0, y: 0, width: shown?.width ?? 0, height: label.frame.height)
    }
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
      guard let column = style.cliColumn(width: width) else { return }
      let size = label.sizeThatFits(CGSize(width: column.width, height: .greatestFiniteMagnitude))
      label.frame = CGRect(
        x: cli.rtl ? width - column.leading - column.width : column.leading, y: 0,
        width: column.width, height: ceil(size.height))
      idealHeight = label.frame.height + CLIMetrics.blockGap
      if flashingRowID != nil { flashView?.frame = flashFrame }
      showFlash(style.environment.values?.transcriptFocus?.flashedRowID)
    }
  }
#endif
