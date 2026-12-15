import Foundation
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
