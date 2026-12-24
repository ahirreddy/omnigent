#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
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

  // MARK: - TranscriptTableTextFrames

  /// The pending caption wraps at the chat column's width, independently of the bubble.
  struct TranscriptAwaitingPrompt: Equatable {
    let title: String
    let identifier: String
    let width: CGFloat
    let captionHeight: CGFloat
    let labelFrame: CGRect
    let buttonFrame: CGRect?
    let submission: Submission?

    struct Submission: Equatable {
      let title: String
      let identifier: String
      let isEnabled: Bool
      let unavailableReason: String?

      init?(rowID: String, values: NativeViewContext?) {
        guard let values, let action = values.conversationActions.pendingSubmission?(rowID) else {
          return nil
        }
        title = action.title(locale: values.locale)
        identifier = "message-submit-now-\(rowID)"
        isEnabled = values.isEnabled && action.isEnabled
        unavailableReason = action.unavailableReason
      }
    }

    private static let measuringButton = makeButton()

    static func makeButton() -> NSButton {
      let button = NSButton(title: "", target: nil, action: nil)
      configure(button)
      return button
    }

    static func configure(_ button: NSButton) {
      button.isBordered = true
      button.controlSize = .small
      button.bezelStyle = .rounded
      button.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    }

    var height: CGFloat { captionHeight + Theme.Spacing.tiny + Theme.Control.target }

    private static let measuringLabel = makeLabel()

    static func makeLabel() -> NSTextField {
      let label = NSTextField(wrappingLabelWithString: "")
      label.alignment = .right
      label.font = .preferredFont(forTextStyle: .caption1)
      label.textColor = .secondaryLabelColor
      return label
    }

    init?(_ message: TranscriptTableTextMessage, style: TranscriptTableTextStyle, width: CGFloat) {
      guard message.row.awaitingAgentSince != nil else { return nil }
      let values = style.environment.values
      submission = Submission(rowID: message.row.id, values: values)
      title = MessageActionRow.awaitingCaption(
        locale: values?.locale ?? .current, reason: submission?.unavailableReason)
      identifier = "awaiting-agent-\(message.row.id)"
      self.width = width
      Self.measuringLabel.stringValue = title
      guard let submission else {
        captionHeight = RoutingText.height(Self.measuringLabel, width: width)
        labelFrame = CGRect(x: 0, y: 0, width: width, height: captionHeight)
        buttonFrame = nil
        return
      }
      Self.measuringButton.title = submission.title
      let size = Self.measuringButton.intrinsicContentSize
      let buttonWidth = min(width, ceil(size.width))
      let buttonHeight = max(Theme.Control.target, ceil(size.height))
      let remaining = width - buttonWidth - Theme.Spacing.small
      let stacked = remaining < 120
      let textWidth = stacked ? width : remaining
      let textHeight = RoutingText.height(Self.measuringLabel, width: textWidth)
      captionHeight =
        stacked
        ? textHeight + Theme.Spacing.tiny + buttonHeight : max(textHeight, buttonHeight)
      labelFrame = CGRect(
        x: 0, y: stacked ? 0 : floor((captionHeight - textHeight) / 2),
        width: textWidth, height: textHeight)
      buttonFrame = CGRect(
        x: width - buttonWidth,
        y: stacked ? captionHeight - buttonHeight : floor((captionHeight - buttonHeight) / 2),
        width: buttonWidth, height: buttonHeight)
    }
  }

  /// Where a text cell puts a message's entries, from their sizes: the cell lays its views out
  /// by it, and a row far from view is measured by it with no views.
  struct TranscriptTableTextFrames: Equatable {
    /// Each entry's frame, top to bottom (``TranscriptTableTextMessage/entries``).
    var entries: [CGRect] = []
    /// A user's bubble.
    var bubble: CGRect?
    /// What shows under a prompt's bubble, at the column's trailing edge.
    var belowBubble: CGRect?
    /// A shared session author's avatar, beside their prompt's bubble.
    var avatar: CGRect?
    /// An answer's "Worked for" line.
    var worked: CGRect?
    /// Where the actions' row starts (under the text, or on the "Worked for" line) and ends.
    var actionsTop: CGFloat = 0
    var actionsLineHeight: CGFloat = 0
    var actionsTrailing: CGFloat = 0
    /// The focus ring and linked-message flash share this rectangle in the text column.
    var content: CGRect = .zero
    var height: CGFloat = 0

    /// - Parameters:
    ///   - role: An answer's entries go down the column; a prompt's sit in a bubble that hugs
    ///     them at its trailing edge.
    ///   - gaps: The gap above each entry.
    ///   - sizes: Each entry's size: an answer's as wide as the column, a prompt's as its own.
    ///   - metrics: The column.
    ///   - workedHeight: The "Worked for" line's height, when an answer has one.
    ///   - belowBubbleSize: The size of what shows under a prompt's bubble, if anything does.
    ///   - hasAvatar: A prompt shows its author's avatar beside its bubble.
    ///   - hasFooter: A settled answer reserves space for its actions.
    ///   - awaitingHeight: A pending prompt reserves its caption and actions even off hover.
    init(
      role: TranscriptTableTextMessage.Role, gaps: [CGFloat], sizes: [CGSize],
      metrics: TranscriptTableTextMetrics, workedHeight: CGFloat?,
      belowBubbleSize: CGSize? = nil, hasAvatar: Bool = false, hasFooter: Bool = true,
      awaitingHeight: CGFloat = 0
    ) {
      actionsTrailing = metrics.columnX + metrics.columnWidth
      switch role {
      case .answer:
        stackAnswer(
          gaps: gaps, sizes: sizes, metrics: metrics, workedHeight: workedHeight,
          hasFooter: hasFooter)
      case .user:
        if hasAvatar {
          let size = TranscriptTableAvatarView.size
          avatar = CGRect(x: actionsTrailing - size, y: 0, width: size, height: size)
        }
        stackPrompt(gaps: gaps, sizes: sizes, metrics: metrics, belowBubbleSize: belowBubbleSize)
        if awaitingHeight > 0 {
          actionsTop = content.maxY
          content.size.height += awaitingHeight
          height += awaitingHeight
        }
      }
    }

    private static func gap(_ gaps: [CGFloat], _ index: Int) -> CGFloat {
      gaps.indices.contains(index) ? gaps[index] : 0
    }

    /// An answer's entries down the column, then its footer.
    private mutating func stackAnswer(
      gaps: [CGFloat], sizes: [CGSize], metrics: TranscriptTableTextMetrics,
      workedHeight: CGFloat?, hasFooter: Bool
    ) {
      var bottom: CGFloat = 0
      for (index, size) in sizes.enumerated() {
        bottom += Self.gap(gaps, index)
        entries.append(
          CGRect(x: metrics.columnX, y: bottom, width: size.width, height: size.height))
        bottom += size.height
      }
      // The footer follows the stack's spacing; without "Worked for" it takes no height and
      // the actions hang into the gap below the text.
      if hasFooter { bottom += Theme.Spacing.small }
      if let workedHeight {
        worked = CGRect(
          x: metrics.columnX, y: bottom, width: metrics.columnWidth / 2, height: workedHeight)
        actionsTop = bottom
        actionsLineHeight = workedHeight
        bottom += workedHeight
      } else {
        actionsTop = bottom - Theme.Spacing.small
      }
      content = CGRect(x: metrics.columnX, y: 0, width: metrics.columnWidth, height: bottom)
      height = (bottom + Theme.Spacing.row).rounded(.up)
    }

    /// A prompt's entries in a bubble that hugs them at the column's trailing edge (before the
    /// avatar, if it has one), then what shows under them.
    private mutating func stackPrompt(
      gaps: [CGFloat], sizes: [CGSize], metrics: TranscriptTableTextMetrics,
      belowBubbleSize: CGSize?
    ) {
      let used = sizes.map(\.width).max() ?? 0
      let bubbleWidth = used + 2 * Theme.Spacing.large
      let trailing = actionsTrailing - (avatar == nil ? 0 : TranscriptTableTextMetrics.avatarLane)
      let bubbleX = trailing - bubbleWidth
      var bottom = Theme.Spacing.bubbleVertical
      for (index, size) in sizes.enumerated() {
        bottom += Self.gap(gaps, index)
        entries.append(
          CGRect(
            x: bubbleX + Theme.Spacing.large, y: bottom, width: size.width, height: size.height))
        bottom += size.height
      }
      let bubbleHeight = bottom + Theme.Spacing.bubbleVertical
      bubble = CGRect(x: bubbleX, y: 0, width: bubbleWidth, height: bubbleHeight)
      // The row's stack spaces what follows the bubble and avatar at its trailing edge: a line,
      // then the actions.
      bottom = max(bubbleHeight, avatar?.maxY ?? 0)
      if let belowBubbleSize {
        bottom += Theme.Spacing.extraSmall
        belowBubble = CGRect(
          x: actionsTrailing - belowBubbleSize.width, y: bottom, width: belowBubbleSize.width,
          height: belowBubbleSize.height)
        bottom += belowBubbleSize.height
      }
      actionsTop = bottom
      // Settled prompts let actions hang into the row gap.
      content = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth,
        height: bottom + Theme.Spacing.extraSmall)
      height = (bottom + Theme.Spacing.extraSmall + Theme.Spacing.row).rounded(.up)
    }
  }

  // MARK: - TranscriptTableTextMeasure

  extension TranscriptTableTextCell {
    /// Measures offscreen messages from TextKit runs and individual block and accessory sizes.
    /// A new run’s layout is retained for the first view that displays it.
    /// - Parameters:
    ///   - message: The message.
    ///   - style: The style text cells draw in.
    ///   - width: The table's width.
    ///   - version: The row content version used to size any retained Markdown images.
    ///   - blockHeight: Measures a standalone Markdown block at the proposed width.
    ///   - accessorySize: A part beside the text's size, offered a width, for message
    ///     `rowID`; `nil` measures each in a view of its own.
    /// - Returns: The height; `nil` before the style is known.
    static func measuredHeight(
      of message: TranscriptTableTextMessage, style: TranscriptTableTextStyle, width: CGFloat,
      version: Int = 0,
      blockHeight: (MarkdownBlock, Int, CGFloat) -> CGFloat,
      accessorySize: ((TranscriptTableAccessory, String, CGFloat) -> CGSize)? = nil
    ) -> CGFloat? {
      guard let textStyle = style.style else { return nil }
      let metrics = style.metrics(width: width)
      let isAnswer = message.role == .answer
      let textWidth = message.textWidth(metrics, layoutWidth: style.layoutWidth)
      func measureAccessory(_ accessory: TranscriptTableAccessory) -> CGSize {
        Self.accessorySize(
          accessory, rowID: message.row.id, width: textWidth, style: style, measuring: accessorySize
        )
      }
      let sizes = message.entries.map { entry -> CGSize in
        switch entry {
        case .piece(let piece):
          switch piece.content {
          case .text(let blocks):
            let document = MessageTextBlocksView.document(
              source: MessageTextSource(text: message.markdown, piece: piece.id),
              blocks: blocks, linked: [], math: typesetMath(piece.inlineMath, ramp: textStyle.ramp),
              style: textStyle, links: nil)
            let size = runSize(document, width: textWidth)
            // A prompt's bubble hugs its text, unless a block in it spans the column.
            let hugs = !isAnswer && !document.hasWideBlocks
            return CGSize(
              width: hugs ? min(textWidth, size.usedWidth) : textWidth, height: size.height)
          case .block(let block):
            let equation = TranscriptTableMathView.Equation.cached(block, style: style)
            let height =
              equation?.height(width: textWidth, scroller: NSScroller.preferredScrollerStyle)
              ?? MacMermaidCard.cachedHeight(for: block, style: style, width: textWidth)
              ?? MacPullRequestImage.linkHeight(block, width: textWidth, style: style)
              ?? style.markdownImages.height(
                for: block, key: .init(row: message.row.id, version: version, piece: piece.id),
                width: textWidth, environment: style.environment)
              ?? blockHeight(block, piece.id, textWidth)
            return CGSize(width: textWidth, height: height)
          }
        case .accessory(let accessory):
          let size = measureAccessory(accessory)
          return CGSize(
            width: isAnswer ? textWidth : min(textWidth, size.width), height: size.height)
        case .empty:
          return .zero
        }
      }
      let frames = TranscriptTableTextFrames(
        role: message.role, gaps: message.gaps, sizes: sizes, metrics: metrics,
        workedHeight: isAnswer ? message.decoration.workedFor.map { _ in workedLabelHeight } : nil,
        belowBubbleSize: message.belowBubble.map(measureAccessory),
        hasAvatar: message.avatar != nil,
        awaitingHeight: TranscriptAwaitingPrompt(
          message, style: style, width: metrics.columnWidth)?.height ?? 0)
      return frames.height
    }

    /// A piece's inline math typeset at `ramp`'s size so far, by TeX: from the renderer's
    /// cache, kept where the prewarm reads it too.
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

    private static func accessorySize(
      _ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat,
      style: TranscriptTableTextStyle,
      measuring: ((TranscriptTableAccessory, String, CGFloat) -> CGSize)?
    ) -> CGSize {
      let renderer = TranscriptTableAccessoryRenderer(accessory, style: style, width: width)
      switch (renderer, accessory) {
      case (.fileAttachments, .attachments(let files)):
        return TranscriptTableFileCards.measure(
          files, width: width, previews: style.environment.values?.attachmentPreviews)
      case (.sessionOrigin, _):
        return TranscriptTableSessionOrigin.measure(
          accessory, width: width, environment: style.environment)
      case (.mentions, .mentions(let mentions)):
        return TranscriptTableMentionChips.measure(mentions, width: width)
      default:
        break
      }
      if let measuring { return measuring(accessory, rowID, width) }
      let view = renderer.make(style: style)
      view.show(accessory, rowID: rowID, width: width)
      return view.idealSize
    }

    /// Inline math at `ramp`'s size, as ``MessageTextMarkdownView`` asks for it.
    nonisolated static func mathRequest(_ tex: String, ramp: TypeRamp) -> RichBlockRequest {
      RichBlockRequest(kind: .math(display: false, size: ramp.body), source: tex)
    }

    /// `document`'s size `width` wide: as laid out ahead or drawn, else laid out now.
    static func runSize(_ document: MessageTextDocument, width: CGFloat) -> MessageTextSize {
      if let size = MessageTextSizes.shared.size(document: document.serial, width: width) {
        return size
      }
      let layout = MessageTextPreparedLayout(text: document.text, width: width)
      let size = MessageTextSize.measure(layout.manager, width: width, topInset: document.topInset)
      MessageTextSizes.shared.store(size, document: document.serial, width: width)
      document.offer(layout)
      return size
    }
  }

  // MARK: - TranscriptTableAvatarView

  /// A shared session author's initials in their color, beside their prompt's bubble, as
  /// ``AuthorAvatar`` draws them: 11 pt bold rounded white initials, narrowed to fit, in a
  /// 24 pt circle, with the name as its tooltip and accessibility label.
  final class TranscriptTableAvatarView: NSView {
    /// The circle's size, as the row's avatar.
    static let size: CGFloat = 24
    /// Smallest permitted scale for initials that exceed the circle’s width.
    static let minimumScale: CGFloat = 0.8

    private(set) var initials = ""
    private var color = NSColor.clear

    init() {
      super.init(frame: .zero)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows `author`'s initials in their color.
    func show(author: String) {
      let initials = AuthorAvatar.initials(author)
      let hex = AuthorAvatar.color(for: author)
      let color = NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
      toolTip = author
      setAccessibilityLabel(author)
      guard initials != self.initials || color != self.color else { return }
      self.initials = initials
      self.color = color
      needsDisplay = true
    }

    /// The initials' font at `scale` of their 11 pt size.
    static func font(scale: CGFloat) -> NSFont {
      let size = 11 * scale
      let bold = NSFont.systemFont(ofSize: size, weight: .bold)
      guard let rounded = bold.fontDescriptor.withDesign(.rounded) else { return bold }
      return NSFont(descriptor: rounded, size: size) ?? bold
    }

    /// Scales the initials down to fit before centering them in the circle.
    func drawnInitials() -> NSAttributedString {
      let full = Self.attributed(initials, scale: 1)
      let width = full.size().width
      guard width > bounds.width, width > 0 else { return full }
      return Self.attributed(initials, scale: max(Self.minimumScale, bounds.width / width))
    }

    private static func attributed(_ text: String, scale: CGFloat) -> NSAttributedString {
      NSAttributedString(
        string: text, attributes: [.font: font(scale: scale), .foregroundColor: NSColor.white])
    }

    override func draw(_ dirtyRect: NSRect) {
      color.setFill()
      NSBezierPath(ovalIn: bounds).fill()
      let text = drawnInitials()
      let size = text.size()
      text.draw(
        at: CGPoint(
          x: ((bounds.width - size.width) / 2).rounded(),
          y: ((bounds.height - size.height) / 2).rounded()))
    }
  }
#endif
