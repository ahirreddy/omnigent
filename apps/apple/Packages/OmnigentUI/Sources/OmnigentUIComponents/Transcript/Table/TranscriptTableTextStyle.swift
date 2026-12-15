#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The style text cells draw in, read from the transcript's environment: the reading ramp, the
  /// built text's style and palette, the column and the bubble's color. ``serial`` rises when
  /// any of it changes, and the cells showing the old style lay out again.
  @MainActor
  final class TranscriptTableTextStyle {
    let environment: TranscriptTableEnvironment
    let markdownImages = TranscriptTableImageSizes()
    let streaming = TranscriptTableStreamingText()
    private(set) var ramp = TypeRamp(body: TypeRamp.defaultBody)
    private(set) var style: MessageTextStyle?
    private(set) var palette: MessageTextPalette?
    private(set) var layoutWidth = LayoutWidth.regular
    private(set) var usesNativeTableGrid = false
    var defersTableFields = false
    /// One detached grid for the next measured table in this transcript.
    var spareGrid: TranscriptTableGridView?
    private(set) var canOpenAttachments = false
    private(set) var increasedContrast = false
    private var previews: AttachmentPreviews?
    private(set) var controlsEnabled = true
    private var accessoryLocale: Locale?
    private var layoutDirection = InterfaceDirection.leftToRight
    private var textSize: InterfaceTextSize?
    private var textWeight: InterfaceTextWeight?
    private(set) var maxWidth = Theme.transcriptWidth
    private(set) var bubble = NSColor.clear
    /// The transcript's own text size, outside the reading ramp: a Worked fold's title.
    private(set) var labelSize = TypeRamp.defaultBody
    /// The session's commands and skills, whose leading one a prompt tints.
    private(set) var promptCommands: [SlashCommand] = []
    /// Whether settled messages draw in text cells: the TextKit renderer, chat style, rich
    /// output.
    private(set) var isEnabled = false
    /// Live text views, or runs drawn ahead.
    var surface = MessageTextSurface.launchValue
    /// The window's pixels per point, which runs are drawn ahead at.
    private(set) var scale: CGFloat = 0
    /// The layers' colors and the controls at rest for runs drawn ahead.
    private(set) var rasterStyle: MessageTextRasterStyle?
    private(set) var serial = 0
    /// Documents that show as live text, not drawn ahead: the reader set a code block's long
    /// lines scrolling sideways, which a drawing can't.
    var liveDocuments: Set<UInt64> = []

    init(environment: TranscriptTableEnvironment) {
      self.environment = environment
    }

    /// Reads the environment again.
    /// - Returns: Whether the style changed.
    @discardableResult
    func refresh() -> Bool {
      guard let values = environment.values else { return false }
      let imageScopeChanged = markdownImages.refreshScope(values)
      let appearance = values.transcriptAppearance
      var reading = values
      reading.typeRamp = TypeRamp(body: CGFloat(appearance.chatFontSize))
      let style = MessageTextStyle(environment: reading, code: MessageCodeFont())
      let isEnabled = !appearance.isCLI && appearance.outputRendering == .rich
      // Custom text sizes and right-to-left columns use the full Markdown table layout.
      let usesNativeTableGrid =
        values.layoutDirection == .leftToRight && values.dynamicTypeSize == .large
      let canOpenAttachments = values.isEnabled && values.conversationActions.openAttachment != nil
      let increasedContrast = values.colorSchemeContrast == .increased
      let maxWidth = appearance.contentWidth.maxWidth
      let bubble = ThemeColor.userBubble.resolve(in: values)
      let labelSize = values.typeRamp.body
      guard
        imageScopeChanged || style != self.style || isEnabled != self.isEnabled
          || values.attachmentPreviews !== previews || values.isEnabled != controlsEnabled
          || canOpenAttachments != self.canOpenAttachments
          || increasedContrast != self.increasedContrast
          || values.layoutWidth != layoutWidth || usesNativeTableGrid != self.usesNativeTableGrid
          || values.locale != accessoryLocale || values.layoutDirection != layoutDirection
          || values.dynamicTypeSize != textSize || values.legibilityWeight != textWeight
          || maxWidth != self.maxWidth
          || bubble != self.bubble || labelSize != self.labelSize
          || values.promptCommands != promptCommands
      else { return false }
      if style != self.style {
        palette = MessageTextPalette(style)
        makeRasterStyle()
      }
      self.style = style
      self.ramp = style.ramp
      previews = values.attachmentPreviews
      controlsEnabled = values.isEnabled
      self.canOpenAttachments = canOpenAttachments
      self.increasedContrast = increasedContrast
      self.isEnabled = isEnabled
      self.usesNativeTableGrid = usesNativeTableGrid
      accessoryLocale = values.locale
      layoutDirection = values.layoutDirection
      textSize = values.dynamicTypeSize
      textWeight = values.legibilityWeight
      layoutWidth = values.layoutWidth
      self.maxWidth = maxWidth
      self.bubble = bubble
      self.labelSize = labelSize
      promptCommands = values.promptCommands
      serial += 1
      return true
    }

    /// Takes the window's scale.
    /// - Returns: Whether it changed.
    @discardableResult
    func setScale(_ scale: CGFloat) -> Bool {
      guard scale > 0, scale != self.scale else { return false }
      self.scale = scale
      makeRasterStyle()
      serial += 1
      return true
    }

    /// The raster style for the palette and scale, its controls stamped at that scale.
    private func makeRasterStyle() {
      guard let palette else { return }
      let stamps =
        surface == .raster
        ? MessageTextChromeStamps.stamps(for: palette, scale: scale)
        : MessageTextChromeStamps.Stamps()
      rasterStyle = MessageTextRasterStyle(
        codeSurface: palette.codeSurface.cgColor, codeHeader: palette.hover.cgColor,
        separator: palette.separator.cgColor, border: palette.border.cgColor,
        quoteBar: palette.tertiary.cgColor, link: palette.link.cgColor,
        codeRadius: Theme.Radius.large, codeChrome: stamps.code, tableChrome: stamps.table)
    }

    /// Whether the window is being resized live: text lays out at column widths snapped to
    /// ``liveResizeSnap`` meanwhile, and exactly once the resize ends.
    private(set) var isLiveResizing = false
    static let liveResizeSnap: CGFloat = 32
    /// While a column slides beside the transcript, the widest the chat column lays out at: its
    /// width as the slide began, so a widening slide lays no text out again until it ends.
    var columnCeiling: CGFloat?

    /// Starts or ends a live resize. `restyles` lays the cells out again in the new style, which
    /// an end needs only when the snapped widths differed from the exact ones.
    /// - Returns: Whether that changed.
    @discardableResult
    func setLiveResizing(_ resizing: Bool, restyles: Bool = true) -> Bool {
      guard resizing != isLiveResizing else { return false }
      isLiveResizing = resizing
      if restyles { serial += 1 }
      return true
    }

    /// Where a cell `width` wide puts its message's column.
    func metrics(width: CGFloat) -> TranscriptTableTextMetrics {
      guard isLiveResizing else { return exactMetrics(width: width) }
      return TranscriptTableTextMetrics(
        width: width, layoutWidth: layoutWidth, maxWidth: maxWidth, snap: Self.liveResizeSnap,
        ceiling: columnCeiling ?? .infinity)
    }

    /// The column at `width` with no live resize or slide under way.
    func exactMetrics(width: CGFloat) -> TranscriptTableTextMetrics {
      TranscriptTableTextMetrics(width: width, layoutWidth: layoutWidth, maxWidth: maxWidth)
    }

    /// Whether runs are drawn ahead, at a known scale.
    var drawsAhead: Bool { surface == .raster && scale > 0 && rasterStyle != nil }

    /// The raster kept for `document` at `width`, if one was drawn and can show it.
    func raster(for document: MessageTextDocument, width: CGFloat) -> MessageTextRaster? {
      guard drawsAhead else { return nil }
      let raster = MessageTextRasters.shared.raster(
        for: MessageTextRasterKey(document: document.serial, width: width, scale: scale))
      return raster?.overflows == false ? raster : nil
    }
  }

  /// One part of a text cell, displayed as live text, a cached drawing or a standalone block.
  enum TranscriptTableTextRun {
    case live(MessageTextContentView)
    case raster(MessageTextRasterView)
    case block(any TranscriptTableBlockSurface)

    var view: NSView {
      switch self {
      case .live(let view): view
      case .raster(let view): view
      case .block(let view): view
      }
    }

    /// The text document, or nil for a standalone block.
    var document: MessageTextDocument? {
      switch self {
      case .live(let view): view.document
      case .raster(let view): view.document
      case .block: nil
      }
    }

    /// The run's size at a proposed width: the width when it fills it, else its text's.
    func size(for width: CGFloat, fillsWidth: Bool) -> CGSize {
      switch self {
      case .live(let view):
        return view.fittingSize(for: width, fillsWidth: fillsWidth)
      case .raster(let view):
        let size = view.raster.size
        let hugs = !fillsWidth && !view.document.hasWideBlocks
        return CGSize(width: hugs ? min(width, size.usedWidth) : width, height: size.height)
      case .block(let view):
        return CGSize(width: width, height: view.idealHeight)
      }
    }

    /// Whether the run can keep showing its document at `width`: a raster of that width and
    /// scale while runs draw ahead, a live view until a raster arrives or while the reader is
    /// selecting in it. A newer raster replaces the one shown.
    func keeps(_ raster: MessageTextRaster?, width: CGFloat, style: TranscriptTableTextStyle)
      -> Bool
    {
      switch self {
      case .raster(let view):
        guard !style.liveDocuments.contains(view.document.serial) else { return false }
        if let raster {
          if raster !== view.raster { view.show(raster) }
          return true
        }
        return style.drawsAhead && !view.isReleased && view.raster.width == width
          && view.raster.scale == style.scale
      case .live(let view):
        return unsafe raster == nil || view.window?.firstResponder === view.textView
          || view.textView.selectedRange().length > 0
      case .block:
        return true
      }
    }

    func setCopyFileCitation(_ copy: (@MainActor (String) -> Void)?) {
      switch self {
      case .live(let view): view.copyFileCitation = copy
      case .raster(let view): view.copyFileCitation = copy
      case .block: break
      }
    }

    /// Opens links with `openURL`.
    func setOpenURL(_ openURL: (@MainActor (URL) -> Void)?) {
      switch self {
      case .live(let view): view.openURL = openURL
      case .raster(let view): view.openURL = openURL
      case .block: break
      }
    }

    /// Hands a live view back for the next run that shows its document.
    func release() {
      view.removeFromSuperview()
      switch self {
      case .live(let view):
        if view.alphaValue != 1 { view.alphaValue = 1 }
        if !view.isStreaming { MessageTextViews.shared.checkIn(view) }
      case .raster(let view): view.deactivate()
      case .block(let view):
        view.sizeChanged = nil
        (view as? TranscriptTableGridView)?.recycle()
      }
    }
  }
#endif
