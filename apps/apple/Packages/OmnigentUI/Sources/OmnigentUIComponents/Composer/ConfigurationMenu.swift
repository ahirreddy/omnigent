import Foundation
import OmnigentCoreFFI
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
    if context.composerLayoutStyle == .card, showsAgent {
      return StartConfigurationMenus(menu: self).makeView(in: context)
    }
    return combined(in: context)
  }

  func statusLineView(in context: NativeViewContext) -> NativeView {
    let values = context.setting(\.isEnabled, context.isEnabled && !configuration.isApplying)
    let title = [configuration.modelTitle, configuration.effortTitle?.lowercased()]
      .compactMap(\.self).joined(separator: " ")
    let text = contentLabel(
      title, font: values.cliFont(), color: values.cliPalette.strong.color, lines: 1)
    let button = contentMenu(
      "Agent, model and effort, \(configuration.title)", symbol: nil, in: values
    ) { menuContent }
    button.explain("Agent, model and effort: \(configuration.title)")
    return ComposerMenuFace(text, trigger: button.named("composer-configuration"))
  }

  private func combined(in context: NativeViewContext) -> NativeView {
    let portrait = context.usesPhonePortraitComposer
    let touch = context.composerLayoutStyle == .touch
    let line = NativeStack(
      .horizontal, spacing: touch ? Theme.Spacing.extraSmall : 6,
      insets: .init(
        horizontal: portrait ? Theme.Spacing.small : Theme.Spacing.extraSmall, vertical: 0))
    if touch && !portrait {
      line.append(
        HarnessGlyph(
          harness: configuration.harness ?? configuration.selectedAgent?.harness, size: 15
        ).makeView(in: context), fixed: 15)
      if !isCompact {
        line.append(contentLabel(configuration.agentTitle, font: Theme.Typography.label, lines: 1))
        line.append(context.formDetail("·"))
      }
    }
    if showsModel || portrait || !touch {
      let font =
        portrait
        ? context.font(.subheadline)
        : (touch ? Theme.Typography.label : context.font(.callout))
      let color: NativeColor =
        touch && configuration.isModelInherited && !portrait ? .secondaryText : .primaryText
      let title = contentLabel(configuration.modelTitle, font: font, color: color, lines: 1)
      title.lineBreakMode = touch && !portrait ? .byTruncatingTail : .byTruncatingMiddle
      line.append(title, share: 1, hugs: true)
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
    (configuration.busyReason.map { [note($0), .divider] } ?? []) + choices
      + (configuration.errorMessage.map { [.divider, note($0)] } ?? [])
  }

  private func note(_ title: String) -> TabMenuEntry {
    .action(.init(title: title, enabled: false) {})
  }

  var agentChoices: [TabMenuEntry] {
    guard let select = actions.selectAgent, !configuration.harnessChoices.isEmpty else { return [] }
    if configuration.agentGroups.isEmpty {
      return [note("Agent")] + agentRows(configuration.harnessChoices, select)
    }
    func group(_ kind: AgentPickerGroup) -> [HarnessChoice] {
      configuration.harnessChoices.filter { configuration.agentGroups[$0.id] == kind }
    }
    let (primary, others, agents, custom) = (
      group(.harness), group(.otherHarness), group(.agent), group(.custom)
    )
    var entries: [TabMenuEntry] = []
    if !primary.isEmpty || !others.isEmpty {
      entries += [note("Harnesses")] + agentRows(primary, select)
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
    { extra.append(.divider) }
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
      entries += [note("Agents")] + agentRows(agents, select)
      if !extra.isEmpty {
        entries.append(
          .submenu(otherTitle(custom), extra, identifier: "composer-agent-other-agents"))
      }
    }
    return entries
  }

  private func otherTitle(_ choices: [HarnessChoice]) -> String {
    choices.first { $0.id == configuration.selectedAgentId }.map { "Other\u{2026} (\($0.name))" }
      ?? "Other\u{2026}"
  }

  private func agentRows(
    _ rows: [HarnessChoice], _ select: @escaping @MainActor (String) -> Void
  ) -> [TabMenuEntry] {
    rows.map { choice in
      let current = choice.id == configuration.selectedAgentId
      return .action(
        .init(
          title: choice.name, symbol: current ? "checkmark" : nil,
          identifier: "composer-agent-\(choice.id)", help: choice.unavailableReason,
          enabled: configuration.acceptsChanges && (current || choice.unavailableReason == nil)
        ) { select(choice.id) })
    }
  }

  var modelChoices: [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    if configuration.smartRouting != .unavailable, let set = actions.extras.setSmartRouting {
      let enabled = configuration.isSmartRoutingOn
      entries.append(
        .action(
          .init(
            title: ComposerConfiguration.smartRoutingTitle,
            symbol: enabled ? "checkmark" : "wand.and.sparkles",
            identifier: "composer-smart-routing",
            help: "Picks the model and effort for each turn", enabled: configuration.acceptsChanges
          ) { set(!enabled) }))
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
        ) { select(id) })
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
    face.configureAccessibility(isElement: false)
    face.hideFromAccessibilityTree()
    #if os(iOS)
      trigger.configuration = nil
    #endif
    addSubview(trigger)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = super.preferredSize(in: limit)
    let minHeight: CGFloat = platformValue(mac: 22, ios: Theme.Control.target)
    return CGSize(width: size.width, height: max(minHeight, size.height))
  }
}

private struct StartConfigurationMenus {
  let menu: ConfigurationMenu
  private var configuration: ComposerConfiguration { menu.configuration }

  func makeView(in context: NativeViewContext) -> NativeView {
    var chips: [NativeView] = []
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
        chip("Model", value: configuration.modelTitle, identifier: "composer-model-menu", in: context)
        { menu.modelChoices })
    }
    if menu.actions.selectEffort != nil, !configuration.efforts.isEmpty {
      let enabled = context.isEnabled && !configuration.isSmartRoutingOn
      chips.append(
        chip(
          "Effort", value: configuration.effortTitle ?? "Effort",
          identifier: "composer-effort-menu", in: context.setting(\.isEnabled, enabled)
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

nonisolated struct ModelCreator: Hashable, Sendable {
  let id: String
  let label: String

  static let other = Self(id: "other", label: "Other models")
  static let browseMinimum = 10

  private struct Rule {
    let creator: ModelCreator
    let namespaces: [String]
    let models: String
  }

  private static let rules: [Rule] = [
    rule(
      "anthropic", "Anthropic", ["anthropic"],
      #"^(?:claude|(?:opus|sonnet|haiku|fable)(?:$|[-\d\[]))"#),
    rule(
      "openai", "OpenAI", ["openai"],
      #"^(?:gpt|chatgpt|codex|o\d+(?:$|-)|text-embedding|whisper)"#),
    rule("google", "Google", ["google"], #"^(?:gemini|gemma|codegemma|learnlm)"#),
    rule("xai", "xAI", ["xai", "x-ai"], #"^grok"#),
    rule(
      "moonshotai", "Moonshot AI", ["moonshotai", "moonshot", "moonshot-ai"],
      #"^(?:kimi|moonshot)"#),
    rule(
      "zai", "Z.ai", ["zai", "z-ai", "zai-org", "zhipuai", "zhipu", "thudm"],
      #"^(?:zai-)?(?:glm|chatglm|autoglm|codegeex)"#),
    rule("alibaba", "Alibaba / Qwen", ["alibaba", "qwen", "dashscope"], #"^(?:qwen|qwq|qvq)"#),
    rule(
      "meta", "Meta", ["meta", "meta-llama", "facebook"],
      #"^(?:(?:meta-|code)?llama(?!.*nemotron)|muse-spark)"#),
    rule("deepseek", "DeepSeek", ["deepseek", "deepseek-ai"], #"^deepseek"#),
    rule(
      "mistral", "Mistral AI", ["mistral", "mistralai"],
      #"^(?:open-)?(?:mistral|mixtral|codestral|devstral|magistral|ministral|pixtral|voxtral)"#),
    rule("minimax", "MiniMax", ["minimax", "minimaxai"], #"^minimax"#),
    rule("amazon", "Amazon", ["amazon"], #"^(?:nova|titan)-"#),
    rule("cohere", "Cohere", ["cohere", "cohereforai", "coherelabs"], #"^(?:command|c4ai|aya)"#),
    rule("microsoft", "Microsoft", ["microsoft"], #"^(?:phi-?\d|mai-)"#),
    rule("nvidia", "NVIDIA", ["nvidia"], #"nemotron"#),
    rule("bytedance", "ByteDance", ["bytedance", "bytedance-seed"], #"^(?:doubao|seed-)"#),
    rule("xiaomi", "Xiaomi", ["xiaomi", "xiaomimimo"], #"^mimo"#),
    rule("perplexity", "Perplexity", ["perplexity"], #"^sonar"#),
    rule("ibm", "IBM", ["ibm", "ibm-granite"], #"^granite"#),
  ]

  private static func rule(_ id: String, _ label: String, _ namespaces: [String], _ models: String)
    -> Rule
  { Rule(creator: Self(id: id, label: label), namespaces: namespaces, models: models) }

  private static let pathSegments: Set<String> = ["accounts", "models"]

  static func of(id: String, model: String?, displayName: String?) -> Self {
    var references = [model, id].compactMap(\.self)
    if !references.contains(where: { $0.split(separator: "/").count > 2 }) {
      references += [displayName].compactMap(\.self)
    }
    return references.lazy.compactMap(rule(for:)).first?.creator ?? .other
  }

  var rank: Int { Self.rules.firstIndex { $0.creator == self } ?? Self.rules.count }

  private static func rule(for reference: String) -> Rule? {
    var segments = reference.trimmingCharacters(in: .whitespaces).lowercased()
      .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
      .split(separator: "/").map { segment in
        String(segment.hasPrefix("~") || segment.hasPrefix("@") ? segment.dropFirst() : segment)
      }
      .filter { !$0.isEmpty && !pathSegments.contains($0) }
    guard let name = segments.popLast() else { return nil }
    let local = name
      .replacingOccurrences(
        of: #"^(?:databricks-|system\.ai\.)"#, with: "", options: .regularExpression
      )
      .replacingOccurrences(
        of: #"^(?:us|us-gov|eu|apac|jp|au|ca|in|global)\."#, with: "", options: .regularExpression)
    if let dot = local.firstIndex(of: "."), let vendor = namespace(String(local[..<dot])) {
      return vendor
    }
    let owner = segments.last.flatMap(namespace)
    if let owner, segments.count > 1 { return owner }
    return rules.first { local.range(of: $0.models, options: .regularExpression) != nil } ?? owner
  }

  private static func namespace(_ name: String) -> Rule? {
    rules.first { $0.namespaces.contains(name) }
  }

  static func groups(_ models: [ModelOption]) -> [(creator: ModelCreator, models: [ModelOption])] {
    guard models.count >= browseMinimum else { return [(.other, models)] }
    var order: [ModelCreator] = []
    var grouped: [ModelCreator: [ModelOption]] = [:]
    for model in models {
      let creator = of(id: model.id, model: model.model, displayName: model.displayName)
      if grouped[creator] == nil { order.append(creator) }
      grouped[creator, default: []].append(model)
    }
    guard order.count > 1 else { return [(.other, models)] }
    return order.sorted { $0.rank < $1.rank }.map { ($0, grouped[$0] ?? []) }
  }
}
