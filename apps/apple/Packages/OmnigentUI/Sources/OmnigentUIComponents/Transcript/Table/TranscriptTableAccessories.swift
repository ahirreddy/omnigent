import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#endif

enum TranscriptTableAccessory: Hashable {
  case attachments([Attachment])
  case mentions([UserPrompt.Mention])
  case promptToggle(title: String, collapses: Bool)
  case designSubject(DesignRequest)
  case interrupted, preparing, responding
  case startupDelivery(StartupDelivery)
  case promptState(PromptRunState)
  case unsupported(Activity)
  case origin(sessionID: String)
  case collapsedOrigin(sessionID: String, preview: String)
  var togglesOrigin: Bool {
    switch self {
    case .origin, .collapsedOrigin: true
    default: false
    }
  }
}
#if os(macOS)
  @MainActor protocol TranscriptTableAccessorySurface: NSView {
    var accessory: TranscriptTableAccessory? { get }
    var idealSize: CGSize { get }
    var onToggle: (@MainActor () -> Void)? { get set }
    var sizeChanged: (() -> Void)? { get set }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat)
  }
  final class TranscriptTableAccessoryView: TranscriptTablePieceView<TranscriptClosureContent>,
    TranscriptTableAccessorySurface
  {
    private let env: TranscriptTableEnvironment
    private(set) var accessory: TranscriptTableAccessory?
    private var (rowID, shownWidth) = ("", CGFloat(0))
    var onToggle: (@MainActor () -> Void)?
    init(environment: TranscriptTableEnvironment) {
      env = environment
      super.init(
        rootView: TranscriptClosureContent(width: 0, env: environment) { _, _ in
          NativeSlot(frame: .zero)
        })
    }
    required init?(coder: NSCoder) { nil }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard accessory != self.accessory || rowID != self.rowID || width != shownWidth else {
        return
      }
      (self.accessory, self.rowID, shownWidth) = (accessory, rowID, width)
      let toggle = onToggle
      present(
        TranscriptClosureContent(width: width, env: env) { ctx, _ in
          switch accessory {
          case .attachments(let items): AttachmentStrip(attachments: items).makeView(in: ctx)
          case .mentions(let items): AttachedPathChips(mentions: items).makeView(in: ctx)
          case .promptToggle(let title, let col):
            UserPromptToggle(title: title, collapses: col) { toggle?() }.makeView(in: ctx)
          case .designSubject(let req): DesignRequestSubject(request: req).makeView(in: ctx)
          case .interrupted: InterruptedLabel(rowID: rowID).makeView(in: ctx)
          case .preparing, .responding:
            RespondingLabel(preparing: accessory == .preparing).makeView(in: ctx)
          case .startupDelivery(let out):
            StartupDeliveryLabel(outcome: out, rowID: rowID).makeView(in: ctx)
          case .promptState(let state):
            PromptRunStateLabel(state: state, rowID: rowID).makeView(in: ctx)
          case .unsupported(let act):
            UnsupportedContentView(activity: act, rowID: rowID).makeView(in: ctx)
          case .origin(let sid): SessionOriginHeader(sessionID: sid) { toggle?() }.makeView(in: ctx)
          case .collapsedOrigin(let sid, let prev):
            CollapsedSessionMessage(sessionID: sid, preview: prev) { toggle?() }.makeView(in: ctx)
          }
        })
    }
  }
  enum TranscriptTableAccessoryRenderer: Hashable {
    case hosted, promptToggle, status, responding, fileAttachments, mentions, sessionOrigin
    case annotation
    init(_ accessory: TranscriptTableAccessory, style: TranscriptTableTextStyle, width _: CGFloat) {
      let fixed = style.usesNativeTableGrid && style.environment.values?.legibilityWeight != .bold
      self =
        switch accessory {
        case .promptToggle: .promptToggle
        case .interrupted, .startupDelivery, .promptState: .status
        case .responding, .preparing: .responding
        case .designSubject, .unsupported: .annotation
        case .origin, .collapsedOrigin: fixed ? .sessionOrigin : .hosted
        case .attachments: fixed ? .fileAttachments : .hosted
        case .mentions: fixed ? .mentions : .hosted
        }
    }
    func accepts(_ view: any TranscriptTableAccessorySurface) -> Bool {
      switch self {
      case .annotation: view is MacMessageAnnotation
      case .sessionOrigin: view is TranscriptTableSessionOrigin
      case .mentions: view is TranscriptMentionChips
      case .fileAttachments: view is TranscriptFileCards
      case .hosted: view is TranscriptTableAccessoryView
      case .promptToggle: view is TranscriptTablePromptToggle
      case .status: view is TranscriptTableStatusLabel
      case .responding: view is TranscriptRespondingView
      }
    }
    func make(style: TranscriptTableTextStyle) -> any TranscriptTableAccessorySurface {
      switch self {
      case .annotation: MacMessageAnnotation(style: style)
      case .sessionOrigin: TranscriptTableSessionOrigin(style: style)
      case .mentions: TranscriptMentionChips(style: style)
      case .fileAttachments: TranscriptFileCards(style: style)
      case .hosted: TranscriptTableAccessoryView(environment: style.environment)
      case .promptToggle: TranscriptTablePromptToggle(environment: style.environment)
      case .status: TranscriptTableStatusLabel(environment: style.environment)
      case .responding: TranscriptRespondingView(style: style)
      }
    }
  }
  final class MacMessageAccessory: NativeLayoutView {
    private let (surface, accessory, rowID, rtl): (any TranscriptTableAccessorySurface, TranscriptTableAccessory, String, Bool)
    private var offeredWidth: CGFloat?
    init?(
      _ accessory: TranscriptTableAccessory, rowID: String = "", in ctx: TabCtx, onToggle: (@MainActor () -> Void)? = nil
    ) {
      let style = TranscriptTableEnvironment.styled(ctx, disclosures: .init())
      let renderer = TranscriptTableAccessoryRenderer(accessory, style: style, width: 0)
      guard renderer != .hosted else { return nil }
      (surface, self.accessory, self.rowID, rtl) = (
        renderer.make(style: style), accessory, rowID, ctx.isRightToLeft
      )
      super.init(frame: .zero)
      (surface.onToggle, surface.sizeChanged) = (
        onToggle, { [weak self] in self?.invalidateMeasurement() }
      )
      addSubview(surface)
    }
    required init?(coder: NSCoder) { nil }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      measure(width: limit.width ?? Theme.transcriptWidth)
    }
    override func arrange(in rect: CGRect) {
      let size = measure(width: rect.width)
      surface.place(
        x: rtl ? rect.maxX - size.width : rect.minX, y: rect.minY, width: size.width,
        height: size.height)
    }
    private func measure(width: CGFloat) -> CGSize {
      if offeredWidth != width {
        offeredWidth = width
        surface.show(accessory, rowID: rowID, width: width)
      }
      return surface.idealSize
    }
  }
  extension NSAttributedString {
    fileprivate func accessorySize(width: CGFloat) -> CGSize {
      let rect = boundingRect(
        with: cgSize(max(1, width), .greatestFiniteMagnitude),
        options: [.usesFontLeading, .usesLineFragmentOrigin])
      return cgSize(min(max(0, width), ceil(rect.width)), ceil(rect.height))
    }
  }
  final class TranscriptTablePromptToggle: NSButton, TranscriptTableAccessorySurface {
    private(set) var (accessory, idealSize) = (nil as TranscriptTableAccessory?, CGSize.zero)
    var (onToggle, sizeChanged): ((@MainActor () -> Void)?, (() -> Void)?) = (nil, nil)
    private let env: TranscriptTableEnvironment
    init(environment: TranscriptTableEnvironment) {
      env = environment
      super.init(frame: .zero)
      (isBordered, lineBreakMode) = (false, .byWordWrapping)
      cell?.wraps = true
      setPrimaryAction(target: self, action: #selector(toggle))
    }
    required init?(coder: NSCoder) { nil }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard case .promptToggle(let title, let col) = accessory else { return }
      let ctx = env.values ?? TabCtx()
      let (labelFont, rtl) = (ctx.font(.callout), ctx.layoutDirection == .rightToLeft)
      let dir: NSUserInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
      if self.accessory != accessory || font != labelFont || isEnabled != ctx.isEnabled
        || userInterfaceLayoutDirection != dir
      {
        (self.accessory, font, isEnabled, userInterfaceLayoutDirection, alignment) = (
          accessory, labelFont, ctx.isEnabled, dir, rtl ? .right : .left
        )
        attributedTitle = .styled(
          title, font: labelFont,
          color: isEnabled ? .controlAccentColor : .disabledControlTextColor)
        a11y(label: title)
        identify(col ? nil : "user-prompt-show-more")
      }
      idealSize = attributedTitle.accessorySize(width: width)
    }
    @objc private func toggle() { onToggle?() }
  }
  final class TranscriptTableStatusLabel: TranscriptFlippedView, TranscriptTableAccessorySurface {
    private(set) var (accessory, idealSize) = (nil as TranscriptTableAccessory?, CGSize.zero)
    var (onToggle, sizeChanged): ((@MainActor () -> Void)?, (() -> Void)?) = (nil, nil)
    private let (env, glyph): (TranscriptTableEnvironment, NativeIcon)
    let label = NativeLabel("", secondary: true)
    private var (symbol, symbolWeight) = (nil as TranscriptTableCaptionLabel?, nil as NSFont.Weight?)
    init(environment: TranscriptTableEnvironment) {
      (env, glyph) = (environment, NativeIcon(tintColor: .secondaryLabel))
      super.init(frame: .zero)
      (label.isSelectable, glyph.imageAlignment) = (false, .alignLeft)
      label.configureAccessibility(isElement: false)
      addSubviews([glyph, label])
      configureAccessibility(role: .staticText, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      let ctx = env.values ?? TabCtx()
      guard let info = TranscriptStatusPresentation(accessory, rowID: rowID, locale: ctx.locale)
      else { return }
      let weight: NSFont.Weight =
        ctx.legibilityWeight == .bold ? .semibold : (info.isEmphasized ? .medium : .regular)
      let baseFont = ctx.font(info.isInterrupted ? .callout : .caption1)
      let font =
        info.isEmphasized ? NSFont.systemFont(ofSize: baseFont.pointSize, weight: weight) : baseFont
      if self.accessory != accessory || label.font != font || symbolWeight != weight {
        (label.font, symbolWeight) = (font, weight)
        symbol = TranscriptTableCaptionLabel(symbol: info.symbol, font: font, weight: weight)
        glyph.image = symbol?.image
      }
      let tint = info.tint?.resolve(in: ctx) ?? .secondaryLabelColor
      (glyph.contentTintColor, label.textColor, self.accessory, label.value) = (
        tint, tint, accessory, info.title
      )
      a11y(id: info.identifier, label: info.title)
      guard let symbol else { return }
      let (rtl, interrupted, limit) = (
        ctx.layoutDirection == .rightToLeft, accessory == .interrupted, max(0, width)
      )
      let imageW = symbol.imageFrame.width
      let leading = min(
        max(0, limit - 1),
        (interrupted ? TranscriptTurnStatusColumn.columnWidth : imageW) + Gap.small)
      let imageSpan = min(leading, imageW)
      label.align(rtl ? .right : .left)
      let text = label.attributedStringValue.accessorySize(width: limit - leading)
      let hgt: CGFloat =
        interrupted
        ? max(text.height, symbol.imageFrame.height)
        : ceil(
          max(symbol.height, ceil(font.ascender) + ceil(font.leading - font.descender))
            + text.height - font.lineHeight)
      idealSize = cgSize(leading + text.width, hgt)
      label.frame = label.frame(
        forAlignmentRect: cgRect(
          rtl ? 0 : leading, interrupted ? (hgt - text.height) / 2 : symbol.textTop, text.width,
          text.height))
      glyph.frame = cgRect(
        rtl ? idealSize.width - imageSpan : 0, interrupted ? 0 : symbol.imageFrame.minY, imageSpan,
        interrupted ? hgt : symbol.imageFrame.height)
    }
  }
  final class TranscriptTableSessionOrigin: TranscriptFlippedView, TranscriptTableAccessorySurface {
    private static let font = TranscriptTableCaptionLabel.font
    private static let rightImage = TranscriptTableFoldButton.chevronImage?.withSymbolConfiguration(
      .init(paletteColors: [.secondaryLabelColor]))
    private static let originImage = NativeImage.symbol(
      "arrow.turn.down.right", pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize,
      tint: .secondaryLabel)
    private static let upImage = NativeImage.symbol(
      "chevron.up", pointSize: font.pointSize, weight: .semibold, tint: .secondaryLabel)
    private static let captionAttributes: AttrMap = {
      let para = NSMutableParagraphStyle()
      para.lineBreakMode = .byTruncatingTail
      return [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para]
    }()
    private(set) var (accessory, idealSize) = (nil as TranscriptTableAccessory?, CGSize.zero)
    var (onToggle, sizeChanged): ((@MainActor () -> Void)?, (() -> Void)?) = (nil, nil)
    let (sender, disclosure): (MacPressButton, MacPressButton) = (
      TranscriptLinkButton(), TranscriptLinkButton()
    )
    private let (style, observer): (TranscriptTableTextStyle, TranscriptObservation)
    private var (geometry, rowID, displayed, watchingID) = (
      nil as Geometry?, nil as String?, nil as Content?, nil as String?
    )
    private var (offeredWidth, displayedWidth, displayedStyle) = (CGFloat(0), CGFloat(-1), -1)
    init(style: TranscriptTableTextStyle) {
      (self.style, observer) = (style, TranscriptObservation())
      super.init(frame: .zero)
      for btn in [sender, disclosure] {
        (btn.isBordered, btn.title) = (false, "")
        btn.configureAccessibility(isElement: true)
        btn.cell?.setAccessibilityElement(false)
        addSubview(btn)
      }
      sender.alignment = .left
      sender.cell?.lineBreakMode = .byTruncatingTail
      sender.setPrimaryAction(target: self, action: #selector(open))
      disclosure.setPrimaryAction(target: self, action: #selector(toggle))
      a11y(role: .group)
    }
    required init?(coder: NSCoder) { nil }
    private struct Content: Equatable {
      let (id, detail, name, title): (String, String?, String?, String)
      let (canOpen, enabled, locale): (Bool, Bool, Locale)
      init?(_ accessory: TranscriptTableAccessory?, env: TranscriptTableEnvironment) {
        switch accessory {
        case .origin(let sid): (id, detail) = (sid, nil)
        case .collapsedOrigin(let sid, let prev): (id, detail) = (sid, prev)
        default: return nil
        }
        let (ctx, actions) = (env.values, env.values?.conversationActions)
        (name, locale) = (SessionOrigin.name(actions?.sessionTitle?(id)), ctx?.locale ?? .current)
        title = name.map { "@\($0)" } ?? String(localized: "another session", locale: locale)
        (enabled, canOpen) = (ctx?.isEnabled ?? true, name != nil && actions?.openSession != nil)
      }
    }
    private struct Geometry {
      let (icon, from, sender, preview, arrow, disclosure):
        (CGRect, CGRect, CGRect, CGRect, CGRect, CGRect)
      let size: CGSize
      init(_ content: Content, width: CGFloat) {
        let font = TranscriptTableSessionOrigin.font
        func textW(_ txt: String) -> CGFloat { ceil(AttrStr.styled(txt, font: font).size().width) }
        let middle = content.detail == nil ? Gap.medium : Gap.small
        let img = content.detail == nil ? upImage : TranscriptTableFoldButton.chevronImage
        let (hgt, limit) = (TranscriptTableCaptionLabel.textHeight, max(0, width))
        let (iconW, arrowW) = (originImage?.size.width ?? 0, img?.size.width ?? 0)
        let (nameW, detailW) = (textW(content.title), textW(content.detail ?? ""))
        let (prevGap, prefixW) = (
          content.detail != nil ? Gap.tiny : 0, iconW + 2 * Gap.tiny + textW("From")
        )
        let avail = max(0, width - prefixW - middle - prevGap - arrowW)
        let stacked =
          width < prefixW + middle + arrowW + prevGap + min(nameW, 3 * font.pointSize)
          + min(detailW, 4 * font.pointSize)
        let name =
          stacked
          ? min(nameW, max(0, width - prefixW)) : min(nameW, max(avail / 2, avail - detailW))
        let start = stacked ? 0 : prefixW + name + middle
        let detail = min(detailW, max(0, width - start - prevGap - arrowW))
        func rect(_ lead: CGFloat, _ len: CGFloat, top: CGFloat = 0) -> CGRect {
          cgRect(min(lead, limit), top, max(0, min(len, limit - lead)), hgt)
        }
        (icon, from, sender) = (
          rect(0, iconW), rect(iconW + Gap.tiny, prefixW - iconW - 2 * Gap.tiny),
          rect(prefixW, name)
        )
        let top = stacked ? hgt + Gap.tiny : 0
        (preview, arrow, disclosure) = (
          rect(start, detail, top: top), rect(start + detail + prevGap, arrowW, top: top),
          rect(start, detail + prevGap + arrowW, top: top)
        )
        size = cgSize(max(sender.maxX, arrow.maxX), top + hgt)
      }
    }
    static func measure(_ accessory: TranscriptTableAccessory, width: CGFloat, environment: TranscriptTableEnvironment) -> CGSize {
      Content(accessory, env: environment).map { Geometry($0, width: width).size } ?? .zero
    }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      if self.rowID != rowID || self.accessory != accessory {
        sender.cancelPress()
        disclosure.cancelPress()
      }
      (self.rowID, self.accessory, offeredWidth) = (rowID, accessory, width)
      refresh()
    }
    override func attachmentChanged() {
      watchingID = nil
      observer.reset()
      if isAttachedToWindow { refresh() }
    }
    private func refresh() {
      let id: String
      switch accessory {
      case .origin(let sid), .collapsedOrigin(let sid, _): id = sid
      default: return
      }
      if isAttachedToWindow, watchingID != id {
        watchingID = id
        observer.reset()
      }
      let content = observer.track(
        when: isAttachedToWindow, { Content(accessory, env: style.environment) },
        onChange: { [weak self] in
          guard let self else { return }
          watchingID = nil
          let prev = idealSize
          refresh()
          if prev != idealSize { sizeChanged?() }
        })
      guard let content,
        displayed != content || displayedWidth != offeredWidth || displayedStyle != style.serial
      else { return }
      (displayed, displayedWidth, displayedStyle) = (content, offeredWidth, style.serial)
      let ctx = style.environment.values ?? TabCtx()
      (sender.attributedTitle, sender.isEnabled) = (
        .styled(
          content.title, font: Self.font,
          color: content.canOpen ? Theme.link.resolve(in: ctx) : .secondaryLabelColor),
        content.enabled && content.canOpen
      )
      sender.a11y(
        id: content.canOpen ? "message-origin-open-\(content.id)" : nil,
        label: "From \(content.title)", role: content.canOpen ? .button : .staticText)
      sender.setToolTip(content.canOpen ? content.name.map { "Open \($0)" } : nil)
      let col = content.detail != nil
      disclosure.isEnabled = content.enabled
      disclosure.a11y(
        id: col ? "expand-session-message" : "collapse-session-message",
        label: String(localized: col ? "Show message" : "Collapse message", locale: content.locale))
      disclosure.setAccessibilityValueOptional(content.detail)
      identify(col ? "collapsed-session-message" : "message-origin")
      let geom = Geometry(content, width: offeredWidth)
      (geometry, sender.frame, disclosure.frame, idealSize) = (
        geom, geom.sender, geom.disclosure, geom.size
      )
      setNeedsRedraw()
    }
    override func draw(_ dirtyRect: NSRect) {
      guard let geometry, let displayed else { return }
      func drawSymbol(_ img: NSImage?, in frame: CGRect) {
        guard let img, frame.width > 0 else { return }
        img.draw(
          in: cgRect(frame.minX, frame.midY - img.size.height / 2, frame.width, img.size.height),
          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      }
      drawSymbol(Self.originImage, in: geometry.icon)
      "From".draw(in: geometry.from, withAttributes: Self.captionAttributes)
      displayed.detail?.draw(in: geometry.preview, withAttributes: Self.captionAttributes)
      drawSymbol(displayed.detail == nil ? Self.upImage : Self.rightImage, in: geometry.arrow)
    }
    @objc private func open() {
      guard let id = displayed?.id, let ctx = style.environment.values, ctx.isEnabled,
        ctx.conversationActions.sessionTitle?(id) != nil
      else { return }
      ctx.conversationActions.openSession?(id)
    }
    @objc private func toggle() { if style.environment.values?.isEnabled != false { onToggle?() } }
  }
  final class TranscriptLinkButton: MacPressButton {
    private func activates(_ event: NSEvent) -> Bool {
      guard event.keyCode == 49,
        event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        unsafe window?.firstResponder === self, isEnabled
      else { return false }
      if !event.isARepeat { _ = accessibilityPerformPress() }
      return true
    }
    override func keyDown(with event: NSEvent) {
      if !activates(event) { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      activates(event) || super.performKeyEquivalent(with: event)
    }
  }
#endif
