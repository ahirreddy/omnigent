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

/// Who made a model, as opposed to who serves it (Claude through Bedrock is Anthropic), as the
/// web's `modelCreators` reads it from a catalog row's ids: a `<creator>/<model>` namespace, a
/// Bedrock `<creator>.<model>` prefix, then the model name. The model menu groups long catalogs
/// by it.
nonisolated struct ModelCreator: Hashable, Sendable {
  /// A stable id.
  let id: String
  /// Its name.
  let label: String

  /// Unknown ids stay selectable under this group, which sorts last.
  static let other = Self(id: "other", label: "Other models")

  /// Catalogs at least this long group by creator when they span creators.
  static let browseMinimum = 10

  private struct Rule {
    let creator: ModelCreator
    let namespaces: [String]
    /// A regular expression the lowercased model name matches.
    let models: String
  }

  // Display order. Patterns run against the lowercased name once serving prefixes are removed.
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
  {
    Rule(creator: Self(id: id, label: label), namespaces: namespaces, models: models)
  }

  /// Path segments that are neither a host nor an organization (`accounts/…/models/<model>`).
  private static let pathSegments: Set<String> = ["accounts", "models"]

  /// The creator of a catalog row, or ``other`` when its ids don't name one.
  /// - Parameters:
  ///   - id: The row's id.
  ///   - model: Its provider model name.
  ///   - displayName: Its display name.
  /// - Returns: The creator.
  static func of(id: String, model: String?, displayName: String?) -> Self {
    var references = [model, id].compactMap(\.self)
    // Under an organization (`host/<org>/<model>`) a display name may name a fine-tune's base.
    if !references.contains(where: { $0.split(separator: "/").count > 2 }) {
      references += [displayName].compactMap(\.self)
    }
    return references.lazy.compactMap(rule(for:)).first?.creator ?? .other
  }

  /// The groups' order: the rules' order, then ``other``.
  var rank: Int { Self.rules.firstIndex { $0.creator == self } ?? Self.rules.count }

  private static func rule(for reference: String) -> Rule? {
    var segments = reference.trimmingCharacters(in: .whitespaces).lowercased()
      .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
      .split(separator: "/").map { segment in
        String(segment.hasPrefix("~") || segment.hasPrefix("@") ? segment.dropFirst() : segment)
      }
      .filter { !$0.isEmpty && !pathSegments.contains($0) }
    guard let name = segments.popLast() else { return nil }
    let local =
      name
      .replacingOccurrences(
        of: #"^(?:databricks-|system\.ai\.)"#, with: "", options: .regularExpression
      )
      .replacingOccurrences(
        of: #"^(?:us|us-gov|eu|apac|jp|au|ca|in|global)\."#, with: "", options: .regularExpression)
    if let dot = local.firstIndex(of: "."), let vendor = namespace(String(local[..<dot])) {
      return vendor
    }
    let owner = segments.last.flatMap(namespace)
    // Under a host the organization published the model; a lone leading namespace is usually
    // the serving provider, so the model's name wins.
    if let owner, segments.count > 1 { return owner }
    return rules.first { local.range(of: $0.models, options: .regularExpression) != nil } ?? owner
  }

  private static func namespace(_ name: String) -> Rule? {
    rules.first { $0.namespaces.contains(name) }
  }
}

nonisolated extension ModelCreator {
  /// `models` by creator, in the groups' order with catalog order within; a single group when
  /// the catalog is shorter than ``browseMinimum`` or one creator made it all.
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

struct SmartRoutingToggle {
  let configuration: ComposerConfiguration
  let set: (@MainActor (Bool) -> Void)?

  var entry: TabMenuEntry? {
    guard configuration.smartRouting != .unavailable, let set else { return nil }
    let enabled = configuration.isSmartRoutingOn
    return .action(
      .init(
        title: ComposerConfiguration.smartRoutingTitle,
        symbol: enabled ? "checkmark" : "wand.and.sparkles", identifier: "composer-smart-routing",
        help: "Picks the model and effort for each turn", enabled: configuration.acceptsChanges
      ) {
        set(!enabled)
      })
  }
}

#if os(macOS)
  /// The session's model and effort stay in the composer. Only an open menu needs the catalog.
  struct MacConfigurationMenu: NativeControlConfiguration {
    typealias Control = MacConfigurationButton
    typealias Coordinator = Void
    enum Style: Equatable {
      case footer(modelWidth: CGFloat?)
      case statusLine(points: CGFloat)
    }

    let menu: ConfigurationMenu
    let style: Style

    func makeControl(context: Context) -> MacConfigurationButton {
      MacConfigurationButton(frame: .zero)
    }

    func refresh(_ button: MacConfigurationButton, context: Context) {
      let environment = context.environment
      let configuration = menu.configuration
      button.items = menu
      let enabled = environment.isEnabled && !configuration.isApplying
      if button.isEnabled != enabled { button.isEnabled = enabled }
      button.update(configuration, style: style, environment: environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacConfigurationButton, context: Context
    ) -> CGSize? {
      let size = nsView.intrinsicContentSize
      guard let width = proposal.width else { return size }
      let limit = menu.isCompact ? nsView.maximumFooterWidth : size.width
      return CGSize(width: min(width, limit), height: size.height)
    }

    static func releaseControl(_ button: MacConfigurationButton, coordinator: ()) {
      button.items = nil
    }
  }

  final class MacConfigurationButton: MacPressButton {
    var items: ConfigurationMenu? {
      didSet {
        guard let items else {
          trackingMenu?.cancelTracking()
          return
        }
        if let trackingMenu {
          trackingMenu.removeAllItems()
          MacTabMenu.append(items.menuContent, to: trackingMenu)
        }
      }
    }
    private weak var trackingMenu: NSMenu?
    private struct Face: Equatable {
      let style: MacConfigurationMenu.Style
      let configuration: ComposerConfiguration
      let enabled: Bool
      let rtl: Bool
      let locale: Locale
      let ink: NSColor
      let warning: NSColor?
    }
    private var face: Face?
    private let model = NSTextField(labelWithString: "")
    private let effort = NSTextField(labelWithString: "")
    private var indicator: NSView?
    private var maximumModelWidth: CGFloat = .infinity
    private var spacing: CGFloat = 0
    private var inset: CGSize = .zero
    private var rightToLeft = false
    private var idealSize = CGSize.zero
    private var modelDrawingWidth: CGFloat = 0
    private var trailingWidth: CGFloat = 0

    override init(frame: CGRect) {
      super.init(frame: frame)
      cell = AccessibleCell(textCell: "")
      title = ""
      isBordered = false
      bezelStyle = .regularSquare
      target = self
      action = #selector(openMenu)
      setAccessibilityRole(.popUpButton)
      setAccessibilityIdentifier("composer-configuration")
      cell?.setAccessibilityRole(.popUpButton)
      cell?.setAccessibilityIdentifier("composer-configuration")
      model.lineBreakMode = .byTruncatingMiddle
      for label in [model, effort] {
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        addSubview(label)
      }
      effort.textColor = .secondaryLabelColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(
      _ configuration: ComposerConfiguration, style: MacConfigurationMenu.Style,
      environment: NativeViewContext
    ) {
      let ink: NSColor
      switch style {
      case .statusLine: ink = environment.cliPalette.strong.platformColor
      case .footer: ink = .labelColor
      }
      let next = Face(
        style: style, configuration: configuration,
        enabled: isEnabled, rtl: environment.layoutDirection == .rightToLeft,
        locale: environment.locale,
        ink: ink,
        warning: configuration.errorMessage == nil
          ? nil : Theme.warning.resolve(in: environment))
      guard face != next else { return }
      face = next
      show(next)
    }

    private func show(_ next: Face) {
      let configuration = next.configuration
      let title = configuration.title
      model.textColor = next.ink
      alphaValue = isEnabled ? 1 : 0.5
      let label = String(localized: "Agent, model and effort, \(title)", locale: next.locale)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
      switch next.style {
      case .footer(let cap):
        let font = NSFont.preferredFont(forTextStyle: .callout)
        model.font = font
        effort.font = font
        let name = configuration.modelTitle
        if model.stringValue != name { model.stringValue = name }
        let value = configuration.effortTitle ?? ""
        if effort.stringValue != value { effort.stringValue = value }
        maximumModelWidth = cap ?? .infinity
        inset = CGSize(width: Theme.Spacing.extraSmall, height: Theme.Spacing.tiny)
        spacing = Theme.Spacing.small
        toolTip = String(
          localized: "Agent, model and effort: \(title) (Control-Shift-M)",
          locale: next.locale)
        setAccessibilityHelp(
          String(
            localized: "Chooses the agent, then its model and reasoning effort",
            locale: next.locale))
        updateIndicator(
          applying: configuration.isApplying, warningColor: next.warning)
      case .statusLine(let points):
        model.font = .monospacedSystemFont(ofSize: points, weight: .regular)
        let text = [configuration.modelTitle, configuration.effortTitle?.lowercased()].compactMap(
          \.self
        ).joined(separator: " ")
        if model.stringValue != text { model.stringValue = text }
        effort.stringValue = ""
        maximumModelWidth = .infinity
        inset = .zero
        spacing = 0
        toolTip = String(localized: "Agent, model and effort: \(title)", locale: next.locale)
        setAccessibilityHelp(toolTip)
        updateIndicator(applying: false, warningColor: nil)
      }
      cell?.setAccessibilityHelp(accessibilityHelp())
      effort.isHidden = effort.stringValue.isEmpty
      updateSize()
      rightToLeft = next.rtl
      needsLayout = true
    }

    private func updateSize() {
      let oldSize = idealSize
      let modelSize = model.intrinsicContentSize
      modelDrawingWidth = ceil(model.cell?.cellSize.width ?? modelSize.width)
      let indicatorSize = indicator?.intrinsicContentSize
      trailingWidth =
        (effort.isHidden ? 0 : effort.intrinsicContentSize.width + spacing)
        + (indicatorSize.map { $0.width + spacing } ?? 0)
      idealSize = CGSize(
        width: ceil(min(maximumModelWidth, modelSize.width) + trailingWidth + inset.width * 2),
        height: ceil(max(modelSize.height, indicatorSize?.height ?? 0) + inset.height * 2))
      if oldSize != idealSize { invalidateIntrinsicContentSize() }
    }

    private func updateIndicator(applying: Bool, warningColor: NSColor?) {
      if applying {
        guard !(indicator is NSProgressIndicator) else { return }
        let progress = NSProgressIndicator()
        progress.style = .spinning
        progress.controlSize = .mini
        progress.startAnimation(nil)
        replaceIndicator(progress)
      } else if let warningColor {
        let warning = indicator as? NSImageView ?? NSImageView()
        if warning !== indicator {
          warning.image = NSImage(
            systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
          replaceIndicator(warning)
        }
        warning.contentTintColor = warningColor
      } else if indicator != nil {
        replaceIndicator(nil)
      }
    }

    private func replaceIndicator(_ view: NSView?) {
      indicator?.removeFromSuperview()
      indicator = view
      if let view {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      needsLayout = true
    }

    var maximumFooterWidth: CGFloat {
      guard maximumModelWidth.isFinite else { return idealSize.width }
      return ceil(maximumModelWidth + trailingWidth + inset.width * 2)
    }

    override var intrinsicContentSize: CGSize { idealSize }

    override var firstBaselineOffsetFromTop: CGFloat {
      inset.height + model.firstBaselineOffsetFromTop
    }

    override func layout() {
      super.layout()
      var leading = inset.width
      let available = max(0, bounds.width - inset.width * 2)
      func place(_ view: NSView, width: CGFloat) {
        // Let the cell's drawing margins use the button padding without displacing other controls.
        let drawnWidth = view === model ? min(width + inset.width * 2, modelDrawingWidth) : width
        let height = view.intrinsicContentSize.height
        let originX = rightToLeft ? bounds.width - leading - width : leading
        view.frame = CGRect(
          x: originX + (width - drawnWidth) / 2, y: (bounds.height - height) / 2,
          width: drawnWidth, height: height)
        leading += width + spacing
      }
      place(
        model,
        width: min(
          maximumModelWidth, max(0, available - trailingWidth)))
      if !effort.isHidden {
        place(
          effort,
          width: min(
            effort.intrinsicContentSize.width, max(0, bounds.width - leading - inset.width)))
      }
      if let indicator { place(indicator, width: indicator.intrinsicContentSize.width) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }

    @objc private func openMenu() { _ = accessibilityPerformShowMenu() }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let items else { return false }
      let menu = NSMenu()
      MacTabMenu.append(items.menuContent, to: menu)
      trackingMenu = menu
      defer { trackingMenu = nil }
      return menu.popUp(
        positioning: nil, at: CGPoint(x: rightToLeft ? bounds.maxX : bounds.minX, y: bounds.minY),
        in: self)
    }
  }
#endif
