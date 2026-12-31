import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import os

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
  func makeView(in ctx: NativeViewContext) -> NativeView {
    guard ctx.composerLayoutStyle == .card else { return combined(in: ctx) }
    return showsAgent ? startMenus(in: ctx) : footerMenus(in: ctx)
  }
  func statusLineView(in ctx: NativeViewContext) -> NativeView {
    let values = ctx.setting(\.isEnabled, ctx.isEnabled && !configuration.isApplying)
    let title = [configuration.modelTitle, configuration.effortTitle?.lowercased()]
      .compactMap(\.self).joined(separator: " ")
    let text = contentLabel(
      title, font: values.cliFont(), color: values.cliPalette.strong.color, lines: 1)
    let name = "Agent, model and effort, \(configuration.title)"
    let help = "Agent, model and effort: \(configuration.title)"
    let button = contentMenu(name, symbol: nil, in: values) { menuContent }
      .composerMeta(id: "composer-configuration", help: help)
    return ComposerMenuFace(text, trigger: button)
  }
  private func combined(in ctx: NativeViewContext) -> NativeView {
    let (portrait, touch) = (ctx.usesPhonePortraitComposer, ctx.composerLayoutStyle == .touch)
    let pad: ContentInsets = .edges(portrait ? Gap.small : Gap.extraSmall, 0)
    let line = hRow(touch ? Gap.extraSmall : 6, insets: pad)
    if touch && !portrait {
      let harness = configuration.harness ?? configuration.selectedAgent?.harness
      line.append(HarnessGlyph(harness: harness, size: 15).makeView(in: ctx), fixed: 15)
      if !isCompact {
        line.append(contentLabel(configuration.agentTitle, font: Theme.Typography.label, lines: 1))
        line.append(ctx.formDetail("·"))
      }
    } else if touch && portrait && showsAgent {
      line.append(
        contentLabel(configuration.agentTitle, font: ctx.font(.subheadline), lines: 1))
      line.append(ctx.formDetail("·"))
    }
    if showsModel || portrait || !touch {
      let font =
        portrait ? ctx.font(.subheadline) : (touch ? Theme.Typography.label : ctx.font(.callout))
      let color: NativeColor =
        touch && configuration.isModelInherited && !portrait ? .secondaryText : .primaryText
      let title = contentLabel(configuration.modelTitle, font: font, color: color, lines: 1)
      title.lineBreakMode = touch && !portrait ? .byTruncatingTail : .byTruncatingMiddle
      line.append(title, share: 1, hugs: true)
    }
    if let effort = configuration.effortTitle, !isCompact || portrait || !touch {
      line.append(ctx.muted(effort, lines: 1))
    }
    if let status = statusIndicator(in: ctx) { line.append(status) }
    if touch && !portrait { line.append(contentIcon("chevron.down", size: 10)) }
    let values = ctx.setting(\.isEnabled, ctx.isEnabled && !configuration.isApplying)
    let name = "Agent, model and effort, \(configuration.title)"
    let help = "Agent, model and effort: \(configuration.title) (Control-Shift-M)"
    let trigger = contentMenu(name, symbol: nil, in: values) { menuContent }
      .composerMeta(id: "composer-configuration", help: help)
    return ComposerMenuFace(line, trigger: trigger)
  }
  private func footerMenus(in ctx: NativeViewContext) -> NativeView {
    let values = ctx.setting(\.isEnabled, ctx.isEnabled && !configuration.isApplying)
    let hasEffortMenu =
      actions.selectEffort != nil && !configuration.efforts.isEmpty && !configuration.isSmartRoutingOn
    let showEffortChip = configuration.effortTitle != nil || hasEffortMenu
    let modelEntries: @MainActor () -> [TabMenuEntry] = {
      if showEffortChip && hasEffortMenu {
        let groups = [agentChoices, modelChoices].filter { !$0.isEmpty }
        return availableChoices(Array(groups.joined(separator: [.divider])))
      }
      return menuContent
    }
    let canOpenModel = values.isEnabled && !modelEntries().isEmpty
    var items: [NativeView] = [
      pillChip(
        "Model", value: configuration.modelTitle, id: "composer-configuration",
        help: "Model: \(configuration.modelTitle) (Control-Shift-M)",
        clickable: canOpenModel, muted: false, in: values, entries: modelEntries)
    ]
    if showEffortChip {
      let effortValue = configuration.effortTitle ?? "Effort"
      let effCtx = values.setting(\.isEnabled, values.isEnabled && !configuration.isSmartRoutingOn)
      let canOpenEffort = effCtx.isEnabled && hasEffortMenu
      items.append(
        pillChip(
          "Effort", value: effortValue, id: "composer-effort-menu",
          help: "Reasoning effort: \(effortValue)",
          clickable: canOpenEffort, muted: !canOpenEffort, in: effCtx
        ) { availableChoices(effortChoices) })
    }
    if let status = statusIndicator(in: ctx) { items.append(status) }
    return hRow(6, items)
  }
  private func pillChip(
    _ title: String, value: String, id: String, help: String, icon: NativeView? = nil,
    clickable: Bool, muted: Bool, in ctx: NativeViewContext,
    entries: @escaping @MainActor () -> [TabMenuEntry]
  ) -> NativeView {
    let face = hRow(5, insets: .edges(8, 3))
    if let icon { face.append(icon, fixed: 14) }
    let label = ctx.text(
      value, style: .callout, color: muted ? .secondaryText : .primaryText, lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    let cap = isCompact ? Theme.Control.compactModelWidth : Theme.Control.modelWidth
    face.append(label, fixed: min(cap, label.contentSizeThatFits().width))
    if clickable {
      face.append(contentIcon("chevron.down", size: 9, color: .secondaryText))
    }
    let trigger = contentMenu("\(title), \(value)", symbol: nil, in: ctx, entries: entries)
      .composerMeta(id: id, help: help)
    trigger.isEnabled = clickable
    return ComposerChipPill(ComposerMenuFace(face, trigger: trigger), clickable: clickable, in: ctx)
  }
  private func startMenus(in ctx: NativeViewContext) -> NativeView {
    let raw = ctx.settingsDefaults.string(forKey: InterfacePreferences.harnessIconKey)
    let style = raw.flatMap(HarnessIconStyle.init(rawValue:)) ?? .default
    let harness = configuration.harness ?? configuration.selectedAgent?.harness
    let icon =
      style == .hidden
      ? nil
      : HarnessIcon(harness: harness, style: style.resolved(isActive: true), size: 14)
        .makeView(in: ctx)
    var chips = [
      startChip(
        "Agent", value: configuration.agentTitle, id: "composer-configuration", icon: icon, in: ctx
      ) { agentChoices }
    ]
    if actions.selectModel != nil,
      !configuration.visibleModels.isEmpty || configuration.smartRouting != .unavailable
    {
      chips.append(
        startChip("Model", value: configuration.modelTitle, id: "composer-model-menu", in: ctx) {
          modelChoices
        })
    }
    if actions.selectEffort != nil, !configuration.efforts.isEmpty {
      let effCtx = ctx.setting(\.isEnabled, ctx.isEnabled && !configuration.isSmartRoutingOn)
      let val = configuration.effortTitle ?? "Effort"
      chips.append(
        startChip("Effort", value: val, id: "composer-effort-menu", in: effCtx) { effortChoices })
    }
    if let status = statusIndicator(in: ctx) { chips.append(status) }
    return FlowLayout(spacing: Gap.small, views: chips)
  }
  private func startChip(
    _ title: String, value: String, id: String, icon: NativeView? = nil, in ctx: NativeViewContext,
    entries: @escaping @MainActor () -> [TabMenuEntry]
  ) -> NativeView {
    let menuEntries = entries()
    let clickable = ctx.isEnabled && !configuration.isApplying && !menuEntries.isEmpty
    return pillChip(
      title, value: value, id: id, help: "\(title): \(value)", icon: icon,
      clickable: clickable, muted: !clickable, in: ctx
    ) { availableChoices(entries()) }
  }
  func statusIndicator(in ctx: NativeViewContext) -> NativeView? {
    if configuration.isApplying { return inspectorSpinner(compact: true) }
    guard let error = configuration.errorMessage else { return nil }
    return contentIcon("exclamationmark.triangle.fill", size: 12, color: ctx.tint(Theme.warning))
      .composerMeta(label: "Model list unavailable", help: error)
  }
  var menuContent: [TabMenuEntry] {
    let groups = [agentChoices, modelChoices, effortChoices].filter { !$0.isEmpty }
    return availableChoices(Array(groups.joined(separator: [.divider])))
  }
  func availableChoices(_ choices: [TabMenuEntry]) -> [TabMenuEntry] {
    (configuration.busyReason.map { [note($0), .divider] } ?? []) + choices
      + (configuration.errorMessage.map { [.divider, note($0)] } ?? [])
  }
  private func note(_ title: String) -> TabMenuEntry { .item(title, enabled: false) {} }
  var agentChoices: [TabMenuEntry] {
    guard let select = actions.selectAgent, !configuration.harnessChoices.isEmpty else { return [] }
    if configuration.agentGroups.isEmpty {
      return [note("Agent")] + agentRows(configuration.harnessChoices, select)
    }
    func group(_ kind: AgentPickerGroup) -> [HarnessChoice] {
      configuration.harnessChoices.filter { configuration.agentGroups[$0.id] == kind }
    }
    let (primary, others) = (group(.harness), group(.otherHarness))
    let (agents, custom) = (group(.agent), group(.custom))
    var entries: [TabMenuEntry] = []
    if !primary.isEmpty || !others.isEmpty {
      entries += [note("Harnesses")] + agentRows(primary, select)
      if !others.isEmpty {
        let rows = agentRows(others, select)
        entries.append(
          .submenu(otherTitle(others), rows, identifier: "composer-agent-other-harnesses"))
      }
    }
    var extra = agentRows(custom, select)
    let hasManage = actions.extras.createAgent != nil || actions.extras.importAgentBundle != nil
    if !extra.isEmpty && hasManage { extra.append(.divider) }
    let ok = configuration.acceptsChanges
    if let create = actions.extras.createAgent {
      let item = TabMenuEntry.item(
        "Create Custom Agent\u{2026}", symbol: "plus", id: "composer-agent-create", enabled: ok,
        run: create)
      extra.append(item)
    }
    if let load = actions.extras.importAgentBundle {
      let item = TabMenuEntry.item(
        "Import Bundle\u{2026}", symbol: "square.and.arrow.down", id: "composer-agent-import",
        enabled: ok, run: load)
      extra.append(item)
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
  private func agentRows(_ rows: [HarnessChoice], _ select: @escaping @MainActor (String) -> Void)
    -> [TabMenuEntry]
  {
    rows.map { choice in
      let current = choice.id == configuration.selectedAgentId
      let ok = configuration.acceptsChanges && (current || choice.unavailableReason == nil)
      return .item(
        choice.name, symbol: current ? "checkmark" : nil, id: "composer-agent-\(choice.id)",
        help: choice.unavailableReason, enabled: ok
      ) { select(choice.id) }
    }
  }
  var modelChoices: [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    if configuration.smartRouting != .unavailable, let set = actions.extras.setSmartRouting {
      let active = configuration.isSmartRoutingOn
      let sym = active ? "checkmark" : "wand.and.sparkles"
      entries.append(
        .item(
          ComposerConfiguration.smartRoutingTitle, symbol: sym, id: "composer-smart-routing",
          help: "Picks the model and effort for each turn", enabled: configuration.acceptsChanges
        ) { set(!active) })
    }
    let models = configuration.visibleModels
    guard let select = actions.selectModel, !models.isEmpty else { return entries }
    let selected = configuration.pickedModelId
    func item(_ id: String?, _ title: String) -> TabMenuEntry {
      .item(
        title, symbol: selected == id ? "checkmark" : nil,
        id: "composer-model-picker-\(id ?? "default")", enabled: configuration.acceptsChanges
      ) { select(id) }
    }
    if !entries.isEmpty { entries.append(.divider) }
    entries += [note("Model"), item(nil, configuration.defaultModelTitle)]
    let groups = ModelCreator.groups(models)
    if groups.count <= 1 {
      entries += models.map { item($0.id, $0.label) }
    } else {
      for group in groups {
        let active = group.models.contains { $0.id == selected }
        entries.append(
          .submenu(
            group.creator.label, group.models.map { item($0.id, $0.label) },
            symbol: active ? "checkmark" : nil,
            identifier: "composer-model-creator-\(group.creator.id)"))
      }
    }
    return entries
  }
  var effortChoices: [TabMenuEntry] {
    guard let select = actions.selectEffort, !configuration.efforts.isEmpty else { return [] }
    let ok = configuration.acceptsChanges && !configuration.isSmartRoutingOn
    func item(_ id: String?, _ title: String) -> TabMenuEntry {
      .item(
        title, symbol: configuration.pickedEffort == id ? "checkmark" : nil,
        id: "composer-effort-\(id ?? "default")", enabled: ok
      ) { select(id) }
    }
    return [note("Effort"), item(nil, configuration.defaultEffortTitle)]
      + configuration.efforts.map { item($0, ComposerConfiguration.effortLabel($0)) }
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
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = super.preferredSize(in: limit)
    let minHeight: CGFloat = platformValue(mac: 24, ios: Theme.Control.target)
    return CGSize(width: size.width, height: max(minHeight, size.height))
  }
}
/// Subtle interactive pill chrome for clickable macOS composer footer controls.
final class ComposerChipPill: NativeSlot {
  private let clickable: Bool
  private let isDark: Bool
  private var hovered = false
  init(_ body: NativeView, clickable: Bool, in ctx: NativeViewContext) {
    (self.clickable, self.isDark) = (clickable, ctx.isDark)
    super.init(frame: .zero)
    content = body
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = 7
      layer?.cornerCurve = .continuous
      applyStyle()
      if clickable {
        _ = onHover { [weak self] inside in
          guard let self, self.hovered != inside else { return }
          self.hovered = inside
          self.applyStyle()
        }
      }
    #endif
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = super.preferredSize(in: limit)
    let minHeight: CGFloat = platformValue(mac: 24, ios: size.height)
    return CGSize(width: size.width, height: max(minHeight, size.height))
  }
  #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyStyle()
    }
    override func resetCursorRects() {
      super.resetCursorRects()
      if clickable { addCursorRect(bounds, cursor: .pointingHand) }
    }
    private func applyStyle() {
      guard clickable else {
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.borderWidth = 0
        return
      }
      effectiveAppearance.performAsCurrentDrawingAppearance {
        let fillAlpha: CGFloat = hovered ? (isDark ? 0.16 : 0.11) : (isDark ? 0.08 : 0.055)
        let strokeAlpha: CGFloat = hovered ? (isDark ? 0.26 : 0.18) : (isDark ? 0.14 : 0.10)
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(fillAlpha).cgColor
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(strokeAlpha).cgColor
        layer?.borderWidth = 0.5
      }
    }
  #endif
}
nonisolated struct ModelCreator: Hashable, Sendable {
  let id, label: String
  static let other = Self(id: "other", label: "Other models")
  static let browseMinimum = 10
  private struct Rule: Sendable {
    let creator: ModelCreator
    let namespaces: [String]
    let regex: NSRegularExpression
  }
  private static func compiled(_ pattern: String) -> NSRegularExpression {
    // All patterns below are static literals; invalid regexes fail loudly during development.
    // swiftlint:disable:next force_try
    try! NSRegularExpression(pattern: pattern)
  }
  private static let whitespaceRegex = compiled(#"\s+"#)
  private static let vendorPrefixRegex = compiled(#"^(?:databricks-|system\.ai\.)"#)
  private static let regionPrefixRegex = compiled(#"^(?:us|us-gov|eu|apac|jp|au|ca|in|global)\."#)
  private static let groupsCache = OSAllocatedUnfairLock<
    (models: [ModelOption], result: [(creator: ModelCreator, models: [ModelOption])])?
  >(initialState: nil)
  private static let rules: [Rule] = [
    rule(
      "anthropic", "Anthropic", ["anthropic"],
      #"^(?:claude|(?:opus|sonnet|haiku|fable)(?:$|[-\d\[]))"#),
    rule(
      "openai", "OpenAI", ["openai"], #"^(?:gpt|chatgpt|codex|o\d+(?:$|-)|text-embedding|whisper)"#),
    rule("google", "Google", ["google"], #"^(?:gemini|gemma|codegemma|learnlm)"#),
    rule("xai", "xAI", ["xai", "x-ai"], #"^grok"#),
    rule(
      "moonshotai", "Moonshot AI", ["moonshotai", "moonshot", "moonshot-ai"], #"^(?:kimi|moonshot)"#
    ),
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
  private static func rule(_ id: String, _ label: String, _ spaces: [String], _ models: String)
    -> Rule
  { Rule(creator: Self(id: id, label: label), namespaces: spaces, regex: compiled(models)) }
  private static let pathSegments: Set<String> = ["accounts", "models"]
  private static func replace(_ regex: NSRegularExpression, in text: String, with template: String)
    -> String
  {
    regex.stringByReplacingMatches(
      in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
  }
  static func of(id: String, model: String?, displayName: String?) -> Self {
    var refs = [model, id].compactMap(\.self)
    if !refs.contains(where: { $0.split(separator: "/").count > 2 }) {
      refs += [displayName].compactMap(\.self)
    }
    return refs.lazy.compactMap(rule(for:)).first?.creator ?? .other
  }
  var rank: Int { Self.rules.firstIndex { $0.creator == self } ?? Self.rules.count }
  private static func rule(for reference: String) -> Rule? {
    let normalized = replace(whitespaceRegex, in: reference.trimmedSpaces.lowercased(), with: "-")
    var segments = normalized.split(separator: "/").map { seg in
      String(seg.hasPrefix("~") || seg.hasPrefix("@") ? seg.dropFirst() : seg)
    }.filter { !$0.isEmpty && !pathSegments.contains($0) }
    guard let name = segments.popLast() else { return nil }
    let local = replace(
      regionPrefixRegex, in: replace(vendorPrefixRegex, in: name, with: ""), with: "")
    if let dot = local.firstIndex(of: "."), let vendor = namespace(String(local[..<dot])) {
      return vendor
    }
    let owner = segments.last.flatMap(namespace)
    if let owner, segments.count > 1 { return owner }
    let localRange = NSRange(local.startIndex..., in: local)
    return rules.first { $0.regex.firstMatch(in: local, range: localRange) != nil } ?? owner
  }
  private static func namespace(_ name: String) -> Rule? {
    rules.first { $0.namespaces.contains(name) }
  }
  static func groups(_ models: [ModelOption]) -> [(creator: ModelCreator, models: [ModelOption])] {
    guard models.count >= browseMinimum else { return [(.other, models)] }
    if let cached = groupsCache.withLock({ $0 }), cached.models == models { return cached.result }
    var (order, grouped) = ([ModelCreator](), [ModelCreator: [ModelOption]]())
    for model in models {
      let creator = of(id: model.id, model: model.model, displayName: model.displayName)
      if grouped[creator] == nil { order.append(creator) }
      grouped[creator, default: []].append(model)
    }
    let result: [(creator: ModelCreator, models: [ModelOption])] =
      order.count > 1 ? order.sorted { $0.rank < $1.rank }.map { ($0, grouped[$0] ?? []) }
      : [(.other, models)]
    groupsCache.withLock { $0 = (models, result) }
    return result
  }
}
