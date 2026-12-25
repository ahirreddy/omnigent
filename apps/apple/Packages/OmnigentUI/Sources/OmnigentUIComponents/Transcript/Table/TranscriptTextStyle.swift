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

private typealias TextMsg = TranscriptTableTextMessage
private typealias Metrics = TranscriptTableTextMetrics
private typealias Doc = MessageTextDocument
private typealias Ras = MessageTextRaster
private typealias Palette = MessageTextPalette
private typealias Acc = TranscriptTableAccessory
private typealias RasKey = MessageTextRasterKey
private typealias Rasters = MessageTextRasters
private typealias Sizes = MessageTextSizes

@MainActor final class TranscriptNativeTextStyle {
  let (environment, disclosures, streaming):
    (TranscriptTableEnvironment, TranscriptDisclosures, TranscriptTableStreamingText)
  private(set) var (ramp, style, palette) = (
    TypeRamp(body: TypeRamp.defaultBody), nil as MessageTextStyle?, nil as MessageTextPalette?
  )
  private(set) var (layoutDirection, maxWidth, promptCommands) = (
    InterfaceDirection.leftToRight, Theme.transcriptWidth, [] as [SlashCommand]
  )
  private(set) var (canOpenAttachments, bubble, locale, isEnabled) = (
    false, NativeColor.clear, Locale.current, false
  )
  private(set) var (scale, rasterStyle, serial) = (CGFloat(0), nil as MessageTextRasterStyle?, 0)
  #if os(macOS)
    let markdownImages = TranscriptTableImageSizes()
    private(set) var (layoutWidth, usesNativeTableGrid, increasedContrast, controlsEnabled) = (
      LayoutWidth.regular, false, false, true
    )
    var (defersTableFields, spareGrid, surface, liveDocuments, columnCeiling) = (
      false, nil as TranscriptTableGridView?, MessageTextSurface.launchValue, Set<UInt64>(),
      nil as CGFloat?
    )
    private var (previews, textSize, textWeight) = (
      nil as AttachmentPreviews?, nil as InterfaceTextSize?, nil as InterfaceTextWeight?
    )
    private(set) var (labelSize, isLiveResizing) = (TypeRamp.defaultBody, false)
    static let liveResizeSnap: CGFloat = 32
    var codeWrapBinding: NativeValue<Bool> { environment.toolCodeWrapBinding }
  #else
    let images = TranscriptCollectionImageSizes()
    private(set) var (layoutWidth, cli, hasHinge, wrapsCode, drawnNow) = (
      LayoutWidth.compact, nil as TranscriptCollectionCLIStyle?, false, true, 0
    )
    private(set) var (captionFont, captionHeight) = (
      UIFont.preferredFont(forTextStyle: .caption1), CGFloat(0)
    )
    var (setCodeWrap, redraws) = ({ (_: Bool) in }, MessageTextRunRedraws.shared)
    private var (messages, answerColumnWidth) = (
      [:] as [String: (version: Int, content: MessageContent?)], CGFloat.infinity
    )
    var cliMessages = BoundedCache<TranscriptCollectionCLIStyle.Version, TranscriptTableCLIText?>(
      limit: 256)
    static let tallestDrawing: CGFloat = 16_384
    var codeWrapBinding: NativeValue<Bool> {
      NativeValue(get: { self.wrapsCode }, set: { self.setCodeWrap($0) })
    }
  #endif
  init(environment: TranscriptTableEnvironment, disclosures: TranscriptDisclosures = .init()) {
    (self.environment, self.disclosures, streaming) = (
      environment, disclosures, TranscriptTableStreamingText()
    )
  }
  static func typesetMath(_ math: [String], ramp: TypeRamp) -> [String: RenderedRichBlock] {
    var typeset: [String: RenderedRichBlock] = [:]
    for tex in math {
      let req = mathRequest(tex, ramp: ramp)
      if let img = RichBlockRenderer.shared.cached(req) {
        MessageTextTypesetMath.shared.store(img, for: req)
        typeset[tex] = img
      } else if let img = MessageTextTypesetMath.shared.image(for: req) {
        typeset[tex] = img
      }
    }
    return typeset
  }
  static func typesetTask(
    _ math: [String], ramp: TypeRamp, onDone: @escaping @MainActor () -> Void
  ) -> Task<Void, Never>? {
    guard !math.isEmpty else { return nil }
    return Task {
      var typeset = false
      for tex in math {
        let req = mathRequest(tex, ramp: ramp)
        do {
          MessageTextTypesetMath.shared.store(
            try await RichBlockRenderer.shared.render(req), for: req)
          typeset = true
        } catch is CancellationError { return } catch { continue }
      }
      if typeset, !Task.isCancelled { onDone() }
    }
  }
  nonisolated static func mathRequest(_ tex: String, ramp: TypeRamp) -> RichBlockRequest {
    RichBlockRequest(kind: .math(display: false, size: ramp.body), source: tex)
  }
  fileprivate struct CommonInputs {
    let (style, enabled, canOpen, maxW, bubble, ctx):
      (MessageTextStyle, Bool, Bool, CGFloat, NativeColor, TabCtx)
    init(_ ctx: TabCtx, bodySize: CGFloat, compactLeading: Bool, canOpen: Bool) {
      let app = ctx.transcriptAppearance
      var reading = ctx
      reading.typeRamp = TypeRamp(body: bodySize, usesCompactLeading: compactLeading)
      (style, enabled, self.canOpen, maxW, bubble, self.ctx) = (
        MessageTextStyle(environment: reading, code: MessageCodeFont()),
        !app.isCLI && app.outputRendering == .rich, canOpen, app.contentWidth.maxWidth,
        ThemeColor.userBubble.resolve(in: ctx), ctx
      )
    }
  }
  fileprivate func commonStyleChanged(_ next: CommonInputs) -> Bool {
    next.style != style || next.enabled != isEnabled || next.canOpen != canOpenAttachments
      || next.ctx.layoutWidth != layoutWidth || next.ctx.locale != locale
      || next.ctx.layoutDirection != layoutDirection || next.maxW != maxWidth
      || next.bubble != bubble || next.ctx.promptCommands != promptCommands
  }
  fileprivate func applyCommonStyle(_ next: CommonInputs) {
    if next.style != style {
      palette = Palette(next.style)
      makeRasterStyle()
    }
    (style, ramp, isEnabled, canOpenAttachments) = (
      next.style, next.style.ramp, next.enabled, next.canOpen
    )
    (layoutWidth, layoutDirection, locale, maxWidth, bubble, promptCommands) = (
      next.ctx.layoutWidth, next.ctx.layoutDirection, next.ctx.locale, next.maxW, next.bubble,
      next.ctx.promptCommands
    )
    serial += 1
  }
  fileprivate func makeRasterStyle() {
    guard let palette else { return }
    #if os(macOS)
      let stamps =
        surface == .raster ? MessageTextChromeStamps.stamps(for: palette, scale: scale) : nil
      let (codeChrome, tableChrome) = (stamps?.code, stamps?.table)
    #else
      let (codeChrome, tableChrome): (MessageTextChromeStamp?, MessageTextChromeStamp?) = (nil, nil)
    #endif
    rasterStyle = MessageTextRasterStyle(
      codeSurface: palette.codeSurface.cgColor, codeHeader: palette.hover.cgColor,
      separator: palette.separator.cgColor, border: palette.border.cgColor,
      quoteBar: palette.tertiary.cgColor, link: palette.link.cgColor,
      codeRadius: Theme.Radius.large, codeChrome: codeChrome, tableChrome: tableChrome)
  }
}
private func avatarRoundedBoldFont(size: CGFloat) -> NativeFont {
  let bold = NativeFont.systemFont(ofSize: size, weight: .bold)
  return bold.fontDescriptor.withDesign(.rounded).flatMap { NativeFont(descriptor: $0, size: size) }
    ?? bold
}
#if os(macOS)
  extension TranscriptNativeTextStyle {
    @discardableResult func refresh() -> Bool {
      guard let ctx = environment.values else { return false }
      let scopeChanged = markdownImages.refreshScope(ctx)
      let next = CommonInputs(
        ctx, bodySize: CGFloat(ctx.transcriptAppearance.chatFontSize), compactLeading: false,
        canOpen: ctx.isEnabled && ctx.conversationActions.openAttachment != nil)
      let usesGrid = ctx.layoutDirection == .leftToRight && ctx.dynamicTypeSize == .large
      let (contrast, lblSize) = (ctx.colorSchemeContrast == .increased, ctx.typeRamp.body)
      guard
        scopeChanged || ctx.attachmentPreviews !== previews || ctx.isEnabled != controlsEnabled
          || contrast != increasedContrast || usesGrid != usesNativeTableGrid
          || ctx.dynamicTypeSize != textSize || ctx.legibilityWeight != textWeight
          || lblSize != labelSize || commonStyleChanged(next)
      else { return false }
      (previews, controlsEnabled, increasedContrast, usesNativeTableGrid) = (
        ctx.attachmentPreviews, ctx.isEnabled, contrast, usesGrid
      )
      (textSize, textWeight, labelSize) = (ctx.dynamicTypeSize, ctx.legibilityWeight, lblSize)
      applyCommonStyle(next)
      return true
    }
    @discardableResult func setScale(_ scale: CGFloat) -> Bool {
      guard scale > 0, scale != self.scale else { return false }
      self.scale = scale
      makeRasterStyle()
      serial += 1
      return true
    }
    @discardableResult func setLiveResizing(_ resizing: Bool, restyles: Bool = true) -> Bool {
      guard resizing != isLiveResizing else { return false }
      isLiveResizing = resizing
      if restyles { serial += 1 }
      return true
    }
    func metrics(width: CGFloat) -> TranscriptTableTextMetrics {
      isLiveResizing
        ? Metrics(
          width: width, layoutWidth: layoutWidth, maxWidth: maxWidth, snap: Self.liveResizeSnap,
          ceiling: columnCeiling ?? .infinity) : exactMetrics(width: width)
    }
    func exactMetrics(width: CGFloat) -> TranscriptTableTextMetrics {
      Metrics(width: width, layoutWidth: layoutWidth, maxWidth: maxWidth)
    }
    var drawsAhead: Bool { surface == .raster && scale > 0 && rasterStyle != nil }
    func raster(for doc: MessageTextDocument, width: CGFloat) -> MessageTextRaster? {
      guard drawsAhead else { return nil }
      let ras = Rasters.shared.raster(for: RasKey(document: doc.serial, width: width, scale: scale))
      return ras?.overflows == false ? ras : nil
    }
  }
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
      case .live(let view): view.fittingSize(for: width, fillsWidth: fillsWidth)
      case .raster(let view):
        cgSize(
          !fillsWidth && !view.document.hasWideBlocks
            ? min(width, view.raster.size.usedWidth) : width, view.raster.size.height)
      case .block(let view): cgSize(width, view.idealHeight)
      }
    }
    func keeps(_ ras: MessageTextRaster?, width: CGFloat, style: TranscriptTableTextStyle) -> Bool {
      switch self {
      case .raster(let view):
        guard !style.liveDocuments.contains(view.document.serial) else { return false }
        if let ras {
          if ras !== view.raster { view.show(ras) }
          return true
        }
        return style.drawsAhead && !view.isReleased && view.raster.width == width
          && view.raster.scale == style.scale
      case .live(let view):
        return unsafe ras == nil || view.window?.firstResponder === view.textView
          || view.textView.selectedRange().length > 0
      case .block: return true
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
        if view.alphaValue != 1 { view.setOpacity(1) }
        if !view.isStreaming { MessageTextViews.shared.checkIn(view) }
      case .raster(let view): view.deactivate()
      case .block(let view):
        view.sizeChanged = nil
        (view as? TranscriptTableGridView)?.recycle()
      }
    }
  }
  struct TranscriptAwaitingPrompt: Equatable {
    let state: PromptRunState
    let (title, identifier): (String, String)
    let attributedTitle: AttrStr
    let (width, captionHeight): (CGFloat, CGFloat)
    let labelFrame: CGRect
    let buttonFrame: CGRect?
    let submission: Submission?
    struct Submission: Equatable {
      let (title, identifier): (String, String)
      let isEnabled: Bool
      let unavailableReason: String?
      init?(rowID: String, values: TabCtx?) {
        guard let values, let act = values.conversationActions.pendingSubmission?(rowID) else {
          return nil
        }
        (title, identifier, isEnabled, unavailableReason) = (
          act.title(locale: values.locale), "message-submit-now-\(rowID)",
          values.isEnabled && act.isEnabled, act.unavailableReason
        )
      }
    }
    private static let (measuringButton, measuringLabel) = (makeButton(), makeLabel())
    static func makeButton() -> NSButton {
      let btn = NSButton(title: "", target: nil, action: nil)
      configure(btn)
      return btn
    }
    static func configure(_ btn: NSButton) {
      (btn.isBordered, btn.controlSize, btn.bezelStyle) = (true, .small, .rounded)
      btn.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    }
    static func makeLabel() -> NSTextField {
      let lbl = NativeLabel("", secondary: true)
      lbl.align(.right)
      lbl.font = .preferredFont(forTextStyle: .caption1)
      return lbl
    }
    var height: CGFloat { captionHeight + Gap.tiny + Theme.Control.target }
    init?(_ msg: TranscriptTableTextMessage, style: TranscriptTableTextStyle, width: CGFloat) {
      guard msg.row.awaitingAgentSince != nil else { return nil }
      let ctx = style.environment.values ?? TabCtx()
      let resolved = msg.decoration.promptState ?? (msg.row.isQueuedPending ? .queued : .submitted)
      submission = Submission(rowID: msg.row.id, values: style.environment.values)
      (state, title) = (
        resolved,
        MessageActionRow.awaitingCaption(
          state: resolved, locale: ctx.locale, reason: submission?.unavailableReason)
      )
      let attributed = MutAttrStr(
        attributedString: MessageActionRow.awaitingAttributed(
          state: resolved, reason: submission?.unavailableReason, font: ctx.font(.caption1),
          locale: ctx.locale, in: ctx))
      let para = NSMutableParagraphStyle()
      para.alignment = ctx.isRightToLeft ? .left : .right
      attributed.addAttribute(.paragraphStyle, value: para, range: nsRange(0, attributed.length))
      (attributedTitle, identifier, self.width) = (
        attributed, "awaiting-agent-\(msg.row.id)", width
      )
      Self.measuringLabel.attributedStringValue = attributed
      guard let submission else {
        captionHeight = RoutingText.height(Self.measuringLabel, width: width)
        (labelFrame, buttonFrame) = (cgRect(0, 0, width, captionHeight), nil)
        return
      }
      Self.measuringButton.title = submission.title
      let size = Self.measuringButton.intrinsicContentSize
      let (btnW, btnH) = (
        min(width, ceil(size.width)), max(Theme.Control.target, ceil(size.height))
      )
      let rem = width - btnW - Gap.small
      let stacked = rem < 120
      let textW = stacked ? width : rem
      let textH = RoutingText.height(Self.measuringLabel, width: textW)
      captionHeight = stacked ? textH + Gap.tiny + btnH : max(textH, btnH)
      labelFrame = cgRect(0, stacked ? 0 : floor((captionHeight - textH) / 2), textW, textH)
      buttonFrame = cgRect(
        width - btnW, stacked ? captionHeight - btnH : floor((captionHeight - btnH) / 2), btnW, btnH
      )
    }
  }
  struct TranscriptTableTextFrames: Equatable {
    var (entries, bubble, belowBubble, avatar, worked) = (
      [] as [CGRect], nil as CGRect?, nil as CGRect?, nil as CGRect?, nil as CGRect?
    )
    var (actionsTop, actionsLineHeight, actionsTrailing, content, height) = (
      CGFloat(0), CGFloat(0), CGFloat(0), CGRect.zero, CGFloat(0)
    )
    init(
      role: TranscriptTableTextMessage.Role, gaps: [CGFloat], sizes: [CGSize],
      metrics: TranscriptTableTextMetrics,
      workedHeight: CGFloat?, belowBubbleSize: CGSize? = nil, hasAvatar: Bool = false,
      hasFooter: Bool = true, awaitingHeight: CGFloat = 0
    ) {
      actionsTrailing = metrics.columnX + metrics.columnWidth
      func placeEntries(originX: CGFloat, startY: CGFloat) -> CGFloat {
        var bottom = startY
        for (idx, size) in sizes.enumerated() {
          bottom += gaps.indices.contains(idx) ? gaps[idx] : 0
          entries.append(cgRect(originX, bottom, size.width, size.height))
          bottom += size.height
        }
        return bottom
      }
      switch role {
      case .answer:
        var bottom = placeEntries(originX: metrics.columnX, startY: 0)
        if hasFooter { bottom += Gap.small }
        if let workedHeight {
          worked = cgRect(metrics.columnX, bottom, metrics.columnWidth / 2, workedHeight)
          (actionsTop, actionsLineHeight) = (bottom, workedHeight)
          bottom += workedHeight
        } else {
          actionsTop = bottom - Gap.small
        }
        content = cgRect(metrics.columnX, 0, metrics.columnWidth, bottom)
        height = (bottom + Gap.row).rounded(.up)
      case .user:
        if hasAvatar {
          let side = TranscriptAvatarView.size
          avatar = cgRect(actionsTrailing - side, 0, side, side)
        }
        let bubbleW = (sizes.map(\.width).max() ?? 0) + 2 * Gap.large
        let bubbleX = actionsTrailing - (avatar == nil ? 0 : Metrics.avatarLane) - bubbleW
        let bubbleH =
          placeEntries(originX: bubbleX + Gap.large, startY: Gap.bubbleVertical)
          + Gap.bubbleVertical
        bubble = cgRect(bubbleX, 0, bubbleW, bubbleH)
        var bottom = max(bubbleH, avatar?.maxY ?? 0)
        if let below = belowBubbleSize {
          bottom += Gap.extraSmall
          belowBubble = cgRect(actionsTrailing - below.width, bottom, below.width, below.height)
          bottom += below.height
        }
        actionsTop = bottom
        content = cgRect(metrics.columnX, 0, metrics.columnWidth, bottom + Gap.extraSmall)
        height = (bottom + Gap.extraSmall + Gap.row).rounded(.up)
        if awaitingHeight > 0 {
          actionsTop = content.maxY
          content.size.height += awaitingHeight
          height += awaitingHeight
        }
      }
    }
  }
  extension TranscriptTableTextCell {
    static func measuredHeight(
      of msg: TranscriptTableTextMessage, style: TranscriptTableTextStyle, width: CGFloat,
      version: Int = 0,
      blockHeight: (MarkdownBlock, Int, CGFloat) -> CGFloat,
      accessorySize: ((TranscriptTableAccessory, String, CGFloat) -> CGSize)? = nil
    ) -> CGFloat? {
      guard let textStyle = style.style else { return nil }
      let (metrics, isAnswer) = (style.metrics(width: width), msg.role == .answer)
      let textW = msg.textWidth(metrics, layoutWidth: style.layoutWidth)
      func measureAcc(_ acc: Acc) -> CGSize {
        Self.accessorySize(
          acc, rowID: msg.row.id, width: textW, style: style, measuring: accessorySize)
      }
      let sizes = msg.entries.map { entry -> CGSize in
        switch entry {
        case .piece(let piece):
          switch piece.content {
          case .text(let blocks):
            let doc = MessageTextBlocksView.document(
              source: MessageTextSource(text: msg.markdown, piece: piece.id), blocks: blocks,
              linked: [],
              math: TranscriptNativeTextStyle.typesetMath(piece.inlineMath, ramp: textStyle.ramp),
              style: textStyle, links: nil)
            let size = runSize(doc, width: textW)
            return cgSize(
              !isAnswer && !doc.hasWideBlocks ? min(textW, size.usedWidth) : textW, size.height)
          case .block(let blk):
            let hgt =
              TranscriptTableMathView.Equation.cached(blk, style: style)?.height(
                width: textW, scroller: NSScroller.preferredScrollerStyle)
              ?? MacMermaidCard.cachedHeight(for: blk, style: style, width: textW)
              ?? MacPullRequestImage.linkHeight(blk, width: textW, style: style)
              ?? style.markdownImages.height(
                for: blk, key: .init(row: msg.row.id, version: version, piece: piece.id),
                width: textW, environment: style.environment) ?? blockHeight(blk, piece.id, textW)
            return cgSize(textW, hgt)
          }
        case .accessory(let acc):
          let size = measureAcc(acc)
          return cgSize(isAnswer ? textW : min(textW, size.width), size.height)
        case .empty: return .zero
        }
      }
      return TranscriptTableTextFrames(
        role: msg.role, gaps: msg.gaps, sizes: sizes, metrics: metrics,
        workedHeight: isAnswer ? msg.decoration.workedFor.map { _ in workedLabelHeight } : nil,
        belowBubbleSize: msg.belowBubble.map(measureAcc), hasAvatar: msg.avatar != nil,
        awaitingHeight: TranscriptAwaitingPrompt(msg, style: style, width: metrics.columnWidth)?
          .height ?? 0
      ).height
    }
    private static func accessorySize(
      _ acc: Acc, rowID: String, width: CGFloat, style: TranscriptTableTextStyle,
      measuring: ((Acc, String, CGFloat) -> CGSize)?
    ) -> CGSize {
      let renderer = TranscriptTableAccessoryRenderer(acc, style: style, width: width)
      switch (renderer, acc) {
      case (.fileAttachments, .attachments(let files)):
        return TranscriptFileCards.measure(
          files, width: width, previews: style.environment.values?.attachmentPreviews)
      case (.sessionOrigin, _):
        return TranscriptTableSessionOrigin.measure(
          acc, width: width, environment: style.environment)
      case (.mentions, .mentions(let mentions)):
        return TranscriptMentionChips.measure(mentions, width: width)
      default: break
      }
      if let measuring { return measuring(acc, rowID, width) }
      let view = renderer.make(style: style)
      view.show(acc, rowID: rowID, width: width)
      return view.idealSize
    }
    static func runSize(_ doc: MessageTextDocument, width: CGFloat) -> MessageTextSize {
      if let size = Sizes.shared.size(document: doc.serial, width: width) { return size }
      let layout = MessageTextPreparedLayout(text: doc.text, width: width)
      let size = MessageTextSize.measure(layout.manager, width: width, topInset: doc.topInset)
      Sizes.shared.store(size, document: doc.serial, width: width)
      doc.offer(layout)
      return size
    }
  }
  final class TranscriptAvatarView: TranscriptFlippedView {
    static let (size, minimumScale): (CGFloat, CGFloat) = (24, 0.8)
    private(set) var initials = ""
    private var color = NSColor.clear
    override init(frame: CGRect = .zero) {
      super.init(frame: frame)
      configureAccessibility(role: .staticText, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(author: String) {
      let (nextInitials, nextColor) = (
        AuthorAvatar.initials(author), NativeColor(hex: AuthorAvatar.color(for: author))
      )
      setToolTip(author)
      a11y(label: author)
      guard nextInitials != initials || nextColor != color else { return }
      (initials, color) = (nextInitials, nextColor)
      setNeedsRedraw()
    }
    static func font(scale: CGFloat) -> NSFont { avatarRoundedBoldFont(size: 11 * scale) }
    override func draw(_ dirtyRect: NSRect) {
      color.setFill()
      NSBezierPath(ovalIn: bounds).fill()
      func label(_ scale: CGFloat) -> AttrStr {
        .styled(initials, font: Self.font(scale: scale), color: .white)
      }
      let full = label(1)
      let fullW = full.size().width
      let text =
        fullW > bounds.width && fullW > 0
        ? label(max(Self.minimumScale, bounds.width / fullW)) : full
      let size = text.size()
      text.draw(
        at: cgPoint(
          ((bounds.width - size.width) / 2).rounded(), ((bounds.height - size.height) / 2).rounded()
        )
      )
    }
  }
#else
  final class TranscriptAvatarView: UILabel {
    private var author = ""
    override init(frame: CGRect) {
      super.init(frame: frame)
      (font, textAlignment, textColor, adjustsFontSizeToFitWidth, minimumScaleFactor) = (
        avatarRoundedBoldFont(size: 11), .center, .white, true, 0.8
      )
      (baselineAdjustment, clipsToBounds) = (.alignCenters, true)
      setSurface(cornerRadius: frame.height / 2, continuous: false)
      setInteractionEnabled(true)
      configureAccessibility(role: .staticText, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(author: String) {
      guard self.author != author else { return }
      (self.author, text, backgroundColor) = (
        author, AuthorAvatar.initials(author), NativeColor(hex: AuthorAvatar.color(for: author))
      )
      setToolTip(author)
      a11y(label: author)
    }
  }
  extension TranscriptNativeTextStyle {
    @discardableResult func refresh() -> Bool {
      environment.values.map { refresh(from: $0, wrapsCode: wrapsCode) } ?? false
    }
    @discardableResult func refresh(from ctx: TabCtx, wrapsCode: Bool) -> Bool {
      let readerChanged = images.refresh(ctx)
      let traits = UITraitCollection(preferredContentSizeCategory: ctx.dynamicTypeSize.category)
      let pct = UIFontMetrics(forTextStyle: .body).scaledValue(for: 100, compatibleWith: traits)
      let next = CommonInputs(
        ctx, bodySize: CGFloat(ctx.transcriptAppearance.chatFontSize) * pct / 100,
        compactLeading: ctx.hasDeviceHinge, canOpen: ctx.conversationActions.openAttachment != nil)
      let cli = TranscriptCollectionCLIStyle(ctx, bodyScale: pct / 100)
      let capFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      guard
        readerChanged || cli != self.cli || wrapsCode != self.wrapsCode
          || ctx.hasDeviceHinge != hasHinge || capFont.pointSize != captionFont.pointSize
          || commonStyleChanged(next)
      else { return false }
      (self.cli, cliMessages, self.wrapsCode, hasHinge) = (
        cli, BoundedCache(limit: 256), wrapsCode, ctx.hasDeviceHinge
      )
      (captionFont, captionHeight, scale, messages) = (
        capFont, capFont.lineHeight.rounded(.up), next.style.scale, [:]
      )
      applyCommonStyle(next)
      return true
    }
    func metrics(width: CGFloat) -> TranscriptTableTextMetrics {
      Metrics(
        width: width, layoutWidth: layoutWidth, maxWidth: maxWidth, hasHinge: hasHinge,
        isRightToLeft: layoutDirection == .rightToLeft)
    }
    enum MessageContent {
      case single(TextMsg)
      indirect case foldable(preview: TextMsg, full: TextMsg)
      indirect case adaptiveTable(inline: TextMsg, scrolling: TextMsg, minimum: CGFloat)
      func selected(in disclosures: TranscriptDisclosures, columnWidth: CGFloat) -> TextMsg {
        switch self {
        case .single(let msg): msg
        case .adaptiveTable(let inline, let scrolling, let minW):
          minW > columnWidth + 0.5 ? scrolling : inline
        case .foldable(let prev, let full):
          disclosures.madeChoice(prev.row.id) == true ? full : prev
        }
      }
    }
    func message(for row: TranscriptTableRow, version: Int) -> TextMsg? {
      guard isEnabled else { return nil }
      if let known = messages[row.id], known.version == version {
        return known.content?.selected(in: disclosures, columnWidth: answerColumnWidth)
      }
      let made =
        streaming.message(for: row, ramp: ramp, serial: serial)
        ?? TextMsg.make(row, ramp: ramp, commands: promptCommands, awaitingPrompts: true)
      let content = made.flatMap { msg -> MessageContent? in
        if msg.promptFold != nil {
          guard msg.supportsProseEditor,
            let full = TextMsg.make(
              row, ramp: ramp, expandsPrompt: true, commands: promptCommands, awaitingPrompts: true),
            full.supportsProseEditor
          else { return nil }
          return .foldable(preview: msg, full: full)
        }
        if msg.collectionImage != nil { return .single(msg) }
        if msg.row.isStreaming { return msg.supportsProseEditor ? .single(msg) : nil }
        if msg.role == .answer, msg.entries.count == 1,
          let minW = msg.split.inlineTable?.width,
          let split = msg.split.separatingTable(ramp: ramp)
        {
          let scrolling = TextMsg(
            role: .answer, row: msg.row, decoration: msg.decoration, markdown: msg.markdown,
            split: split, entries: split.pieces.map { .piece($0) })
          return .adaptiveTable(inline: msg, scrolling: scrolling, minimum: minW)
        }
        return Self.draws(msg) || msg.messageAccessory != nil || msg.hasTrailingFigures
          ? .single(msg) : nil
      }
      messages[row.id] = (version, content)
      return content?.selected(in: disclosures, columnWidth: answerColumnWidth)
    }
    func keepHosted(_ id: String, version: Int) { messages[id] = (version, nil) }
    static func draws(_ msg: TextMsg) -> Bool {
      (msg.role == .answer || !msg.decoration.showsActions) && msg.supportsPromptStatus
        && msg.promptFold == nil && msg.hasSingleTextBody
    }
    func document(for msg: TextMsg, linked: [URL?] = []) -> Doc? {
      if msg.row.isStreaming, let palette { return streaming.document(for: msg, palette: palette) }
      guard let palette, let run = msg.runs.first, let key = documentKey(for: msg, linked: linked)
      else { return nil }
      let (math, links) = (
        Self.typesetMath(run.inlineMath, ramp: palette.style.ramp),
        environment.values?.workspaceFileLinks
      )
      return MessageTextDocuments.shared.document(for: key) {
        let blocks =
          !linked.isEmpty
          ? links.map { lnk in run.blocks.map { $0.linking(with: lnk) } } ?? run.blocks : run.blocks
        var builder = MessageTextBuilder(palette: palette)
        builder.typesetMath = math
        return builder.document(blocks)
      }
    }
    func documentKey(for msg: TextMsg, linked: [URL?] = []) -> MessageTextDocumentKey? {
      guard let style, let run = msg.runs.first else { return nil }
      return MessageTextDocumentKey(
        text: msg.markdown, piece: run.id, style: style, linked: linked,
        math: Self.typesetMath(run.inlineMath, ramp: style.ramp).keys.sorted(),
        separatesTable: msg.split.separatesTable)
    }
    func isBuilt(_ msg: TextMsg) -> Bool {
      documentKey(for: msg).flatMap { MessageTextDocuments.shared.cached($0) } != nil
    }
    func textWidth(of msg: TextMsg, width: CGFloat) -> CGFloat {
      msg.textWidth(metrics(width: width), layoutWidth: layoutWidth)
    }
    func rasterKey(for doc: Doc, width: CGFloat) -> RasKey {
      RasKey(document: doc.serial, width: width, scale: scale)
    }
    func keptRaster(for doc: Doc, width: CGFloat) -> Ras? {
      scale > 0 ? Rasters.shared.raster(for: rasterKey(for: doc, width: width)) : nil
    }
    func raster(for doc: MessageTextDocument, width: CGFloat) -> MessageTextRaster? {
      guard scale > 0, let rasterStyle else { return nil }
      let key = rasterKey(for: doc, width: width)
      if let kept = Rasters.shared.raster(for: key) { return kept }
      drawnNow += 1
      #if DEBUG
        FrameMonitor.count("text drawn here")
      #endif
      let ras = Ras.make(doc.run, width: width, scale: scale, style: rasterStyle)
      Rasters.shared.store(ras, for: key)
      Sizes.shared.store(ras.size, document: doc.serial, width: width)
      return ras
    }
    func redraw(
      _ doc: Doc, width: CGFloat, at pos: Double, landed: @escaping MessageTextRunRedraws.Landed
    ) -> Bool {
      guard scale > 0, let rasterStyle else { return false }
      redraws.draw(
        doc, as: rasterKey(for: doc, width: width), style: rasterStyle, at: pos, landed: landed)
      return true
    }
    func size(of doc: Doc, width: CGFloat) -> MessageTextSize {
      if let size = Sizes.shared.size(document: doc.serial, width: width) { return size }
      #if DEBUG
        FrameMonitor.count("text laid out here")
      #endif
      let size = MessageTextSize.measure(doc.run, width: width)
      Sizes.shared.store(size, document: doc.serial, width: width)
      return size
    }
    func canDraw(_ doc: Doc, width: CGFloat) -> Bool {
      !(doc.hasWideBlocks && doc.run.needsHorizontalScroll(width: width, wrapsCode: wrapsCode))
        && (Sizes.shared.size(document: doc.serial, width: width)?.height ?? 0) * scale
          <= Self.tallestDrawing
    }
    func runSize(_ size: MessageTextSize, of doc: Doc, role: TextMsg.Role, textWidth: CGFloat)
      -> CGSize
    {
      cgSize(
        role == .user && !doc.hasWideBlocks ? min(textWidth, size.usedWidth) : textWidth,
        size.height
      )
    }
    func frames(of msg: TextMsg, runSize size: CGSize, width: CGFloat)
      -> TranscriptCollectionTextFrames
    {
      TranscriptCollectionTextFrames(
        role: msg.role, runSize: size, metrics: metrics(width: width),
        stripLayout: stripLayout(for: msg, width: width),
        mirrored: layoutDirection == .rightToLeft, hasAvatar: msg.avatar != nil,
        workedHeight: msg.role == .answer && !msg.decoration.showsActions
          ? msg.decoration.workedFor.map { _ in captionHeight } : nil)
    }
    func measuredHeight(of msg: TextMsg, width: CGFloat, draws: Bool = false) -> CGFloat? {
      guard msg.usesDrawingHeight else { return nil }
      let textW = textWidth(of: msg, width: width)
      guard let doc = document(for: msg), canDraw(doc, width: textW) else { return nil }
      let known = Sizes.shared.size(document: doc.serial, width: textW)
      let drawn = known == nil && draws ? raster(for: doc, width: textW)?.size : nil
      let size = known ?? drawn ?? self.size(of: doc, width: textW)
      guard size.height * scale <= Self.tallestDrawing else { return nil }
      return frames(
        of: msg, runSize: runSize(size, of: doc, role: msg.role, textWidth: textW), width: width
      ).height
    }
    var hasPrewarms: Bool { isEnabled && MessageTextRunPrewarm.answers.context != nil }
    func notePrewarms(width: CGFloat) {
      guard isEnabled, let palette, let rasterStyle, scale > 0, width > 0 else { return }
      let metrics = metrics(width: width)
      answerColumnWidth = metrics.columnWidth
      func note(_ prewarm: MessageTextRunPrewarm, width: CGFloat, tables: Bool = false) {
        prewarm.note(
          MessageTextRunPrewarm.Context(
            palette: palette, width: width, scale: scale, raster: rasterStyle,
            wrapsCode: wrapsCode, separatesWideTables: tables))
      }
      note(.answers, width: metrics.columnWidth, tables: true)
      note(.prompts, width: metrics.promptWidth(layoutWidth))
    }
    func promptChanged(_ msg: TextMsg?) -> Bool {
      guard let msg, let fold = msg.promptFold else { return false }
      return (fold == .expanded) != (disclosures.madeChoice(msg.row.id) == true)
    }
  }
  struct TranscriptCollectionTextFrames: Equatable {
    var (run, bubble, avatar, strip, worked, content, height) = (
      CGRect.zero, nil as CGRect?, nil as CGRect?, nil as CGRect?, nil as CGRect?, CGRect.zero,
      CGFloat(0)
    )
    var stripLayout: TranscriptCollectionStripLayout?
    init(
      role: TextMsg.Role, runSize: CGSize, metrics: Metrics,
      stripLayout: TranscriptCollectionStripLayout? = nil, mirrored: Bool = false,
      hasAvatar: Bool = false, workedHeight: CGFloat?
    ) {
      self.stripLayout = stripLayout
      let bottom: CGFloat
      switch role {
      case .answer:
        run = CGRect(origin: cgPoint(metrics.columnX, 0), size: runSize)
        strip = stripLayout?.below(run, mirrored: mirrored)
        var cursor = strip?.maxY ?? run.maxY
        if let workedHeight {
          cursor += Gap.small
          worked = cgRect(metrics.columnX, cursor, metrics.columnWidth, workedHeight)
          cursor += workedHeight
        }
        bottom = cursor
      case .user:
        let innerW = max(runSize.width, stripLayout?.size.width ?? 0)
        let pad = Gap.bubbleHorizontal(hasHinge: metrics.hasHinge)
        let (bubbleW, lane, right) = (
          innerW + 2 * pad, hasAvatar ? Metrics.avatarLane : 0,
          metrics.columnX + metrics.columnWidth
        )
        if hasAvatar {
          let side = lane - Gap.small
          avatar = cgRect(mirrored ? metrics.columnX : right - side, 0, side, side)
        }
        let bubbleX = mirrored ? metrics.columnX + lane : right - lane - bubbleW
        let (lead, gap) = (bubbleX + pad, stripLayout.map { $0.size.height + Gap.small } ?? 0)
        if let stripLayout {
          strip = cgRect(
            lead + (mirrored ? innerW - stripLayout.size.width : 0), Gap.bubbleVertical,
            stripLayout.size.width, stripLayout.size.height)
        }
        run = CGRect(
          origin: cgPoint(
            lead + (mirrored ? innerW - runSize.width : 0), Gap.bubbleVertical + gap),
          size: runSize)
        let bubbleH = runSize.height + gap + 2 * Gap.bubbleVertical
        bubble = cgRect(bubbleX, 0, bubbleW, bubbleH)
        bottom = max(bubbleH, avatar?.maxY ?? 0)
      }
      content = cgRect(metrics.columnX, 0, metrics.columnWidth, bottom)
      height = (bottom + Gap.row).rounded(.up)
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
      if entries.count == (hasStatus ? 2 : 1), case .piece(let piece) = entries[0],
        case .text = piece.content
      {
        return true
      }
      return false
    }
    var messageStatus: Acc? {
      role == .user ? belowBubble : (row.interrupted ? .interrupted : nil)
    }
    var supportsPromptStatus: Bool {
      switch belowBubble {
      case nil, .interrupted, .promptState: true
      case .startupDelivery: !row.interrupted
      default: false
      }
    }
    var promptToggle: (title: String, collapses: Bool)? {
      if case .accessory(.promptToggle(let title, let col)) = entries.last {
        (title, col)
      } else {
        nil
      }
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
      (isEditable, isSelectable, isScrollEnabled, backgroundColor) = (false, true, false, .clear)
      (textContainer.lineFragmentPadding, linkTextAttributes, self.delegate) = (0, [:], delegate)
    }
    func updateTranscript(_ next: Doc, replacing prev: Doc?, appends: Bool) {
      guard prev !== next else { return }
      let sel = selectedRange
      let start =
        appends
        ? prev.map { Doc.unchangedPrefix(of: $0, and: next, upTo: textStorage.length) } ?? 0 : 0
      let tail = nsRange(start, next.text.length - start)
      textStorage.replaceCharacters(
        in: nsRange(start, textStorage.length - start),
        with: next.text.attributedSubstring(from: tail))
      if prev != nil, sel.location != NSNotFound, sel.length > 0 {
        let clamped = min(sel.location, textStorage.length)
        selectedRange = nsRange(clamped, min(sel.length, textStorage.length - clamped))
      }
      let insets = UIEdgeInsets(top: next.topInset, left: 0, bottom: 0, right: 0)
      if insets != textContainerInset { textContainerInset = insets }
    }
  }
  final class TranscriptCollectionLiveProse: UIView, UITextViewDelegate {
    let textView = MessageTextSelectionView(usingTextLayoutManager: true)
    private weak var owner: TranscriptCollectionTextView?
    private var (document, actionFooter, responding) = (
      nil as Doc?, nil as TranscriptCollectionAnswerFooter?, nil as TranscriptRespondingView?
    )
    init(owner: TranscriptCollectionTextView) {
      self.owner = owner
      super.init(frame: .zero)
      textView.configureForTranscript(delegate: self)
      addSubview(textView)
    }
    required init?(coder: NSCoder) { nil }
    func show(
      _ msg: TextMsg, document next: Doc?, width: CGFloat, sameAnswer: Bool, appends: Bool
    ) {
      guard let owner else { return }
      if !sameAnswer { endSelecting() }
      textView.isHidden = msg.isPreparing
      guard let next else {
        endSelecting()
        (document, textView.attributedText, textView.frame) = (nil, nil, .zero)
        layoutFooter(msg, owner: owner, width: width)
        return
      }
      textView.updateTranscript(next, replacing: sameAnswer ? document : nil, appends: appends)
      document = next
      textView.accessibilityIdentifier = msg.role == .answer ? "message-text-\(msg.row.id)" : nil
      textView.accessibilityCustomActions = owner.messageAccessibilityActions()
      let textH = ceil(textView.sizeThatFits(cgSize(width, .greatestFiniteMagnitude)).height)
      textView.frame = cgRect(0, 0, width, textH)
      if msg.role == .user {
        detachView(&responding)
        detachView(&actionFooter)
        (accessibilityElements, frame.size) = (nil, textView.frame.size)
      } else {
        layoutFooter(msg, owner: owner, width: width)
      }
    }
    private func layoutFooter(_ msg: TextMsg, owner: TranscriptCollectionTextView, width: CGFloat) {
      let style = owner.style
      let (footer, hgt): (UIView?, CGFloat)
      if msg.row.isStreaming {
        actionFooter?.sizeChanged = nil
        detachView(&actionFooter)
        let status = mount(&responding) { TranscriptRespondingView(style: style) }
        status.sizeChanged = { [weak self] in self?.owner?.showAgain() }
        status.show(width: width, preparing: msg.isPreparing)
        status.accessibilityCustomActions =
          msg.isPreparing ? owner.messageAccessibilityActions() : nil
        (footer, hgt) = (status, status.lineHeight)
      } else {
        responding?.sizeChanged = nil
        detachView(&responding)
        if msg.decoration.showsActions || msg.decoration.workedFor != nil {
          let actions = mount(&actionFooter) { TranscriptCollectionAnswerFooter(style: style) }
          actions.sizeChanged = { [weak self] in self?.owner?.showAgain() }
          hgt = actions.show(msg.row, decoration: msg.decoration, width: width)
        } else {
          actionFooter?.sizeChanged = nil
          detachView(&actionFooter)
          hgt = 0
        }
        footer = actionFooter
      }
      let col = owner.placeProseFiles(msg, in: self, column: textView.frame)
      let statusH = owner.placeStatus(msg, in: self, column: col)
      if owner.fileCards != nil || owner.messageStatus != nil {
        setAccessibleElements(
          ([textView, owner.fileCards, owner.messageStatus, footer] as [NativeView?]).compactMap {
            $0
          })
      } else if accessibilityElements != nil {
        accessibilityElements = nil
      }
      let footerY = col.maxY + statusH + (hgt > 0 && !msg.isPreparing ? Gap.small : 0)
      footer?.frame = cgRect(0, footerY, width, hgt)
      frame.size = cgSize(width, footerY + hgt)
    }
    func endSelecting() { textView.clearSelection() }
    func textView(
      _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
    ) -> UIAction? {
      owner?.linkPrimaryAction(for: textItem, defaultAction: defaultAction) ?? defaultAction
    }
    func textView(
      _ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      owner?.selectionEditMenu(for: range, in: document?.text, suggestedActions: suggestedActions)
    }
  }
#endif
