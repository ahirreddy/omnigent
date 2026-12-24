import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension ApprovalRisk {
  /// The chip's tint: neutral, then primary, then the theme's warning for full access.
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

  /// A short risk word for VoiceOver.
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

/// The approval-mode chip: a shield symbol tinted by risk and the mode's name (a state, never an
/// action). Single-choice menu; ⇧Tab in the editor cycles the switchable modes. It sits apart
/// from the host and sandbox, and from the model picker.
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

  /// The first word: "Auto-edit", "Full", "Ask".
  static func shortName(_ name: String) -> String {
    name.split(separator: " ").first.map(String.init) ?? name
  }
}

/// The brief notice after ⇧Tab switches the mode: its symbol, name and what it allows. Announced
/// to VoiceOver; it fades on its own.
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

/// The same choice list serves toolbar requests from the card and the CLI.
struct ComposerPickerRequests {
  private var lastApproval: Int?
  private var lastModel: Int?

  mutating func apply(
    _ state: ComposerViewState, actions: ComposerActions, in context: NativeViewContext
  ) {
    defer {
      lastApproval = state.approvalPickerRequest
      lastModel = state.modelPickerRequest
    }
    guard context.isEnabled, !context.isTabContentHidden else { return }
    if let lastApproval, state.approvalPickerRequest != lastApproval,
      let modes = state.approvalModes, let select = actions.extras.selectApprovalMode
    {
      context.presentSheet(modes.title, size: CGSize(width: 410, height: 380)) { sheet in
        let choices = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large))
        choices.append(
          sheet.formDetail("Shift-Tab also switches modes. The sandbox and model are separate."))
        for option in modes.options where option.isSwitchable {
          let title = option.id == modes.selectedID ? "\(option.label) (current)" : option.label
          choices.append(
            ContentAction(title, symbol: option.risk.systemImage, in: sheet) {
              sheet.dismiss()
              select(option)
            }.named("composer-approval-picker-\(option.id)"))
        }
        return NativeScrollPane(content: choices)
      }
    } else if let lastModel, state.modelPickerRequest != lastModel,
      let configuration = state.configuration,
      let select = actions.selectModel, !configuration.visibleModels.isEmpty
    {
      context.presentSheet("Model", size: CGSize(width: 420, height: 500)) { sheet in
        let choices = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large))
        let values = sheet.setting(\.isEnabled, configuration.acceptsChanges)
        if let reason = configuration.busyReason { choices.append(sheet.formDetail(reason)) }
        choices.append(
          ContentAction(configuration.defaultModelTitle, in: values) {
            sheet.dismiss()
            select(nil)
          }.named("composer-model-picker-default"))
        for model in configuration.visibleModels {
          let title =
            model.id == configuration.pickedModelId ? "\(model.label) (current)" : model.label
          choices.append(
            ContentAction(title, in: values) {
              sheet.dismiss()
              select(model.id)
            }.named("composer-model-picker-\(model.id)"))
        }
        return NativeScrollPane(content: choices)
      }
    }
  }
}

/// Both native menus resolve an action against the harness's latest reported options.
struct NativeApprovalMenu {
  enum Style: Equatable {
    case footer
    case touch(compact: Bool)
    case statusLine(points: CGFloat)

    var isStatusLine: Bool {
      if case .statusLine = self { return true }
      return false
    }

    var isTouchChip: Bool {
      if case .touch = self { return true }
      return false
    }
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
    guard let current = modes.options.first(where: { $0.id == id }), canSelect(current) else {
      return
    }
    select?(current)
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
    let symbol: String?
    let symbolColor: PlatformColor
    let font: PlatformFont
    let touch: Bool

    init(_ source: NativeApprovalMenu, environment: NativeViewContext) {
      let mode = source.modes.selected
      let name = mode?.label ?? String(localized: "Approvals", locale: environment.locale)
      let risk = mode?.risk ?? .ask
      let style = source.style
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
        text = risk == .fullAccess ? palette.needsYou.platformColor : palette.dim.platformColor
        font = .monospacedSystemFont(ofSize: points, weight: .regular)
        symbol = nil
      } else {
        text = (risk == .fullAccess ? Theme.warning : ThemeColor.primary).resolve(in: environment)
        #if os(macOS)
          font = .preferredFont(forTextStyle: .callout)
        #else
          let traits = UITraitCollection(
            preferredContentSizeCategory: environment.dynamicTypeSize.category)
          font = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
        #endif
        symbol = risk.systemImage
      }
      let symbolTint: ThemeColor
      if style == .footer {
        symbolTint = risk.symbolColor
      } else if risk == .fullAccess {
        symbolTint = Theme.warning
      } else {
        symbolTint = risk <= .ask ? .secondary : .primary
      }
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

#if os(macOS)
  extension NativeApprovalMenu: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MacApprovalMenuButton
    func makeControl(context: Context) -> MacApprovalMenuButton {
      MacApprovalMenuButton(frame: .zero)
    }

    func refresh(_ button: MacApprovalMenuButton, context: Context) {
      button.source = self
      button.locale = context.environment.locale
      let enabled = context.environment.isEnabled && select != nil
      if button.isEnabled != enabled { button.isEnabled = enabled }
      button.show(Face(self, environment: context.environment))
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacApprovalMenuButton, context: Context
    )
      -> CGSize?
    {
      nsView.face?.size(nsView.intrinsicContentSize, proposal: proposal)
    }

    static func releaseControl(_ nsView: MacApprovalMenuButton, coordinator: ()) {
      nsView.source = nil
    }
  }

  final class MacApprovalMenuButton: NSButton {
    var source: NativeApprovalMenu?
    var locale = Locale.current
    private(set) var face: NativeApprovalMenu.Face?

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      bezelStyle = .regularSquare
      alignment = .natural
      cell?.lineBreakMode = .byTruncatingTail
      target = self
      action = #selector(openMenu)
      setAccessibilityRole(.popUpButton)
      cell?.setAccessibilityRole(.popUpButton)
      identify("composer-approval-mode")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: NativeApprovalMenu.Face) {
      guard next != face else { return }
      face = next
      font = next.font
      imagePosition = next.symbol == nil ? .noImage : .imageLeading
      image = next.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
        .withSymbolConfiguration(
          .init(pointSize: next.font.pointSize, weight: .regular)
            .applying(.init(paletteColors: [next.symbolColor])))
      let title = NSMutableAttributedString(
        string: next.title, attributes: [.foregroundColor: next.text, .font: next.font])
      if next.touch,
        let arrow = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
          .withSymbolConfiguration(
            .init(textStyle: .caption2).applying(.init(paletteColors: [.secondaryLabelColor])))
      {
        title.append(NSAttributedString(string: " "))
        let attachment = NSTextAttachment()
        attachment.image = arrow
        title.append(NSAttributedString(attachment: attachment))
      }
      attributedTitle = title
      toolTip = next.help
      setAccessibilityLabel(next.label)
      setAccessibilityValue(next.value)
      setAccessibilityHelp(next.help)
    }

    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let source else { return false }
      let menu = NSMenu()
      menu.autoenablesItems = false
      if !source.style.isStatusLine { menu.addItem(.sectionHeader(title: source.modes.title)) }
      for option in source.options {
        let item = menu.addItem(
          withTitle: option.label, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = option.id
        item.state = option.id == source.modes.selectedID ? .on : .off
        item.isEnabled = source.canSelect(option)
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
      guard isEnabled, let id = sender.representedObject as? String else { return }
      source?.choose(id)
    }
  }
#endif

#if os(iOS)
  extension NativeApprovalMenu: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileApprovalMenuButton
    func makeControl(context: Context) -> MobileApprovalMenuButton {
      let button = MobileApprovalMenuButton(type: .system)
      button.showsMenuAsPrimaryAction = true
      button.isPointerInteractionEnabled = true
      button.accessibilityIdentifier = "composer-approval-mode"
      button.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak button] complete in complete(button?.choices() ?? [])
        }
      ])
      return button
    }

    func refresh(_ button: MobileApprovalMenuButton, context: Context) {
      button.source = self
      button.locale = context.environment.locale
      let enabled = context.environment.isEnabled && select != nil
      if button.isEnabled != enabled { button.isEnabled = enabled }
      button.show(Face(self, environment: context.environment))
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileApprovalMenuButton, context: Context
    ) -> CGSize? {
      uiView.face?.size(uiView.intrinsicContentSize, proposal: proposal)
    }

    static func releaseControl(_ uiView: MobileApprovalMenuButton, coordinator: ()) {
      uiView.source = nil
    }
  }

  final class MobileApprovalMenuButton: UIButton {
    var source: NativeApprovalMenu?
    var locale = Locale.current
    private(set) var face: NativeApprovalMenu.Face?

    func show(_ next: NativeApprovalMenu.Face) {
      guard next != face else { return }
      face = next
      var config = UIButton.Configuration.plain()
      config.contentInsets = .zero
      config.title = next.title
      config.titleLineBreakMode = .byTruncatingTail
      config.titleTextAttributesTransformer = .init { attributes in
        var attributes = attributes
        attributes.font = next.font
        return attributes
      }
      config.image = next.symbol.flatMap {
        UIImage(systemName: $0)?.withTintColor(next.symbolColor, renderingMode: .alwaysOriginal)
      }
      config.imagePadding = Theme.Spacing.extraSmall
      config.preferredSymbolConfigurationForImage = .init(
        pointSize: next.font.pointSize, weight: .regular)
      config.baseForegroundColor = next.text
      config.indicator = next.touch ? .popup : .none
      config.indicatorColorTransformer = .init { _ in .secondaryLabel }
      configuration = config
      accessibilityLabel = next.label
      accessibilityValue = next.value
      accessibilityHint = next.help
      toolTip = next.help
    }

    func choices() -> [UIMenuElement] {
      guard isEnabled, let source else { return [] }
      let actions = source.options.map { option in
        let action = UIAction(
          title: option.label,
          image: source.style.isStatusLine ? nil : UIImage(systemName: option.risk.systemImage),
          attributes: source.canSelect(option) ? [] : .disabled,
          state: option.id == source.modes.selectedID ? .on : .off
        ) { [weak self] _ in
          guard let self, isEnabled else { return }
          self.source?.choose(option.id)
        }
        if !source.style.isStatusLine { action.subtitle = option.detail }
        action.accessibilityIdentifier = "composer-approval-mode-\(option.id)"
        return action
      }
      if source.style.isStatusLine { return actions }
      return [
        UIMenu(title: source.modes.title, options: .displayInline, children: actions),
        UIAction(title: source.note(locale), attributes: .disabled) { _ in },
      ]
    }

    override func accessibilityActivate() -> Bool {
      guard isEnabled else { return false }
      performPrimaryAction()
      return true
    }
  }
#endif
