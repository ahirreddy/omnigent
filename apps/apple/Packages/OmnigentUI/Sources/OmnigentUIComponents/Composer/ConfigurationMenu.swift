import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ConfigurationMenu {
  let configuration: ComposerConfiguration
  let actions: ComposerActions
  var isCompact = false
  var showsModel = true
  var showsAgent = false

  func makeView(in context: NativeViewContext) -> NativeView {
    if context.composerLayoutStyle == .card {
      if showsAgent { return StartConfigurationMenus(menu: self).makeView(in: context) }
      #if os(macOS)
        let width = isCompact ? Theme.Control.compactModelWidth : Theme.Control.modelWidth
        return MacConfigurationMenu(menu: self, style: .footer(modelWidth: width)).makeView(
          in: context)
      #endif
    }
    return combined(in: context)
  }

  private func combined(in context: NativeViewContext) -> NativeView {
    let portrait = context.usesPhonePortraitComposer
    let touch = context.composerLayoutStyle == .touch
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall,
      insets: .init(
        horizontal: portrait ? Theme.Spacing.small : Theme.Spacing.extraSmall, vertical: 0))
    if touch && !portrait {
      line.append(
        HarnessGlyph(
          harness: configuration.harness ?? configuration.selectedAgent?.harness,
          size: 15
        ).makeView(in: context), fixed: 15)
      if !isCompact {
        line.append(contentLabel(configuration.agentTitle, font: Theme.Typography.label, lines: 1))
        line.append(context.formDetail("·"))
      }
    }
    if showsModel || portrait || !touch {
      let font = portrait ? context.font(.subheadline) : Theme.Typography.label
      let title = contentLabel(
        configuration.modelTitle, font: font,
        color: configuration.isModelInherited && !portrait ? .secondaryText : .primaryText, lines: 1
      )
      title.lineBreakMode = touch && !portrait ? .byTruncatingTail : .byTruncatingMiddle
      line.append(title, share: 1)
    }
    if let effort = configuration.effortTitle, !isCompact || portrait || !touch {
      line.append(
        contentLabel(effort, font: context.font(.callout), color: .secondaryText, lines: 1))
    }
    if let status = statusIndicator(in: context) { line.append(status) }
    if touch && !portrait {
      line.append(contentIcon("chevron.down", size: 10, color: .secondaryText))
    }
    let name = "Agent, model and effort, \(configuration.title)"
    let values = context.setting(\.isEnabled, context.isEnabled && !configuration.isApplying)
    let trigger = contentMenu(name, symbol: nil, in: values) { menuContent }
    trigger.explain("Agent, model and effort: \(configuration.title) (Control-Shift-M)")
    trigger.identify("composer-configuration")
    return ComposerMenuFace(line, trigger: trigger)
  }

  func statusIndicator(in context: NativeViewContext) -> NativeView? {
    if configuration.isApplying { return inspectorSpinner(compact: true) }
    guard let error = configuration.errorMessage else { return nil }
    let warning = contentIcon(
      "exclamationmark.triangle.fill", size: 12, color: Theme.warning.resolve(in: context))
    warning.describeContent("Model list unavailable")
    warning.explain(error)
    return warning
  }

  var menuContent: [TabMenuEntry] {
    availableChoices(
      [agentChoices, modelChoices, effortChoices].filter { !$0.isEmpty }
        .joined(separator: [.divider]).map { $0 })
  }

  func availableChoices(_ choices: [TabMenuEntry]) -> [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    if let reason = configuration.busyReason { entries += [note(reason), .divider] }
    entries += choices
    if let error = configuration.errorMessage { entries += [.divider, note(error)] }
    return entries
  }

  private func note(_ title: String) -> TabMenuEntry {
    .action(.init(title: title, enabled: false) {})
  }

  var agentChoices: [TabMenuEntry] {
    guard let select = actions.selectAgent, !configuration.harnessChoices.isEmpty else { return [] }
    if configuration.agentGroups.isEmpty {
      return [note("Agent")] + agentRows(configuration.harnessChoices, select)
    }
    let primary = choices(in: .harness)
    let others = choices(in: .otherHarness)
    let agents = choices(in: .agent)
    let custom = choices(in: .custom)
    var entries: [TabMenuEntry] = []
    if !primary.isEmpty || !others.isEmpty {
      entries.append(note("Harnesses"))
      entries += agentRows(primary, select)
      if !others.isEmpty {
        entries.append(
          .submenu(
            otherTitle(others), agentRows(others, select),
            identifier: "composer-agent-other-harnesses"))
      }
    }
    var extra = agentRows(custom, select)
    if !extra.isEmpty
      && (actions.extras.createAgent != nil || actions.extras.importAgentBundle != nil)
    {
      extra.append(.divider)
    }
    if let create = actions.extras.createAgent {
      extra.append(
        .action(
          .init(
            title: "Create Custom Agent\u{2026}", symbol: "plus",
            identifier: "composer-agent-create", enabled: configuration.acceptsChanges, run: create)
        ))
    }
    if let load = actions.extras.importAgentBundle {
      extra.append(
        .action(
          .init(
            title: "Import Bundle\u{2026}", symbol: "square.and.arrow.down",
            identifier: "composer-agent-import", enabled: configuration.acceptsChanges, run: load)))
    }
    if !agents.isEmpty || !extra.isEmpty {
      if !entries.isEmpty { entries.append(.divider) }
      entries.append(note("Agents"))
      entries += agentRows(agents, select)
      if !extra.isEmpty {
        entries.append(
          .submenu(otherTitle(custom), extra, identifier: "composer-agent-other-agents"))
      }
    }
    return entries
  }

  private func choices(in group: AgentPickerGroup) -> [HarnessChoice] {
    configuration.harnessChoices.filter { configuration.agentGroups[$0.id] == group }
  }

  private func otherTitle(_ choices: [HarnessChoice]) -> String {
    guard let selected = choices.first(where: { $0.id == configuration.selectedAgentId }) else {
      return "Other\u{2026}"
    }
    return "Other\u{2026} (\(selected.name))"
  }

  private func agentRows(
    _ rows: [HarnessChoice],
    _ select: @escaping @MainActor (String) -> Void
  ) -> [TabMenuEntry] {
    rows.map { choice in
      let current = choice.id == configuration.selectedAgentId
      return .action(
        .init(
          title: choice.name, symbol: current ? "checkmark" : nil,
          identifier: "composer-agent-\(choice.id)", help: choice.unavailableReason,
          enabled: configuration.acceptsChanges && (current || choice.unavailableReason == nil)
        ) {
          select(choice.id)
        })
    }
  }

  var modelChoices: [TabMenuEntry] {
    var entries = [TabMenuEntry]()
    if let smart = SmartRoutingToggle(
      configuration: configuration, set: actions.extras.setSmartRouting
    ).entry {
      entries.append(smart)
    }
    let models = configuration.visibleModels
    guard let select = actions.selectModel, !models.isEmpty else { return entries }
    let selected = configuration.pickedModelId
    func item(_ id: String?, _ title: String) -> TabMenuEntry {
      .action(
        .init(
          title: title, symbol: selected == id ? "checkmark" : nil,
          identifier: "composer-model-picker-\(id ?? "default")",
          enabled: configuration.acceptsChanges
        ) {
          select(id)
        })
    }
    if !entries.isEmpty { entries.append(.divider) }
    entries += [note("Model"), item(nil, configuration.defaultModelTitle)]
    let groups = ModelCreator.groups(models)
    if groups.count <= 1 {
      entries += models.map { item($0.id, $0.label) }
    } else {
      for group in groups {
        let current = group.models.contains { $0.id == selected }
        entries.append(
          .submenu(
            group.creator.label, group.models.map { item($0.id, $0.label) },
            symbol: current ? "checkmark" : nil,
            identifier: "composer-model-creator-\(group.creator.id)"))
      }
    }
    return entries
  }

  var effortChoices: [TabMenuEntry] {
    guard let select = actions.selectEffort, !configuration.efforts.isEmpty else { return [] }
    let enabled = configuration.acceptsChanges && !configuration.isSmartRoutingOn
    func item(_ id: String?, title: String) -> TabMenuEntry {
      .action(
        .init(
          title: title, symbol: configuration.pickedEffort == id ? "checkmark" : nil,
          identifier: "composer-effort-\(id ?? "default")", enabled: enabled
        ) { select(id) })
    }
    return [note("Effort"), item(nil, title: configuration.defaultEffortTitle)]
      + configuration.efforts.map { item($0, title: ComposerConfiguration.effortLabel($0)) }
  }
}

final class ComposerMenuFace: NativeSlot {
  let trigger: ContentAction

  init(_ face: NativeView, trigger: ContentAction) {
    self.trigger = trigger
    super.init(frame: .zero)
    content = face
    #if os(macOS)
      face.setAccessibilityElement(false)
    #else
      face.accessibilityElementsHidden = true
      face.isUserInteractionEnabled = false
      trigger.configuration = nil
    #endif
    addSubview(trigger)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = super.preferredSize(in: limit)
    return CGSize(width: size.width, height: max(Theme.Control.target, size.height))
  }
}
