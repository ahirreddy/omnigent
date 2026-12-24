#if os(iOS)
  import OmnigentCoreFFI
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

  // MARK: - TranscriptCollectionTextFrames

  /// Where a text row puts a message from its run's size: an answer's run down the column with
  /// its "Worked for" line under it, a prompt's in a bubble that hugs it at the column's
  /// trailing edge, as ``MessageRowView`` stacks them on touch, where a hidden action row takes
  /// no space.
  struct TranscriptCollectionTextFrames: Equatable {
    var run: CGRect = .zero
    /// A prompt's bubble.
    var bubble: CGRect?
    var avatar: CGRect?
    var strip: CGRect?
    var stripLayout: TranscriptCollectionStripLayout?
    /// An answer's "Worked for" line.
    var worked: CGRect?
    /// The message's own frame in the column: what a linked message's flash tints.
    var content: CGRect = .zero
    var height: CGFloat = 0

    init(
      role: TranscriptTableTextMessage.Role, runSize: CGSize,
      metrics: TranscriptTableTextMetrics, stripLayout: TranscriptCollectionStripLayout? = nil,
      mirrored: Bool = false, hasAvatar: Bool = false, workedHeight: CGFloat?
    ) {
      self.stripLayout = stripLayout
      let bottom: CGFloat
      switch role {
      case .answer:
        run = CGRect(origin: CGPoint(x: metrics.columnX, y: 0), size: runSize)
        strip = stripLayout?.below(run, mirrored: mirrored)
        var height = strip?.maxY ?? run.maxY
        if let workedHeight {
          height += Theme.Spacing.small
          worked = CGRect(
            x: metrics.columnX, y: height, width: metrics.columnWidth, height: workedHeight)
          height += workedHeight
        }
        bottom = height
      case .user:
        let innerWidth = max(runSize.width, stripLayout?.size.width ?? 0)
        let padding = Theme.Spacing.bubbleHorizontal(hasHinge: metrics.hasHinge)
        let bubbleWidth = innerWidth + 2 * padding
        let lane = hasAvatar ? TranscriptTableTextMetrics.avatarLane : 0
        let right = metrics.columnX + metrics.columnWidth
        if hasAvatar {
          let size = lane - Theme.Spacing.small
          avatar = CGRect(
            x: mirrored ? metrics.columnX : right - size, y: 0, width: size, height: size)
        }
        let bubbleX = mirrored ? metrics.columnX + lane : right - lane - bubbleWidth
        let leading = bubbleX + padding
        let gap = stripLayout.map { $0.size.height + Theme.Spacing.small } ?? 0
        if let stripLayout {
          strip = CGRect(
            x: leading + (mirrored ? innerWidth - stripLayout.size.width : 0),
            y: Theme.Spacing.bubbleVertical, width: stripLayout.size.width,
            height: stripLayout.size.height)
        }
        run = CGRect(
          origin: CGPoint(
            x: leading + (mirrored ? innerWidth - runSize.width : 0),
            y: Theme.Spacing.bubbleVertical + gap),
          size: runSize)
        let bubbleHeight = runSize.height + gap + 2 * Theme.Spacing.bubbleVertical
        bubble = CGRect(x: bubbleX, y: 0, width: bubbleWidth, height: bubbleHeight)
        bottom = max(bubbleHeight, avatar?.maxY ?? 0)
      }
      content = CGRect(x: metrics.columnX, y: 0, width: metrics.columnWidth, height: bottom)
      height = (bottom + Theme.Spacing.row).rounded(.up)
    }
  }

  // MARK: - TranscriptCollectionLiveProse

  extension TranscriptTableTextMessage {
    var usesProseEditor: Bool {
      promptFold != nil || row.isStreaming
        || (role == .answer && decoration.showsActions && supportsProseEditor)
    }
    var isPreparing: Bool { row.isStreaming && row.text.isEmpty }

    /// UITextView draws prose directly. The rich renderer owns blocks with additional controls or layers.
    var supportsProseEditor: Bool {
      if isPreparing { return true }
      guard role == .user ? supportsPromptFold : (hasSingleTextBody || messageAccessory != nil),
        split.cited.isEmpty,
        runs.count == 1, let run = runs.first, run.inlineMath.isEmpty
      else { return false }
      return run.blocks.allSatisfy(\.isTranscriptProse)
    }
  }

  extension MessageTextSelectionView {
    func configureForTranscript(delegate: any UITextViewDelegate) {
      isEditable = false
      isSelectable = true
      isScrollEnabled = false
      backgroundColor = .clear
      textContainer.lineFragmentPadding = 0
      linkTextAttributes = [:]
      self.delegate = delegate
    }

    /// Replace the growing tail without moving a selection in the same message.
    func updateTranscript(
      _ next: MessageTextDocument, replacing previous: MessageTextDocument?, appends: Bool
    ) {
      guard previous !== next else { return }
      let selected = selectedRange
      let start =
        appends
        ? previous.map {
          MessageTextDocument.unchangedPrefix(of: $0, and: next, upTo: textStorage.length)
        } ?? 0 : 0
      let tail = NSRange(location: start, length: next.text.length - start)
      textStorage.replaceCharacters(
        in: NSRange(location: start, length: textStorage.length - start),
        with: next.text.attributedSubstring(from: tail))
      if previous != nil, selected.location != NSNotFound, selected.length > 0 {
        let start = min(selected.location, textStorage.length)
        selectedRange = NSRange(
          location: start, length: min(selected.length, textStorage.length - start))
      }
      let insets = UIEdgeInsets(top: next.topInset, left: 0, bottom: 0, right: 0)
      if insets != textContainerInset { textContainerInset = insets }
    }
  }

  /// A selectable TextKit surface for live replies, their final action rows and long prompts.
  final class TranscriptCollectionLiveProse: UIView, UITextViewDelegate {
    let textView = MessageTextSelectionView(usingTextLayoutManager: true)
    private weak var owner: TranscriptCollectionTextView?
    private var document: MessageTextDocument?
    private var actionFooter: TranscriptCollectionAnswerFooter?
    private var responding: TranscriptRespondingView?

    init(owner: TranscriptCollectionTextView) {
      self.owner = owner
      super.init(frame: .zero)
      textView.configureForTranscript(delegate: self)
      addSubview(textView)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ message: TranscriptTableTextMessage, document next: MessageTextDocument?, width: CGFloat,
      sameAnswer: Bool, appends: Bool
    ) {
      guard let owner else { return }
      if !sameAnswer { endSelecting() }
      textView.isHidden = message.isPreparing
      guard let next else {
        endSelecting()
        document = nil
        textView.attributedText = nil
        textView.frame = .zero
        layoutFooter(message, owner: owner, width: width)
        return
      }
      textView.updateTranscript(next, replacing: sameAnswer ? document : nil, appends: appends)
      document = next
      textView.accessibilityIdentifier =
        message.role == .answer ? "message-text-\(message.row.id)" : nil
      textView.accessibilityCustomActions = owner.messageAccessibilityActions()
      let textHeight = ceil(
        textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      textView.frame = CGRect(x: 0, y: 0, width: width, height: textHeight)
      if message.role == .user {
        responding?.removeFromSuperview()
        responding = nil
        actionFooter?.removeFromSuperview()
        actionFooter = nil
        accessibilityElements = nil
        frame.size = textView.frame.size
      } else {
        layoutFooter(message, owner: owner, width: width)
      }
    }

    private func layoutFooter(
      _ message: TranscriptTableTextMessage, owner: TranscriptCollectionTextView, width: CGFloat
    ) {
      let style = owner.style
      let footer: UIView?
      let height: CGFloat
      if message.row.isStreaming {
        actionFooter?.removeFromSuperview()
        actionFooter = nil
        let status = responding ?? TranscriptRespondingView(style: style)
        if responding == nil {
          responding = status
          addSubview(status)
          status.sizeChanged = { [weak self] in self?.owner?.showAgain() }
        }
        status.show(width: width, preparing: message.isPreparing)
        status.accessibilityCustomActions =
          message.isPreparing ? owner.messageAccessibilityActions() : nil
        footer = status
        height = status.lineHeight
      } else {
        responding?.removeFromSuperview()
        responding = nil
        if message.decoration.showsActions || message.decoration.workedFor != nil {
          let actions = actionFooter ?? TranscriptCollectionAnswerFooter(style: style)
          if actionFooter == nil {
            actionFooter = actions
            addSubview(actions)
            actions.sizeChanged = { [weak self] in self?.owner?.showAgain() }
          }
          height = actions.show(message.row, decoration: message.decoration, width: width)
        } else {
          actionFooter?.removeFromSuperview()
          actionFooter = nil
          height = 0
        }
        footer = actionFooter
      }
      let column = owner.placeProseFiles(message, in: self, column: textView.frame)
      let statusHeight = owner.placeStatus(message, in: self, column: column)
      if owner.fileCards != nil || owner.messageStatus != nil {
        let elements: [UIView?] = [textView, owner.fileCards, owner.messageStatus, footer]
        accessibilityElements = elements.compactMap { $0 }
      } else if accessibilityElements != nil {
        accessibilityElements = nil
      }
      let footerY =
        column.maxY + statusHeight
        + (height > 0 && !message.isPreparing ? Theme.Spacing.small : 0)
      footer?.frame = CGRect(x: 0, y: footerY, width: width, height: height)
      frame.size = CGSize(width: width, height: footerY + height)
    }

    func endSelecting() {
      textView.selectedRange = NSRange(location: 0, length: 0)
      if textView.isFirstResponder { textView.resignFirstResponder() }
    }

    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem,
      defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.owner?.openLink(url) }
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange,
      suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard let owner, let document, range.length > 0 else { return nil }
      let selected = document.text.messageCopyText(in: range)
      let actions = owner.selectionMenu(for: selected, range: range)
      guard !actions.isEmpty else { return nil }
      return UIMenu(
        children: Array(suggestedActions.prefix(1)) + [
          UIMenu(options: .displayInline, children: actions)
        ] + suggestedActions.dropFirst())
    }
  }

  // MARK: - TranscriptCollectionMessageStatus

  extension TranscriptTableTextMessage {
    /// A single text body may be followed by a native answer status.
    var hasSingleTextBody: Bool {
      let hasStatus = role == .answer && (row.isStreaming || row.interrupted)
      guard entries.count == (hasStatus ? 2 : 1),
        case .piece(let piece) = entries[0], case .text = piece.content
      else { return false }
      return true
    }

    /// The one status line supported after a prompt bubble or an answer's text.
    var messageStatus: TranscriptTableAccessory? {
      role == .user ? belowBubble : (row.interrupted ? .interrupted : nil)
    }

    var supportsPromptStatus: Bool {
      switch belowBubble {
      case nil, .interrupted: true
      case .startupDelivery: !row.interrupted
      default: false
      }
    }
  }

  /// A static status shares the working line's glyph column and the message's menu actions.
  final class TranscriptCollectionMessageStatus: UIView {
    private let image = UIImageView()
    private let label = UILabel()

    init() {
      super.init(frame: .zero)
      image.contentMode = .scaleAspectFit
      image.tintColor = .secondaryLabel
      label.textColor = .secondaryLabel
      label.numberOfLines = 0
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      addSubview(image)
      addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    func show(
      _ accessory: TranscriptTableAccessory, message: TranscriptTableTextMessage,
      style: TranscriptCollectionTextStyle, column: CGRect
    ) {
      var title: LocalizedStringResource
      let symbol: String
      let font: UIFont
      switch accessory {
      case .interrupted:
        title = InterruptedLabel.title
        symbol = InterruptedLabel.symbol
        accessibilityIdentifier = InterruptedLabel(rowID: message.row.id).identifier
        font = RoutingText.font(style)
      case .startupDelivery(let outcome):
        let delivery = StartupDeliveryLabel(outcome: outcome, rowID: message.row.id)
        title = delivery.title
        symbol = StartupDeliveryLabel.symbol
        accessibilityIdentifier = delivery.identifier
        font = style.captionFont
      default: return
      }
      title.locale = style.locale
      label.text = String(localized: title)
      accessibilityLabel = label.text
      let resolvedFont: UIFont =
        style.environment.values?.legibilityWeight == .bold
        ? .systemFont(ofSize: font.pointSize, weight: .semibold) : font
      label.font = resolvedFont
      image.image = UIImage(
        systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: resolvedFont))
      layout(
        in: column, prompt: message.role == .user, interrupted: accessory == .interrupted,
        rtl: style.layoutDirection == .rightToLeft)
    }

    private func layout(in column: CGRect, prompt: Bool, interrupted: Bool, rtl: Bool) {
      let glyph = image.image?.size ?? .zero
      let indent = TranscriptTurnStatusColumn(
        originX: 0, width: column.width, glyphWidth: glyph.width, rightToLeft: rtl)
      let reserved =
        interrupted
        ? column.width - indent.captionWidth
        : min(column.width, ceil(glyph.width) + Theme.Spacing.small)
      let available = column.width - reserved
      let measured = label.sizeThatFits(
        CGSize(width: max(1, available), height: .greatestFiniteMagnitude))
      let textWidth = min(available, ceil(measured.width))
      let width = reserved + textWidth
      let height = ceil(max(glyph.height, measured.height))
      let gap = prompt ? Theme.Spacing.extraSmall : Theme.Spacing.small
      let alignLeft = prompt ? rtl : !rtl
      frame = CGRect(
        x: alignLeft ? column.minX : column.maxX - width, y: column.maxY + gap,
        width: width, height: height)
      let iconWidth = interrupted ? indent.glyphWidth : min(glyph.width, width)
      image.frame = CGRect(x: rtl ? width - iconWidth : 0, y: 0, width: iconWidth, height: height)
      label.textAlignment = rtl ? .right : .left
      label.frame = CGRect(x: rtl ? 0 : reserved, y: 0, width: textWidth, height: height)
    }
  }

  extension TranscriptCollectionTextView {
    /// The same label follows a retained editor or the settled drawing that replaces it.
    func placeStatus(_ message: TranscriptTableTextMessage, in parent: UIView, column: CGRect)
      -> CGFloat
    {
      guard let accessory = message.messageStatus else {
        clearStatus()
        return 0
      }
      let status = messageStatus ?? TranscriptCollectionMessageStatus()
      if status.superview !== parent {
        messageStatus = status
        accessibilityElements = nil
        parent.addSubview(status)
      }
      status.show(accessory, message: message, style: style, column: column)
      status.accessibilityCustomActions = messageAccessibilityActions()
      return status.frame.maxY - column.maxY
    }

    func clearStatus() {
      guard let messageStatus else { return }
      messageStatus.removeFromSuperview()
      self.messageStatus = nil
      accessibilityElements = nil
    }
  }

  // MARK: - TranscriptCollectionPromptFold

  extension TranscriptTableTextMessage {
    var promptToggle: (title: String, collapses: Bool)? {
      guard case .accessory(.promptToggle(let title, let collapses)) = entries.last else {
        return nil
      }
      return (title, collapses)
    }

    var supportsPromptFold: Bool {
      guard promptFold != nil, promptToggle != nil,
        supportsPromptStatus, !decoration.showsActions
      else { return false }
      if entries.count == 2, case .piece(let piece) = entries.first,
        case .text = piece.content
      {
        return true
      }
      return messageAccessory != nil
    }
  }

  extension TranscriptCollectionTextStyle {
    /// Cache both states once. Expanding a prompt must never switch to a collapsed hosted row.
    enum MessageContent {
      case single(TranscriptTableTextMessage)
      indirect case foldable(preview: TranscriptTableTextMessage, full: TranscriptTableTextMessage)
      indirect case adaptiveTable(
        inline: TranscriptTableTextMessage, scrolling: TranscriptTableTextMessage, minimum: CGFloat)

      func selected(in disclosures: TranscriptDisclosures, columnWidth: CGFloat)
        -> TranscriptTableTextMessage
      {
        switch self {
        case .single(let message): message
        case .adaptiveTable(let inline, let scrolling, let minimum):
          minimum > columnWidth + 0.5 ? scrolling : inline
        case .foldable(let preview, let full):
          disclosures.madeChoice(preview.row.id) == true ? full : preview
        }
      }
    }

    func foldablePrompt(_ preview: TranscriptTableTextMessage, row: TranscriptTableRow)
      -> MessageContent?
    {
      guard preview.supportsProseEditor,
        let full = TranscriptTableTextMessage.make(
          row, ramp: ramp, expandsPrompt: true, commands: promptCommands, awaitingPrompts: true),
        full.supportsProseEditor
      else { return nil }
      return .foldable(preview: preview, full: full)
    }

    func promptChanged(_ message: TranscriptTableTextMessage?) -> Bool {
      guard let message, let fold = message.promptFold else { return false }
      return (fold == .expanded) != (disclosures.madeChoice(message.row.id) == true)
    }
  }

  extension TranscriptCollectionTextView {
    /// Long prompts use selectable prose so the text can exceed a single bitmap's height.
    func placeLongPrompt(
      _ message: TranscriptTableTextMessage, editor: TranscriptCollectionLiveProse, width: CGFloat
    ) -> TranscriptCollectionTextFrames {
      let button = promptButton ?? makePromptButton()
      let toggle = message.promptToggle
      let rtl = style.layoutDirection == .rightToLeft
      button.isEnabled = style.environment.unobservedValues?.isEnabled ?? true
      button.accessibilityIdentifier = toggle?.collapses == false ? "user-prompt-show-more" : nil
      button.contentHorizontalAlignment = rtl ? .right : .left
      button.titleLabel?.textAlignment = rtl ? .right : .left
      button.titleLabel?.font = RoutingText.font(style)
      button.setTitle(toggle?.title, for: .normal)
      let textWidth = editor.bounds.width
      let proposal = CGSize(width: textWidth, height: .greatestFiniteMagnitude)
      let height = max(
        Theme.Control.target, ceil(button.titleLabel?.sizeThatFits(proposal).height ?? 0))
      let size = CGSize(
        width: textWidth, height: editor.bounds.height + Theme.Spacing.small + height)
      var frames = style.frames(of: message, runSize: size, width: width)
      frames.run.size = editor.bounds.size
      editor.frame = frames.run
      button.frame = CGRect(
        x: frames.run.minX, y: frames.run.maxY + Theme.Spacing.small,
        width: textWidth, height: height)
      placeBubble(message, frames: frames)
      placeMessageFooter(message, frames: &frames)
      updateAccessibilityOrder()
      return frames
    }

    private func makePromptButton() -> UIButton {
      let button = TouchPrimaryActionButton(type: .system)
      button.titleLabel?.numberOfLines = 0
      button.titleLabel?.lineBreakMode = .byWordWrapping
      button.addAction(
        UIAction { [weak self] _ in
          guard let self, let message, let fold = message.promptFold,
            style.environment.unobservedValues?.isEnabled != false
          else { return }
          style.disclosures.choice(message.row.id).isExpanded = fold == .collapsed
          style.disclosures.changed()
          showAgain()
        }, for: .primaryActionTriggered)
      addSubview(button)
      promptButton = button
      return button
    }

    func clearPromptButton() {
      guard let promptButton else { return }
      promptButton.removeFromSuperview()
      self.promptButton = nil
      accessibilityElements = nil
    }
  }
#endif
