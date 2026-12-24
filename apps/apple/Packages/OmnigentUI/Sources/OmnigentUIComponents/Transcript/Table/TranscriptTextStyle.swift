import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TranscriptTableTextStyle = TranscriptNativeTextStyle
#else
  import UIKit
  typealias TranscriptCollectionTextStyle = TranscriptNativeTextStyle
#endif

/// Shared reading style, palette, raster configuration, and measurement caches for transcript rows.
@MainActor
final class TranscriptNativeTextStyle {
  let environment: TranscriptTableEnvironment
  let disclosures: TranscriptDisclosures
  let streaming = TranscriptTableStreamingText()
  private(set) var ramp = TypeRamp(body: TypeRamp.defaultBody)
  private(set) var style: MessageTextStyle?
  private(set) var palette: MessageTextPalette?
  private(set) var layoutWidth: LayoutWidth
  private(set) var layoutDirection = InterfaceDirection.leftToRight
  private(set) var maxWidth = Theme.transcriptWidth
  private(set) var promptCommands: [SlashCommand] = []
  private(set) var canOpenAttachments = false
  private(set) var bubble = NativeColor.clear
  private(set) var isEnabled = false
  private(set) var scale: CGFloat = 0
  private(set) var rasterStyle: MessageTextRasterStyle?
  private(set) var serial = 0

  #if os(macOS)
    let markdownImages = TranscriptTableImageSizes()
    private(set) var usesNativeTableGrid = false
    var defersTableFields = false
    var spareGrid: TranscriptTableGridView?
    private(set) var increasedContrast = false
    private var previews: AttachmentPreviews?
    private(set) var controlsEnabled = true
    private var accessoryLocale: Locale?
    private var textSize: InterfaceTextSize?
    private var textWeight: InterfaceTextWeight?
    private(set) var labelSize = TypeRamp.defaultBody
    var surface = MessageTextSurface.launchValue
    var liveDocuments: Set<UInt64> = []
    private(set) var isLiveResizing = false
    static let liveResizeSnap: CGFloat = 32
    var columnCeiling: CGFloat?
  #else
    let images = TranscriptCollectionImageSizes()
    private(set) var cli: TranscriptCollectionCLIStyle?
    private(set) var hasHinge = false
    private(set) var locale = Locale.current
    private var bubbleColor: NativeColor?
    private(set) var captionFont = UIFont.preferredFont(forTextStyle: .caption1)
    private(set) var captionHeight: CGFloat = 0
    private(set) var wrapsCode = true
    var setCodeWrap: (Bool) -> Void = { _ in }
    private(set) var drawnNow = 0
    var redraws = MessageTextRunRedraws.shared
    private var messages: [String: (version: Int, content: MessageContent?)] = [:]
    private var answerColumnWidth: CGFloat = .infinity
    var cliMessages = BoundedCache<TranscriptCollectionCLIStyle.Version, TranscriptTableCLIText?>(
      limit: 256)
    static let tallestDrawing: CGFloat = 16_384
  #endif

  init(environment: TranscriptTableEnvironment, disclosures: TranscriptDisclosures = .init()) {
    self.environment = environment
    self.disclosures = disclosures
    #if os(macOS)
      layoutWidth = .regular
    #else
      layoutWidth = .compact
    #endif
  }

  var codeWrapBinding: NativeValue<Bool> {
    #if os(macOS)
      environment.toolCodeWrapBinding
    #else
      NativeValue(get: { self.wrapsCode }, set: { self.setCodeWrap($0) })
    #endif
  }

  /// Inline math typeset so far at `ramp`'s size, bridging the renderer and prewarm caches.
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

  nonisolated static func mathRequest(_ tex: String, ramp: TypeRamp) -> RichBlockRequest {
    RichBlockRequest(kind: .math(display: false, size: ramp.body), source: tex)
  }

  fileprivate func makeRasterStyle() {
    guard let palette else { return }
    #if os(macOS)
      let stamps =
        surface == .raster
        ? MessageTextChromeStamps.stamps(for: palette, scale: scale)
        : MessageTextChromeStamps.Stamps()
      let (codeChrome, tableChrome) = (stamps.code, stamps.table)
    #else
      let codeChrome: MessageTextChromeStamp? = nil
      let tableChrome: MessageTextChromeStamp? = nil
    #endif
    rasterStyle = MessageTextRasterStyle(
      codeSurface: palette.codeSurface.cgColor, codeHeader: palette.hover.cgColor,
      separator: palette.separator.cgColor, border: palette.border.cgColor,
      quoteBar: palette.tertiary.cgColor, link: palette.link.cgColor,
      codeRadius: Theme.Radius.large, codeChrome: codeChrome, tableChrome: tableChrome)
  }
}

// MARK: - macOS Table Style & Frames

#if os(macOS)
  extension TranscriptNativeTextStyle {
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
          || maxWidth != self.maxWidth || bubble != self.bubble || labelSize != self.labelSize
          || values.promptCommands != promptCommands
      else { return false }
      if style != self.style {
        palette = MessageTextPalette(style)
        makeRasterStyle()
      }
      self.style = style
      ramp = style.ramp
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

    @discardableResult
    func setScale(_ scale: CGFloat) -> Bool {
      guard scale > 0, scale != self.scale else { return false }
      self.scale = scale
      makeRasterStyle()
      serial += 1
      return true
    }

    @discardableResult
    func setLiveResizing(_ resizing: Bool, restyles: Bool = true) -> Bool {
      guard resizing != isLiveResizing else { return false }
      isLiveResizing = resizing
      if restyles { serial += 1 }
      return true
    }

    func metrics(width: CGFloat) -> TranscriptTableTextMetrics {
      guard isLiveResizing else { return exactMetrics(width: width) }
      return TranscriptTableTextMetrics(
        width: width, layoutWidth: layoutWidth, maxWidth: maxWidth, snap: Self.liveResizeSnap,
        ceiling: columnCeiling ?? .infinity)
    }

    func exactMetrics(width: CGFloat) -> TranscriptTableTextMetrics {
      TranscriptTableTextMetrics(width: width, layoutWidth: layoutWidth, maxWidth: maxWidth)
    }

    var drawsAhead: Bool { surface == .raster && scale > 0 && rasterStyle != nil }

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

    var document: MessageTextDocument? {
      switch self {
      case .live(let view): view.document
      case .raster(let view): view.document
      case .block: nil
      }
    }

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

    func setOpenURL(_ openURL: (@MainActor (URL) -> Void)?) {
      switch self {
      case .live(let view): view.openURL = openURL
      case .raster(let view): view.openURL = openURL
      case .block: break
      }
    }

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
    private static let measuringLabel = makeLabel()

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

    static func makeLabel() -> NSTextField {
      let label = NSTextField(wrappingLabelWithString: "")
      label.alignment = .right
      label.font = .preferredFont(forTextStyle: .caption1)
      label.textColor = .secondaryLabelColor
      return label
    }

    var height: CGFloat { captionHeight + Theme.Spacing.tiny + Theme.Control.target }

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
        stacked ? textHeight + Theme.Spacing.tiny + buttonHeight : max(textHeight, buttonHeight)
      labelFrame = CGRect(
        x: 0, y: stacked ? 0 : floor((captionHeight - textHeight) / 2),
        width: textWidth, height: textHeight)
      buttonFrame = CGRect(
        x: width - buttonWidth,
        y: stacked ? captionHeight - buttonHeight : floor((captionHeight - buttonHeight) / 2),
        width: buttonWidth, height: buttonHeight)
    }
  }

  /// Frame geometry for a macOS text cell's entries, bubble, avatar, and footer.
  struct TranscriptTableTextFrames: Equatable {
    var entries: [CGRect] = []
    var bubble: CGRect?
    var belowBubble: CGRect?
    var avatar: CGRect?
    var worked: CGRect?
    var actionsTop: CGFloat = 0
    var actionsLineHeight: CGFloat = 0
    var actionsTrailing: CGFloat = 0
    var content: CGRect = .zero
    var height: CGFloat = 0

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
      bottom = max(bubbleHeight, avatar?.maxY ?? 0)
      if let belowBubbleSize {
        bottom += Theme.Spacing.extraSmall
        belowBubble = CGRect(
          x: actionsTrailing - belowBubbleSize.width, y: bottom, width: belowBubbleSize.width,
          height: belowBubbleSize.height)
        bottom += belowBubbleSize.height
      }
      actionsTop = bottom
      content = CGRect(
        x: metrics.columnX, y: 0, width: metrics.columnWidth,
        height: bottom + Theme.Spacing.extraSmall)
      height = (bottom + Theme.Spacing.extraSmall + Theme.Spacing.row).rounded(.up)
    }
  }

  extension TranscriptTableTextCell {
    /// Measures offscreen messages from TextKit runs and individual block and accessory sizes.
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

    static func typesetMath(_ math: [String], ramp: TypeRamp) -> [String: RenderedRichBlock] {
      TranscriptNativeTextStyle.typesetMath(math, ramp: ramp)
    }

    nonisolated static func mathRequest(_ tex: String, ramp: TypeRamp) -> RichBlockRequest {
      TranscriptNativeTextStyle.mathRequest(tex, ramp: ramp)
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

  /// Shared-session author avatar circle with scaled bold rounded initials.
  final class TranscriptTableAvatarView: TranscriptFlippedView {
    static let size: CGFloat = 24
    static let minimumScale: CGFloat = 0.8

    private(set) var initials = ""
    private var color = NSColor.clear

    init() {
      super.init(frame: .zero)
      configureAccessibility(role: .staticText, isElement: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(author: String) {
      let initials = AuthorAvatar.initials(author)
      let color = NativeColor(hex: AuthorAvatar.color(for: author))
      setToolTip(author)
      configureAccessibility(label: author)
      guard initials != self.initials || color != self.color else { return }
      self.initials = initials
      self.color = color
      setNeedsRedraw()
    }

    static func font(scale: CGFloat) -> NSFont {
      let size = 11 * scale
      let bold = NSFont.systemFont(ofSize: size, weight: .bold)
      guard let rounded = bold.fontDescriptor.withDesign(.rounded) else { return bold }
      return NSFont(descriptor: rounded, size: size) ?? bold
    }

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
#else

  // MARK: - iOS Collection Style, Frames, Live Prose & Status

  extension TranscriptNativeTextStyle {
    func unwrapCode() { setCodeWrap(false) }

    @discardableResult
    func refresh() -> Bool {
      guard let values = environment.values else { return false }
      return refresh(from: values, wrapsCode: wrapsCode)
    }

    @discardableResult
    func refresh(from values: NativeViewContext, wrapsCode: Bool) -> Bool {
      let readerChanged = images.refresh(values)
      let appearance = values.transcriptAppearance
      let traits = UITraitCollection(preferredContentSizeCategory: values.dynamicTypeSize.category)
      let percent = UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits)
      var reading = values
      reading.typeRamp = TypeRamp(
        body: CGFloat(appearance.chatFontSize) * percent / 100,
        usesCompactLeading: values.hasDeviceHinge)
      let style = MessageTextStyle(environment: reading, code: MessageCodeFont())
      let isEnabled = !appearance.isCLI && appearance.outputRendering == .rich
      let cli = TranscriptCollectionCLIStyle(values, bodyScale: percent / 100)
      let maxWidth = appearance.contentWidth.maxWidth
      let bubbleColor = ThemeColor.userBubble.resolve(in: values)
      let captionFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      guard
        readerChanged || style != self.style || cli != self.cli || isEnabled != self.isEnabled
          || wrapsCode != self.wrapsCode || values.layoutWidth != layoutWidth
          || values.hasDeviceHinge != hasHinge || values.layoutDirection != layoutDirection
          || values.locale != locale || maxWidth != self.maxWidth
          || bubbleColor != self.bubbleColor || values.promptCommands != promptCommands
          || (values.conversationActions.openAttachment != nil) != canOpenAttachments
          || captionFont.pointSize != self.captionFont.pointSize
      else { return false }
      if style != self.style {
        palette = MessageTextPalette(style)
        makeRasterStyle()
      }
      self.cli = cli
      cliMessages = BoundedCache(limit: 256)
      self.style = style
      ramp = style.ramp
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

    func metrics(width: CGFloat) -> TranscriptTableTextMetrics {
      TranscriptTableTextMetrics(
        width: width, layoutWidth: layoutWidth, maxWidth: maxWidth, hasHinge: hasHinge,
        isRightToLeft: layoutDirection == .rightToLeft)
    }

    /// Cache both states once so expanding a prompt never switches to a collapsed hosted row.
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

    func keepHosted(_ id: String, version: Int) { messages[id] = (version, nil) }

    static func draws(_ message: TranscriptTableTextMessage) -> Bool {
      (message.role == .answer || !message.decoration.showsActions)
        && message.supportsPromptStatus && message.promptFold == nil && message.hasSingleTextBody
    }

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

    func documentKey(for message: TranscriptTableTextMessage, linked: [URL?] = [])
      -> MessageTextDocumentKey?
    {
      guard let style, let run = message.runs.first else { return nil }
      let math = Self.typesetMath(run.inlineMath, ramp: style.ramp)
      return MessageTextDocumentKey(
        text: message.markdown, piece: run.id, style: style, linked: linked,
        math: math.keys.sorted(), separatesTable: message.split.separatesTable)
    }

    func isBuilt(_ message: TranscriptTableTextMessage) -> Bool {
      documentKey(for: message).flatMap { MessageTextDocuments.shared.cached($0) } != nil
    }

    func textWidth(of message: TranscriptTableTextMessage, width: CGFloat) -> CGFloat {
      message.textWidth(metrics(width: width), layoutWidth: layoutWidth)
    }

    func rasterKey(for document: MessageTextDocument, width: CGFloat) -> MessageTextRasterKey {
      MessageTextRasterKey(document: document.serial, width: width, scale: scale)
    }

    func keptRaster(for document: MessageTextDocument, width: CGFloat) -> MessageTextRaster? {
      scale > 0 ? MessageTextRasters.shared.raster(for: rasterKey(for: document, width: width)) : nil
    }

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

    func canDraw(_ document: MessageTextDocument, width: CGFloat) -> Bool {
      if document.hasWideBlocks
        && document.run.needsHorizontalScroll(width: width, wrapsCode: wrapsCode)
      {
        return false
      }
      let size = MessageTextSizes.shared.size(document: document.serial, width: width)
      return (size?.height ?? 0) * scale <= Self.tallestDrawing
    }

    func runSize(
      _ size: MessageTextSize, of document: MessageTextDocument,
      role: TranscriptTableTextMessage.Role, textWidth: CGFloat
    ) -> CGSize {
      let hugs = role == .user && !document.hasWideBlocks
      return CGSize(width: hugs ? min(textWidth, size.usedWidth) : textWidth, height: size.height)
    }

    func frames(of message: TranscriptTableTextMessage, runSize size: CGSize, width: CGFloat)
      -> TranscriptCollectionTextFrames
    {
      TranscriptCollectionTextFrames(
        role: message.role, runSize: size, metrics: metrics(width: width),
        stripLayout: stripLayout(for: message, width: width),
        mirrored: layoutDirection == .rightToLeft, hasAvatar: message.avatar != nil,
        workedHeight: message.role == .answer && !message.decoration.showsActions
          ? message.decoration.workedFor.map { _ in captionHeight } : nil)
    }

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

    var hasPrewarms: Bool { isEnabled && MessageTextRunPrewarm.answers.context != nil }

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

  /// Frame geometry for an iOS collection text cell.
  struct TranscriptCollectionTextFrames: Equatable {
    var run: CGRect = .zero
    var bubble: CGRect?
    var avatar: CGRect?
    var strip: CGRect?
    var stripLayout: TranscriptCollectionStripLayout?
    var worked: CGRect?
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

  extension TranscriptTableTextMessage {
    var usesProseEditor: Bool {
      promptFold != nil || row.isStreaming
        || (role == .answer && decoration.showsActions && supportsProseEditor)
    }
    var isPreparing: Bool { row.isStreaming && row.text.isEmpty }

    var supportsProseEditor: Bool {
      if isPreparing { return true }
      guard role == .user ? supportsPromptFold : (hasSingleTextBody || messageAccessory != nil),
        split.cited.isEmpty, runs.count == 1, let run = runs.first, run.inlineMath.isEmpty
      else { return false }
      return run.blocks.allSatisfy(\.isTranscriptProse)
    }

    var hasSingleTextBody: Bool {
      let hasStatus = role == .answer && (row.isStreaming || row.interrupted)
      guard entries.count == (hasStatus ? 2 : 1),
        case .piece(let piece) = entries[0], case .text = piece.content
      else { return false }
      return true
    }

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

    var promptToggle: (title: String, collapses: Bool)? {
      guard case .accessory(.promptToggle(let title, let collapses)) = entries.last else {
        return nil
      }
      return (title, collapses)
    }

    var supportsPromptFold: Bool {
      guard promptFold != nil, promptToggle != nil, supportsPromptStatus, !decoration.showsActions
      else { return false }
      if entries.count == 2, case .piece(let piece) = entries.first, case .text = piece.content {
        return true
      }
      return messageAccessory != nil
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

  /// Selectable TextKit surface for live replies, their final action rows and long prompts.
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
        accessibilityElements = ([textView, owner.fileCards, owner.messageStatus, footer] as [UIView?])
          .compactMap { $0 }
      } else if accessibilityElements != nil {
        accessibilityElements = nil
      }
      let footerY =
        column.maxY + statusHeight + (height > 0 && !message.isPreparing ? Theme.Spacing.small : 0)
      footer?.frame = CGRect(x: 0, y: footerY, width: width, height: height)
      frame.size = CGSize(width: width, height: footerY + height)
    }

    func endSelecting() {
      textView.selectedRange = NSRange(location: 0, length: 0)
      if textView.isFirstResponder { textView.resignFirstResponder() }
    }

    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      guard case .link(let url) = textItem.content else { return defaultAction }
      return UIAction { [weak self] _ in self?.owner?.openLink(url) }
    }

    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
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

  /// Static status line below a prompt bubble or answer text.
  final class TranscriptCollectionMessageStatus: UIView {
    private let image = NativeIcon()
    private let label = NativeLabel("", secondary: true)

    init() {
      super.init(frame: .zero)
      configureAccessibility(role: .staticText, isElement: true)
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
      label.value = String(localized: title)
      accessibilityLabel = label.value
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
      label.align(rtl ? .right : .left)
      label.frame = CGRect(x: rtl ? 0 : reserved, y: 0, width: textWidth, height: height)
    }
  }

  extension TranscriptCollectionTextView {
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
