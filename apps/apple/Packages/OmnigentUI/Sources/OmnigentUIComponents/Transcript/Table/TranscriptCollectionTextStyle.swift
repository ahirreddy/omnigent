#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Builds and measures iPhone and iPad text rows in the transcript’s current style.
  /// A change to ``serial`` makes visible rows check their renderer and layout again.
  @MainActor
  final class TranscriptCollectionTextStyle {
    let images = TranscriptCollectionImageSizes()
    let streaming = TranscriptTableStreamingText()
    let environment: TranscriptTableEnvironment
    let disclosures: TranscriptDisclosures
    private(set) var ramp = TypeRamp(body: TypeRamp.defaultBody)
    private(set) var cli: TranscriptCollectionCLIStyle?
    private(set) var style: MessageTextStyle?
    private(set) var palette: MessageTextPalette?
    private(set) var layoutWidth = LayoutWidth.compact
    private(set) var hasHinge = false
    private(set) var locale = Locale.current
    private(set) var layoutDirection = InterfaceDirection.leftToRight
    private(set) var maxWidth = Theme.transcriptWidth
    private(set) var promptCommands: [SlashCommand] = []
    private(set) var canOpenAttachments = false
    private(set) var bubble = UIColor.clear
    /// The bubble's color as resolved, which compares by value where `UIColor`s may not.
    private var bubbleColor: NativeColor?
    /// The "Worked for" line's caption font at the transcript's text size, and its height.
    private(set) var captionFont = UIFont.preferredFont(forTextStyle: .caption1)
    private(set) var captionHeight: CGFloat = 0
    /// Whether settled messages draw as text: the TextKit renderer, chat style, rich output.
    private(set) var isEnabled = false
    private(set) var wrapsCode = true
    var setCodeWrap: (Bool) -> Void = { _ in }
    func unwrapCode() { setCodeWrap(false) }
    /// The display's pixels per point, which runs draw at.
    private(set) var scale: CGFloat = 0
    /// The layers' colors for drawn runs.
    private(set) var rasterStyle: MessageTextRasterStyle?
    private(set) var serial = 0
    /// Runs drawn on the main actor because no drawing was kept when their row showed.
    private(set) var drawnNow = 0
    /// Draws runs rows show at a new width; a test gives it its own.
    var redraws = MessageTextRunRedraws.shared
    /// Renderer choice for each row and content version. Native blocks have no text content.
    private var messages: [String: (version: Int, content: MessageContent?)] = [:]
    private var answerColumnWidth: CGFloat = .infinity

    var cliMessages = BoundedCache<TranscriptCollectionCLIStyle.Version, TranscriptTableCLIText?>(
      limit: 256)

    /// Switch to native blocks when a drawing would exceed the layer height limit in pixels.
    static let tallestDrawing: CGFloat = 16_384

    init(environment: TranscriptTableEnvironment, disclosures: TranscriptDisclosures = .init()) {
      self.environment = environment
      self.disclosures = disclosures
    }

    /// Refreshes the style from the current environment and reports changes.
    @discardableResult
    func refresh() -> Bool {
      guard let values = environment.values else { return false }
      return refresh(from: values, wrapsCode: wrapsCode)
    }

    /// Take the new context without observing the values being updated.
    /// - Returns: Whether the style changed.
    @discardableResult
    func refresh(from values: NativeViewContext, wrapsCode: Bool) -> Bool {
      let readerChanged = images.refresh(values)
      let appearance = values.transcriptAppearance
      let traits = UITraitCollection(
        preferredContentSizeCategory: values.dynamicTypeSize.category)
      // As ``ReadingProseStyle`` scales the chat text size with Dynamic Type.
      let percent = UIFontMetrics(forTextStyle: .body).scaledValue(
        for: 100, compatibleWith: traits)
      var reading = values
      reading.typeRamp = TypeRamp(
        body: CGFloat(appearance.chatFontSize) * percent / 100,
        usesCompactLeading: values.hasDeviceHinge)
      let style = MessageTextStyle(environment: reading, code: MessageCodeFont())
      let isEnabled =
        !appearance.isCLI
        && appearance.outputRendering == .rich
      let cli = TranscriptCollectionCLIStyle(values, bodyScale: percent / 100)
      let maxWidth = appearance.contentWidth.maxWidth
      let bubbleColor = ThemeColor.userBubble.resolve(in: values)
      let captionFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      guard
        readerChanged || style != self.style || cli != self.cli || isEnabled != self.isEnabled
          || wrapsCode != self.wrapsCode
          || values.layoutWidth != layoutWidth || values.hasDeviceHinge != hasHinge
          || values.layoutDirection != layoutDirection
          || values.locale != locale || maxWidth != self.maxWidth
          || bubbleColor != self.bubbleColor || values.promptCommands != promptCommands
          || (values.conversationActions.openAttachment != nil) != canOpenAttachments
          || captionFont.pointSize != self.captionFont.pointSize
      else { return false }
      if style != self.style { updatePalette(style) }
      self.cli = cli
      cliMessages = BoundedCache(limit: 256)
      self.style = style
      self.ramp = style.ramp
      self.isEnabled = isEnabled
      self.wrapsCode = wrapsCode
      layoutWidth = values.layoutWidth
      hasHinge = values.hasDeviceHinge
      layoutDirection = values.layoutDirection
      locale = values.locale
      (self.maxWidth, promptCommands) = (maxWidth, values.promptCommands)
      canOpenAttachments = values.conversationActions.openAttachment != nil
      self.bubbleColor = bubbleColor
      bubble = bubbleColor
      self.captionFont = captionFont
      captionHeight = captionFont.lineHeight.rounded(.up)
      scale = style.scale
      messages = [:]
      serial += 1
      return true
    }

    private func updatePalette(_ style: MessageTextStyle) {
      let palette = MessageTextPalette(style)
      self.palette = palette
      rasterStyle = MessageTextRasterStyle(
        codeSurface: palette.codeSurface.cgColor, codeHeader: palette.hover.cgColor,
        separator: palette.separator.cgColor, border: palette.border.cgColor,
        quoteBar: palette.tertiary.cgColor, link: palette.link.cgColor,
        codeRadius: Theme.Radius.large)
    }

    /// Where a row `width` wide puts its message's column.
    func metrics(width: CGFloat) -> TranscriptTableTextMetrics {
      TranscriptTableTextMetrics(
        width: width, layoutWidth: layoutWidth, maxWidth: maxWidth, hasHinge: hasHinge,
        isRightToLeft: layoutDirection == .rightToLeft)
    }

  }

  extension TranscriptCollectionTextStyle {
    // MARK: Messages

    /// Resolve the text message once per content version. Native blocks return nil.
    func message(for row: TranscriptTableRow, version: Int) -> TranscriptTableTextMessage? {
      guard isEnabled else { return nil }
      if let known = messages[row.id], known.version == version {
        return known.content?.selected(in: disclosures, columnWidth: answerColumnWidth)
      }
      let made =
        streaming.message(for: row, ramp: ramp, serial: serial)
        ?? TranscriptTableTextMessage.make(
          row, ramp: ramp, commands: promptCommands, awaitingPrompts: true)
      let content = made.flatMap { message -> MessageContent? in
        if message.promptFold != nil { return foldablePrompt(message, row: row) }
        if message.collectionImage != nil { return .single(message) }
        if message.row.isStreaming { return message.supportsProseEditor ? .single(message) : nil }
        if message.role == .answer, message.entries.count == 1,
          let minimum = message.split.inlineTable?.width,
          let split = message.split.separatingTable(ramp: ramp)
        {
          let scrolling = TranscriptTableTextMessage(
            role: .answer, row: message.row, decoration: message.decoration,
            markdown: message.markdown, split: split, entries: split.pieces.map { .piece($0) })
          return .adaptiveTable(inline: message, scrolling: scrolling, minimum: minimum)
        }
        return Self.draws(message) || message.messageAccessory != nil || message.hasTrailingFigures
          ? .single(message) : nil
      }
      messages[row.id] = (version, content)
      return content?.selected(in: disclosures, columnWidth: answerColumnWidth)
    }

    /// Keep an oversized table or drawing in a block view until the style changes.
    func keepHosted(_ id: String, version: Int) {
      messages[id] = (version, nil)
    }

    /// One drawn text run with an optional native status and elapsed line.
    static func draws(_ message: TranscriptTableTextMessage) -> Bool {
      (message.role == .answer || !message.decoration.showsActions)
        && message.supportsPromptStatus && message.promptFold == nil && message.hasSingleTextBody
    }

    /// The document of `message`'s text run: built once per text, style, linked paths and
    /// typeset math, or taken from the prewarm.
    /// - Parameters:
    ///   - message: The message.
    ///   - linked: The URLs of the paths the message cites, empty while none is known.
    /// - Returns: The document; `nil` before the style is known.
    func document(for message: TranscriptTableTextMessage, linked: [URL?] = [])
      -> MessageTextDocument?
    {
      if message.row.isStreaming, let palette {
        return streaming.document(for: message, palette: palette)
      }
      guard let palette, let run = message.runs.first,
        let key = documentKey(for: message, linked: linked)
      else { return nil }
      let math = Self.typesetMath(run.inlineMath, ramp: palette.style.ramp)
      let links = environment.values?.workspaceFileLinks
      return MessageTextDocuments.shared.document(for: key) {
        var blocks = run.blocks
        if !linked.isEmpty, let links { blocks = blocks.map { $0.linking(with: links) } }
        var builder = MessageTextBuilder(palette: palette)
        builder.typesetMath = math
        return builder.document(blocks)
      }
    }

    /// What `message`'s text run's document is built from, with the inline math typeset so far.
    func documentKey(for message: TranscriptTableTextMessage, linked: [URL?] = [])
      -> MessageTextDocumentKey?
    {
      guard let style, let run = message.runs.first else { return nil }
      let math = Self.typesetMath(run.inlineMath, ramp: style.ramp)
      return MessageTextDocumentKey(
        text: message.markdown, piece: run.id, style: style, linked: linked,
        math: math.keys.sorted(), separatesTable: message.split.separatesTable)
    }

    /// Whether `message`'s document is built, here or by a prewarm, with nothing built now.
    func isBuilt(_ message: TranscriptTableTextMessage) -> Bool {
      guard let key = documentKey(for: message) else { return false }
      return MessageTextDocuments.shared.cached(key) != nil
    }

    /// Whether `message`'s run is laid out for a row `width` wide, here or ahead, with nothing
    /// built or laid out now.
    func isLaidOut(_ message: TranscriptTableTextMessage, width: CGFloat) -> Bool {
      guard let key = documentKey(for: message),
        let document = MessageTextDocuments.shared.cached(key)
      else { return false }
      let textWidth = textWidth(of: message, width: width)
      return MessageTextSizes.shared.size(document: document.serial, width: textWidth) != nil
    }

    /// The width `message`'s text lays out at in a row `width` wide.
    func textWidth(of message: TranscriptTableTextMessage, width: CGFloat) -> CGFloat {
      message.textWidth(metrics(width: width), layoutWidth: layoutWidth)
    }

    // MARK: Drawings and sizes

    func rasterKey(for document: MessageTextDocument, width: CGFloat) -> MessageTextRasterKey {
      MessageTextRasterKey(document: document.serial, width: width, scale: scale)
    }

    /// The drawing kept for `document` at `width`, if one is.
    func keptRaster(for document: MessageTextDocument, width: CGFloat) -> MessageTextRaster? {
      guard scale > 0 else { return nil }
      return MessageTextRasters.shared.raster(for: rasterKey(for: document, width: width))
    }

    /// The drawing kept for `document` at `width`, else one drawn now on the main actor.
    func raster(for document: MessageTextDocument, width: CGFloat) -> MessageTextRaster? {
      guard scale > 0, let rasterStyle else { return nil }
      let key = rasterKey(for: document, width: width)
      if let kept = MessageTextRasters.shared.raster(for: key) { return kept }
      drawnNow += 1
      #if DEBUG
        FrameMonitor.count("text drawn here")
      #endif
      let raster = MessageTextRaster.make(
        document.run, width: width, scale: scale, style: rasterStyle)
      MessageTextRasters.shared.store(raster, for: key)
      MessageTextSizes.shared.store(raster.size, document: document.serial, width: width)
      return raster
    }

    /// Draws `document` at `width` off the main actor for a row at `position` in the
    /// transcript, which shows its drawing at another width meanwhile, and hands it to
    /// `landed`.
    /// - Returns: Whether it is drawing: not before the style is known.
    func redraw(
      _ document: MessageTextDocument, width: CGFloat, at position: Double,
      landed: @escaping MessageTextRunRedraws.Landed
    ) -> Bool {
      guard scale > 0, let rasterStyle else { return false }
      redraws.draw(
        document, as: rasterKey(for: document, width: width), style: rasterStyle, at: position,
        landed: landed)
      return true
    }

    /// `document`'s size `width` wide: as laid out ahead or drawn, else laid out now.
    func size(of document: MessageTextDocument, width: CGFloat) -> MessageTextSize {
      if let size = MessageTextSizes.shared.size(document: document.serial, width: width) {
        return size
      }
      #if DEBUG
        FrameMonitor.count("text laid out here")
      #endif
      let size = MessageTextSize.measure(document.run, width: width)
      MessageTextSizes.shared.store(size, document: document.serial, width: width)
      return size
    }

    /// Unwrapped code, overflowing tables and runs taller than one layer use the hosted row.
    func canDraw(_ document: MessageTextDocument, width: CGFloat) -> Bool {
      if document.hasWideBlocks
        && document.run.needsHorizontalScroll(width: width, wrapsCode: wrapsCode)
      {
        return false
      }
      let size = MessageTextSizes.shared.size(document: document.serial, width: width)
      return (size?.height ?? 0) * scale <= Self.tallestDrawing
    }

    /// The run's size in its row: a prompt's hugs its text, unless a block in it spans the
    /// column.
    func runSize(
      _ size: MessageTextSize, of document: MessageTextDocument,
      role: TranscriptTableTextMessage.Role, textWidth: CGFloat
    ) -> CGSize {
      let hugs = role == .user && !document.hasWideBlocks
      return CGSize(width: hugs ? min(textWidth, size.usedWidth) : textWidth, height: size.height)
    }

    /// Where a text row puts `message`'s parts at `width`, its run `size` large.
    func frames(of message: TranscriptTableTextMessage, runSize size: CGSize, width: CGFloat)
      -> TranscriptCollectionTextFrames
    {
      let strip = stripLayout(for: message, width: width)
      return TranscriptCollectionTextFrames(
        role: message.role, runSize: size, metrics: metrics(width: width), stripLayout: strip,
        mirrored: layoutDirection == .rightToLeft, hasAvatar: message.avatar != nil,
        workedHeight: message.role == .answer && !message.decoration.showsActions
          ? message.decoration.workedFor.map { _ in captionHeight } : nil)
    }

    /// `message`'s height in a text row `width` wide, from its run's laid-out size, with no
    /// view: `nil` when the row can't draw it.
    /// - Parameters:
    ///   - message: The message.
    ///   - width: The row's width.
    ///   - draws: A run not laid out yet is drawn now, for a row about to show, rather than only
    ///     laid out: it is then laid out once.
    /// - Returns: The height.
    func measuredHeight(
      of message: TranscriptTableTextMessage, width: CGFloat, draws: Bool = false
    ) -> CGFloat? {
      guard message.usesDrawingHeight else { return nil }
      let textWidth = self.textWidth(of: message, width: width)
      guard let document = document(for: message), canDraw(document, width: textWidth) else {
        return nil
      }
      let known = MessageTextSizes.shared.size(document: document.serial, width: textWidth)
      let drawn = known == nil && draws ? raster(for: document, width: textWidth)?.size : nil
      let size = known ?? drawn ?? self.size(of: document, width: textWidth)
      guard size.height * scale <= Self.tallestDrawing else { return nil }
      let run = runSize(size, of: document, role: message.role, textWidth: textWidth)
      return frames(of: message, runSize: run, width: width).height
    }

    // MARK: Inline math

    /// A run's inline math typeset at `ramp`'s size so far, by TeX: from the renderer's cache,
    /// kept where the prewarm reads it too.
    static func typesetMath(_ math: [String], ramp: TypeRamp) -> [String: RenderedRichBlock] {
      var typeset: [String: RenderedRichBlock] = [:]
      for tex in math {
        let request = mathRequest(tex, ramp: ramp)
        if let image = RichBlockRenderer.shared.cached(request) {
          MessageTextTypesetMath.shared.store(image, for: request)
          typeset[tex] = image
        } else if let image = MessageTextTypesetMath.shared.image(for: request) {
          typeset[tex] = image
        }
      }
      return typeset
    }

    /// Request inline math at the current text size.
    static func mathRequest(_ tex: String, ramp: TypeRamp) -> RichBlockRequest {
      RichBlockRequest(kind: .math(display: false, size: ramp.body), source: tex)
    }

    // MARK: Prewarm

    /// Whether the prewarms build messages: they know the width and style to.
    var hasPrewarms: Bool { isEnabled && MessageTextRunPrewarm.answers.context != nil }

    /// Has the prewarms build answers at the column's width and prompts at their bubbles', in a
    /// row `width` wide.
    func notePrewarms(width: CGFloat) {
      guard isEnabled, let palette, let rasterStyle, scale > 0, width > 0 else { return }
      let metrics = metrics(width: width)
      answerColumnWidth = metrics.columnWidth
      MessageTextRunPrewarm.answers.note(
        MessageTextRunPrewarm.Context(
          palette: palette, width: metrics.columnWidth, scale: scale, raster: rasterStyle,
          wrapsCode: wrapsCode, separatesWideTables: true))
      MessageTextRunPrewarm.prompts.note(
        MessageTextRunPrewarm.Context(
          palette: palette, width: metrics.promptWidth(layoutWidth), scale: scale,
          raster: rasterStyle, wrapsCode: wrapsCode))
    }
  }
#endif
