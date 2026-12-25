import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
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
  let mode: NativeValue<SessionViewMode>
  let showsInspector: NativeValue<Bool>
  var dockedOverview: NativeValue<Bool>?
  let showsInfo: NativeValue<Bool>
  let showShare: @MainActor () -> Void
  var creatorAction: TabMenuEntry.Item?
  let titleMenu: @MainActor () -> [TabMenuEntry]
  var tabCarriesViewSwitch: Bool { tabsInTitlebar && defaultTabCarriesViewSwitch }
  var creatorShortcut: TabMenuEntry.Item? {
    platformValue(
      mac: state.sideChatSourceID == nil && state.parentSessionID == nil ? creatorAction : nil,
      ios: nil)
  }
  var showsSessionMenu: Bool {
    tabsInTitlebar || platformValue(mac: false, ios: creatorAction != nil)
  }
  var browserTarget: (state: BrowserTargetState, choose: @MainActor (BrowserTargetChoice) -> Void)?
  { state.browserTarget.flatMap { val in extras.chooseBrowserTarget.map { (val, $0) } } }
  var terminalSplit: TerminalSplitControls? {
    offersTerminal && isRegular && mode.wrappedValue == .terminal ? extras.terminalSplit : nil
  }
}
struct ConversationToolbar: SlotContent {
  let items: ConversationToolbarItems
  func makeView(in ctx: TabCtx) -> NativeView {
    BarView(frame: .zero).tabWith { $0.show(items, in: ctx) }
  }
  func update(_ view: NativeView, in ctx: TabCtx) { (view as? BarView)?.show(items, in: ctx) }
  static func otherViewers(_ state: ConvState) -> [SectionReading.Viewer] {
    state.section("presence").map { sec in
      SectionReading.viewers(sec).filter { $0.name != state.viewerName }
    } ?? []
  }
}
private final class BarView: NativeSlot {
  private let (line, infoPopover) = (hRow(6), PullRequestPopover())
  private var sandboxView: SandboxControl?
  func show(_ items: ConversationToolbarItems, in ctx: TabCtx) {
    content = line
    #if !os(macOS)
      if items.hasHinge {
        let menu = ctx.usesPhoneTabMenu ? [] : [PhoneSessionMenu(items: items).makeView(in: ctx)]
        line.setViews(menu)
        return
      }
    #endif
    let help = "\(items.showsInspector.value ? "Hide" : "Show") the right panel (Option-Command-])"
    let panel = ctx.button(
      "Right panel", symbol: "sidebar.trailing", iconOnly: true, help: help, id: "toggle-inspector"
    ) { items.showsInspector.value.toggle() }
    let views = tools(items, in: ctx) + sessionActions(items, in: ctx) + [panel]
    #if os(macOS)
      panel.keyEquivalent = AppShortcuts.rightPanel.key.input
      panel.keyEquivalentModifierMask = AppShortcuts.rightPanel.modifiers
      line.spacing = WorkspaceToolbarIcon.gap
      line.setViews(views.map(WorkspaceToolbarIcon.slot))
    #else
      line.setViews(views)
    #endif
  }
  private func tools(_ items: ConversationToolbarItems, in ctx: TabCtx) -> [NativeView] {
    let state = items.state
    var views: [NativeView] = []
    if items.offersTerminal, items.isRegular, !items.tabCarriesViewSwitch {
      let mode = items.mode
      #if os(macOS)
        let buttons = MacTabModeButtons { mode.value = $0 }
        buttons.show(mode.value, env: ctx, hoverColor: .secondaryText.applyingOpacity(0.1))
      #else
        let buttons = MobileTabModeSwitch(frame: .zero)
        buttons.choose = { mode.value = $0 }
        buttons.show(mode.value, in: ctx)
      #endif
      buttons.explain("Chat or Terminal (Option-Command-\\)")
      views.append(SizedContent(buttons, width: 78, height: 26))
    }
    if let split = items.terminalSplit {
      views.append(TerminalSplitToolbarItems(controls: split).makeView(in: ctx))
    }
    let others = ConversationToolbar.otherViewers(state)
    if items.isRegular, !others.isEmpty {
      let avatars: [NativeView] = others.prefix(3).map { who in
        AuthorAvatar(name: who.name, initials: who.initials, size: 22, isIdle: who.isIdle)
          .makeView(in: ctx).tabWith { $0.explain(who.isIdle ? "\(who.name) (idle)" : who.name) }
      }
      let overflow = others.dropFirst(3)
      let extra =
        overflow.isEmpty
        ? nil
        : ctx.text(
          "+\(overflow.count)", style: .caption2, weight: .semibold, color: .secondaryText, lines: 1
        )
        .tabWith { $0.explain(overflow.map(\.name).csvJoined) }
      let row = hRow(Gap.extraSmall, avatars + [extra])
      row.describeContent("Also viewing: \(others.map(\.name).csvJoined)")
      views.append(row.named("header-presence"))
    }
    #if os(macOS)
      if let sandbox = state.sandbox {
        let view = sandboxView ?? SandboxControl(sandbox, actions: items.extras.sandbox, in: ctx)
        if sandboxView != nil { view.apply(sandbox, actions: items.extras.sandbox, in: ctx) }
        sandboxView = view
        views.append(view)
      }
      if state.sandbox == nil { sandboxView = nil }
      if let browser = items.browserTarget {
        let btn = contentMenu(
          browser.state.choice.title, symbol: browser.state.choice.systemImage, iconOnly: false,
          in: ctx
        ) { browser.state.menuEntries(choose: browser.choose) }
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
      btn.invoke = { [weak btn, infoPopover] in
        guard let btn else { return }
        if infoPopover.isShown {
          infoPopover.close()
          return
        }
        let body = info.popoverView(in: ctx)
        let hgt = min(520, max(100, body.contentSizeThatFits(width: 300).height))
        infoPopover.present(body, size: cgSize(300, hgt), from: btn, in: ctx)
      }
      views.append(btn.named("header-agent-info"))
    }
    if let creator = items.creatorShortcut {
      let label = creator.subtitle.map { "Created by \($0)" } ?? creator.title
      let btn = ContentAction(
        label, symbol: creator.symbol, iconOnly: true, in: ctx, action: creator.run)
      btn.a11y(id: creator.identifier, help: creator.title)
      views.append(btn)
    }
    if items.showsSessionMenu {
      let btn = contentMenu("Session", symbol: "ellipsis.circle", in: ctx, entries: items.titleMenu)
      btn.explain("Session actions")
      views.append(btn.named("header-session-menu"))
    }
    if items.extras.share != nil, items.isRegular {
      let share = ContentAction(
        "Share", symbol: "person.badge.plus", iconOnly: true, in: ctx, action: items.showShare)
      share.isEnabled = state.shareUnavailableReason == nil
      share.explain(state.shareUnavailableReason ?? "Share this session")
      views.append(share.named("header-share"))
    }
    if items.isRegular, ctx.offersSessionOverview {
      views.append(
        SessionCostChip(
          state: state, costs: items.extras.agentCosts, changes: items.extras.overviewChanges,
          docked: items.dockedOverview
        ).makeView(in: ctx))
    }
    return views
  }
}
struct SessionHarnessMenus {
  let configuration: ConfigurationMenu?
  let offersModel, offersEffort: Bool
  let approval: NativeApprovalMenu?
  init?(state: ComposerViewState, actions: ComposerActions) {
    guard state.purpose == .session, state.isEditable, !state.isReadOnly else { return nil }
    let cfg = state.configuration
    configuration = cfg.map { ConfigurationMenu(configuration: $0, actions: actions) }
    offersModel =
      cfg.map {
        (actions.selectModel != nil && !$0.visibleModels.isEmpty)
          || (actions.extras.setSmartRouting != nil && $0.smartRouting != .unavailable)
      } ?? false
    offersEffort =
      cfg.map { actions.selectEffort != nil && !$0.efforts.isEmpty && !$0.isSmartRoutingOn }
      ?? false
    approval = state.approvalModes.flatMap { modes in
      guard let select = actions.extras.selectApprovalMode,
        modes.options.contains(where: \.isSwitchable)
      else { return nil }
      return NativeApprovalMenu(modes: modes, style: .footer, select: select)
    }
    if !offersModel && !offersEffort && approval == nil { return nil }
  }
}
extension TitlebarTrailingItems {
  static func presence(_ state: ConvState, isRegular: Bool) -> Int {
    isRegular ? min(ConversationToolbar.otherViewers(state).count, 2) : 0
  }
  static func platformExtraCount(_ state: ConvState) -> Int {
    platformValue(
      mac: (state.sandbox != nil ? 1 : 0)
        + (state.browserTarget.map { $0.choice == .remote ? 4 : 3 } ?? 0), ios: 0)
  }
  static func count(_ state: ConvState, hasShare: Bool, tabsInTitlebar: Bool, isRegular: Bool)
    -> Int
  {
    let hasInfo = state.agentInfo.map { !($0.tools.isEmpty && $0.policies.isEmpty) } == true
    return 2 + (hasInfo ? 1 : 0) + (tabsInTitlebar ? 1 : 0) + (hasShare && isRegular ? 1 : 0)
      + platformExtraCount(state) + presence(state, isRegular: isRegular)
  }
  static let viewSwitch = 3
}
/// Browser destination options for an agent session.
nonisolated public enum BrowserTargetChoice: String, CaseIterable, Hashable, Sendable {
  case auto, local, remote
  /// Menu order: the two browsers, then letting Omnigent pick.
  public static let menuOrder: [Self] = [.local, .remote, .auto]
  /// Display name shown in the chip and menu.
  public var title: String {
    self == .auto ? "Auto" : (self == .local ? "This Mac" : "Agent\u{2019}s machine")
  }
  /// SF Symbol beside the name.
  public var systemImage: String {
    self == .auto ? "wand.and.stars" : (self == .local ? "laptopcomputer" : "cloud")
  }
}
/// Current browser target choice and any local unavailability reason.
nonisolated public struct BrowserTargetState: Hashable, Sendable {
  /// Current choice.
  public var choice: BrowserTargetChoice
  /// Why this Mac's browser can't be chosen; `nil` when available.
  public var localUnavailableReason: String?
  /// Explanation for unshared-session requirement.
  public static let ownerOnly =
    "Only the owner of an unshared session can use this Mac\u{2019}s browser."
  /// Explanation that each browser keeps its own logins.
  public static let separateLogins =
    "Logins and cookies don\u{2019}t carry over between this Mac and the agent\u{2019}s machine."
  /// Creates the browser target state.
  public init(choice: BrowserTargetChoice, localUnavailableReason: String? = nil) {
    (self.choice, self.localUnavailableReason) = (choice, localUnavailableReason)
  }
  /// Whether `option` can be picked in this session.
  public func allows(_ option: BrowserTargetChoice) -> Bool {
    option != .local || localUnavailableReason == nil
  }
  var summary: String { "Browser: \(choice.title)" }
  @MainActor func menuEntries(choose: @escaping @MainActor (BrowserTargetChoice) -> Void)
    -> [TabMenuEntry]
  {
    let items = BrowserTargetChoice.menuOrder.map { opt in
      TabMenuEntry.item(
        opt.title, symbol: opt == choice ? "checkmark" : opt.systemImage,
        id: "browser-target-\(opt.rawValue)", enabled: allows(opt)
      ) { if choice != opt, allows(opt) { choose(opt) } }
    }
    let notes = [localUnavailableReason, Self.separateLogins].compactMap(\.self)
    return items + [.divider] + notes.map { .item($0, enabled: false) {} }
  }
  @MainActor func submenu(choose: @escaping @MainActor (BrowserTargetChoice) -> Void)
    -> TabMenuEntry
  {
    .submenu(
      summary, menuEntries(choose: choose), symbol: choice.systemImage,
      identifier: "header-browser-target")
  }
}
#if !os(macOS)
  extension NativeViewContext {
    private enum PhoneTabTag {}
    var usesPhoneTabMenu: Bool {
      get { self[FalseContextKey<PhoneTabTag>.self] }
      set { self[FalseContextKey<PhoneTabTag>.self] = newValue }
    }
  }
  struct PhoneSessionMenu {
    let items: ConversationToolbarItems?
    func makeView(in ctx: TabCtx, additional: @escaping () -> [TabMenuEntry] = { [] }) -> NativeView
    {
      let menu = contentMenu("More", in: ctx) {
        var entries = additional()
        if let items {
          if !entries.isEmpty { entries.append(.divider) }
          entries += sessionActions(items, in: ctx)
        }
        return entries
      }
      menu.tintColor = .primaryLabel
      menu.a11y(id: "header-session-menu", value: items?.state.header.title)
      return menu
    }
    private func sessionActions(_ items: ConversationToolbarItems, in ctx: TabCtx) -> [TabMenuEntry]
    {
      let title = "\(items.state.header.title) · \(SessionStatusLine(items.state).text)"
      var entries: [TabMenuEntry] = [.item(title, enabled: false) {}]
      if !items.usesVerticalSessionToolbar {
        entries.append(PhoneInspectorToggle(isPresented: items.showsInspector).menuEntry)
        if let approval = items.harnessMenus?.approval {
          let sym = approval.modes.selected?.risk.systemImage ?? "shield"
          entries.append(
            .submenu(
              "Approval mode", approval.toolbarEntries, symbol: sym,
              identifier: "session-toolbar-approvals"))
        }
        if items.mode.value == .terminal, let cfg = items.harnessMenus?.configuration {
          entries.append(.submenu("Agent, model and effort", cfg.menuContent, symbol: "cpu"))
        }
      }
      entries += items.titleMenu() + [.divider]
      if let split = items.terminalSplit {
        if !split.isBusy && !split.shells.isEmpty {
          for axis in [TerminalSplitAxis.columns, .rows] {
            let opts = split.shells.enumerated().map { idx, cmd in
              TabMenuEntry.item(idx == 0 ? "\(cmd) (default)" : cmd) { split.split(axis, cmd) }
            }
            entries.append(.submenu(axis == .columns ? "Split Right" : "Split Down", opts))
          }
        }
        if let focused = split.panes.state?.focused, focused != .agent {
          entries.append(.item("Close Pane", symbol: "xmark.rectangle") { split.close(focused) })
        }
      }
      if items.extras.share != nil, items.state.summary == nil {
        let ok = items.state.shareUnavailableReason == nil
        entries.append(
          .item("Share", symbol: "person.badge.plus", enabled: ok, run: items.showShare))
      }
      if let info = items.state.agentInfo, !(info.tools.isEmpty && info.policies.isEmpty) {
        let show = {
          ctx.presentSheet("Agent info", size: cgSize(320, 440)) { info.popoverView(in: $0) }
        }
        entries.append(.item("Agent info", symbol: "info.circle", run: show))
      }
      if ctx.offersSessionOverview {
        entries.append(
          .item("Session overview", symbol: "chart.bar") {
            ctx.presentSheet("Session overview", size: cgSize(320, 440), showsDone: false) {
              sheet in
              SessionOverviewView(
                state: items.state, costs: items.extras.agentCosts,
                changes: items.extras.overviewChanges, close: sheet.dismiss
              ).makeView(in: sheet)
            }
          })
      }
      let others = ConversationToolbar.otherViewers(items.state)
      if !others.isEmpty {
        let rows = others.map {
          TabMenuEntry.item($0.isIdle ? "\($0.name) (idle)" : $0.name, enabled: false) {}
        }
        entries.append(.submenu("Also viewing", rows, symbol: "person.2"))
      }
      return entries
    }
  }
  struct PhoneInspectorToggle {
    @NativeValue var isPresented: Bool
    var title: String { isPresented ? "Close right sidebar" : "Open right sidebar" }
    func makeView(in ctx: TabCtx) -> NativeView {
      let sym = isPresented ? "sidebar.trailing.fill" : "sidebar.trailing"
      return ctx.button(title, symbol: sym, iconOnly: true, id: "toggle-inspector") {
        isPresented.toggle()
      }
    }
    var menuEntry: TabMenuEntry {
      .item(title, symbol: "sidebar.trailing", id: "toggle-inspector") { isPresented.toggle() }
    }
  }
  struct SessionHarnessToolbar {
    let menus: SessionHarnessMenus
    let sessionID: String
    func makeView(in ctx: TabCtx) -> NativeView {
      let col = vCol(6, alignment: .center)
      if let menu = menus.configuration {
        let cfg = menu.configuration
        if menus.offersModel {
          let btn = contentMenu("Model", symbol: "cpu", in: ctx) {
            menu.availableChoices(menu.agentChoices + menu.modelChoices)
          }
          if let harness = cfg.harness ?? cfg.selectedAgent?.harness,
            let img = AgentHarnessImageKey(
              identifier: harness, scheme: ctx.colorScheme, scale: ctx.displayScale
            ).image()
          {
            btn.configuration?.image = img.withRenderingMode(.alwaysOriginal)
          }
          btn.isEnabled = !cfg.isApplying
          btn.a11y(id: "session-toolbar-model", value: cfg.modelTitle)
          col.append(btn)
        }
        if menus.offersEffort {
          let btn = contentMenu(
            "Reasoning effort", symbol: "gauge.with.dots.needle.67percent", in: ctx
          ) { menu.availableChoices(menu.effortChoices) }
          btn.isEnabled = !cfg.isApplying
          btn.a11y(id: "session-toolbar-effort", value: cfg.effortTitle ?? cfg.defaultEffortTitle)
          col.append(btn)
        }
      }
      if let approval = menus.approval {
        let sel = approval.modes.selected
        let btn = contentMenu("Approval mode", symbol: sel?.risk.systemImage ?? "shield", in: ctx) {
          approval.toolbarEntries
        }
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
        let sym = modes.selectedID == opt.id ? "checkmark" : opt.risk.systemImage
        return .item(
          opt.label, symbol: sym, id: "composer-approval-mode-\(opt.id)", help: opt.detail,
          enabled: canSelect(opt)
        ) { choose(opt.id) }
      }
    }
  }
#endif
private final class SandboxControl: NativeLayoutView {
  private let (model, popover) = (SandboxPanelModel(), PullRequestPopover())
  private let (observer, mark) = (NativeObservation(), NativeSlot())
  private let (panel, button) = (NativeSlot(), NativeSlot())
  private var (state, actions): (SandboxStatusState, SandboxStatusActions)
  private var ctx: TabCtx
  init(_ state: SandboxStatusState, actions: SandboxStatusActions, in ctx: TabCtx) {
    (self.state, self.actions, self.ctx) = (state, actions, ctx)
    super.init(frame: .zero)
    addSubviews([mark, button])
    apply(state, actions: actions, in: ctx)
    attachmentDidChange = { [weak self] in if !$0 { self?.popover.close() } }
    observer.bind(
      { [model] in model.isPresented },
      update: { [weak self] shown in
        guard let self else { return }
        if shown, contentIsAttached { show() } else { popover.close() }
      })
  }
  required init?(coder: NSCoder) { nil }
  func apply(_ state: SandboxStatusState, actions: SandboxStatusActions, in ctx: TabCtx) {
    if self.state.mark != state.mark { model.sandboxChanged() }
    (self.state, self.actions, self.ctx) = (state, actions, ctx)
    let action = ctx.button(
      state.title, symbol: "shippingbox", iconOnly: true,
      help: "Shows the sandbox’s state and what it can do", id: "header-sandbox"
    ) { [model] in model.toggle() }
    action.a11y(value: state.statusLine)
    #if os(macOS)
      WorkspaceToolbarIcon.style(action)
    #endif
    button.content = ComposerHover(action) { [model] in model.pointerChanged(overControl: $0) }
    mark.content = sandboxMark(state.mark, in: ctx)
    if popover.isShown { fillPanel() }
  }
  private func fillPanel() {
    let body = SandboxStatusPanel(state: state, actions: actions, model: model).makeView(in: ctx)
    panel.content = ComposerHover(body) { [model] in model.pointerChanged(overPanel: $0) }
    panel.sizeDidChange = { [weak self] in
      if let self, popover.isShown { popover.resize(panelSize) }
    }
  }
  private var panelSize: CGSize {
    cgSize(320, min(560, panel.contentSizeThatFits(width: 320).height))
  }
  private func show() {
    fillPanel()
    let region = NativeScrollPane(content: panel)
    region.attachmentDidChange = { [weak model] in if !$0 { model?.isPresented = false } }
    popover.present(region, size: panelSize, from: button, in: ctx)
  }
  override func preferredSize(in _: ControlSizeLimit) -> CGSize { cgSize(30, 28) }
  override func arrange(in rect: CGRect) {
    button.place(in: rect)
    mark.place(x: rect.maxX - 10, y: rect.maxY - 10, width: 10, height: 10)
  }
}
private func sandboxMark(_ mark: SandboxStatusState.Mark, in ctx: TabCtx) -> NativeView {
  let meta: [SandboxStatusState.Mark: (String, ThemeColor?)] = [
    .attention: ("exclamationmark.circle.fill", Theme.attention),
    .failed: ("xmark.circle.fill", Theme.failure), .running: ("circle.fill", Theme.success),
  ]
  let (sym, tint) = meta[mark] ?? ("moon.circle.fill", nil)
  let status: NativeView =
    mark == .progress
    ? LiveIndicator.makeView(in: ctx, color: .success)
    : contentIcon(sym, size: 10, color: tint.map(ctx.tint) ?? .secondaryText)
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
  init(openDelay: Duration = .milliseconds(350), closeDelay: Duration = .milliseconds(400)) {
    (self.openDelay, self.closeDelay) = (openDelay, closeDelay)
  }
  func toggle() {
    pending?.cancel()
    pending = nil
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
    pending?.cancel()
    pending = nil
    let wantsOpen = isOverControl || isOverPanel
    guard wantsOpen != isPresented, wantsOpen || !isPinned else { return }
    let delay = wantsOpen ? openDelay : closeDelay
    pending = Task { [weak self] in
      guard await pauseFor(delay) else { return }
      self?.isPresented = wantsOpen
    }
  }
  func request(
    _ act: SandboxStatusState.Operation, isTurnRunning: Bool,
    perform: @escaping @MainActor (String) async -> String?
  ) {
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
    let prof = state.profile.map { ctx.formDetail("Profile: \($0)").named("sandbox-panel-profile") }
    let stack = vCol([header, prof], insets: .large)
    func row(_ title: String, _ text: String, _ id: String, tint: ThemeColor? = nil) {
      let line = hRow(Gap.medium, alignment: .start)
      line.append(ctx.muted(title), fixed: 82)
      let color = tint.map(ctx.tint) ?? .primaryText
      let val = contentLabel(text, font: ctx.font(.callout), color: color, selectable: true)
      line.append(val.named("sandbox-panel-\(id)"), share: 1)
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
      stack.append(
        ObservedContent {
          let rows: [NativeView] = state.operations.map { act in
            let key = "sandbox-operation-\(act.id)"
            let btn = ContentAction(act.title, in: ctx) {
              guard act.unavailableReason == nil, model.runningID == nil else { return }
              model.request(act, isTurnRunning: state.isTurnRunning, perform: perform)
            }
            if model.confirmingID == act.id {
              let cancel = ctx.button("Cancel", id: "\(key)-cancel") { model.cancelConfirmation() }
              let msg = ctx.text("A turn is running. \(act.title) ends it.", style: .callout)
              return vCol(Gap.extraSmall, [msg, hRow([btn.named("\(key)-confirm"), cancel])])
            }
            btn.isEnabled = act.unavailableReason == nil && model.runningID == nil
            btn.explain(act.unavailableReason ?? act.help)
            let spin = model.runningID == act.id ? LiveIndicator.makeView(in: ctx) : nil
            let note = ctx.formDetail(act.unavailableReason ?? act.help).named("\(key)-note")
            return vCol(Gap.extraSmall, [hRow(Gap.extraSmall, [spin, btn.named(key)]), note])
          }
          let fail = model.failure.map {
            contentCaption(
              $0, symbol: "exclamationmark.triangle.fill", in: ctx, color: ctx.tint(Theme.failure),
              selectable: true
            ).named("sandbox-operation-error")
          }
          return vCol(Gap.medium, rows + [fail])
        })
    }
    return stack.named("sandbox-panel")
  }
}
