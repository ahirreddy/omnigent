import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
extension ApprovalRisk {
  var tint: ThemeColor {
    switch self {
    case .readOnly, .ask: .secondary
    case .autoEdit, .autoApprove: .system(.primaryText)
    case .fullAccess: Theme.warning
    }
  }
  var symbolColor: ThemeColor {
    switch self {
    case .readOnly: Theme.info
    case .ask: Theme.success
    case .autoEdit: Theme.link
    case .autoApprove: Theme.attention
    case .fullAccess: Theme.warning
    }
  }
  var accessibilityDescription: String {
    switch self {
    case .readOnly: "read only"
    case .ask: "asks first"
    case .autoEdit: "edits without asking"
    case .autoApprove: "approves without asking"
    case .fullAccess: "full access, no approvals"
    }
  }
}
@MainActor func composerApprovalModeHUD(_ option: ApprovalModeOption, in ctx: NativeViewContext)
  -> NativeView
{
  let items: [NativeView?] = [
    contentIcon(option.risk.systemImage, size: 15, color: ctx.tint(option.risk.tint)),
    ctx.text(option.label, style: .callout, weight: .semibold, lines: 1),
    option.detail.map { ctx.muted($0, lines: 1) },
  ]
  return hRow(Gap.small, insets: .edges(Gap.medium, Gap.small), items)
    .backdropGlass(ctx, radius: 22).named("composer-approval-mode-hud")
}
final class ComposerPickerRequests {
  private var lastApproval: Int?
  private var lastModel: Int?
  private typealias ChoiceRow = (
    id: String, title: String, symbol: String?, run: @MainActor () -> Void
  )
  private func presentChoices(
    title: String, size: CGSize, note: String?, enabled: Bool = true, rows: [ChoiceRow],
    in ctx: NativeViewContext
  ) {
    ctx.presentSheet(title, size: size) { sheet in
      let values = sheet.setting(\.isEnabled, enabled)
      let items: [NativeView?] =
        [note.map { sheet.formDetail($0) }]
        + rows.map { row in
          values.button(row.title, symbol: row.symbol, id: row.id) {
            sheet.dismiss()
            row.run()
          }
        }
      return NativeScrollPane(content: vCol(Gap.small, insets: .init(Gap.large), items))
    }
  }
  func apply(
    _ state: ComposerViewState, actions: ComposerActions, in ctx: NativeViewContext
  ) {
    defer { (lastApproval, lastModel) = (state.approvalPickerRequest, state.modelPickerRequest) }
    guard ctx.isEnabled, !ctx.isTabContentHidden else { return }
    if let lastApproval, state.approvalPickerRequest != lastApproval,
      let modes = state.approvalModes, let select = actions.extras.selectApprovalMode
    {
      let rows: [ChoiceRow] = modes.options.filter(\.isSwitchable).map { opt in
        let title = opt.id == modes.selectedID ? "\(opt.label) (current)" : opt.label
        return ("composer-approval-picker-\(opt.id)", title, opt.risk.systemImage, { select(opt) })
      }
      let note = "Shift-Tab also switches modes. The sandbox and model are separate."
      presentChoices(
        title: modes.title, size: .init(width: 410, height: 380), note: note, rows: rows, in: ctx)
    } else if let lastModel, state.modelPickerRequest != lastModel,
      let config = state.configuration, let select = actions.selectModel,
      !config.visibleModels.isEmpty
    {
      let rows: [ChoiceRow] =
        [
          (
            "composer-model-picker-default", config.defaultModelTitle, nil,
            { @MainActor in select(nil) }
          )
        ]
        + config.visibleModels.map { model in
          let title = model.id == config.pickedModelId ? "\(model.label) (current)" : model.label
          return (
            "composer-model-picker-\(model.id)", title, nil, { @MainActor in select(model.id) }
          )
        }
      presentChoices(
        title: "Model", size: .init(width: 420, height: 500), note: config.busyReason,
        enabled: config.acceptsChanges, rows: rows, in: ctx)
    }
  }
}
struct NativeApprovalMenu {
  enum Style: Equatable {
    case footer
    case touch(compact: Bool)
    case statusLine(points: CGFloat)
    var isStatusLine: Bool { if case .statusLine = self { true } else { false } }
    var isTouchChip: Bool { if case .touch = self { true } else { false } }
  }
  let modes: ApprovalModes
  let style: Style
  let select: (@MainActor (ApprovalModeOption) -> Void)?
  var options: [ApprovalModeOption] {
    style.isStatusLine ? modes.options.filter(\.isSwitchable) : modes.options
  }
  func canSelect(_ option: ApprovalModeOption) -> Bool {
    option.isSwitchable || (!style.isStatusLine && modes.selectedID == option.id)
  }
  func choose(_ id: String) {
    if let cur = modes.options.first(where: { $0.id == id }), canSelect(cur) { select?(cur) }
  }
  func note(_ locale: Locale) -> String {
    String(
      localized: "Shift-Tab switches modes. The sandbox and model are separate.", locale: locale)
  }
  func menuEntries(locale: Locale) -> [TabMenuEntry] {
    let full = !style.isStatusLine
    let items: [TabMenuEntry] = options.map { opt in
      .item(
        opt.label, subtitle: full ? opt.detail : nil, symbol: full ? opt.risk.systemImage : nil,
        id: "composer-approval-mode-\(opt.id)", enabled: canSelect(opt),
        checked: opt.id == modes.selectedID
      ) { choose(opt.id) }
    }
    return full ? [.header(modes.title)] + items + [.divider, .label(note(locale))] : items
  }
  struct Face: Equatable {
    let title, label, value, help: String
    let text, symbolColor: PlatformColor
    let symbol: String?
    let font: PlatformFont
    let touch, footerPill, isFullAccess, isDark, isClickable: Bool
    init(_ source: NativeApprovalMenu, environment env: NativeViewContext) {
      let mode = source.modes.selected
      let name = mode?.label ?? env.locale.loc("Approvals")
      let (risk, style) = (mode?.risk ?? .ask, source.style)
      touch = style.isTouchChip
      footerPill = style == .footer
      isFullAccess = risk == .fullAccess
      isDark = env.isDark
      isClickable = env.isEnabled && source.select != nil
      let short = name.split(separator: " ").first.map(String.init) ?? name
      title = style == .touch(compact: true) ? short : name
      label =
        style.isStatusLine
        ? "\(source.modes.title), \(name)"
        : env.locale.loc("Approval mode, \(name)")
      value = mode?.risk.accessibilityDescription ?? "not reported"
      var desc = env.locale.loc("Approval mode: \(name)")
      if let harness = mode?.harnessLabel, harness != name { desc += " (\(harness))" }
      if let detail = mode?.detail { desc += " \u{2014} \(detail)" }
      help = desc + ". " + env.locale.loc("Shift-Tab switches modes.")
      if case .statusLine(let points) = style {
        let palette = env.cliPalette
        text = risk == .fullAccess ? palette.needsYou.platformColor : palette.dim.platformColor
        (font, symbol) = (monoFont(points), nil)
      } else {
        text = env.tint(risk == .fullAccess ? Theme.warning : .primary)
        (font, symbol) = (env.font(.callout), risk.systemImage)
      }
      let tint: ThemeColor =
        style == .footer
        ? risk.symbolColor
        : (risk == .fullAccess ? Theme.warning : (risk <= .ask ? .secondary : .primary))
      symbolColor = env.tint(tint)
    }
    func size(_ intrinsic: CGSize, proposal: ControlSizeLimit) -> CGSize {
      let overflow = touch ? max(0, ceil(title.size(withAttributes: [.font: font]).width) - ComposerBarMetrics.modeWidth) : 0
      #if os(macOS)
        let extraW: CGFloat = footerPill ? 16 : 0
        let minH: CGFloat = footerPill ? 24 : 0
      #else
        let extraW: CGFloat = 0
        let minH: CGFloat = touch ? Theme.Control.target : 0
      #endif
      return CGSize(
        width: min(proposal.width ?? .infinity, max(1, intrinsic.width - overflow + extraW)),
        height: max(minH, intrinsic.height + (footerPill ? 4 : 0)))
    }
  }
}
extension NativeApprovalMenu: NativeControlConfiguration {
  typealias Control = ApprovalMenuButton
  typealias Coordinator = Void
  func makeControl(context: Context) -> Control { Control(frame: .zero) }
  func refresh(_ button: Control, context: Context) {
    (button.source, button.locale) = (self, context.environment.locale)
    let enabled = context.environment.isEnabled && select != nil
    if button.isEnabled != enabled { button.isEnabled = enabled }
    button.show(Face(self, environment: context.environment))
  }
  func measure(_ proposal: ControlSizeLimit, control view: Control, context: Context) -> CGSize? {
    view.face?.size(view.measuredIntrinsicSize, proposal: proposal)
  }
  static func releaseControl(_ view: Control, coordinator: Void) { view.source = nil }
}
#if os(macOS)
  typealias ApprovalMenuButtonBase = NSButton
#else
  typealias ApprovalMenuButtonBase = UIButton
#endif
final class ApprovalMenuButton: ApprovalMenuButtonBase {
  var source: NativeApprovalMenu?
  var locale = Locale.current
  private(set) var face: NativeApprovalMenu.Face?
  private var cachedIntrinsicSize: CGSize?
  #if os(macOS)
    private var hovered = false
    private var hoverArea: NSTrackingArea?
  #endif
  var measuredIntrinsicSize: CGSize {
    if let cachedIntrinsicSize { return cachedIntrinsicSize }
    let size = intrinsicContentSize
    cachedIntrinsicSize = size
    return size
  }
  override func invalidateIntrinsicContentSize() {
    cachedIntrinsicSize = nil
    super.invalidateIntrinsicContentSize()
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("composer-approval-mode")
    #if os(macOS)
      (title, isBordered, bezelStyle, alignment) = ("", false, .regularSquare, .center)
      wantsLayer = true
      layer?.cornerRadius = 7
      layer?.cornerCurve = .continuous
      cell?.lineBreakMode = .byTruncatingTail
      (target, action) = (self, #selector(openMenu))
      setAccessibilityRole(.popUpButton)
      cell?.setAccessibilityRole(.popUpButton)
    #else
      (showsMenuAsPrimaryAction, isPointerInteractionEnabled) = (true, true)
      menu = .deferred { [weak self] in self?.choices() ?? [] }
    #endif
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func show(_ next: NativeApprovalMenu.Face) {
    guard next != face else { return }
    face = next
    cachedIntrinsicSize = nil
    let sym = next.symbol.flatMap {
      NativeImage.symbol($0, pointSize: next.font.pointSize, tint: next.symbolColor)
    }
    #if os(macOS)
      alignment = next.footerPill ? .center : .natural
      font = next.font
      let label = NSMutableAttributedString()
      if next.footerPill, let sym {
        imagePosition = .noImage
        image = nil
        let symAtt = NSTextAttachment()
        symAtt.image = sym
        let symH = sym.size.height
        symAtt.bounds = CGRect(
          x: 0, y: round((next.font.capHeight - symH) / 2), width: sym.size.width, height: symH)
        label.append(NSAttributedString(attachment: symAtt))
        label.append(NSAttributedString(string: " ", attributes: [.font: next.font]))
      } else {
        (imagePosition, image) = (next.symbol == nil ? .noImage : .imageLeading, sym)
      }
      label.append(
        NSAttributedString(
          string: next.title, attributes: [.foregroundColor: next.text, .font: next.font]))
      let showChevron = next.touch || (next.footerPill && next.isClickable)
      let chevronColor: NSColor = next.isFullAccess ? next.text.withAlphaComponent(0.78) : .secondaryLabelColor
      if showChevron,
        let arrow = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
          .withSymbolConfiguration(
            .init(pointSize: 9, weight: .medium).applying(.init(paletteColors: [chevronColor])))
      {
        label.append(NSAttributedString(string: " ", attributes: [.font: next.font]))
        let att = NSTextAttachment()
        att.image = arrow
        let arrH = arrow.size.height
        att.bounds = CGRect(
          x: 0, y: round((next.font.capHeight - arrH) / 2), width: arrow.size.width, height: arrH)
        label.append(NSAttributedString(attachment: att))
      }
      attributedTitle = label
      applyPillStyle()
    #else
      var cfg = UIButton.Configuration.plain()
      cfg.contentInsets = .zero
      (cfg.title, cfg.titleLineBreakMode) = (next.title, .byTruncatingTail)
      cfg.titleTextAttributesTransformer = .init {
        var out = $0
        out.font = next.font
        return out
      }
      (cfg.image, cfg.imagePadding) = (sym, Gap.extraSmall)
      (cfg.baseForegroundColor, cfg.indicator) = (next.text, next.touch ? .popup : .none)
      cfg.indicatorColorTransformer = .init { _ in .secondaryLabel }
      configuration = cfg
    #endif
    setToolTip(next.help)
    configureAccessibility(label: next.label, value: next.value, help: next.help)
  }
  #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyPillStyle()
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let hoverArea { removeTrackingArea(hoverArea) }
      let area = NSTrackingArea(
        rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self, userInfo: nil)
      addTrackingArea(area)
      hoverArea = area
    }
    override func resetCursorRects() {
      super.resetCursorRects()
      if face?.footerPill == true && face?.isClickable == true {
        addCursorRect(bounds, cursor: .pointingHand)
      }
    }
    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      hovered = true
      applyPillStyle()
    }
    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      hovered = false
      applyPillStyle()
    }
    private func applyPillStyle() {
      guard let face, face.footerPill, face.isClickable else {
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.borderWidth = 0
        return
      }
      effectiveAppearance.performAsCurrentDrawingAppearance {
        if face.isFullAccess {
          let fillAlpha: CGFloat = hovered ? (face.isDark ? 0.22 : 0.16) : (face.isDark ? 0.13 : 0.09)
          let strokeAlpha: CGFloat = hovered ? (face.isDark ? 0.42 : 0.34) : (face.isDark ? 0.28 : 0.22)
          layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(fillAlpha).cgColor
          layer?.borderColor = NSColor.systemOrange.withAlphaComponent(strokeAlpha).cgColor
        } else {
          let fillAlpha: CGFloat = hovered ? (face.isDark ? 0.16 : 0.11) : (face.isDark ? 0.08 : 0.055)
          let strokeAlpha: CGFloat = hovered ? (face.isDark ? 0.26 : 0.18) : (face.isDark ? 0.14 : 0.10)
          layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(fillAlpha).cgColor
          layer?.borderColor = NSColor.labelColor.withAlphaComponent(strokeAlpha).cgColor
        }
        layer?.borderWidth = 0.5
      }
    }
    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }
    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let source else { return false }
      let pos = CGPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY)
      return MacTabMenu.menu(source.menuEntries(locale: locale)).popUp(positioning: nil, at: pos, in: self)
    }
  #else
    func choices() -> [UIMenuElement] {
      guard isEnabled, let source else { return [] }
      return MobileTabMenu.elements(source.menuEntries(locale: locale)) { [weak self] in self?.isEnabled == true }
    }
    override func accessibilityActivate() -> Bool {
      guard isEnabled else { return false }
      performPrimaryAction()
      return true
    }
  #endif
}
