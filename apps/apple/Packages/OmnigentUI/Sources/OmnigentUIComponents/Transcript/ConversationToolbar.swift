import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  import QuartzCore
#else
  import UIKit
#endif
extension NativeViewContext {
  private enum HostsTag {}
  private enum CompactTag {}
  private enum PortraitTag {}
  private enum ModelTag {}
  private enum ApprovalsTag {}
  private enum VerticalTag {}
  var hostsConversationToolbar: Bool {
    get { self[FalseContextKey<HostsTag>.self] }
    set { self[FalseContextKey<HostsTag>.self] = newValue }
  }
  var usesCompactHeightComposer: Bool {
    get { self[FalseContextKey<CompactTag>.self] }
    set { self[FalseContextKey<CompactTag>.self] = newValue }
  }
  var usesPhonePortraitComposer: Bool {
    get { self[FalseContextKey<PortraitTag>.self] }
    set { self[FalseContextKey<PortraitTag>.self] = newValue }
  }
  var showsModelInSessionToolbar: Bool {
    get { self[FalseContextKey<ModelTag>.self] }
    set { self[FalseContextKey<ModelTag>.self] = newValue }
  }
  var showsApprovalsInSessionToolbar: Bool {
    get { self[FalseContextKey<ApprovalsTag>.self] }
    set { self[FalseContextKey<ApprovalsTag>.self] = newValue }
  }
  var usesVerticalSessionToolbar: Bool {
    get { self[FalseContextKey<VerticalTag>.self] }
    set { self[FalseContextKey<VerticalTag>.self] = newValue }
  }
}
let defaultTabCarriesViewSwitch = platformValue(mac: true, ios: false)
struct ConversationToolbarItems {
  let state: ConvState
  let extras: ConversationExtras
  let offersTerminal, tabsInTitlebar, isRegular: Bool
  var hasHinge = false
  var usesVerticalSessionToolbar = false
  var harnessMenus: SessionHarnessMenus?
  #if os(iOS)
    var composerConnection: ComposerConnectionNotice?
    var composerLiveness: SessionLivenessNotice?
    var reconnectSession: (@MainActor () -> Void)?
    var livenessActions = SessionLivenessActions()
  #endif
  let mode: NativeValue<SessionViewMode>
  let showsInspector: NativeValue<Bool>
  var dockedOverview: NativeValue<Bool>?
  let showsInfo: NativeValue<Bool>
  let showShare: @MainActor () -> Void
  var creatorAction: TabMenuEntry.Item?
  let titleMenu: @MainActor () -> [TabMenuEntry]
  var tabCarriesViewSwitch: Bool { tabsInTitlebar && defaultTabCarriesViewSwitch }
  var creatorShortcut: TabMenuEntry.Item? {
    platformValue(mac: state.sideChatSourceID == nil && state.parentSessionID == nil ? creatorAction : nil, ios: nil)
  }
  var showsSessionMenu: Bool { tabsInTitlebar || platformValue(mac: false, ios: creatorAction != nil) }
  var browserTarget: (state: BrowserTargetState, choose: @MainActor (BrowserTargetChoice) -> Void)? {
    state.browserTarget.flatMap { val in extras.chooseBrowserTarget.map { (val, $0) } }
  }
  var terminalSplit: TerminalSplitControls? {
    offersTerminal && isRegular && mode.wrappedValue == .terminal ? extras.terminalSplit : nil
  }
}
struct ConversationToolbar: SlotContent {
  let items: ConversationToolbarItems
  func makeView(in ctx: TabCtx) -> NativeView { ConversationToolbarBarView(frame: .zero).tabWith { _ = $0.show(items, in: ctx) } }
  func update(_ view: NativeView, in ctx: TabCtx) { _ = (view as? ConversationToolbarBarView)?.show(items, in: ctx) }
  static func otherViewers(_ state: ConvState) -> [SectionReading.Viewer] {
    state.section("presence").map { SectionReading.viewers($0).filter { $0.name != state.viewerName } } ?? []
  }
}
final class ConversationToolbarBarView: NativeSlot {
  private struct CreatorKey: Equatable {
    let title: String
    let subtitle, symbol, identifier: String?
  }
  private struct TerminalSplitKey: Equatable {
    let panesID: ObjectIdentifier
    let shells: [String]
    let isBusy: Bool
    let focused: TerminalPaneKey?
  }
  private struct Snapshot: Equatable {
    let hasHinge: Bool
    #if os(macOS)
      let controlSize: NSControl.ControlSize
    #else
      let usesPhoneTabMenu: Bool
    #endif
    let showsInspector, offersTerminal, isRegular, tabCarriesViewSwitch: Bool
    let mode: SessionViewMode
    let terminalSplit: TerminalSplitKey?
    let otherViewers: [SectionReading.Viewer]
    let hasEnvironment: Bool
    let hasBackgroundTasks: Bool
    let executionContext: ExecutionContext?
    let sandbox: SandboxStatusState?
    let backgroundTasks: Int
    let agentWorking: Bool
    #if os(macOS)
      let hasPullRequest: Bool
      let pullRequestLabel: String?
      let pullRequestStatus: PullRequestSummary.Status?
      let browserTarget: BrowserTargetState?
    #endif
    let hasAgentInfo: Bool
    let creatorShortcut: CreatorKey?
    let showsSessionMenu, hasShare: Bool
    let shareUnavailableReason: String?
    let offersSessionOverview: Bool
    let cost: String?
    let dockedOverview: Bool?
    let isDark, isRightToLeft, isEnabled: Bool
    let dynamicTypeSize: InterfaceTextSize
    let colorSchemeContrast: InterfaceContrast
    let omnigentTheme: OmnigentTheme
    let locale: Locale
    init(_ items: ConversationToolbarItems, in ctx: TabCtx) {
      let state = items.state
      hasHinge = items.hasHinge
      showsInspector = items.showsInspector.value
      offersTerminal = items.offersTerminal
      isRegular = items.isRegular
      tabCarriesViewSwitch = items.tabCarriesViewSwitch
      mode = items.mode.value
      terminalSplit = items.terminalSplit.map {
        TerminalSplitKey(panesID: ObjectIdentifier($0.panes), shells: $0.shells, isBusy: $0.isBusy, focused: $0.panes.state?.focused)
      }
      otherViewers = items.isRegular ? ConversationToolbar.otherViewers(state) : []
      hasEnvironment = state.executionContext != nil || state.sandbox != nil
      hasBackgroundTasks = state.backgroundIndicators.backgroundTasks > 0
      executionContext = state.executionContext
      sandbox = state.sandbox
      backgroundTasks = state.backgroundIndicators.backgroundTasks
      agentWorking = state.backgroundIndicators.agentWorking
      #if os(macOS)
        hasPullRequest = state.pullRequestLabel != nil
        pullRequestLabel = state.pullRequestLabel
        pullRequestStatus = state.pullRequestStatus
        controlSize = ctx.controlSize
        browserTarget = items.browserTarget?.state
      #else
        usesPhoneTabMenu = ctx.usesPhoneTabMenu
      #endif
      hasAgentInfo = state.agentInfo.map { !($0.tools.isEmpty && $0.policies.isEmpty) } ?? false
      creatorShortcut = items.creatorShortcut.map {
        CreatorKey(title: $0.title, subtitle: $0.subtitle, symbol: $0.symbol, identifier: $0.identifier)
      }
      showsSessionMenu = items.showsSessionMenu
      hasShare = items.extras.share != nil
      shareUnavailableReason = state.shareUnavailableReason
      offersSessionOverview = ctx.offersSessionOverview
      cost = items.isRegular && ctx.offersSessionOverview ? SessionOverviewReading.cost(in: state.section("usage")) : nil
      dockedOverview = items.dockedOverview?.value
      isDark = ctx.isDark
      isRightToLeft = ctx.isRightToLeft
      isEnabled = ctx.isEnabled
      dynamicTypeSize = ctx.dynamicTypeSize
      colorSchemeContrast = ctx.colorSchemeContrast
      omnigentTheme = ctx.omnigentTheme
      locale = ctx.locale
    }
  }
  private let (line, infoPopover) = (hRow(6), PullRequestPopover())
  private var environmentView: EnvironmentControl?
  #if os(macOS)
    private var pullRequestView: ComposerPullRequestChipView?
  #endif
  private var backgroundTasksView: HeaderBackgroundTasksChip?
  private var (current, currentContext, lastSnapshot): (ConversationToolbarItems?, TabCtx?, Snapshot?) = (nil, nil, nil)
  @discardableResult
  func show(_ items: ConversationToolbarItems, in ctx: TabCtx) -> Bool {
    (current, currentContext) = (items, ctx)
    content = line
    #if !os(macOS)
      if items.hasHinge {
        lastSnapshot = nil
        line.setViews(ctx.usesPhoneTabMenu ? [] : [PhoneSessionMenu(items: items).makeView(in: ctx)])
        return true
      }
    #endif
    let snapshot = Snapshot(items, in: ctx)
    if snapshot == lastSnapshot {
      refreshStatusViews(items, in: ctx)
      return false
    }
    lastSnapshot = snapshot
    let help = "\(items.showsInspector.value ? "Hide" : "Show") the right panel (Option-Command-])"
    let panel = ctx.button("Right panel", symbol: "sidebar.trailing", iconOnly: true, help: help, id: "toggle-inspector") { [weak self] in
      self?.current?.showsInspector.value.toggle()
    }
    let views = tools(items, in: ctx) + sessionActions(items, in: ctx) + [panel]
    #if os(macOS)
      (panel.keyEquivalent, panel.keyEquivalentModifierMask, line.spacing) = (AppShortcuts.rightPanel.key.input, AppShortcuts.rightPanel.modifiers, WorkspaceToolbarIcon.gap)
      line.setViews(views.map(WorkspaceToolbarIcon.slot))
    #else
      line.setViews(views)
    #endif
    return true
  }
  private func refreshStatusViews(_ items: ConversationToolbarItems, in ctx: TabCtx) {
    let state = items.state
    if state.executionContext != nil || state.sandbox != nil {
      environmentView?.apply(
        context: state.executionContext, sandbox: state.sandbox, sandboxActions: items.extras.sandbox,
        switchHost: items.extras.switchHost, reconnectHost: items.extras.reconnectHost,
        compact: !items.isRegular, in: ctx)
    }
    #if os(macOS)
      if let prLabel = state.pullRequestLabel {
        pullRequestView?.apply(
          label: prLabel, status: state.pullRequestStatus, preview: state.pullRequestPreview,
          open: items.extras.openPullRequests, openOne: items.extras.openPullRequest, in: ctx)
      }
    #endif
    if state.backgroundIndicators.backgroundTasks > 0 {
      backgroundTasksView?.apply(state.backgroundIndicators, in: ctx)
    }
  }
  private func tools(_ items: ConversationToolbarItems, in ctx: TabCtx) -> [NativeView] {
    let state = items.state
    var views: [NativeView] = []
    if items.offersTerminal, items.isRegular, !items.tabCarriesViewSwitch {
      #if os(macOS)
        let buttons = TabModeSwitchView { [weak self] in self?.current?.mode.value = $0 }
        buttons.show(items.mode.value, env: ctx, hoverColor: .secondaryText.applyingOpacity(0.1))
      #else
        let buttons = TabModeSwitchView(frame: .zero)
        buttons.choose = { [weak self] in self?.current?.mode.value = $0 }
        buttons.show(items.mode.value, in: ctx)
      #endif
      buttons.explain("Chat or Terminal (Option-Command-\\)")
      views.append(SizedContent(buttons, width: 78, height: 26))
    }
    if let split = items.terminalSplit, !platformValue(mac: items.tabsInTitlebar, ios: false) {
      views.append(TerminalSplitToolbarItems(controls: split).makeView(in: ctx))
    }
    let others = ConversationToolbar.otherViewers(state)
    if items.isRegular, !others.isEmpty {
      let avatars: [NativeView] = others.prefix(3).map { who in
        AuthorAvatar(name: who.name, initials: who.initials, size: 22, isIdle: who.isIdle)
          .makeView(in: ctx).tabWith { $0.explain(who.isIdle ? "\(who.name) (idle)" : who.name) }
      }
      let overflow = others.dropFirst(3)
      let extra = overflow.isEmpty ? nil : ctx.text("+\(overflow.count)", style: .caption2, weight: .semibold, color: .secondaryText, lines: 1).tabWith {
        $0.explain(overflow.map(\.name).csvJoined)
      }
      let row = hRow(Gap.extraSmall, avatars + [extra])
      row.describeContent("Also viewing: \(others.map(\.name).csvJoined)")
      views.append(row.named("header-presence"))
    }
    if state.executionContext != nil || state.sandbox != nil {
      let view = environmentView ?? EnvironmentControl(
        context: state.executionContext, sandbox: state.sandbox, sandboxActions: items.extras.sandbox,
        switchHost: items.extras.switchHost, reconnectHost: items.extras.reconnectHost,
        compact: !items.isRegular, in: ctx)
      if environmentView != nil {
        view.apply(
          context: state.executionContext, sandbox: state.sandbox, sandboxActions: items.extras.sandbox,
          switchHost: items.extras.switchHost, reconnectHost: items.extras.reconnectHost,
          compact: !items.isRegular, in: ctx)
      }
      environmentView = view
      views.append(view)
    } else {
      environmentView = nil
    }
    #if os(macOS)
      if let prLabel = state.pullRequestLabel {
        let chip = pullRequestView ?? ComposerPullRequestChipView(
          in: ctx, identifier: "header-pull-requests", iconOnlyBadge: true)
        chip.apply(
          label: prLabel, status: state.pullRequestStatus, preview: state.pullRequestPreview,
          open: items.extras.openPullRequests, openOne: items.extras.openPullRequest, in: ctx)
        pullRequestView = chip
        views.append(chip)
      } else {
        pullRequestView = nil
      }
    #endif
    if state.backgroundIndicators.backgroundTasks > 0 {
      let chip = backgroundTasksView ?? HeaderBackgroundTasksChip()
      chip.apply(state.backgroundIndicators, in: ctx)
      backgroundTasksView = chip
      views.append(chip)
    } else {
      backgroundTasksView = nil
    }
    #if os(macOS)
      if let browser = items.browserTarget {
        let btn = contentMenu(browser.state.choice.title, symbol: browser.state.choice.systemImage, iconOnly: false, in: ctx) { [weak self] in
          self?.current?.browserTarget.map { $0.state.menuEntries(choose: $0.choose) } ?? []
        }
        btn.explain(browser.state.summary)
        btn.describeContent(browser.state.summary)
        views.append(btn.named("header-browser-target"))
      }
    #endif
    return views
  }
  private func sessionActions(_ items: ConversationToolbarItems, in ctx: TabCtx) -> [NativeView] {
    let state = items.state
    var views: [NativeView] = []
    if let info = state.agentInfo, !(info.tools.isEmpty && info.policies.isEmpty) {
      let btn = ContentAction("Agent info", symbol: "info.circle", iconOnly: true, in: ctx) {}
      btn.invoke = { [weak self, weak btn, infoPopover] in
        guard let self, let btn, let latestInfo = current?.state.agentInfo else { return }
        if infoPopover.isShown {
          infoPopover.close()
          return
        }
        let activeCtx = currentContext ?? ctx
        let body = latestInfo.popoverView(in: activeCtx)
        infoPopover.present(body, size: cgSize(300, min(520, max(100, body.contentSizeThatFits(width: 300).height))), from: btn, in: activeCtx)
      }
      views.append(btn.named("header-agent-info"))
    }
    if let creator = items.creatorShortcut {
      let btn = ContentAction(creator.subtitle.map { "Created by \($0)" } ?? creator.title, symbol: creator.symbol, iconOnly: true, in: ctx) { [weak self] in
        self?.current?.creatorShortcut?.run()
      }
      btn.a11y(id: creator.identifier, help: creator.title)
      views.append(btn)
    }
    if items.showsSessionMenu {
      let btn = contentMenu("Session", symbol: "ellipsis.circle", in: ctx) { [weak self] in
        self?.current?.titleMenu() ?? []
      }
      btn.explain("Session actions")
      views.append(btn.named("header-session-menu"))
    }
    if items.extras.share != nil, items.isRegular, !platformValue(mac: items.tabsInTitlebar, ios: false) {
      let share = ContentAction("Share", symbol: "person.badge.plus", iconOnly: true, in: ctx) { [weak self] in
        self?.current?.showShare()
      }
      share.isEnabled = state.shareUnavailableReason == nil
      share.explain(state.shareUnavailableReason ?? "Share this session")
      views.append(share.named("header-share"))
    }
    if items.isRegular, ctx.offersSessionOverview {
      let chip = SessionCostChip(state: state, costs: items.extras.agentCosts, changes: items.extras.overviewChanges, docked: items.dockedOverview) { [weak self] in
        guard let self, let latest = current else { return nil }
        let next = SessionCostChip(state: latest.state, costs: latest.extras.agentCosts, changes: latest.extras.overviewChanges, docked: latest.dockedOverview)
        return (next, currentContext ?? ctx)
      }
      views.append(chip.makeView(in: ctx))
    }
    return views
  }
}
struct SessionHarnessMenus {
  let configuration: ConfigurationMenu?
  let offersModel, offersEffort: Bool
  let approval: NativeApprovalMenu?
  init?(state: ComposerViewState, actions: ComposerActions, includeConfiguration: Bool = false) {
    guard state.purpose == .session, state.isEditable, !state.isReadOnly else { return nil }
    let cfg = state.configuration
    configuration = cfg.map { ConfigurationMenu(configuration: $0, actions: actions) }
    offersModel = cfg.map { (actions.selectModel != nil && !$0.visibleModels.isEmpty) || (actions.extras.setSmartRouting != nil && $0.smartRouting != .unavailable) } ?? false
    offersEffort = cfg.map { actions.selectEffort != nil && !$0.efforts.isEmpty && !$0.isSmartRoutingOn } ?? false
    approval = state.approvalModes.flatMap { modes in
      let switchable = actions.extras.selectApprovalMode != nil && modes.options.contains(where: \.isSwitchable)
      guard switchable || includeConfiguration else { return nil }
      return NativeApprovalMenu(modes: modes, style: .footer, select: actions.extras.selectApprovalMode)
    }
    if !offersModel && !offersEffort && approval == nil && !(includeConfiguration && cfg != nil) { return nil }
  }
  #if os(iOS)
    @MainActor func bottomControlMenuElements(in ctx: TabCtx) -> [UIMenuElement] {
      var elements: [UIMenuElement] = []
      if let menu = configuration {
        let cfg = menu.configuration
        let modelSubtitle = cfg.isSmartRoutingOn ? ComposerConfiguration.smartRoutingTitle : cfg.modelTitle
        let modelEntries = menu.availableChoices(menu.modelChoices)
        if !modelEntries.isEmpty {
          let sub = UIMenu(
            title: ctx.locale.loc("Model"), subtitle: modelSubtitle,
            image: NativeImage.sym("sparkles"),
            children: MobileTabMenu.elements(modelEntries, enabled: ctx.isEnabled && !cfg.isApplying))
          sub.accessibilityIdentifier = "phone-controls-model"
          elements.append(sub)
        } else {
          let act = UIAction(title: ctx.locale.loc("Model"), image: NativeImage.sym("sparkles"), attributes: .disabled) { _ in }
          act.subtitle = modelSubtitle
          act.accessibilityIdentifier = "phone-controls-model"
          elements.append(act)
        }
        let effortEntries = menu.availableChoices(menu.effortChoices)
        if offersEffort || !effortEntries.isEmpty {
          let effortSubtitle = cfg.isSmartRoutingOn
            ? ctx.locale.loc("Auto")
            : (cfg.effortTitle ?? cfg.defaultEffortTitle)
          let sub = UIMenu(
            title: ctx.locale.loc("Effort"), subtitle: effortSubtitle,
            image: NativeImage.sym("gauge.with.dots.needle.67percent"),
            children: MobileTabMenu.elements(effortEntries, enabled: ctx.isEnabled && !cfg.isApplying && !cfg.isSmartRoutingOn))
          sub.accessibilityIdentifier = "phone-controls-effort"
          elements.append(sub)
        }
        let agentEntries = menu.availableChoices(menu.agentChoices)
        if !agentEntries.isEmpty {
          let sub = UIMenu(
            title: ctx.locale.loc("Agent"), subtitle: cfg.agentTitle,
            image: NativeImage.sym("cpu"),
            children: MobileTabMenu.elements(agentEntries, enabled: ctx.isEnabled && !cfg.isApplying))
          sub.accessibilityIdentifier = "phone-controls-agent"
          elements.append(sub)
        }
      }
      if let approval {
        let sel = approval.modes.selected
        let symbol = sel?.risk.systemImage ?? "shield"
        let subtitle = sel?.label ?? ctx.locale.loc("Not reported")
        let canSwitch = approval.select != nil && approval.modes.options.contains(where: \.isSwitchable)
        if canSwitch {
          let sub = UIMenu(
            title: ctx.locale.loc("Permissions"), subtitle: subtitle,
            image: NativeImage.sym(symbol),
            children: MobileTabMenu.elements(approval.toolbarEntries, enabled: ctx.isEnabled))
          sub.accessibilityIdentifier = "phone-controls-permissions"
          elements.append(sub)
        } else {
          let act = UIAction(title: ctx.locale.loc("Permissions"), image: NativeImage.sym(symbol), attributes: .disabled) { _ in }
          act.subtitle = subtitle
          act.accessibilityIdentifier = "phone-controls-permissions"
          elements.append(act)
        }
      }
      return elements
    }
  #endif
}
extension TitlebarTrailingItems {
  static func presence(_ state: ConvState, isRegular: Bool) -> Int { isRegular ? min(ConversationToolbar.otherViewers(state).count, 2) : 0 }
  static func platformExtraCount(_ state: ConvState) -> Int {
    let envCount = (state.executionContext != nil || state.sandbox != nil) ? 1 : 0
    let prCount = state.pullRequestLabel != nil ? 1 : 0
    let bgCount = state.backgroundIndicators.backgroundTasks > 0 ? 1 : 0
    return platformValue(
      mac: envCount + prCount + bgCount + (state.browserTarget.map { $0.choice == .remote ? 4 : 3 } ?? 0),
      ios: 0)
  }
  static func count(_ state: ConvState, hasShare: Bool, tabsInTitlebar: Bool, isRegular: Bool) -> Int {
    let hasInfo = state.agentInfo.map { !($0.tools.isEmpty && $0.policies.isEmpty) } == true
    let trailingShare = hasShare && isRegular && !platformValue(mac: tabsInTitlebar, ios: false)
    return 2 + (hasInfo ? 1 : 0) + (tabsInTitlebar ? 1 : 0) + (trailingShare ? 1 : 0) + platformExtraCount(state) + presence(state, isRegular: isRegular)
  }
  static let viewSwitch = 3
}
/// Browser destination options for an agent session.
nonisolated public enum BrowserTargetChoice: String, CaseIterable, Hashable, Sendable {
  case auto, local, remote
  /// Menu order: the two browsers, then letting Omnigent pick.
  public static let menuOrder: [Self] = [.local, .remote, .auto]
  /// Display name shown in the chip and menu.
  public var title: String { self == .auto ? "Auto" : (self == .local ? "This Mac" : "Agent\u{2019}s machine") }
  /// SF Symbol beside the name.
  public var systemImage: String { self == .auto ? "wand.and.stars" : (self == .local ? "laptopcomputer" : "cloud") }
}
/// Current browser target choice and any local unavailability reason.
nonisolated public struct BrowserTargetState: Hashable, Sendable {
  /// Current choice.
  public var choice: BrowserTargetChoice
  /// Why this Mac's browser can't be chosen; `nil` when available.
  public var localUnavailableReason: String?
  /// Explanation for unshared-session requirement.
  public static let ownerOnly = "Only the owner of an unshared session can use this Mac\u{2019}s browser."
  /// Explanation that each browser keeps its own logins.
  public static let separateLogins = "Logins and cookies don\u{2019}t carry over between this Mac and the agent\u{2019}s machine."
  /// Creates the browser target state.
  public init(choice: BrowserTargetChoice, localUnavailableReason: String? = nil) { (self.choice, self.localUnavailableReason) = (choice, localUnavailableReason) }
  /// Whether `option` can be picked in this session.
  public func allows(_ option: BrowserTargetChoice) -> Bool { option != .local || localUnavailableReason == nil }
  var summary: String { "Browser: \(choice.title)" }
  @MainActor func menuEntries(choose: @escaping @MainActor (BrowserTargetChoice) -> Void) -> [TabMenuEntry] {
    let items = BrowserTargetChoice.menuOrder.map { opt in
      TabMenuEntry.item(opt.title, symbol: opt == choice ? "checkmark" : opt.systemImage, id: "browser-target-\(opt.rawValue)", enabled: allows(opt)) {
        if choice != opt, allows(opt) { choose(opt) }
      }
    }
    return items + [.divider] + [localUnavailableReason, Self.separateLogins].compactMap(\.self).map { .item($0, enabled: false) {} }
  }
  @MainActor func submenu(choose: @escaping @MainActor (BrowserTargetChoice) -> Void) -> TabMenuEntry {
    .submenu(summary, menuEntries(choose: choose), symbol: choice.systemImage, identifier: "header-browser-target")
  }
}
#if !os(macOS)
  extension NativeViewContext {
    private enum PhoneTabTag {}
    private enum FloatingTopInsetTag {}
    var usesPhoneTabMenu: Bool {
      get { self[FalseContextKey<PhoneTabTag>.self] }
      set { self[FalseContextKey<PhoneTabTag>.self] = newValue }
    }
    var floatingTopHeaderInset: CGFloat {
      get { self[ZeroTopInsetKey.self] }
      set { self[ZeroTopInsetKey.self] = newValue }
    }
    private enum ZeroTopInsetKey: NativeContextKey { static let defaultValue: CGFloat = 0 }
  }
  struct PhoneSessionMenu {
    let items: ConversationToolbarItems?
    func entries(in ctx: TabCtx, additional: @escaping () -> [TabMenuEntry] = { [] }) -> [TabMenuEntry] {
      let extra = additional()
      guard let items else { return extra }
      var list = sessionActions(items, in: ctx)
      if !extra.isEmpty { list += [.divider] + extra }
      return list
    }
    func makeView(in ctx: TabCtx, additional: @escaping () -> [TabMenuEntry] = { [] }) -> NativeView {
      let menu = contentMenu("More", in: ctx) { entries(in: ctx, additional: additional) }
      menu.tintColor = .primaryLabel
      menu.a11y(id: "header-session-menu", value: items?.state.header.title)
      return menu
    }
    private func sessionActions(_ items: ConversationToolbarItems, in ctx: TabCtx) -> [TabMenuEntry] {
      var entries: [TabMenuEntry] = [.item(items.state.header.title, subtitle: SessionStatusLine(items.state).text, enabled: false) {}]
      let hasPhoneBottomBar = UIDevice.current.userInterfaceIdiom == .phone && !items.usesVerticalSessionToolbar
      if !items.usesVerticalSessionToolbar && !hasPhoneBottomBar {
        entries.append(PhoneInspectorToggle(isPresented: items.showsInspector).menuEntry)
        if let approval = items.harnessMenus?.approval {
          entries.append(.submenu("Approval mode", approval.toolbarEntries, symbol: approval.modes.selected?.risk.systemImage ?? "shield", identifier: "session-toolbar-approvals"))
        }
        if items.mode.value == .terminal, let cfg = items.harnessMenus?.configuration {
          entries.append(.submenu("Agent, model and effort", cfg.menuContent, symbol: "cpu"))
        }
      }
      entries += items.titleMenu()
      var tail: [TabMenuEntry] = []
      if let split = items.terminalSplit {
        if !split.isBusy && !split.shells.isEmpty {
          for axis in [TerminalSplitAxis.columns, .rows] {
            let opts = split.shells.enumerated().map { idx, cmd in TabMenuEntry.item(idx == 0 ? "\(cmd) (default)" : cmd) { split.split(axis, cmd) } }
            tail.append(.submenu(axis == .columns ? "Split Right" : "Split Down", opts))
          }
        }
        if let focused = split.panes.state?.focused, focused != .agent {
          tail.append(.item("Close Pane", symbol: "xmark.rectangle") { split.close(focused) })
        }
      }
      if items.extras.share != nil, items.state.summary == nil {
        tail.append(.item("Share", symbol: "person.badge.plus", enabled: items.state.shareUnavailableReason == nil, run: items.showShare))
      }
      if let info = items.state.agentInfo, !(info.tools.isEmpty && info.policies.isEmpty) {
        tail.append(.item("Agent info", symbol: "info.circle") { ctx.presentSheet("Agent info", size: cgSize(320, 440)) { info.popoverView(in: $0) } })
      }
      if ctx.offersSessionOverview {
        tail.append(.item("Session overview", symbol: "chart.bar") {
          ctx.presentSheet("Session overview", size: cgSize(320, 440), showsDone: false) { sheet in
            SessionOverviewView(state: items.state, costs: items.extras.agentCosts, changes: items.extras.overviewChanges, close: sheet.dismiss).makeView(in: sheet)
          }
        })
      }
      let others = ConversationToolbar.otherViewers(items.state)
      if !others.isEmpty {
        tail.append(.submenu("Also viewing", others.map { .item($0.isIdle ? "\($0.name) (idle)" : $0.name, enabled: false) {} }, symbol: "person.2"))
      }
      if !tail.isEmpty { entries += [.divider] + tail }
      return entries
    }
  }
  struct PhoneInspectorToggle {
    @NativeValue var isPresented: Bool
    var title: String { isPresented ? "Close right sidebar" : "Open right sidebar" }
    func makeView(in ctx: TabCtx) -> NativeView {
      ctx.button(title, symbol: isPresented ? "sidebar.trailing.fill" : "sidebar.trailing", iconOnly: true, id: "toggle-inspector") { isPresented.toggle() }
    }
    var menuEntry: TabMenuEntry { .item(title, symbol: "sidebar.trailing", id: "toggle-inspector") { isPresented.toggle() } }
  }
  struct SessionHarnessToolbar {
    let menus: SessionHarnessMenus
    let sessionID: String
    func makeView(in ctx: TabCtx) -> NativeView {
      let col = vCol(6, alignment: .center)
      if let menu = menus.configuration {
        let cfg = menu.configuration
        if menus.offersModel {
          let btn = contentMenu("Model", symbol: "cpu", in: ctx) { menu.availableChoices(menu.agentChoices + menu.modelChoices) }
          if let harness = cfg.harness ?? cfg.selectedAgent?.harness,
            let img = AgentHarnessImageKey(identifier: harness, scheme: ctx.colorScheme, scale: ctx.displayScale).image()
          {
            btn.configuration?.image = img.withRenderingMode(.alwaysOriginal)
          }
          btn.isEnabled = !cfg.isApplying
          btn.a11y(id: "session-toolbar-model", value: cfg.modelTitle)
          col.append(btn)
        }
        if menus.offersEffort {
          let btn = contentMenu("Reasoning effort", symbol: "gauge.with.dots.needle.67percent", in: ctx) { menu.availableChoices(menu.effortChoices) }
          btn.isEnabled = !cfg.isApplying
          btn.a11y(id: "session-toolbar-effort", value: cfg.effortTitle ?? cfg.defaultEffortTitle)
          col.append(btn)
        }
      }
      if let approval = menus.approval {
        let sel = approval.modes.selected
        let btn = contentMenu("Approval mode", symbol: sel?.risk.systemImage ?? "shield", in: ctx) { approval.toolbarEntries }
        if sel?.risk == .fullAccess { btn.tintColor = .systemOrange }
        btn.a11y(id: "session-toolbar-approvals", value: sel?.label ?? "Not reported")
        col.append(btn)
      }
      return col
    }
  }
  extension NativeApprovalMenu {
    var toolbarEntries: [TabMenuEntry] {
      options.map { opt in
        .item(opt.label, symbol: modes.selectedID == opt.id ? "checkmark" : opt.risk.systemImage, id: "composer-approval-mode-\(opt.id)", help: opt.detail, enabled: canSelect(opt)) {
          choose(opt.id)
        }
      }
    }
  }
#endif
#if !os(macOS)
  private struct PhoneHeaderAlertSnapshot: Equatable {
    struct Entry: Equatable {
      enum Kind: Equatable { case reconnecting, offline, failure, warning, reconnected }
      let kind: Kind
      let title: String
      let detail: String?
      let canRetry: Bool
      let canReconnectLiveness: Bool
    }
    let badgeKind: Entry.Kind
    let entries: [Entry]
    let problems: [WorkspaceHeaderAlert.Problem]
    let canDismissProblems: Bool
    let isDark, isEnabled: Bool
    let textSize: InterfaceTextSize
    let theme: OmnigentTheme
    var accessibilityLabel: String {
      entries.first?.title ?? problems.first?.title ?? "Status"
    }
  }
  private final class PhoneHeaderAlertControl: NativeLayoutView {
    private let (popover, buttonSlot) = (PullRequestPopover(), NativeSlot())
    private var snapshot: PhoneHeaderAlertSnapshot?
    private var retryAction: (@MainActor () -> Void)?
    private var livenessAction: (@MainActor () -> Void)?
    private var dismissAction: (@MainActor () -> Void)?
    private var ctx: TabCtx = .init()
    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(buttonSlot)
      attachmentDidChange = { [weak self] in if !$0 { self?.popover.close() } }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func apply(
      _ next: PhoneHeaderAlertSnapshot,
      retry: (@MainActor () -> Void)?,
      liveness: (@MainActor () -> Void)?,
      dismiss: (@MainActor () -> Void)?,
      in ctx: TabCtx
    ) {
      (retryAction, livenessAction, dismissAction, self.ctx) = (retry, liveness, dismiss, ctx)
      if snapshot != next {
        snapshot = next
        buttonSlot.content = makeTrigger(next, in: ctx)
        invalidateMeasurement()
      }
      if popover.isShown { presentPopover(in: ctx, toggle: false) }
    }
    private func makeTrigger(_ snap: PhoneHeaderAlertSnapshot, in ctx: TabCtx) -> NativeView {
      let lead: NativeView
      switch snap.badgeKind {
      case .reconnecting:
        let spinner = NativeSpinner(size: .small)
        spinner.configureAccessibility(isElement: false)
        lead = spinner
      case .offline:
        lead = contentIcon("wifi.exclamationmark", size: 15, color: ctx.tint(Theme.warning))
      case .failure:
        let isConn = snap.entries.contains { $0.kind == .failure }
        lead = contentIcon(isConn ? "wifi.slash" : "exclamationmark.triangle.fill", size: 15, color: ctx.tint(Theme.failure))
      case .warning:
        lead = contentIcon("exclamationmark.triangle.fill", size: 15, color: ctx.tint(Theme.warning))
      case .reconnected:
        lead = contentIcon("checkmark.circle.fill", size: 15, color: ctx.tint(Theme.success))
      }
      let line = hRow(Gap.tiny, insets: .edges(2, 0), [lead])
      let pressable = PressableContent(line, label: snap.accessibilityLabel, in: ctx) { [weak self] in
        guard let self else { return }
        self.presentPopover(in: self.ctx, toggle: true)
      }
      pressable.button.configureAccessibility(id: "phone-header-alert", label: snap.accessibilityLabel)
      return pressable
    }
    private func presentPopover(in ctx: TabCtx, toggle: Bool) {
      guard let snap = snapshot, contentIsAttached else {
        popover.close()
        return
      }
      if toggle, popover.isShown {
        popover.close()
        return
      }
      let body = buildPopoverBody(snap, in: ctx)
      let width: CGFloat = 310
      let height = min(420, max(88, body.contentSizeThatFits(width: width).height))
      popover.present(
        NativeScrollPane(content: body, maximumHeight: height),
        size: cgSize(width, height), from: self, compact: true, in: ctx)
    }
    private func buildPopoverBody(_ snap: PhoneHeaderAlertSnapshot, in ctx: TabCtx) -> NativeView {
      let col = vCol(Gap.medium, insets: .init(Gap.large))
      for (index, entry) in snap.entries.enumerated() {
        if index > 0 { col.append(contentDivider()) }
        let iconView: NativeView = switch entry.kind {
        case .reconnecting: NativeSpinner(size: .small)
        case .offline: contentIcon("wifi.exclamationmark", size: 15, color: ctx.tint(Theme.warning))
        case .failure: contentIcon("wifi.slash", size: 15, color: ctx.tint(Theme.failure))
        case .warning: contentIcon("exclamationmark.triangle.fill", size: 15, color: ctx.tint(Theme.warning))
        case .reconnected: contentIcon("checkmark.circle.fill", size: 15, color: ctx.tint(Theme.success))
        }
        let textCol = vCol(Gap.tiny, [
          ctx.text(entry.title, style: .callout, weight: .semibold, lines: 3),
          entry.detail.map { contentLabel($0, font: ctx.font(.caption1), color: .secondaryText, lines: 5, selectable: true) },
        ].compactMap(\.self))
        let row = hRow(Gap.small, alignment: .start, [iconView])
        row.append(textCol, share: 1)
        col.append(row)
        var actions: [NativeView] = []
        if entry.canRetry, let retryAction {
          actions.append(ctx.button("Retry Now", symbol: "arrow.clockwise", id: "phone-alert-retry") { [weak self] in
            self?.popover.close()
            retryAction()
          })
        }
        if entry.canReconnectLiveness, let livenessAction {
          actions.append(ctx.button("Reconnect\u{2026}", symbol: "wifi.slash", id: "phone-alert-reconnect-host") { [weak self] in
            self?.popover.close()
            livenessAction()
          })
        }
        if !actions.isEmpty {
          let bar = hRow(Gap.small, actions)
          bar.appendSpace()
          col.append(bar)
        }
      }
      if !snap.problems.isEmpty {
        if !snap.entries.isEmpty { col.append(contentDivider()) }
        for problem in snap.problems {
          let textCol = vCol(Gap.tiny, [
            contentLabel(problem.title, font: ctx.font(.callout), color: .primaryText, lines: 4, selectable: true),
            problem.detail.map { contentLabel($0, font: ctx.font(.caption1), color: .secondaryText, lines: 4, selectable: true) },
          ].compactMap(\.self))
          let row = hRow(Gap.small, alignment: .start, [contentIcon("exclamationmark.triangle.fill", size: 15, color: ctx.tint(Theme.failure))])
          row.append(textCol, share: 1)
          col.append(row)
        }
        var footer: [NativeView] = []
        let copyText = snap.problems.map { p in p.detail.map { "\(p.title)\n\($0)" } ?? p.title }.joined(separator: "\n\n")
        footer.append(ctx.button("Copy", symbol: "doc.on.doc", id: "phone-alert-copy") {
          Pasteboard.copy(copyText)
        })
        if snap.canDismissProblems, let dismissAction {
          footer.append(ctx.button("Dismiss", id: "phone-alert-dismiss") { [weak self] in
            self?.popover.close()
            dismissAction()
          })
        }
        let bar = hRow(Gap.small, footer)
        bar.appendSpace()
        col.append(bar)
      }
      return col.named("phone-header-alert-popover")
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      buttonSlot.contentSizeThatFits(width: limit.width, height: limit.height)
    }
    override func arrange(in rect: CGRect) { buttonSlot.place(in: rect) }
  }
  final class PhoneHeaderStatusCluster: NativeLayoutView {
    private let row = hRow(Gap.small, insets: .edges(10, 0))
    private var environmentView: EnvironmentControl?
    private var backgroundTasksView: HeaderBackgroundTasksChip?
    private var alertView: PhoneHeaderAlertControl?
    override init(frame: CGRect) {
      super.init(frame: frame)
      identify("phone-header-status")
      addSubview(row)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    var hasItems: Bool { !row.subviews.isEmpty }
    func configure(_ items: ConversationToolbarItems?, alert: WorkspaceHeaderAlert? = nil, in ctx: TabCtx) {
      var views: [NativeView] = []
      if let items {
        let state = items.state
        if state.executionContext != nil || state.sandbox != nil {
          let view = environmentView ?? EnvironmentControl(
            context: state.executionContext, sandbox: state.sandbox, sandboxActions: items.extras.sandbox,
            switchHost: items.extras.switchHost, reconnectHost: items.extras.reconnectHost,
            compact: true, in: ctx)
          if environmentView != nil {
            view.apply(
              context: state.executionContext, sandbox: state.sandbox, sandboxActions: items.extras.sandbox,
              switchHost: items.extras.switchHost, reconnectHost: items.extras.reconnectHost,
              compact: true, in: ctx)
          }
          environmentView = view
          views.append(view)
        } else {
          environmentView = nil
        }
        if state.backgroundIndicators.backgroundTasks > 0 {
          let chip = backgroundTasksView ?? HeaderBackgroundTasksChip()
          chip.apply(state.backgroundIndicators, in: ctx)
          backgroundTasksView = chip
          views.append(chip)
        } else {
          backgroundTasksView = nil
        }
      } else {
        (environmentView, backgroundTasksView) = (nil, nil)
      }
      if let built = Self.buildAlert(items: items, alert: alert, in: ctx) {
        let control = alertView ?? PhoneHeaderAlertControl()
        control.apply(
          built.snapshot, retry: built.retry, liveness: built.liveness, dismiss: built.dismiss, in: ctx)
        alertView = control
        views.append(control)
      } else {
        alertView = nil
      }
      let changed = !row.subviews.elementsEqual(views, by: ===)
      if changed { row.setViews(views) }
      isHidden = views.isEmpty
      invalidateMeasurement()
    }
    private static func buildAlert(
      items: ConversationToolbarItems?, alert: WorkspaceHeaderAlert?, in ctx: TabCtx
    ) -> (
      snapshot: PhoneHeaderAlertSnapshot,
      retry: (@MainActor () -> Void)?,
      liveness: (@MainActor () -> Void)?,
      dismiss: (@MainActor () -> Void)?
    )? {
      var entries: [PhoneHeaderAlertSnapshot.Entry] = []
      var problems = alert?.problems ?? []
      let retryAction: (@MainActor () -> Void)? = alert?.retry ?? items?.reconnectSession
      var livenessAction: (@MainActor () -> Void)?
      if let conn = alert?.connection {
        let kind: PhoneHeaderAlertSnapshot.Entry.Kind = switch conn {
        case .reconnecting: .reconnecting
        case .unreachable: .offline
        case .reconnected: .reconnected
        }
        entries.append(.init(
          kind: kind, title: conn.title, detail: conn.detail,
          canRetry: conn != .reconnected && retryAction != nil, canReconnectLiveness: false))
      } else if let sessionConn = items?.composerConnection {
        let kind: PhoneHeaderAlertSnapshot.Entry.Kind = sessionConn.isFailure
          ? .failure : (sessionConn.isOffline ? .offline : .reconnecting)
        entries.append(.init(
          kind: kind, title: sessionConn.message, detail: nil,
          canRetry: retryAction != nil, canReconnectLiveness: false))
      }
      if entries.isEmpty, let live = items?.composerLiveness,
        live.liveness.isUnreachable || live.failedLaunch != nil
      {
        let title = live.failedLaunch?.line ?? live.title
        let sheets = items?.livenessActions.sheets
        let reconnectHost = items?.extras.reconnectHost
        if let sheets {
          livenessAction = { sheets.shown = .reconnect }
        } else if let reconnectHost {
          livenessAction = reconnectHost
        }
        entries.append(.init(
          kind: .failure, title: title, detail: live.message.trimmedNonEmpty,
          canRetry: false, canReconnectLiveness: livenessAction != nil))
      }
      if let err = items?.state.errorMessage?.trimmedNonEmpty,
        !problems.contains(where: { $0.title == err })
      {
        problems.append(.init(title: err))
      }
      guard !entries.isEmpty || !problems.isEmpty else { return nil }
      let badgeKind: PhoneHeaderAlertSnapshot.Entry.Kind =
        if entries.contains(where: { $0.kind == .reconnecting }) { .reconnecting }
        else if entries.contains(where: { $0.kind == .failure }) { .failure }
        else if entries.contains(where: { $0.kind == .offline }) { .offline }
        else if !problems.isEmpty { .warning }
        else { entries.first?.kind ?? .warning }
      let snap = PhoneHeaderAlertSnapshot(
        badgeKind: badgeKind, entries: entries, problems: problems,
        canDismissProblems: alert?.dismissProblems != nil && !(alert?.problems.isEmpty ?? true),
        isDark: ctx.isDark, isEnabled: ctx.isEnabled, textSize: ctx.dynamicTypeSize, theme: ctx.omnigentTheme)
      return (snap, retryAction, livenessAction, alert?.dismissProblems)
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let size = row.contentSizeThatFits(width: limit.width, height: limit.height)
      return CGSize(width: size.width, height: max(size.height, 36))
    }
    override func arrange(in rect: CGRect) {
      let size = row.contentSizeThatFits(width: rect.width, height: rect.height)
      let width = min(rect.width, size.width)
      let height = min(rect.height, size.height)
      row.place(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }
  }
#endif
final class EnvironmentControl: NativeLayoutView {
  private struct AppearanceKey: Equatable {
    let context: ExecutionContext?
    let title, statusLine: String?
    let mark: SandboxStatusState.Mark?
    let compact, isDark, isEnabled, reduceMotion: Bool
    let textSize: InterfaceTextSize
    let theme: OmnigentTheme
  }
  private let (model, popover, observer) = (SandboxPanelModel(), PullRequestPopover(), NativeObservation())
  private let (panel, button) = (NativeSlot(), NativeSlot())
  private var context: ExecutionContext?
  private var sandbox: SandboxStatusState?
  private var sandboxActions: SandboxStatusActions
  private var switchHost: HostMoveRoute?
  private var reconnectHost: (@MainActor () -> Void)?
  private var compact: Bool
  private var ctx: TabCtx
  private var lastKey: AppearanceKey?
  init(
    context: ExecutionContext?, sandbox: SandboxStatusState?, sandboxActions: SandboxStatusActions,
    switchHost: HostMoveRoute?, reconnectHost: (@MainActor () -> Void)?,
    compact: Bool, in ctx: TabCtx
  ) {
    (self.context, self.sandbox, self.sandboxActions) = (context, sandbox, sandboxActions)
    (self.switchHost, self.reconnectHost, self.compact, self.ctx) = (switchHost, reconnectHost, compact, ctx)
    super.init(frame: .zero)
    addSubview(button)
    apply(
      context: context, sandbox: sandbox, sandboxActions: sandboxActions,
      switchHost: switchHost, reconnectHost: reconnectHost, compact: compact, in: ctx)
    attachmentDidChange = { [weak self] in if !$0 { self?.popover.close() } }
    observer.bind({ [model] in model.isPresented }) { [weak self] shown in
      guard let self else { return }
      if shown, contentIsAttached { show() } else { popover.close() }
    }
  }
  required init?(coder: NSCoder) { nil }
  func apply(
    context: ExecutionContext?, sandbox: SandboxStatusState?, sandboxActions: SandboxStatusActions,
    switchHost: HostMoveRoute?, reconnectHost: (@MainActor () -> Void)?,
    compact: Bool, in ctx: TabCtx
  ) {
    if self.sandbox?.mark != sandbox?.mark { model.sandboxChanged() }
    (self.context, self.sandbox, self.sandboxActions) = (context, sandbox, sandboxActions)
    (self.switchHost, self.reconnectHost, self.compact, self.ctx) = (switchHost, reconnectHost, compact, ctx)
    let key = AppearanceKey(
      context: context, title: sandbox?.title, statusLine: sandbox?.statusLine, mark: sandbox?.mark,
      compact: compact, isDark: ctx.isDark, isEnabled: ctx.isEnabled,
      reduceMotion: ctx.accessibilityReduceMotion, textSize: ctx.dynamicTypeSize, theme: ctx.omnigentTheme)
    if key != lastKey {
      lastKey = key
      button.content = makeTrigger()
      invalidateMeasurement()
    }
    if popover.isShown { fillPanel() }
  }
  private func makeTrigger() -> NativeView {
    let accessibleLabel = sandbox?.title ?? context.map { "Runs on \($0.summary())" } ?? "Environment"
    #if os(macOS)
      let name = context?.host?.trimmedNonEmpty ?? sandbox?.title
      let status: MacEnvironmentBadgeView.Status =
        if sandbox?.mark == .failed || context?.unavailableReason != nil {
          .error
        } else if sandbox?.mark == .attention {
          .attention
        } else if sandbox?.mark == .progress {
          .booting
        } else if sandbox?.mark == .running || (sandbox == nil && context?.isHostOnline == true) {
          .on
        } else {
          .off
        }
      let statusSummary = context?.unavailableReason ?? sandbox?.statusLine ?? status.label
      let help = [name, statusSummary].compactMap { $0?.trimmedNonEmpty }.joined(separator: " · ")
      let badge = MacEnvironmentBadgeView(status: status, in: ctx)
      let pressable = PressableContent(badge, label: accessibleLabel, in: ctx) { [model] in
        model.toggle()
      }
      pressable.button.configureAccessibility(
        id: sandbox != nil ? "header-sandbox" : "header-environment",
        label: accessibleLabel, value: sandbox?.statusLine ?? status.label, help: help)
      return pressable
    #else
      let warn = context?.unavailableReason != nil
      let isCloud = sandbox != nil || context?.hostKind == .cloud
      let symbol = warn ? "exclamationmark.triangle.fill" : (context == nil && sandbox != nil ? "shippingbox" : (isCloud ? "cloud" : "desktopcomputer"))
      let iconColor: NativeColor = warn ? ctx.tint(Theme.warning) : (compact ? .primaryLabel : .secondaryText)
      let icon = contentIcon(symbol, size: compact ? 15 : 14, color: iconColor)
      let line = hRow(Gap.extraSmall, insets: .edges(compact ? 2 : 6, 0), [icon])
      if !compact, let name = context?.host?.trimmedNonEmpty ?? sandbox?.title {
        let label = contentLabel(name, font: ctx.font(.caption1, weight: .medium), color: warn ? ctx.tint(Theme.warning) : .primaryText, lines: 1)
        label.lineBreakMode = .byTruncatingMiddle
        let measured = label.contentSizeThatFits().width
        line.append(label, fixed: min(112, measured))
      }
      if let sandbox {
        line.append(sandboxMark(sandbox.mark, in: ctx))
      } else if !warn, let online = context?.isHostOnline {
        let dotTint: NativeColor = online ? ctx.tint(Theme.success) : .secondaryText
        line.append(contentIcon(online ? "circle.fill" : "circle", size: 6, color: dotTint))
      }
      let help = context?.unavailableReason ?? sandbox?.statusLine ?? context.map { "Where this runs: \($0.summary())" }
      let pressable = PressableContent(line, label: accessibleLabel, in: ctx) { [model] in
        model.toggle()
      }
      pressable.button.configureAccessibility(
        id: sandbox != nil ? "header-sandbox" : "header-environment",
        label: accessibleLabel, value: sandbox?.statusLine, help: help)
      return pressable
    #endif
  }
  private func hostActions() -> ExecutionHostActions {
    var out = ExecutionHostActions()
    if context?.isHostOnline == false, let reconnectHost {
      out.reconnect = { [weak self] in
        self?.model.isPresented = false
        reconnectHost()
      }
    }
    if let route = switchHost {
      out.switchHost = { [weak self] in
        guard let self else { return }
        self.model.isPresented = false
        let activeCtx = self.ctx
        Task { @MainActor in HostMoveSheet.present(route.kind, actions: route.actions, in: activeCtx) }
      }
    }
    return out
  }
  private var panelWidth: CGFloat { compact ? 320 : 340 }
  private func fillPanel() {
    var sections: [NativeView] = []
    if let context {
      sections.append(ExecutionContextDetails(context: context, hostActions: hostActions()).makeView(in: ctx))
    }
    if let sandbox {
      if !sections.isEmpty { sections.append(contentDivider()) }
      sections.append(SandboxStatusPanel(state: sandbox, actions: sandboxActions, model: model).makeView(in: ctx))
    }
    let contentView: NativeView = sections.count == 1 ? sections[0] : vCol(0, sections)
    #if os(macOS)
      panel.content = sandbox != nil
        ? ComposerHover(contentView) { [model] in model.pointerChanged(overPanel: $0) }
        : contentView
    #else
      panel.content = contentView
    #endif
    panel.sizeDidChange = { [weak self] in if let self, popover.isShown { popover.resize(panelSize) } }
  }
  private var panelSize: CGSize { cgSize(panelWidth, min(560, panel.contentSizeThatFits(width: panelWidth).height)) }
  private func show() {
    fillPanel()
    let region = NativeScrollPane(content: panel, maximumHeight: panelSize.height)
    region.attachmentDidChange = { [weak model] in if !$0 { model?.isPresented = false } }
    if !popover.present(region, size: panelSize, from: button, compact: compact, in: ctx) { model.isPresented = false }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = button.contentSizeThatFits(width: limit.width, height: limit.height)
    let minH: CGFloat = platformValue(mac: WorkspaceToolbarIcon.side, ios: 36)
    let minW: CGFloat = platformValue(mac: WorkspaceToolbarIcon.side, ios: 28)
    return cgSize(max(minW, measured.width), max(minH, measured.height))
  }
  override func arrange(in rect: CGRect) {
    button.place(in: rect)
  }
}
#if os(macOS)
  private final class MacEnvironmentBadgeView: NativeLayoutView {
    enum Status {
      case on, booting, off, attention, error
      var label: String {
        switch self {
        case .on: "Running"
        case .booting: "Booting"
        case .off: "Off"
        case .attention: "Needs attention"
        case .error: "Error"
        }
      }
    }
    private static let pulseKey = "env-boot-pulse"
    private let icon = NativeIcon(symbol: "desktopcomputer", pointSize: 13.5, tintColor: .labelColor).tabWith {
      $0.symbolConfiguration = .init(pointSize: 13.5, weight: .medium)
    }
    private let dot = NSView()
    private let status: Status
    private let dotColor: NSColor
    private let reduceMotion: Bool
    private var occlusionObserver: (any NSObjectProtocol)?
    init(status: Status, in ctx: TabCtx) {
      self.status = status
      reduceMotion = ctx.accessibilityReduceMotion
      dotColor =
        switch status {
        case .on, .booting: ctx.tint(Theme.success)
        case .off: .systemGray
        case .attention: ctx.tint(Theme.attention)
        case .error: ctx.tint(Theme.failure)
        }
      super.init(frame: .zero)
      dot.wantsLayer = true
      dot.layer?.cornerRadius = 3.5
      dot.layer?.borderWidth = 1.25
      addSubviews([icon, dot])
      applyColors()
      attachmentDidChange = { [weak self] _ in self?.syncPulse() }
    }
    isolated deinit {
      if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
    }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyColors()
    }
    private func applyColors() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        dot.layer?.backgroundColor = dotColor.cgColor
        dot.layer?.borderColor = NSColor.windowBackgroundColor.cgColor
      }
    }
    private func syncPulse() {
      if let occlusionObserver {
        NotificationCenter.default.removeObserver(occlusionObserver)
        self.occlusionObserver = nil
      }
      guard status == .booting, !reduceMotion, let win = unsafe window else {
        dot.layer?.removeAnimation(forKey: Self.pulseKey)
        dot.layer?.opacity = 1
        return
      }
      occlusionObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeOcclusionStateNotification, object: win, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.updateAnimation() }
      }
      updateAnimation()
    }
    private func updateAnimation() {
      let visible = (unsafe window?.occlusionState.contains(.visible)) == true && !isHiddenOrHasHiddenAncestor
      guard status == .booting, !reduceMotion, visible else {
        dot.layer?.removeAnimation(forKey: Self.pulseKey)
        dot.layer?.opacity = 1
        return
      }
      guard dot.layer?.animation(forKey: Self.pulseKey) == nil else { return }
      let anim = CABasicAnimation(keyPath: "opacity")
      (anim.fromValue, anim.toValue, anim.duration, anim.autoreverses, anim.repeatCount) = (1.0, 0.18, 0.65, true, .infinity)
      dot.layer?.add(anim, forKey: Self.pulseKey)
    }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: WorkspaceToolbarIcon.side, height: WorkspaceToolbarIcon.side)
    }
    override func arrange(in rect: CGRect) {
      icon.place(x: rect.midX - 8, y: rect.midY - 8, width: 16, height: 15)
      dot.frame = CGRect(x: rect.maxX - 8.5, y: rect.maxY - 8.5, width: 7, height: 7)
    }
  }
#endif
private func sandboxMark(_ mark: SandboxStatusState.Mark, in ctx: TabCtx) -> NativeView {
  let meta: [SandboxStatusState.Mark: (String, ThemeColor?)] = [
    .attention: ("exclamationmark.circle.fill", Theme.attention),
    .failed: ("xmark.circle.fill", Theme.failure), .running: ("circle.fill", Theme.success),
  ]
  let (sym, tint) = meta[mark] ?? ("moon.circle.fill", nil)
  let status: NativeView = mark == .progress ? LiveIndicator.makeView(in: ctx, color: .success) : contentIcon(sym, size: 10, color: tint.map(ctx.tint) ?? .secondaryText)
  status.describeContent(mark.label)
  return status.named("sandbox-mark-\(mark.rawValue)")
}
@MainActor @Observable final class SandboxPanelModel {
  let openDelay: Duration
  let closeDelay: Duration
  var isPresented = false { didSet { if !isPresented { (isPinned, confirmingID) = (false, nil) } } }
  private(set) var isPinned = false
  private(set) var runningID: String?
  private(set) var confirmingID: String?
  private(set) var failure: String?
  @ObservationIgnored private var isOverControl = false
  @ObservationIgnored private var isOverPanel = false
  @ObservationIgnored private(set) var pending: Task<Void, Never>?
  @ObservationIgnored private(set) var inFlight: Task<Void, Never>?
  init(openDelay: Duration = .milliseconds(350), closeDelay: Duration = .milliseconds(400)) { (self.openDelay, self.closeDelay) = (openDelay, closeDelay) }
  func toggle() {
    cancelTask(&pending)
    if isPresented, isPinned { isPresented = false } else { (isPinned, isPresented) = (true, true) }
  }
  func pointerChanged(overControl inside: Bool) {
    isOverControl = inside
    followPointer()
  }
  func pointerChanged(overPanel inside: Bool) {
    isOverPanel = inside
    followPointer()
  }
  func sandboxChanged() { failure = nil }
  private func followPointer() {
    cancelTask(&pending)
    let wantsOpen = isOverControl || isOverPanel
    guard wantsOpen != isPresented, wantsOpen || !isPinned else { return }
    let delay = wantsOpen ? openDelay : closeDelay
    pending = Task { [weak self] in
      guard await pauseFor(delay) else { return }
      self?.isPresented = wantsOpen
    }
  }
  func request(_ act: SandboxStatusState.Operation, isTurnRunning: Bool, perform: @escaping @MainActor (String) async -> String?) {
    if act.isDestructive, isTurnRunning, confirmingID != act.id {
      confirmingID = act.id
      return
    }
    (confirmingID, failure, runningID, isPinned) = (nil, nil, act.id, true)
    inFlight = Task {
      let reason = await perform(act.id)
      (runningID, failure) = (nil, reason.map { "\(act.title) failed: \($0)" })
    }
  }
  func cancelConfirmation() { confirmingID = nil }
}
struct SandboxStatusPanel {
  let state: SandboxStatusState
  let actions: SandboxStatusActions
  let model: SandboxPanelModel
  func makeView(in ctx: TabCtx) -> NativeView {
    let header = hRow([contentIcon("shippingbox", size: 20), sandboxMark(state.mark, in: ctx)])
    header.append(ctx.text(state.title, style: .headline), share: 1)
    let stack = vCol([header, state.profile.map { ctx.formDetail("Profile: \($0)").named("sandbox-panel-profile") }], insets: .large)
    func row(_ title: String, _ text: String, _ id: String, tint: ThemeColor? = nil) {
      let line = hRow(Gap.medium, alignment: .start)
      line.append(ctx.muted(title), fixed: 82)
      line.append(contentLabel(text, font: ctx.font(.callout), color: tint.map(ctx.tint) ?? .primaryText, selectable: true).named("sandbox-panel-\(id)"), share: 1)
      stack.append(line)
    }
    row("State", state.statusLine, "state")
    if let det = state.details { row("Needs you", det, "details", tint: Theme.attention) }
    if let err = state.error { row("Error", err, "error", tint: Theme.failure) }
    row("Host", state.host.label, "host")
    row("Agent", state.runner.label, "agent")
    if let hint = state.hint { stack.append(ctx.formDetail(hint)) }
    if let perform = actions.perform, !state.operations.isEmpty {
      stack.append(contentDivider())
      stack.append(ObservedContent {
        let rows: [NativeView] = state.operations.map { act in
          let key = "sandbox-operation-\(act.id)"
          let btn = ContentAction(act.title, in: ctx) {
            guard act.unavailableReason == nil, model.runningID == nil else { return }
            model.request(act, isTurnRunning: state.isTurnRunning, perform: perform)
          }
          if model.confirmingID == act.id {
            let cancel = ctx.button("Cancel", id: "\(key)-cancel") { model.cancelConfirmation() }
            return vCol(Gap.extraSmall, [ctx.text("A turn is running. \(act.title) ends it.", style: .callout), hRow([btn.named("\(key)-confirm"), cancel])])
          }
          btn.isEnabled = act.unavailableReason == nil && model.runningID == nil
          btn.explain(act.unavailableReason ?? act.help)
          let spin = model.runningID == act.id ? LiveIndicator.makeView(in: ctx) : nil
          return vCol(Gap.extraSmall, [hRow(Gap.extraSmall, [spin, btn.named(key)]), ctx.formDetail(act.unavailableReason ?? act.help).named("\(key)-note")])
        }
        let fail = model.failure.map {
          contentCaption($0, symbol: "exclamationmark.triangle.fill", in: ctx, color: ctx.tint(Theme.failure), selectable: true).named("sandbox-operation-error")
        }
        return vCol(Gap.medium, rows + [fail])
      })
    }
    return stack.named("sandbox-panel")
  }
}
