import CoreGraphics
import Foundation
import OmnigentPlatform

/// Menus can stay open while the host supplies a new set of actions for the same visible choices.
final class ComposerMenuBindings {
  private(set) var current = ComposerActions(send: {})

  func update(_ actions: ComposerActions) { current = actions }

  var forwarded: ComposerActions {
    var result = ComposerActions(send: {})
    if current.selectAgent != nil {
      result.selectAgent = { [weak self] in self?.current.selectAgent?($0) }
    }
    if current.selectModel != nil {
      result.selectModel = { [weak self] in self?.current.selectModel?($0) }
    }
    if current.selectEffort != nil {
      result.selectEffort = { [weak self] in self?.current.selectEffort?($0) }
    }
    let extras = current.extras
    if extras.createAgent != nil {
      result.extras.createAgent = { [weak self] in self?.current.extras.createAgent?() }
    }
    if extras.importAgentBundle != nil {
      result.extras.importAgentBundle = { [weak self] in self?.current.extras.importAgentBundle?() }
    }
    if extras.setSmartRouting != nil {
      result.extras.setSmartRouting = { [weak self] in self?.current.extras.setSmartRouting?($0) }
    }
    if extras.selectHost != nil {
      result.extras.selectHost = { [weak self] in self?.current.extras.selectHost?($0) }
    }
    if extras.connectHost != nil {
      result.extras.connectHost = { [weak self] in self?.current.extras.connectHost?() }
    }
    result.extras.isPlanOn = extras.isPlanOn
    if extras.togglePlan != nil {
      result.extras.togglePlan = { [weak self] in self?.current.extras.togglePlan?() }
    }
    return result
  }

  struct Options: Equatable {
    let agent: Bool
    let model: Bool
    let effort: Bool
    let create: Bool
    let bundle: Bool
    let routing: Bool
    let host: Bool
    let connect: Bool
    let plan: Bool
    let canTogglePlan: Bool

    init(_ actions: ComposerActions) {
      agent = actions.selectAgent != nil
      model = actions.selectModel != nil
      effort = actions.selectEffort != nil
      create = actions.extras.createAgent != nil
      bundle = actions.extras.importAgentBundle != nil
      routing = actions.extras.setSmartRouting != nil
      host = actions.extras.selectHost != nil
      connect = actions.extras.connectHost != nil
      plan = actions.extras.isPlanOn
      canTogglePlan = actions.extras.togglePlan != nil
    }
  }
}

struct ComposerBarStyle: Equatable {
  let appearance: TranscriptAppearance
  let layout: ComposerLayoutStyle
  let width: LayoutWidth
  let size: InterfaceTextSize
  let dark: Bool
  let rtl: Bool
  let enabled: Bool
  let portrait: Bool
  let locale: Locale
  let flat: Bool
  let theme: OmnigentTheme
  let modelInToolbar: Bool
  let approvalsInToolbar: Bool
  let managesHosts: Bool

  init(_ context: NativeViewContext) {
    appearance = context.transcriptAppearance
    layout = context.composerLayoutStyle
    width = context.layoutWidth
    size = context.dynamicTypeSize
    dark = context.isDark
    rtl = context.isRightToLeft
    enabled = context.isEnabled
    portrait = context.usesPhonePortraitComposer
    locale = context.locale
    flat = context.flattensGlass
    theme = context.omnigentTheme
    modelInToolbar = context.showsModelInSessionToolbar
    approvalsInToolbar = context.showsApprovalsInSessionToolbar
    managesHosts = context.remoteHostProviderSource != nil
  }
}

/// A stable layout for the touch tray, desktop footer or CLI status line. The live regions
/// have independent content so activity changes do not replace menus or dismiss popovers.
final class ComposerStatus: NativeSlot {
  enum Kind { case footer, tray, cli }

  let menus = ComposerMenuBindings()
  let model = NativeSlot(frame: .zero)
  let approvals = NativeSlot(frame: .zero)
  let indicators: ComposerIndicatorsView.Body
  let requests = NativeSlot(frame: .zero)
  let usage = NativeSlot(frame: .zero)
  let goal = NativeSlot(frame: .zero)
  let kind: Kind
  private var layout: Layout?
  private var configuration: ComposerConfiguration?
  private var lastUsage: Usage?
  private var lastGoal: ComposerGoal?
  private var canOpenGoal = false

  init(_ kind: Kind) {
    self.kind = kind
    indicators = ComposerIndicatorsView.Body(wraps: kind == .footer)
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private struct Usage: Equatable {
    let fraction: Double?
    let tokens: ContextTokens?
  }

  private struct Layout: Equatable {
    let style: ComposerBarStyle
    let options: ComposerMenuBindings.Options
    let purpose: ComposerPurpose
    let hosts: ComposerHosts?
    let hasModel: Bool
    let context: ExecutionContext?
    let directory: String?
    let branch: String?
    let hasIndicators: Bool
    let hasRequests: Bool
    let hasUsage: Bool
    let hasGoal: Bool
    let hasApproval: Bool
    let isEditable: Bool
    let readOnly: Bool
    let running: Bool
    let fillsWindow: Bool
    let details: Bool
    let warnings: [String]
    let palette: CLIPalette?
  }

  func apply(
    _ state: ComposerViewState, actions: ComposerActions, in context: NativeViewContext,
    isEditable: Bool, details: Bool = false, warnings: [String] = [],
    build: () -> NativeView
  ) {
    menus.update(actions)
    let tray = state.tray
    let links = actions.extras.indicators
    let cli = kind == .cli
    var items = tray?.indicators ?? .init()
    if cli { items.goal = nil }
    let key = Layout(
      style: ComposerBarStyle(context), options: .init(actions), purpose: state.purpose,
      hosts: state.hosts, hasModel: state.configuration != nil, context: state.context,
      directory: tray?.directory, branch: tray?.branch, hasIndicators: !items.isEmpty,
      hasRequests: tray?.pullRequest != nil, hasUsage: tray?.contextFraction != nil,
      hasGoal: cli && tray?.indicators.goal != nil,
      hasApproval: cli ? state.approvalModes?.selected != nil : state.approvalModes != nil,
      isEditable: isEditable, readOnly: state.isReadOnly,
      running: cli && state.isRunning, fillsWindow: context.composerFillsWindow,
      details: details, warnings: warnings, palette: cli ? context.cliPalette : nil)
    let restyle = layout?.style != key.style || layout?.palette != key.palette
    configureUsage(tray, restyle: restyle, in: context)
    if cli { configureGoal(tray?.indicators.goal, restyle: restyle, in: context) }
    indicators.apply(.init(indicators: items, actions: links, wraps: kind == .footer), in: context)
    if let tray, let label = tray.pullRequest {
      ComposerPullRequestChip(
        label: label, status: tray.pullRequestStatus, preview: tray.pullRequestPreview,
        open: links.openPullRequests, openOne: links.openPullRequest
      ).mount(in: requests, context: context)
    } else {
      requests.content = nil
    }
    configureApproval(state.approvalModes, editable: isEditable, restyle: restyle, in: context)
    let rebuild = layout != key
    if rebuild || configuration != state.configuration {
      configuration = state.configuration
      configureModel(key, in: context)
    }
    if rebuild {
      layout = key
      content = build()
    }
  }

  private func configureUsage(_ tray: ComposerTray?, restyle: Bool, in context: NativeViewContext) {
    let next = Usage(fraction: tray?.contextFraction, tokens: tray?.contextTokens)
    guard restyle || lastUsage != next else { return }
    lastUsage = next
    usage.content = next.fraction.map { fraction in
      if kind == .cli { return CLIStatusLine.contextUsage(fraction, in: context) }
      return ComposerTrayView.contextUsage(
        fraction, tokens: next.tokens,
        showsPercent: kind == .tray && context.layoutWidth != .compact, in: context)
    }
  }

  private func configureModel(_ layout: Layout, in context: NativeViewContext) {
    let cli = kind == .cli
    guard let configuration, kind != .tray, !cli || !context.showsModelInSessionToolbar else {
      model.content = nil
      return
    }
    let menu = ConfigurationMenu(
      configuration: configuration, actions: menus.forwarded,
      isCompact: !cli && context.layoutWidth == .compact,
      showsAgent: !cli && layout.purpose == .start)
    let enabled = layout.isEditable && context.isEnabled && (!cli || !layout.readOnly)
    let values = context.setting(\.isEnabled, enabled)
    if menu.showsAgent {
      model.content = menu.makeView(in: values)
      return
    }
    #if os(macOS)
      let width = menu.isCompact ? Theme.Control.compactModelWidth : Theme.Control.modelWidth
      let style: MacConfigurationMenu.Style =
        cli
        ? .statusLine(points: CLIFontSize(context).points) : .footer(modelWidth: width)
      model.mount(MacConfigurationMenu(menu: menu, style: style), in: values)
    #else
      model.content =
        cli
        ? CLIStatusLine.model(menu, in: values) : menu.makeView(in: values)
    #endif
  }

  private func configureGoal(_ current: ComposerGoal?, restyle: Bool, in context: NativeViewContext)
  {
    let enabled = menus.current.extras.indicators.openGoal != nil
    guard restyle || lastGoal != current || canOpenGoal != enabled else { return }
    lastGoal = current
    canOpenGoal = enabled
    var open: (@MainActor () -> Void)?
    if enabled { open = { [weak menus] in menus?.current.extras.indicators.openGoal?() } }
    goal.content = current.map {
      ComposerGoalButton(goal: $0, open: open).makeView(in: context)
    }
  }

  private var approvalLabel: ApprovalModeOption?

  private func configureApproval(
    _ modes: ApprovalModes?, editable: Bool, restyle: Bool, in context: NativeViewContext
  ) {
    guard let modes, kind != .tray else {
      approvalLabel = nil
      approvals.content = nil
      return
    }
    let select = menus.current.extras.selectApprovalMode
    if kind == .cli, select == nil, let mode = modes.selected {
      guard restyle || approvalLabel != mode else { return }
      approvalLabel = mode
      let palette = context.cliPalette
      approvals.content = contentLabel(
        mode.label, font: context.cliFont(),
        color: mode.risk == .fullAccess ? palette.needsYou.color : palette.dim.color, lines: 1)
    } else {
      approvalLabel = nil
      let style: NativeApprovalMenu.Style =
        kind == .cli
        ? .statusLine(points: CLIFontSize(context).points) : .footer
      let enabled = context.isEnabled && (kind == .cli || editable) && select != nil
      approvals.mount(
        NativeApprovalMenu(modes: modes, style: style, select: select),
        in: context.setting(\.isEnabled, enabled))
    }
  }
}
