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

struct ApprovalModeChip {
  let modes: ApprovalModes
  let select: (@MainActor (ApprovalModeOption) -> Void)?
  var isCompact = false

  func makeView(in context: NativeViewContext) -> NativeView {
    let style: NativeApprovalMenu.Style =
      context.composerLayoutStyle == .card ? .footer : .touch(compact: isCompact)
    return NativeApprovalMenu(modes: modes, style: style, select: select)
      .makeView(in: context.setting(\.isEnabled, context.isEnabled && select != nil))
  }

  static func shortName(_ name: String) -> String {
    name.split(separator: " ").first.map(String.init) ?? name
  }
}

struct ApprovalModeHUD {
  let option: ApprovalModeOption

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    line.backdrop = ThemeBackdrop(.glass(), in: context, radius: 22)
    line.append(
      contentIcon(option.risk.systemImage, size: 15, color: option.risk.tint.resolve(in: context)))
    line.append(
      contentLabel(option.label, font: context.font(.callout, weight: .semibold), lines: 1))
    if let detail = option.detail {
      line.append(
        contentLabel(detail, font: context.font(.callout), color: .secondaryText, lines: 1))
    }
    return line.named("composer-approval-mode-hud")
  }
}

struct ComposerPickerRequests {
  private var lastApproval: Int?
  private var lastModel: Int?

  private struct ChoiceRow {
    let id: String
    let title: String
    let symbol: String?
    let run: @MainActor () -> Void
  }

  private func presentChoices(
    title: String, size: CGSize, note: String?, enabled: Bool = true, rows: [ChoiceRow],
    in context: NativeViewContext
  ) {
    context.presentSheet(title, size: size) { sheet in
      let choices = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large))
      let values = sheet.setting(\.isEnabled, enabled)
      if let note { choices.append(sheet.formDetail(note)) }
      for row in rows {
        choices.append(
          ContentAction(row.title, symbol: row.symbol, in: values) {
            sheet.dismiss()
            row.run()
          }.named(row.id))
      }
      return NativeScrollPane(content: choices)
    }
  }

  mutating func apply(
    _ state: ComposerViewState, actions: ComposerActions, in context: NativeViewContext
  ) {
    defer { (lastApproval, lastModel) = (state.approvalPickerRequest, state.modelPickerRequest) }
    guard context.isEnabled, !context.isTabContentHidden else { return }
    if let lastApproval, state.approvalPickerRequest != lastApproval,
      let modes = state.approvalModes, let select = actions.extras.selectApprovalMode
    {
      let rows = modes.options.filter(\.isSwitchable).map { option in
        ChoiceRow(
          id: "composer-approval-picker-\(option.id)",
          title: option.id == modes.selectedID ? "\(option.label) (current)" : option.label,
          symbol: option.risk.systemImage
        ) { select(option) }
      }
      presentChoices(
        title: modes.title, size: CGSize(width: 410, height: 380),
        note: "Shift-Tab also switches modes. The sandbox and model are separate.",
        rows: rows, in: context)
    } else if let lastModel, state.modelPickerRequest != lastModel,
      let configuration = state.configuration,
      let select = actions.selectModel, !configuration.visibleModels.isEmpty
    {
      let rows =
        [
          ChoiceRow(
            id: "composer-model-picker-default", title: configuration.defaultModelTitle, symbol: nil
          ) { select(nil) }
        ]
        + configuration.visibleModels.map { model in
          ChoiceRow(
            id: "composer-model-picker-\(model.id)",
            title: model.id == configuration.pickedModelId
              ? "\(model.label) (current)" : model.label,
            symbol: nil
          ) { select(model.id) }
        }
      presentChoices(
        title: "Model", size: CGSize(width: 420, height: 500), note: configuration.busyReason,
        enabled: configuration.acceptsChanges, rows: rows, in: context)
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
    if let current = modes.options.first(where: { $0.id == id }), canSelect(current) {
      select?(current)
    }
  }

  func note(_ locale: Locale) -> String {
    String(
      localized: "Shift-Tab switches modes. The sandbox and model are separate.", locale: locale)
  }

  struct Face: Equatable {
    let title: String
    let label: String
    let value: String
    let help: String
    let text: PlatformColor
    let symbolColor: PlatformColor
    let symbol: String?
    let font: PlatformFont
    let touch: Bool

    init(_ source: NativeApprovalMenu, environment: NativeViewContext) {
      let mode = source.modes.selected
      let name = mode?.label ?? String(localized: "Approvals", locale: environment.locale)
      let (risk, style) = (mode?.risk ?? .ask, source.style)
      touch = style.isTouchChip
      title = style == .touch(compact: true) ? ApprovalModeChip.shortName(name) : name
      label =
        style.isStatusLine
        ? "\(source.modes.title), \(name)"
        : String(localized: "Approval mode, \(name)", locale: environment.locale)
      value = mode?.risk.accessibilityDescription ?? "not reported"
      var description = String(localized: "Approval mode: \(name)", locale: environment.locale)
      if let harness = mode?.harnessLabel, harness != name { description += " (\(harness))" }
      if let detail = mode?.detail { description += " \u{2014} \(detail)" }
      help =
        description + ". "
        + String(localized: "Shift-Tab switches modes.", locale: environment.locale)
      if case .statusLine(let points) = style {
        let palette = environment.cliPalette
        (text, font, symbol) = (
          risk == .fullAccess ? palette.needsYou.platformColor : palette.dim.platformColor,
          .monospacedSystemFont(ofSize: points, weight: .regular), nil
        )
      } else {
        (text, font, symbol) = (
          (risk == .fullAccess ? Theme.warning : ThemeColor.primary).resolve(in: environment),
          environment.font(.callout), risk.systemImage
        )
      }
      let symbolTint: ThemeColor =
        style == .footer
        ? risk.symbolColor : (risk == .fullAccess ? Theme.warning : (risk <= .ask ? .secondary : .primary))
      symbolColor = symbolTint.resolve(in: environment)
    }

    func size(_ intrinsic: CGSize, proposal: ControlSizeLimit) -> CGSize {
      let overflow =
        touch
        ? max(
          0, ceil(title.size(withAttributes: [.font: font]).width) - ComposerBarMetrics.modeWidth)
        : 0
      return CGSize(
        width: min(proposal.width ?? .infinity, max(1, intrinsic.width - overflow)),
        height: touch ? max(Theme.Control.target, intrinsic.height) : intrinsic.height)
    }
  }
}

extension NativeApprovalMenu: NativeControlConfiguration {
  typealias Coordinator = Void
  typealias Control = ApprovalMenuButton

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
      menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] complete in complete(self?.choices() ?? []) }
      ])
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ next: NativeApprovalMenu.Face) {
    guard next != face else { return }
    face = next
    #if os(macOS)
      (font, imagePosition) = (next.font, next.symbol == nil ? .noImage : .imageLeading)
      image = next.symbol.flatMap {
        NativeImage.symbol($0, pointSize: next.font.pointSize, tint: next.symbolColor)
      }
      let label = NSMutableAttributedString(
        string: next.title, attributes: [.foregroundColor: next.text, .font: next.font])
      if next.touch,
        let arrow = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
          .withSymbolConfiguration(
            .init(textStyle: .caption2).applying(.init(paletteColors: [.secondaryLabelColor])))
      {
        label.append(NSAttributedString(string: " "))
        let attachment = NSTextAttachment()
        attachment.image = arrow
        label.append(NSAttributedString(attachment: attachment))
      }
      attributedTitle = label
    #else
      var config = UIButton.Configuration.plain()
      (config.contentInsets, config.title, config.titleLineBreakMode) = (
        .zero, next.title, .byTruncatingTail
      )
      config.titleTextAttributesTransformer = .init { attributes in
        var attributes = attributes
        attributes.font = next.font
        return attributes
      }
      config.image = next.symbol.flatMap {
        NativeImage.symbol($0, pointSize: next.font.pointSize, tint: next.symbolColor)
      }
      (config.imagePadding, config.baseForegroundColor, config.indicator) = (
        Theme.Spacing.extraSmall, next.text, next.touch ? .popup : .none
      )
      config.indicatorColorTransformer = .init { _ in .secondaryLabel }
      configuration = config
    #endif
    setToolTip(next.help)
    configureAccessibility(label: next.label, value: next.value, help: next.help)
  }

  #if os(macOS)
    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let source else { return false }
      let menu = NSMenu()
      menu.autoenablesItems = false
      if !source.style.isStatusLine { menu.addItem(.sectionHeader(title: source.modes.title)) }
      for option in source.options {
        let item = menu.addItem(
          withTitle: option.label, action: #selector(choose(_:)), keyEquivalent: "")
        (item.target, item.representedObject, item.state, item.isEnabled) = (
          self, option.id, option.id == source.modes.selectedID ? .on : .off,
          source.canSelect(option)
        )
        item.setAccessibilityIdentifier("composer-approval-mode-\(option.id)")
        if !source.style.isStatusLine {
          item.subtitle = option.detail
          item.image = NSImage(
            systemSymbolName: option.risk.systemImage, accessibilityDescription: nil)
        }
      }
      if !source.style.isStatusLine {
        menu.addItem(.separator())
        menu.addItem(withTitle: source.note(locale), action: nil, keyEquivalent: "").isEnabled =
          false
      }
      return menu.popUp(
        positioning: nil, at: CGPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY), in: self)
    }

    @objc private func choose(_ sender: NSMenuItem) {
      if isEnabled, let id = sender.representedObject as? String { source?.choose(id) }
    }
  #else
    func choices() -> [UIMenuElement] {
      guard isEnabled, let source else { return [] }
      let actions = source.options.map { option in
        let action = UIAction(
          title: option.label,
          image: source.style.isStatusLine ? nil : UIImage(systemName: option.risk.systemImage),
          attributes: source.canSelect(option) ? [] : .disabled,
          state: option.id == source.modes.selectedID ? .on : .off
        ) { [weak self] _ in
          if let self, isEnabled { self.source?.choose(option.id) }
        }
        if !source.style.isStatusLine { action.subtitle = option.detail }
        action.accessibilityIdentifier = "composer-approval-mode-\(option.id)"
        return action
      }
      return source.style.isStatusLine
        ? actions
        : [
          UIMenu(title: source.modes.title, options: .displayInline, children: actions),
          UIAction(title: source.note(locale), attributes: .disabled) { _ in },
        ]
    }

    override func accessibilityActivate() -> Bool {
      guard isEnabled else { return false }
      performPrimaryAction()
      return true
    }
  #endif
}
