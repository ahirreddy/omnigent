#if os(macOS)
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// A view filled with one color: a prompt's band.
  final class TranscriptTableCLIFillView: NSView {
    var color = NSColor.clear {
      didSet { if color != oldValue { needsDisplay = true } }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
      layer?.backgroundColor = color.cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// What a CLI text draws beside its text, as Core Animation layers: rules and bars as fills,
  /// marker columns as drawings of their glyphs shared by every cell (``CLIGlyphDrawings``).
  final class TranscriptTableCLIDecorationsView: NSView {
    private let root = CALayer()
    /// The decorations shown, for tests.
    private(set) var shown: [CLITextDecoration] = []
    private var shownSerial = -1

    init() {
      super.init(frame: .zero)
      // A layer-hosting view: these layers are this view's own.
      root.isGeometryFlipped = true
      layer = root
      wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ decorations: [CLITextDecoration], style: TranscriptTableCLIStyle) {
      guard decorations != shown || style.serial != shownSerial else { return }
      shown = decorations
      shownSerial = style.serial
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      root.sublayers = decorations.compactMap { layer(for: $0, style: style) }
      CATransaction.commit()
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
      case .region:
        return nil
      case .markers(let glyph, let rect, let color):
        guard let text = style.text else { return nil }
        let metrics = text.metrics
        // A column one line tall at least, as a marker beside a text shows its first line.
        let lines = max(1, Int((rect.height / metrics.pitch).rounded(.up)))
        let scale = style.textStyle.scale > 0 ? style.textStyle.scale : 2
        let drawing = CLIGlyphDrawings.shared.drawing(
          CLIGlyphDrawings.Key(
            glyph: glyph, lines: lines, color: color, style: text, width: rect.width,
            scale: scale))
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

  /// Drawings of glyph columns (a quote's `>`s, a block's `•`), shared by every cell that shows
  /// one: drawn once per glyph, length, color, style and scale.
  @MainActor
  final class CLIGlyphDrawings {
    static let shared = CLIGlyphDrawings()

    /// What a drawing draws: `lines` lines of `glyph`, `width` wide.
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
            codeSurface: clear, codeHeader: clear, separator: clear, border: clear,
            quoteBar: clear, link: clear, codeRadius: 0))
      }
    }
  }

  // MARK: - TranscriptTableCLIStyle

  /// The style CLI text cells draw in, read from the transcript's environment: the CLI font and
  /// palette, the output rendering, the column, and the documents' and drawings' styles.
  /// ``serial`` rises when any of it changes, and the cells showing the old style lay out again.
  @MainActor
  final class TranscriptTableCLIStyle {
    let environment: TranscriptTableEnvironment
    /// The chat text style, for the window's scale, the surface and a live resize.
    let textStyle: TranscriptTableTextStyle
    private(set) var text: CLITextStyle?
    private(set) var rendering = OutputRendering.styled
    /// Whether CLI rows draw in CLI text cells: the TextKit renderer, CLI style, Plain or Styled.
    private(set) var isEnabled = false
    private(set) var layoutWidth = LayoutWidth.regular
    private(set) var maxWidth = CGFloat.infinity
    /// The documents' style: the links in the CLI's color.
    private(set) var palette: MessageTextPalette?
    private(set) var rasterStyle: MessageTextRasterStyle?
    /// The CLI content and column style, independent of the surrounding window entering live resize.
    private(set) var contentSerial = 0

    init(environment: TranscriptTableEnvironment, textStyle: TranscriptTableTextStyle) {
      self.environment = environment
      self.textStyle = textStyle
    }

    /// Rises with this style's changes and the chat style's (the scale, a live resize).
    var serial: Int { contentSerial &* 1_000_003 &+ textStyle.serial }

    /// Reads the environment again.
    /// - Returns: Whether the style changed.
    @discardableResult
    func refresh() -> Bool {
      guard let values = environment.values else { return false }
      let appearance = values.transcriptAppearance
      let isEnabled =
        appearance.isCLI
        && appearance.outputRendering != .rich
      let accent = values.controlAccent.resolved(in: values).components
      let text = CLITextStyle(
        points: CGFloat(appearance.fontSize), scale: max(1, values.displayScale),
        palette: values.cliPalette, promptCommands: values.promptCommands,
        commandTint: SRGB(
          red: Double(accent.red), green: Double(accent.green), blue: Double(accent.blue)))
      let maxWidth = appearance.contentWidth.maxWidth
      guard
        text != self.text || isEnabled != self.isEnabled
          || appearance.outputRendering != rendering || values.layoutWidth != layoutWidth
          || maxWidth != self.maxWidth
      else { return false }
      if text != self.text || palette == nil {
        var style = MessageTextStyle(environment: values, code: MessageCodeFont())
        style.link = text.palette.link.color.resolved(in: values)
        palette = MessageTextPalette(style)
        let clear = CGColor(gray: 0, alpha: 0)
        rasterStyle = MessageTextRasterStyle(
          codeSurface: clear, codeHeader: clear, separator: clear, border: clear,
          quoteBar: clear, link: text.palette.link.platformColor.cgColor, codeRadius: 0)
      }
      self.text = text
      self.isEnabled = isEnabled
      rendering = appearance.outputRendering
      layoutWidth = values.layoutWidth
      self.maxWidth = maxWidth
      contentSerial += 1
      return true
    }

    /// While a column slides beside the transcript, the widest the text lays out at: its width
    /// as the slide began, so a widening slide lays no text out again until it ends.
    var contentCeiling: CGFloat?

    /// The column in a cell `width` wide, as ``TranscriptColumn`` lays a CLI row out. During a
    /// live resize or a slide (unless `exact`) a column narrower than its limit snaps down, as
    /// the chat's does, and stays within ``contentCeiling``.
    func column(width: CGFloat, exact: Bool = false) -> TranscriptTableCLIColumn {
      let points = text?.points ?? CGFloat(TranscriptAppearance.defaultFontSize)
      return TranscriptTableCLIColumn(
        rowWidth: width, points: points, layoutWidth: layoutWidth, maxWidth: maxWidth,
        scale: textStyle.scale,
        snap: textStyle.isLiveResizing && !exact ? TranscriptTableTextStyle.liveResizeSnap : nil,
        contentCeiling: contentCeiling)
    }

    /// Whether texts are drawn ahead, at a known scale.
    var drawsAhead: Bool { textStyle.drawsAhead && rasterStyle != nil }

    /// The document for `spec` at `width`: built already, by a cell or the prewarm, or now.
    func document(for spec: CLITextSpec, width: CGFloat) -> CLITextDocument? {
      guard let text, let palette, width > 0 else { return nil }
      return CLITextDocuments.shared.document(
        for: CLITextKey(spec: spec, style: text, width: width), palette: palette)
    }

    /// The document for `spec` at `width`, if one is built.
    func builtDocument(for spec: CLITextSpec, width: CGFloat) -> CLITextDocument? {
      guard let text else { return nil }
      return CLITextDocuments.shared.cached(CLITextKey(spec: spec, style: text, width: width))
    }

    /// The raster kept for `document`, if one was drawn at the window's scale.
    func raster(for document: CLITextDocument) -> MessageTextRaster? {
      guard drawsAhead else { return nil }
      return MessageTextRasters.shared.raster(
        for: MessageTextRasterKey(
          document: document.text.serial, width: document.width, scale: textStyle.scale))
    }

    /// The prewarm's context for texts `width` wide, drawn ahead when runs are.
    func prewarmContext(width: CGFloat) -> CLITextPrewarm.Context? {
      guard let text, let palette else { return nil }
      return CLITextPrewarm.Context(
        style: text, width: width, palette: palette, scale: drawsAhead ? textStyle.scale : 0,
        raster: drawsAhead ? rasterStyle : nil)
    }
  }

  // MARK: - TranscriptTableCLIWorkAccess

  extension TranscriptTableCLICell {
    // Expose tool and reasoning lines alongside the text’s accessibility elements.
    // Each “+N lines” region is a button. AppKit requires an optional return type.
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? {
      let children = super.accessibilityChildren() ?? []
      guard block?.kind == .work, let document else { return children }
      if workElements.document !== document {
        workElements = (document, regionElements(document))
      }
      return children + workElements.elements
    }

    /// Creates accessibility groups for named lines and buttons for hidden output.
    private func regionElements(_ document: CLITextDocument) -> [TranscriptTableCLIRegionElement] {
      var elements: [TranscriptTableCLIRegionElement] = []
      for case .region(let rect, let id) in document.decorations {
        let label = document.regionLabels[id] ?? ""
        let role: TranscriptTableCLIRegionElement.Role
        if id.hasPrefix(CLITextDecoration.morePrefix) {
          role = .button(String(id.dropFirst(CLITextDecoration.morePrefix.count)))
        } else if let identifier = workIdentifier(of: id) {
          role = .line(identifier)
        } else {
          continue
        }
        elements.append(
          TranscriptTableCLIRegionElement(cell: self, rect: rect, role: role, label: label))
      }
      return elements
    }

    /// Tool and explored lines share the `tool-` prefix. Reasoning uses its activity row ID.
    private func workIdentifier(of id: String) -> String? {
      switch block?.work?.targets[id] {
      case .steps: "tool-\(id)"
      case .activity(let row): "reasoning-\(row.id)"
      case nil: nil
      }
    }

    /// Where `rect`, in the text's coordinates, is on the screen.
    func screenFrame(ofTextRect rect: CGRect) -> NSRect {
      // AppKit declares `window` unowned(unsafe); it is only read here.
      guard let window = unsafe window else { return .zero }
      let local = rect.offsetBy(dx: textFrame.minX, dy: textFrame.minY)
      return window.convertToScreen(convert(local, to: nil))
    }
  }

  /// A named line or a button to reveal more lines, parented by the CLI cell.
  nonisolated final class TranscriptTableCLIRegionElement: NSAccessibilityElement {
    enum Role {
      /// A tool call's, explored line's or reasoning line's group, by its identifier.
      case line(String)
      /// "… +N lines", which opens the action it names.
      case button(String)
    }

    weak var cell: TranscriptTableCLICell?
    /// In the cell's text's coordinates.
    let rect: CGRect
    let role: Role
    let label: String

    init(cell: TranscriptTableCLICell, rect: CGRect, role: Role, label: String) {
      self.cell = cell
      self.rect = rect
      self.role = role
      self.label = label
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

    // Assistive clients ask on the main thread.
    override func accessibilityFrame() -> NSRect {
      let cell = cell
      let rect = rect
      return MainActor.assumeIsolated { cell?.screenFrame(ofTextRect: rect) ?? .zero }
    }

    override func accessibilityPerformPress() -> Bool {
      guard case .button(let action) = role else { return false }
      let cell = cell
      MainActor.assumeIsolated { cell?.toggle(action) }
      return true
    }
  }

  // MARK: - TranscriptCLIWorkingCell

  /// The selectable elapsed line below the current CLI turn.
  final class TranscriptCLIWorkingCell: NSView, TranscriptTableCell {
    private let style: TranscriptTableCLIStyle
    private let caption = NSTextView()
    private let indicator = LoopingLayerHost()
    private var working: TranscriptTableFooter.Working?
    private var timer: Timer?
    private var observing = false
    private(set) var shown: TranscriptTableShown?
    private(set) var idealHeight: CGFloat = 0
    var kind: TranscriptTableCellKind? { .cliText(.footer) }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableCLIStyle) {
      self.style = style
      super.init(frame: .zero)
      caption.drawsBackground = false
      caption.isEditable = false
      caption.isSelectable = true
      caption.isVerticallyResizable = false
      caption.textContainerInset = .zero
      unsafe caption.textContainer?.lineFragmentPadding = 0
      unsafe caption.textContainer?.widthTracksTextView = false
      caption.setAccessibilityIdentifier(WorkingIndicator.identifier)
      indicator.setAccessibilityElement(false)
      addSubview(caption)
      addSubview(indicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .footer(let footer) = row.content, let working = footer.standaloneCLIWorking
      else { return }
      shown = .init(id: row.id, version: version, width: width)
      self.working = working
      refresh()
      updateClock()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window != nil { refresh() }
      updateClock()
    }

    private func updateClock() {
      guard unsafe window != nil, working?.startedAt != nil else {
        timer?.invalidate()
        timer = nil
        return
      }
      guard timer == nil else { return }
      let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.refreshReportingHeight() }
      }
      clock.tolerance = 0.1
      RunLoop.main.add(clock, forMode: .common)
      timer = clock
    }

    private func refreshReportingHeight() {
      let previous = idealHeight
      refresh()
      if idealHeight != previous { idealSizeChanged?(self) }
    }

    private func refresh() {
      guard let working, let shown, let text = style.text else { return }
      let values: NativeViewContext?
      if unsafe window != nil, !observing {
        observing = true
        values = withObservationTracking {
          style.environment.values
        } onChange: { [weak self] in
          Task { @MainActor in
            guard let self else { return }
            self.observing = false
            if unsafe self.window != nil { self.refreshReportingHeight() }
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
      let lines = max(1, lineCount(in: layout))
      let height = metrics.ceiled(metrics.lineHeight + CGFloat(lines - 1) * metrics.pitch)
      caption.frame = CGRect(x: column.leading, y: 0, width: column.width, height: height)
      indicator.frame = CGRect(
        x: column.leading - metrics.character * CGFloat(CLIMetrics.markerColumns), y: 0,
        width: metrics.character, height: metrics.lineHeight)
      idealHeight = height + TranscriptTableFooterView.bottomPadding(isCLI: true, hasContent: true)
    }

    private func lineCount(in layout: NSLayoutManager) -> Int {
      var count = 0
      let range = NSRange(location: 0, length: layout.numberOfGlyphs)
      unsafe layout.enumerateLineFragments(forGlyphRange: range) { _, _, _, _, _ in count += 1 }
      return count
    }

    func settle() {}
  }
#endif
