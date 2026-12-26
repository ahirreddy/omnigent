import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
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
    if case .origin = self { true } else if case .collapsedOrigin = self { true } else { false }
  }
}
final class TranscriptStatusLabel: TranscriptFlippedView {
  private let glyph = NativeIcon(tintColor: .secondaryLabel)
  let label = NativeLabel("", secondary: true)
  #if os(macOS)
    private(set) var (accessory, idealSize) = (nil as TranscriptTableAccessory?, CGSize.zero)
    var (onToggle, sizeChanged): ((@MainActor () -> Void)?, (() -> Void)?) = (nil, nil)
    private let env: TrEnv
    private var (symbol, symbolWeight) = (nil as TranscriptTableCaptionLabel?, nil as NSFont.Weight?)
    init(environment: TrEnv) {
      env = environment
      super.init(frame: .zero)
      (label.isSelectable, glyph.imageAlignment) = (false, .alignLeft)
      configure()
    }
  #else
    override init(frame: CGRect) {
      super.init(frame: frame)
      configure()
    }
  #endif
  required init?(coder: NSCoder) { nil }
  private func configure() {
    label.configureAccessibility(isElement: false)
    addSubviews([glyph, label])
    configureAccessibility(role: .staticText, isElement: true)
  }
  private func apply(
    _ info: TranscriptStatusPresentation, baseFont: NativeFont, in ctx: TabCtx
  ) -> (font: NativeFont, weight: NativeFontWeight) {
    let weight: NativeFontWeight = ctx.legibilityWeight == .bold ? .semibold : (info.isEmphasized ? .medium : .regular)
    let font = info.isEmphasized || ctx.legibilityWeight == .bold
      ? NativeFont.systemFont(ofSize: baseFont.pointSize, weight: weight) : baseFont
    let tint = info.tint?.resolve(in: ctx) ?? .secondaryLabel
    (label.textColor, label.value) = (tint, info.title)
    label.align(alignRTL(ctx.isRightToLeft))
    glyph.setIconTint(tint)
    a11y(id: info.identifier, label: info.title)
    return (font, weight)
  }
  #if os(macOS)
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      let ctx = env.values ?? TabCtx()
      guard let info = TranscriptStatusPresentation(accessory, rowID: rowID, locale: ctx.locale) else { return }
      let applied = apply(info, baseFont: ctx.font(info.isInterrupted ? .callout : .caption1), in: ctx)
      if self.accessory != accessory || label.font != applied.font || symbolWeight != applied.weight {
        (label.font, symbolWeight) = (applied.font, applied.weight)
        symbol = TranscriptTableCaptionLabel(symbol: info.symbol, font: applied.font, weight: applied.weight)
        glyph.image = symbol?.image
      }
      self.accessory = accessory
      guard let symbol else { return }
      let (rtl, interrupted, limit) = (ctx.isRightToLeft, accessory == .interrupted, max(0, width))
      let imageW = symbol.imageFrame.width
      let leading = min(max(0, limit - 1), (interrupted ? TranscriptTurnStatusColumn.columnWidth : imageW) + Gap.small)
      let imageSpan = min(leading, imageW)
      let text = label.attributedStringValue.accessorySize(width: limit - leading)
      let hgt: CGFloat = interrupted
        ? max(text.height, symbol.imageFrame.height)
        : ceil(max(symbol.height, ceil(applied.font.ascender) + ceil(applied.font.leading - applied.font.descender)) + text.height - applied.font.lineHeight)
      idealSize = cgSize(leading + text.width, hgt)
      label.frame = label.frame(
        forAlignmentRect: cgRect(rtl ? 0 : leading, interrupted ? (hgt - text.height) / 2 : symbol.textTop, text.width, text.height))
      glyph.frame = cgRect(
        rtl ? idealSize.width - imageSpan : 0, interrupted ? 0 : symbol.imageFrame.minY,
        imageSpan, interrupted ? hgt : symbol.imageFrame.height)
    }
  #else
    func show(_ acc: TranscriptTableAccessory, message msg: TrMsg, style: TranscriptCollectionTextStyle, column: CGRect) {
      guard let info = TranscriptStatusPresentation(acc, rowID: msg.row.id, locale: style.locale) else { return }
      let ctx = style.environment.values ?? TabCtx()
      let applied = apply(info, baseFont: info.isInterrupted ? RoutingText.font(style) : style.captionFont, in: ctx)
      label.font = applied.font
      glyph.image = UIImage(systemName: info.symbol, withConfiguration: UIImage.SymbolConfiguration(font: applied.font))
      let (prompt, interrupted, rtl) = (msg.role == .user, info.isInterrupted, style.layoutDirection == .rightToLeft)
      let size = glyph.image?.size ?? .zero
      let indent = TranscriptTurnStatusColumn(originX: 0, width: column.width, glyphWidth: size.width, rightToLeft: rtl)
      let reserved = interrupted ? column.width - indent.captionWidth : min(column.width, ceil(size.width) + Gap.small)
      let avail = column.width - reserved
      let measured = label.sizeThatFits(cgSize(max(1, avail), .greatestFiniteMagnitude))
      let (textW, hgt) = (min(avail, ceil(measured.width)), ceil(max(size.height, measured.height)))
      let wid = reserved + textW
      frame = cgRect((prompt ? rtl : !rtl) ? column.minX : column.maxX - wid, column.maxY + (prompt ? Gap.extraSmall : Gap.small), wid, hgt)
      glyph.frame = CGRect.rtl(leading: 0, top: 0, width: interrupted ? indent.glyphWidth : min(size.width, wid), height: hgt, in: wid, rtl: rtl)
      label.frame = CGRect.rtl(leading: reserved, top: 0, width: textW, height: hgt, in: wid, rtl: rtl)
    }
  #endif
}
#if os(macOS)
  extension TranscriptStatusLabel: TranscriptTableAccessorySurface {}
  @MainActor protocol TranscriptTableAccessorySurface: NSView {
    var accessory: TranscriptTableAccessory? { get }
    var idealSize: CGSize { get }
    var onToggle: (@MainActor () -> Void)? { get set }
    var sizeChanged: (() -> Void)? { get set }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat)
  }
  final class TranscriptTableAccessoryView: TranscriptTablePieceView<TranscriptClosureContent>, TranscriptTableAccessorySurface {
    private let env: TrEnv
    private(set) var accessory: TranscriptTableAccessory?
    private var (rowID, shownWidth) = ("", CGFloat(0))
    var onToggle: (@MainActor () -> Void)?
    init(environment: TrEnv) {
      env = environment
      super.init(rootView: TranscriptClosureContent(width: 0, env: environment) { _, _ in NativeSlot(frame: .zero) })
    }
    required init?(coder: NSCoder) { nil }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard accessory != self.accessory || rowID != self.rowID || width != shownWidth else { return }
      (self.accessory, self.rowID, shownWidth) = (accessory, rowID, width)
      let toggle: @MainActor () -> Void = { [weak self] in self?.onToggle?() }
      present(
        TranscriptClosureContent(width: width, env: env) { ctx, _ in
          switch accessory {
          case .attachments(let items): AttachmentStrip(attachments: items).makeView(in: ctx)
          case .mentions(let items): AttachedPathChips(mentions: items).makeView(in: ctx)
          case .promptToggle(let title, let col): UserPromptToggle(title: title, collapses: col, toggle: toggle).makeView(in: ctx)
          case .designSubject(let req): DesignRequestSubject(request: req).makeView(in: ctx)
          case .interrupted: InterruptedLabel(rowID: rowID).makeView(in: ctx)
          case .preparing, .responding: RespondingLabel(preparing: accessory == .preparing).makeView(in: ctx)
          case .startupDelivery(let out): StartupDeliveryLabel(outcome: out, rowID: rowID).makeView(in: ctx)
          case .promptState(let state): PromptRunStateLabel(state: state, rowID: rowID).makeView(in: ctx)
          case .unsupported(let act): UnsupportedContentView(activity: act, rowID: rowID).makeView(in: ctx)
          case .origin(let sid): SessionOriginHeader(sessionID: sid, collapse: toggle).makeView(in: ctx)
          case .collapsedOrigin(let sid, let prev): CollapsedSessionMessage(sessionID: sid, preview: prev, expand: toggle).makeView(in: ctx)
          }
        })
    }
  }
  enum TranscriptTableAccessoryRenderer: Hashable {
    case hosted, promptToggle, status, responding, fileAttachments, mentions
    init(_ accessory: TranscriptTableAccessory, style: TranscriptTableTextStyle) {
      let fixed = style.usesNativeTableGrid && style.environment.values?.legibilityWeight != .bold
      self =
        switch accessory {
        case .promptToggle: .promptToggle
        case .interrupted, .startupDelivery, .promptState: .status
        case .responding, .preparing: .responding
        case .attachments where fixed: .fileAttachments
        case .mentions where fixed: .mentions
        default: .hosted
        }
    }
    func accepts(_ view: any TranscriptTableAccessorySurface) -> Bool {
      switch self {
      case .mentions: view is TranscriptMentionChips
      case .fileAttachments: view is TranscriptFileCards
      case .hosted: view is TranscriptTableAccessoryView
      case .promptToggle: view is TranscriptTablePromptToggle
      case .status: view is TranscriptStatusLabel
      case .responding: view is TranscriptRespondingView
      }
    }
    func make(style: TranscriptTableTextStyle) -> any TranscriptTableAccessorySurface {
      switch self {
      case .mentions: TranscriptMentionChips(style: style)
      case .fileAttachments: TranscriptFileCards(style: style)
      case .hosted: TranscriptTableAccessoryView(environment: style.environment)
      case .promptToggle: TranscriptTablePromptToggle(environment: style.environment)
      case .status: TranscriptStatusLabel(environment: style.environment)
      case .responding: TranscriptRespondingView(style: style)
      }
    }
  }
  extension AttrStr {
    fileprivate func accessorySize(width: CGFloat) -> CGSize {
      let rect = boundingRect(with: cgSize(max(1, width), .greatestFiniteMagnitude), options: [.usesFontLeading, .usesLineFragmentOrigin])
      return cgSize(min(max(0, width), ceil(rect.width)), ceil(rect.height))
    }
  }
  final class TranscriptTablePromptToggle: NSButton, TranscriptTableAccessorySurface {
    private(set) var (accessory, idealSize) = (nil as TranscriptTableAccessory?, CGSize.zero)
    var (onToggle, sizeChanged): ((@MainActor () -> Void)?, (() -> Void)?) = (nil, nil)
    private let env: TrEnv
    init(environment: TrEnv) {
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
      let (labelFont, rtl) = (ctx.font(.callout), ctx.isRightToLeft)
      let dir: NSUserInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
      if self.accessory != accessory || font != labelFont || isEnabled != ctx.isEnabled || userInterfaceLayoutDirection != dir {
        (self.accessory, font, isEnabled, userInterfaceLayoutDirection, alignment) = (
          accessory, labelFont, ctx.isEnabled, dir, alignRTL(rtl)
        )
        attributedTitle = .styled(title, font: labelFont, color: isEnabled ? .controlAccentColor : .disabledControlTextColor)
        a11y(label: title)
        identify(col ? nil : "user-prompt-show-more")
      }
      idealSize = attributedTitle.accessorySize(width: width)
    }
    @objc private func toggle() { onToggle?() }
  }
#endif
