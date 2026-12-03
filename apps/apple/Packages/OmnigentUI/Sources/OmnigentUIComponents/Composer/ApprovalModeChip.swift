import SwiftUI

extension ApprovalRisk {
  /// The chip's tint: neutral, then primary, then the theme's warning for full access.
  var tint: AnyShapeStyle {
    switch self {
    case .readOnly, .ask: AnyShapeStyle(.secondary)
    case .autoEdit, .autoApprove: AnyShapeStyle(.primary)
    case .fullAccess: AnyShapeStyle(Theme.warning)
    }
  }

  /// The symbol's color in the Mac's row, one per level so the level reads at a glance.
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
struct ApprovalModeChip: View {
  let modes: ApprovalModes
  let select: (@MainActor (ApprovalModeOption) -> Void)?
  var isCompact = false
  @Environment(\.composerLayoutStyle) private var layout

  var body: some View {
    NativeApprovalMenu(
      modes: modes, style: layout == .card ? .footer : .touch(compact: isCompact), select: select
    )
    .modifier(ComposerControlChrome())
    .disabled(select == nil)
  }

  /// The first word: "Auto-edit", "Full", "Ask".
  static func shortName(_ name: String) -> String {
    name.split(separator: " ").first.map(String.init) ?? name
  }
}

/// The brief notice after ⇧Tab switches the mode: its symbol, name and what it allows. Announced
/// to VoiceOver; it fades on its own.
struct ApprovalModeHUD: View {
  let option: ApprovalModeOption

  var body: some View {
    HStack(spacing: Theme.Spacing.small) {
      Image(systemName: option.risk.systemImage)
        .foregroundStyle(option.risk.tint)
        .accessibilityHidden(true)
      Text(option.label).font(.callout.weight(.semibold))
      if let detail = option.detail {
        Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
      }
    }
    .padding(.horizontal, Theme.Spacing.medium)
    .padding(.vertical, Theme.Spacing.small)
    .glassSurface(in: Capsule())
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("composer-approval-mode-hud")
  }
}

/// The approval-mode choice `/permissions` opens: one button per mode the harness can switch
/// to, including when the composer chip is outside the current layout.
struct ApprovalModePicker: ViewModifier {
  let modes: ApprovalModes?
  let request: Int
  @Binding var isPresented: Bool
  let select: (@MainActor (ApprovalModeOption) -> Void)?

  func body(content: Content) -> some View {
    content
      .onChange(of: request) { isPresented = modes != nil && select != nil }
      .confirmationDialog(
        modes?.title ?? "Approvals", isPresented: $isPresented, titleVisibility: .visible
      ) {
        ForEach(modes?.options.filter(\.isSwitchable) ?? []) { option in
          Button(option.id == modes?.selectedID ? "\(option.label) (current)" : option.label) {
            select?(option)
          }
          .accessibilityIdentifier("composer-approval-picker-\(option.id)")
        }
      } message: {
        Text("Shift-Tab also switches modes. The sandbox and model are separate.")
      }
  }
}
