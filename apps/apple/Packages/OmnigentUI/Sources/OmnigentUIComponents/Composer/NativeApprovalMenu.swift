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
          values.actionButton(row.title, symbol: row.symbol, id: row.id) {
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
  struct Face: Equatable {
    let title, label, value, help: String
    let text, symbolColor: PlatformColor
    let symbol: String?
    let font: PlatformFont
    let touch: Bool
    init(_ source: NativeApprovalMenu, environment env: NativeViewContext) {
      let mode = source.modes.selected
      let name = mode?.label ?? env.locale.loc("Approvals")
      let (risk, style) = (mode?.risk ?? .ask, source.style)
      touch = style.isTouchChip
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
      let width = ceil(title.size(withAttributes: [.font: font]).width)
      let overflow = touch ? max(0, width - ComposerBarMetrics.modeWidth) : 0
      return CGSize(
        width: min(proposal.width ?? .infinity, max(1, intrinsic.width - overflow)),
        height: touch ? max(Theme.Control.target, intrinsic.height) : intrinsic.height)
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
    view.face?.size(view.intrinsicContentSize, proposal: proposal)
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
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("composer-approval-mode")
    #if os(macOS)
      (title, isBordered, bezelStyle, alignment) = ("", false, .regularSquare, .natural)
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
    let sym = next.symbol.flatMap {
      NativeImage.symbol($0, pointSize: next.font.pointSize, tint: next.symbolColor)
    }
    #if os(macOS)
      (font, imagePosition, image) = (next.font, next.symbol == nil ? .noImage : .imageLeading, sym)
      let label = NSMutableAttributedString(
        string: next.title, attributes: [.foregroundColor: next.text, .font: next.font])
      if next.touch,
        let arrow = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
          .withSymbolConfiguration(
            .init(textStyle: .caption2).applying(.init(paletteColors: [.secondaryLabelColor])))
      {
        label.append(NSAttributedString(string: " "))
        let att = NSTextAttachment()
        att.image = arrow
        label.append(NSAttributedString(attachment: att))
      }
      attributedTitle = label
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
    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }
    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let source else { return false }
      let (menu, full) = (NSMenu(), !source.style.isStatusLine)
      menu.autoenablesItems = false
      if full { menu.addItem(.sectionHeader(title: source.modes.title)) }
      for opt in source.options {
        let item = menu.addItem(
          withTitle: opt.label, action: #selector(choose(_:)), keyEquivalent: "")
        (item.target, item.representedObject) = (self, opt.id)
        item.state = opt.id == source.modes.selectedID ? .on : .off
        item.isEnabled = source.canSelect(opt)
        item.setAccessibilityIdentifier("composer-approval-mode-\(opt.id)")
        if full {
          item.subtitle = opt.detail
          item.image = NSImage(
            systemSymbolName: opt.risk.systemImage, accessibilityDescription: nil)
        }
      }
      if full {
        menu.addItem(.separator())
        let note = menu.addItem(withTitle: source.note(locale), action: nil, keyEquivalent: "")
        note.isEnabled = false
      }
      let pos = CGPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY)
      return menu.popUp(positioning: nil, at: pos, in: self)
    }
    @objc private func choose(_ sender: NSMenuItem) {
      if isEnabled, let id = sender.representedObject as? String { source?.choose(id) }
    }
  #else
    func choices() -> [UIMenuElement] {
      guard isEnabled, let source else { return [] }
      let full = !source.style.isStatusLine
      let actions = source.options.map { opt in
        let act = UIAction(
          title: opt.label, image: full ? UIImage(systemName: opt.risk.systemImage) : nil,
          attributes: source.canSelect(opt) ? [] : .disabled,
          state: opt.id == source.modes.selectedID ? .on : .off
        ) { [weak self] _ in if let self, isEnabled { self.source?.choose(opt.id) } }
        if full { act.subtitle = opt.detail }
        act.accessibilityIdentifier = "composer-approval-mode-\(opt.id)"
        return act
      }
      return full
        ? [
          UIMenu(title: source.modes.title, options: .displayInline, children: actions),
          UIAction(title: source.note(locale), attributes: .disabled) { _ in },
        ] : actions
    }
    override func accessibilityActivate() -> Bool {
      guard isEnabled else { return false }
      performPrimaryAction()
      return true
    }
  #endif
}
