import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct StartConfigurationMenus {
  let menu: ConfigurationMenu

  private var configuration: ComposerConfiguration { menu.configuration }

  func makeView(in context: NativeViewContext) -> NativeView {
    var chips = [NativeView]()
    let style =
      context.settingsDefaults.string(forKey: InterfacePreferences.harnessIconKey)
      .flatMap(HarnessIconStyle.init(rawValue:)) ?? .default
    let icon = HarnessIcon(
      harness: configuration.harness ?? configuration.selectedAgent?.harness,
      style: style.resolved(isActive: true), size: 14)
    chips.append(
      chip(
        "Agent", value: configuration.agentTitle, identifier: "composer-configuration",
        icon: style == .hidden ? nil : icon.makeView(in: context), in: context
      ) { menu.agentChoices })
    if menu.actions.selectModel != nil,
      !configuration.visibleModels.isEmpty || configuration.smartRouting != .unavailable
    {
      chips.append(
        chip(
          "Model", value: configuration.modelTitle, identifier: "composer-model-menu",
          in: context
        ) { menu.modelChoices })
    }
    if menu.actions.selectEffort != nil, !configuration.efforts.isEmpty {
      let enabled = context.isEnabled && !configuration.isSmartRoutingOn
      chips.append(
        chip(
          "Effort", value: configuration.effortTitle ?? "Effort",
          identifier: "composer-effort-menu",
          in: context.setting(\.isEnabled, enabled)
        ) { menu.effortChoices })
    }
    if let status = menu.statusIndicator(in: context) { chips.append(status) }
    return FlowLayout(spacing: Theme.Spacing.small, views: chips)
  }

  private func chip(
    _ title: String, value: String, identifier: String, icon: NativeView? = nil,
    in context: NativeViewContext, entries: @escaping @MainActor () -> [TabMenuEntry]
  ) -> NativeView {
    let face = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    if let icon { face.append(icon, fixed: 14) }
    let label = contentLabel(value, font: context.font(.callout), lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    let width = menu.isCompact ? Theme.Control.compactModelWidth : Theme.Control.modelWidth
    face.append(label, fixed: min(width, label.contentSizeThatFits().width))
    face.append(contentIcon("chevron.down", size: 10, color: .secondaryText))
    let trigger = contentMenu("\(title), \(value)", symbol: nil, in: context) {
      menu.availableChoices(entries())
    }
    trigger.isEnabled = context.isEnabled && !configuration.isApplying
    trigger.explain("\(title): \(value)")
    return ComposerMenuFace(face, trigger: trigger.named(identifier))
  }
}
