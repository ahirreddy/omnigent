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
  var hostsConversationToolbar: Bool {
    get { self[HostsConversationToolbarOption.self] }
    set { self[HostsConversationToolbarOption.self] = newValue }
  }
  var tabCarriesViewSwitch: Bool {
    get { self[TabCarriesViewSwitchOption.self] }
    set { self[TabCarriesViewSwitchOption.self] = newValue }
  }

  private enum HostsConversationToolbarOption: NativeContextKey { static let defaultValue = false }
  private enum TabCarriesViewSwitchOption: NativeContextKey {
    static let defaultValue = defaultTabCarriesViewSwitch
  }
}

final class ConversationToolbarItems {
  let state: ConversationViewState
  let extras: ConversationExtras
  let offersTerminal: Bool
  let tabsInTitlebar: Bool
  let isRegular: Bool
  let hasHinge: Bool
  let usesVerticalSessionToolbar: Bool
  let harnessMenus: SessionHarnessMenus?
  let tabCarriesViewSwitch: Bool
  let mode: NativeValue<SessionViewMode>
  let showsInspector: NativeValue<Bool>
  let dockedOverview: NativeValue<Bool>?
  let showsInfo: NativeValue<Bool>
  let showShare: @MainActor () -> Void
  let titleMenu: @MainActor () -> [TabMenuEntry]
  let creatorAction: TabMenuEntry.Item?
  init(
    state: ConversationViewState, extras: ConversationExtras, offersTerminal: Bool,
    tabsInTitlebar: Bool, isRegular: Bool, hasHinge: Bool = false,
    usesVerticalSessionToolbar: Bool = false, harnessMenus: SessionHarnessMenus? = nil,
    tabCarriesViewSwitch: Bool = false, mode: NativeValue<SessionViewMode>,
    showsInspector: NativeValue<Bool>, dockedOverview: NativeValue<Bool>? = nil,
    showsInfo: NativeValue<Bool>, showShare: @escaping @MainActor () -> Void,
    creatorAction: TabMenuEntry.Item? = nil, titleMenu: @escaping @MainActor () -> [TabMenuEntry]
  ) {
    (self.state, self.extras, self.offersTerminal) = (state, extras, offersTerminal)
    (self.tabsInTitlebar, self.isRegular, self.hasHinge) = (tabsInTitlebar, isRegular, hasHinge)
    self.usesVerticalSessionToolbar = usesVerticalSessionToolbar
    self.harnessMenus = harnessMenus
    self.tabCarriesViewSwitch = tabCarriesViewSwitch
    (self.mode, self.showsInspector) = (mode, showsInspector)
    (self.dockedOverview, self.showsInfo) = (dockedOverview, showsInfo)
    (self.showShare, self.creatorAction, self.titleMenu) = (showShare, creatorAction, titleMenu)
  }
  var browserTarget: (state: BrowserTargetState, choose: @MainActor (BrowserTargetChoice) -> Void)?
  {
    guard let state = state.browserTarget, let choose = extras.chooseBrowserTarget else {
      return nil
    }
    return (state, choose)
  }
  var terminalSplit: TerminalSplitControls? {
    guard offersTerminal, isRegular, mode.wrappedValue == .terminal else { return nil }
    return extras.terminalSplit
  }
}

struct ConversationToolbar {
  let items: ConversationToolbarItems
  func makeView(in context: NativeViewContext) -> NativeView {
    let toolbar = ConversationControls(frame: .zero)
    toolbar.show(items, in: context)
    return toolbar
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ConversationControls)?.show(items, in: context)
  }
}

private final class ConversationControls: NativeSlot {
  private let line = NativeStack(.horizontal, spacing: 6, alignment: .center)
  private let infoPopover = PullRequestPopover()
  private var sandboxView: NativeView?
  func show(_ items: ConversationToolbarItems, in context: NativeViewContext) {
    content = line
    if let compactViews = compactToolbarViews(for: items, in: context) {
      line.setViews(compactViews)
      return
    }
    var views = [NativeView]()
    appendTools(to: &views, for: items, in: context)
    appendSessionActions(to: &views, for: items, in: context)
    let panel = ContentAction(
      "Right panel", symbol: "sidebar.trailing", iconOnly: true, in: context
    ) { items.showsInspector.value.toggle() }
    panel.explain(
      items.showsInspector.value
        ? "Hide the right panel (Option-Command-])" : "Show the right panel (Option-Command-])")
    views.append(panel.named("toggle-inspector"))
    finishToolbar(views, panel: panel)
  }
  private func appendTools(
    to views: inout [NativeView], for items: ConversationToolbarItems, in context: NativeViewContext
  ) {
    let state = items.state
    if items.offersTerminal, items.isRegular, !items.tabCarriesViewSwitch {
      let mode = items.mode
      #if os(macOS)
        let buttons = MacTabModeButtons { mode.value = $0 }
        buttons.show(
          mode.value, environment: context, hoverColor: .secondaryText.applyingOpacity(0.1))
      #else
        let buttons = MobileTabModeSwitch(frame: .zero)
        buttons.choose = { mode.value = $0 }
        buttons.show(mode.value, in: context)
      #endif
      buttons.explain("Chat or Terminal (Option-Command-\\)")
      views.append(SizedContent(buttons, width: 78, height: 26))
    }
    if let split = items.terminalSplit {
      views.append(TerminalSplitToolbarItems(controls: split).makeView(in: context))
    }
    let others = ConversationToolbar.otherViewers(state)
    if items.isRegular, !others.isEmpty {
      views.append(PresenceAvatars(viewers: others).makeView(in: context))
    }
    appendPlatformTools(to: &views, for: items, in: context)
  }
  private func appendSessionActions(
    to views: inout [NativeView], for items: ConversationToolbarItems, in context: NativeViewContext
  ) {
    let state = items.state
    if let info = state.agentInfo, !(info.tools.isEmpty && info.policies.isEmpty) {
      let button = ContentAction("Agent info", symbol: "info.circle", iconOnly: true, in: context) {
      }
      button.invoke = { [weak button, infoPopover] in
        guard let button else { return }
        if infoPopover.isShown {
          infoPopover.close()
          return
        }
        let body = AgentInfoPopover(info: info).makeView(in: context)
        let size = CGSize(
          width: 300, height: min(520, max(100, body.contentSizeThatFits(width: 300).height)))
        infoPopover.present(body, size: size, from: button, in: context)
      }
      views.append(button.named("header-agent-info"))
    }
    if let creator = items.creatorShortcut {
      let label = creator.subtitle.map { "Created by \($0)" } ?? creator.title
      let button = ContentAction(
        label, symbol: creator.symbol, iconOnly: true, in: context, action: creator.run)
      button.configureAccessibility(id: creator.identifier, help: creator.title)
      views.append(button)
    }
    if items.showsSessionMenu {
      let button = contentMenu(
        "Session", symbol: "ellipsis.circle", in: context, entries: items.titleMenu)
      button.explain("Session actions")
      views.append(button.named("header-session-menu"))
    }
    if items.extras.share != nil, items.isRegular {
      let share = ContentAction(
        "Share", symbol: "person.badge.plus", iconOnly: true, in: context, action: items.showShare)
      share.isEnabled = state.shareUnavailableReason == nil
      share.explain(state.shareUnavailableReason ?? "Share this session")
      views.append(share.named("header-share"))
    }
    if items.isRegular, context.offersSessionOverview {
      views.append(
        SessionCostChip(
          state: state, costs: items.extras.agentCosts, changes: items.extras.overviewChanges,
          docked: items.dockedOverview
        ).makeView(in: context))
    }
  }

  #if os(macOS)
    private func compactToolbarViews(
      for items: ConversationToolbarItems, in context: NativeViewContext
    ) -> [NativeView]? { nil }
    private func finishToolbar(_ views: [NativeView], panel: ContentAction) {
      panel.keyEquivalent = AppShortcuts.rightPanel.key.input
      panel.keyEquivalentModifierMask = AppShortcuts.rightPanel.modifiers
      line.spacing = WorkspaceToolbarIcon.gap
      line.setViews(views.map(WorkspaceToolbarIcon.slot))
    }
    private func appendPlatformTools(
      to views: inout [NativeView], for items: ConversationToolbarItems,
      in context: NativeViewContext
    ) {
      if let sandbox = items.state.sandbox {
        let config = SandboxStatusControl(state: sandbox, actions: items.extras.sandbox)
        if let sandboxView {
          config.update(sandboxView, in: context)
          views.append(sandboxView)
        } else {
          let view = config.makeView(in: context)
          sandboxView = view
          views.append(view)
        }
      } else {
        sandboxView = nil
      }
      if let browser = items.browserTarget {
        views.append(
          BrowserTargetChip(state: browser.state, choose: browser.choose).makeView(in: context))
      }
    }
  #else
    private func compactToolbarViews(
      for items: ConversationToolbarItems, in context: NativeViewContext
    ) -> [NativeView]? {
      guard items.hasHinge else { return nil }
      return context.usesPhoneTabMenu ? [] : [PhoneSessionMenu(items: items).makeView(in: context)]
    }
    private func finishToolbar(_ views: [NativeView], panel: ContentAction) { line.setViews(views) }
    private func appendPlatformTools(
      to views: inout [NativeView], for items: ConversationToolbarItems,
      in context: NativeViewContext
    ) {}
  #endif
}

struct SessionHarnessMenus {
  let configuration: ConfigurationMenu?
  let offersModel: Bool
  let offersEffort: Bool
  let approval: NativeApprovalMenu?
  init?(state: ComposerViewState, actions: ComposerActions) {
    guard state.purpose == .session, state.isEditable, !state.isReadOnly else { return nil }
    configuration = state.configuration.map {
      ConfigurationMenu(configuration: $0, actions: actions)
    }
    if let config = state.configuration {
      offersModel =
        (actions.selectModel != nil && !config.visibleModels.isEmpty)
        || (actions.extras.setSmartRouting != nil && config.smartRouting != .unavailable)
      offersEffort =
        actions.selectEffort != nil && !config.efforts.isEmpty && !config.isSmartRoutingOn
    } else {
      (offersModel, offersEffort) = (false, false)
    }
    if let modes = state.approvalModes, let select = actions.extras.selectApprovalMode,
      modes.options.contains(where: \.isSwitchable)
    {
      approval = NativeApprovalMenu(modes: modes, style: .footer, select: select)
    } else {
      approval = nil
    }
    if !offersModel && !offersEffort && approval == nil { return nil }
  }
}

extension NativeViewContext {
  var usesCompactHeightComposer: Bool {
    get { self[CompactHeightComposer.self] }
    set { self[CompactHeightComposer.self] = newValue }
  }
  var usesPhonePortraitComposer: Bool {
    get { self[UsesPhonePortraitComposerOption.self] }
    set { self[UsesPhonePortraitComposerOption.self] = newValue }
  }
  var showsModelInSessionToolbar: Bool {
    get { self[ShowsModelInSessionToolbarOption.self] }
    set { self[ShowsModelInSessionToolbarOption.self] = newValue }
  }
  var showsApprovalsInSessionToolbar: Bool {
    get { self[ShowsApprovalsInSessionToolbarOption.self] }
    set { self[ShowsApprovalsInSessionToolbarOption.self] = newValue }
  }
  var usesVerticalSessionToolbar: Bool {
    get { self[VerticalToolbar.self] }
    set { self[VerticalToolbar.self] = newValue }
  }

  private enum CompactHeightComposer: NativeContextKey { static let defaultValue = false }
  private enum UsesPhonePortraitComposerOption: NativeContextKey { static let defaultValue = false }
  private enum ShowsModelInSessionToolbarOption: NativeContextKey {
    static let defaultValue = false
  }
  private enum ShowsApprovalsInSessionToolbarOption: NativeContextKey {
    static let defaultValue = false
  }
  private enum VerticalToolbar: NativeContextKey { static let defaultValue = false }
}

extension ConversationToolbar {
  static func otherViewers(_ state: ConversationViewState) -> [SectionReading.Viewer] {
    guard let presence = state.section("presence") else { return [] }
    return PresenceAvatars.others(SectionReading.viewers(presence), selfName: state.viewerName)
  }
}

extension TitlebarTrailingItems {
  static func presence(_ state: ConversationViewState, isRegular: Bool) -> Int {
    guard isRegular else { return 0 }
    return min(ConversationToolbar.otherViewers(state).count, 2)
  }
  static func count(
    _ state: ConversationViewState, hasShare: Bool, tabsInTitlebar: Bool, isRegular: Bool
  ) -> Int {
    var items = 2
    if let info = state.agentInfo, !(info.tools.isEmpty && info.policies.isEmpty) { items += 1 }
    if tabsInTitlebar { items += 1 }
    if hasShare, isRegular { items += 1 }
    return items + platformExtraCount(state) + presence(state, isRegular: isRegular)
  }
  static let viewSwitch = 3
}

struct PresenceAvatars {
  let viewers: [SectionReading.Viewer]
  static let limit = 3
  static func others(_ viewers: [SectionReading.Viewer], selfName: String?) -> [SectionReading
    .Viewer]
  { viewers.filter { $0.name != selfName } }
  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    for viewer in viewers.prefix(Self.limit) {
      let avatar = AuthorAvatar(
        name: viewer.name, initials: viewer.initials, size: 22, isIdle: viewer.isIdle
      ).makeView(in: context)
      avatar.explain(viewer.isIdle ? "\(viewer.name) (idle)" : viewer.name)
      line.append(avatar)
    }
    let overflow = viewers.dropFirst(Self.limit)
    if !overflow.isEmpty {
      let count = contentLabel(
        "+\(overflow.count)", font: context.font(.caption2, weight: .semibold),
        color: .secondaryText, lines: 1)
      count.explain(overflow.map(\.name).joined(separator: ", "))
      line.append(count)
    }
    line.describeContent("Also viewing: \(viewers.map(\.name).joined(separator: ", "))")
    line.isHidden = viewers.isEmpty
    return line.named("header-presence")
  }
}

/// Browser destination options for an agent session.
nonisolated public enum BrowserTargetChoice: String, CaseIterable, Hashable, Sendable {
  case auto
  case local
  case remote

  /// The menu's order: the two browsers, then letting Omnigent pick.
  public static let menuOrder: [Self] = [.local, .remote, .auto]

  /// The name the chip and the menu give it.
  public var title: String {
    switch self {
    case .auto: "Auto"
    case .local: "This Mac"
    case .remote: "Agent\u{2019}s machine"
    }
  }

  /// The SF Symbol beside the name.
  public var systemImage: String {
    switch self {
    case .auto: "wand.and.stars"
    case .local: "laptopcomputer"
    case .remote: "cloud"
    }
  }
}

/// Current browser target choice and any local unavailability reason.
nonisolated public struct BrowserTargetState: Hashable, Sendable {
  /// The current choice.
  public var choice: BrowserTargetChoice
  /// Why this Mac's browser can't be chosen; `nil` when it can.
  public var localUnavailableReason: String?

  /// Why a session others can see or write to can't use the owner's browser.
  public static let ownerOnly =
    "Only the owner of an unshared session can use this Mac\u{2019}s browser."
  /// That each browser keeps its own logins.
  public static let separateLogins =
    "Logins and cookies don\u{2019}t carry over between this Mac and the agent\u{2019}s machine."

  /// Creates the browser target state.
  public init(choice: BrowserTargetChoice, localUnavailableReason: String? = nil) {
    (self.choice, self.localUnavailableReason) = (choice, localUnavailableReason)
  }

  /// Whether `option` can be picked: This Mac only where the session allows it.
  public func allows(_ option: BrowserTargetChoice) -> Bool {
    option != .local || localUnavailableReason == nil
  }
  var summary: String { "Browser: \(choice.title)" }
}

struct BrowserTargetMenuItems {
  let state: BrowserTargetState
  let choose: @MainActor (BrowserTargetChoice) -> Void
  var entries: [TabMenuEntry] {
    var menu = BrowserTargetChoice.menuOrder.map { option in
      TabMenuEntry.action(
        .init(
          title: option.title, symbol: option == state.choice ? "checkmark" : option.systemImage,
          identifier: "browser-target-\(option.rawValue)", enabled: state.allows(option)
        ) { if state.choice != option, state.allows(option) { choose(option) } })
    }
    menu.append(.divider)
    for note in [state.localUnavailableReason, BrowserTargetState.separateLogins].compactMap({ $0 })
    { menu.append(.action(.init(title: note, enabled: false) {})) }
    return menu
  }
  var submenu: TabMenuEntry {
    .submenu(
      state.summary, entries, symbol: state.choice.systemImage, identifier: "header-browser-target")
  }
}

#if os(macOS)
  private let defaultTabCarriesViewSwitch = true
  extension ConversationToolbarItems {
    var creatorShortcut: TabMenuEntry.Item? {
      guard state.sideChatSourceID == nil, state.parentSessionID == nil else { return nil }
      return creatorAction
    }
    var showsSessionMenu: Bool { tabsInTitlebar }
  }

  extension TitlebarTrailingItems {
    static func platformExtraCount(_ state: ConversationViewState) -> Int {
      var count = state.sandbox != nil ? 1 : 0
      if let browser = state.browserTarget { count += BrowserTargetChip.width(browser.choice) }
      return count
    }
  }

  struct BrowserTargetChip {
    let state: BrowserTargetState
    let choose: @MainActor (BrowserTargetChoice) -> Void
    static func width(_ choice: BrowserTargetChoice) -> Int { choice == .remote ? 4 : 3 }
    func makeView(in context: NativeViewContext) -> NativeView {
      let button = contentMenu(
        state.choice.title, symbol: state.choice.systemImage, iconOnly: false, in: context
      ) { BrowserTargetMenuItems(state: state, choose: choose).entries }
      button.explain(state.summary)
      button.describeContent(state.summary)
      return button.named("header-browser-target")
    }
  }
#else
  private let defaultTabCarriesViewSwitch = false
  extension ConversationToolbarItems {
    var creatorShortcut: TabMenuEntry.Item? { nil }
    var showsSessionMenu: Bool { tabsInTitlebar || creatorAction != nil }
  }

  extension TitlebarTrailingItems {
    static func platformExtraCount(_ state: ConversationViewState) -> Int { 0 }
  }

  extension NativeViewContext {
    var usesPhoneTabMenu: Bool {
      get { self[UsesPhoneTabMenuOption.self] }
      set { self[UsesPhoneTabMenuOption.self] = newValue }
    }
    private enum UsesPhoneTabMenuOption: NativeContextKey { static let defaultValue = false }
  }

  struct PhoneSessionMenu {
    let items: ConversationToolbarItems?
    func makeView(
      in context: NativeViewContext, additional: @escaping () -> [TabMenuEntry] = { [] }
    ) -> NativeView {
      let menu = contentMenu("More", in: context) {
        var entries = additional()
        if let items {
          if !entries.isEmpty { entries.append(.divider) }
          entries += sessionActions(items, in: context)
        }
        return entries
      }
      menu.tintColor = .primaryLabel
      menu.configureAccessibility(id: "header-session-menu", value: items?.state.header.title)
      return menu
    }
    private func toolbarEntries(_ items: ConversationToolbarItems) -> [TabMenuEntry] {
      var entries: [TabMenuEntry] = [
        PhoneInspectorToggle(isPresented: items.showsInspector).menuEntry
      ]
      if let approval = items.harnessMenus?.approval {
        entries.append(
          .submenu(
            "Approval mode", approval.toolbarEntries,
            symbol: approval.modes.selected?.risk.systemImage ?? "shield",
            identifier: "session-toolbar-approvals"))
      }
      if items.mode.value == .terminal, let configuration = items.harnessMenus?.configuration {
        entries.append(
          .submenu("Agent, model and effort", configuration.menuContent, symbol: "cpu"))
      }
      return entries
    }
    private func sessionActions(_ items: ConversationToolbarItems, in context: NativeViewContext)
      -> [TabMenuEntry]
    {
      let title = "\(items.state.header.title) · \(SessionStatusLine(items.state).text)"
      var entries: [TabMenuEntry] = [.action(.init(title: title, enabled: false) {})]
      if !items.usesVerticalSessionToolbar { entries += toolbarEntries(items) }
      entries += items.titleMenu()
      entries.append(.divider)
      if let split = items.terminalSplit { entries += split.phoneMenu }
      if items.extras.share != nil, items.state.summary == nil {
        entries.append(
          .action(
            .init(
              title: "Share", symbol: "person.badge.plus",
              enabled: items.state.shareUnavailableReason == nil, run: items.showShare)))
      }
      if let info = items.state.agentInfo, !(info.tools.isEmpty && info.policies.isEmpty) {
        entries.append(
          .action(
            .init(title: "Agent info", symbol: "info.circle") {
              context.presentSheet("Agent info", size: CGSize(width: 320, height: 440)) { sheet in
                AgentInfoPopover(info: info).makeView(in: sheet)
              }
            }))
      }
      if context.offersSessionOverview {
        entries.append(
          .action(
            .init(title: "Session overview", symbol: "chart.bar") {
              context.presentSheet(
                "Session overview", size: CGSize(width: 320, height: 440), showsDone: false
              ) { sheet in
                SessionOverviewView(
                  state: items.state, costs: items.extras.agentCosts,
                  changes: items.extras.overviewChanges, close: { sheet.dismiss() }
                ).makeView(in: sheet)
              }
            }))
      }
      let others = ConversationToolbar.otherViewers(items.state)
      if !others.isEmpty {
        entries.append(
          .submenu(
            "Also viewing",
            others.map {
              .action(.init(title: $0.isIdle ? "\($0.name) (idle)" : $0.name, enabled: false) {})
            }, symbol: "person.2"))
      }
      return entries
    }
  }

  extension TerminalSplitControls {
    fileprivate var phoneMenu: [TabMenuEntry] {
      var menu: [TabMenuEntry] = []
      if !isBusy && !shells.isEmpty {
        for axis in [TerminalSplitAxis.columns, .rows] {
          let options: [TabMenuEntry] = shells.enumerated().map { index, shell in
            .action(.init(title: index == 0 ? "\(shell) (default)" : shell) { split(axis, shell) })
          }
          menu.append(.submenu(axis == .columns ? "Split Right" : "Split Down", options))
        }
      }
      if let focused = panes.state?.focused, focused != .agent {
        menu.append(
          .action(.init(title: "Close Pane", symbol: "xmark.rectangle") { close(focused) }))
      }
      return menu
    }
  }

  struct PhoneInspectorToggle {
    @NativeValue var isPresented: Bool
    var title: String { isPresented ? "Close right sidebar" : "Open right sidebar" }
    func makeView(in context: NativeViewContext) -> NativeView {
      ContentAction(
        title, symbol: isPresented ? "sidebar.trailing.fill" : "sidebar.trailing", iconOnly: true,
        in: context
      ) { isPresented.toggle() }.named("toggle-inspector")
    }
    var menuEntry: TabMenuEntry {
      .action(
        .init(title: title, symbol: "sidebar.trailing", identifier: "toggle-inspector") {
          isPresented.toggle()
        })
    }
  }

  struct SessionHarnessToolbar {
    let menus: SessionHarnessMenus
    let sessionID: String
    func makeView(in context: NativeViewContext) -> NativeView {
      let column = NativeStack(.vertical, spacing: 6, alignment: .center)
      if let menu = menus.configuration {
        let configuration = menu.configuration
        if menus.offersModel {
          let button = contentMenu("Model", symbol: "cpu", in: context) {
            menu.availableChoices(menu.agentChoices + menu.modelChoices)
          }
          if let harness = configuration.harness ?? configuration.selectedAgent?.harness,
            let image = AgentHarnessImageKey(
              identifier: harness, scheme: context.colorScheme, scale: context.displayScale
            ).image()
          {
            button.configuration?.image = image.withRenderingMode(.alwaysOriginal)
          }
          button.isEnabled = !configuration.isApplying
          button.configureAccessibility(
            id: "session-toolbar-model", value: configuration.modelTitle)
          column.append(button)
        }
        if menus.offersEffort {
          let button = contentMenu(
            "Reasoning effort", symbol: "gauge.with.dots.needle.67percent", in: context
          ) { menu.availableChoices(menu.effortChoices) }
          button.isEnabled = !configuration.isApplying
          button.configureAccessibility(
            id: "session-toolbar-effort",
            value: configuration.effortTitle ?? configuration.defaultEffortTitle)
          column.append(button)
        }
      }
      if let approval = menus.approval {
        let button = contentMenu(
          "Approval mode", symbol: approval.modes.selected?.risk.systemImage ?? "shield",
          in: context
        ) { approval.toolbarEntries }
        if approval.modes.selected?.risk == .fullAccess { button.tintColor = .systemOrange }
        button.configureAccessibility(
          id: "session-toolbar-approvals", value: approval.modes.selected?.label ?? "Not reported")
        column.append(button)
      }
      return column
    }
  }

  extension NativeApprovalMenu {
    var toolbarEntries: [TabMenuEntry] {
      options.map { option in
        .action(
          .init(
            title: option.label,
            symbol: modes.selectedID == option.id ? "checkmark" : option.risk.systemImage,
            identifier: "composer-approval-mode-\(option.id)", help: option.detail,
            enabled: canSelect(option)
          ) { choose(option.id) })
      }
    }
  }
#endif
struct SandboxStatusControl {
  let state: SandboxStatusState
  let actions: SandboxStatusActions
  func makeView(in context: NativeViewContext) -> NativeView { SandboxControl(self, in: context) }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SandboxControl)?.apply(self, in: context)
  }
}

private final class SandboxControl: NativeLayoutView {
  private let model = SandboxPanelModel()
  private let popover = PullRequestPopover()
  private let observer = NativeObservation()
  private let mark = NativeSlot(frame: .zero)
  private let panel = NativeSlot(frame: .zero)
  private let button = NativeSlot(frame: .zero)
  private var input: SandboxStatusControl
  private var context: NativeViewContext
  init(_ input: SandboxStatusControl, in context: NativeViewContext) {
    (self.input, self.context) = (input, context)
    super.init(frame: .zero)
    addSubviews([mark, button])
    apply(input, in: context)
    attachmentDidChange = { [weak self] attached in if !attached { self?.popover.close() } }
    observer.bind { [model] in
      model.isPresented
    } update: { [weak self] presented in
      guard let self else { return }
      if presented, contentIsAttached { show() } else { popover.close() }
    }
  }
  required init?(coder: NSCoder) { nil }
  func apply(_ input: SandboxStatusControl, in context: NativeViewContext) {
    if self.input.state.mark != input.state.mark { model.sandboxChanged() }
    (self.input, self.context) = (input, context)
    let state = input.state
    let action = ContentAction(
      state.title, symbol: "shippingbox", iconOnly: true, in: context,
      action: { [model] in model.toggle() })
    action.configureAccessibility(id: "header-sandbox", value: state.statusLine)
    action.explain("Shows the sandbox’s state and what it can do")
    #if os(macOS)
      WorkspaceToolbarIcon.style(action)
    #endif
    button.content = ComposerHover(action) { [model] in model.pointerChanged(overControl: $0) }
    mark.content = SandboxStatusMark(mark: state.mark).makeView(in: context)
    if popover.isShown { fillPanel() }
  }
  private func fillPanel() {
    let body = SandboxStatusPanel(state: input.state, actions: input.actions, model: model)
      .makeView(in: context)
    panel.content = ComposerHover(body) { [model] in model.pointerChanged(overPanel: $0) }
    panel.sizeDidChange = { [weak self] in
      if let self, popover.isShown { popover.resize(panelSize) }
    }
  }
  private var panelSize: CGSize {
    CGSize(width: 320, height: min(560, panel.contentSizeThatFits(width: 320).height))
  }
  private func show() {
    fillPanel()
    let region = NativeScrollPane(content: panel)
    region.attachmentDidChange = { [weak model] attached in
      if !attached { model?.isPresented = false }
    }
    popover.present(region, size: panelSize, from: button, in: context)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: 30, height: 28)
  }
  override func arrange(in rect: CGRect) {
    button.place(in: rect)
    mark.place(in: CGRect(x: rect.maxX - 10, y: rect.maxY - 10, width: 10, height: 10))
  }
}

struct SandboxStatusMark {
  let mark: SandboxStatusState.Mark
  func makeView(in context: NativeViewContext) -> NativeView {
    let status: NativeView
    switch mark {
    case .progress: status = LiveIndicator.makeView(in: context, color: .success)
    case .attention:
      status = contentIcon(
        "exclamationmark.circle.fill", size: 10, color: Theme.attention.resolve(in: context))
    case .failed:
      status = contentIcon("xmark.circle.fill", size: 10, color: Theme.failure.resolve(in: context))
    case .running:
      status = contentIcon("circle.fill", size: 10, color: Theme.success.resolve(in: context))
    case .resting: status = contentIcon("moon.circle.fill", size: 10, color: .secondaryText)
    }
    status.describeContent(mark.label)
    return status.named("sandbox-mark-\(mark.rawValue)")
  }
}

@MainActor @Observable final class SandboxPanelModel {
  let openDelay: Duration
  let closeDelay: Duration
  var isPresented = false {
    didSet {
      guard !isPresented else { return }
      (isPinned, confirmingID) = (false, nil)
    }
  }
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
    if isPresented, isPinned {
      isPresented = false
    } else {
      isPinned = true
      isPresented = true
    }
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
      do { try await Task.sleep(for: Theme.Timing.pause(delay)) } catch { return }
      self?.isPresented = wantsOpen
    }
  }
  func request(
    _ operation: SandboxStatusState.Operation, isTurnRunning: Bool,
    perform: @escaping @MainActor (String) async -> String?
  ) {
    if operation.isDestructive, isTurnRunning, confirmingID != operation.id {
      confirmingID = operation.id
      return
    }
    (confirmingID, failure, runningID, isPinned) = (nil, nil, operation.id, true)
    inFlight = Task {
      let reason = await perform(operation.id)
      runningID = nil
      failure = reason.map { "\(operation.title) failed: \($0)" }
    }
  }
  func cancelConfirmation() { confirmingID = nil }
}

struct SandboxStatusPanel {
  let state: SandboxStatusState
  let actions: SandboxStatusActions
  let model: SandboxPanelModel
  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large))
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    header.append(contentIcon("shippingbox", size: 20))
    header.append(SandboxStatusMark(mark: state.mark).makeView(in: context))
    header.append(contentLabel(state.title, font: context.font(.headline)), share: 1)
    stack.append(header)
    if let profile = state.profile {
      stack.append(context.formDetail("Profile: \(profile)").named("sandbox-panel-profile"))
    }
    appendDetails(to: stack, in: context)
    if let perform = actions.perform, !state.operations.isEmpty {
      stack.append(contentDivider())
      stack.append(
        ObservedContent {
          let operations = NativeStack(
            .vertical, spacing: Theme.Spacing.medium,
            views: state.operations.map { operationRow($0, perform: perform, in: context) })
          if let failure = model.failure {
            operations.append(
              contentCaption(
                failure, symbol: "exclamationmark.triangle.fill", in: context,
                color: Theme.failure.resolve(in: context), selectable: true
              ).named("sandbox-operation-error"))
          }
          return operations
        })
    }
    return stack.named("sandbox-panel")
  }
  private func operationRow(
    _ operation: SandboxStatusState.Operation,
    perform: @escaping @MainActor (String) async -> String?, in context: NativeViewContext
  ) -> NativeView {
    let column = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
    let key = "sandbox-operation-\(operation.id)"
    let button = ContentAction(operation.title, in: context) {
      guard operation.unavailableReason == nil, model.runningID == nil else { return }
      model.request(operation, isTurnRunning: state.isTurnRunning, perform: perform)
    }
    if model.confirmingID == operation.id {
      column.append(
        contentLabel("A turn is running. \(operation.title) ends it.", font: context.font(.callout))
      )
      let cancel = ContentAction("Cancel", in: context) { model.cancelConfirmation() }
      column.append(
        NativeStack(
          .horizontal, spacing: Theme.Spacing.small,
          views: [button.named("\(key)-confirm"), cancel.named("\(key)-cancel")]))
    } else {
      button.isEnabled = operation.unavailableReason == nil && model.runningID == nil
      button.explain(operation.unavailableReason ?? operation.help)
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
      if model.runningID == operation.id { line.append(LiveIndicator.makeView(in: context)) }
      line.append(button.named(key))
      column.append(line)
      column.append(
        context.formDetail(operation.unavailableReason ?? operation.help).named("\(key)-note"))
    }
    return column
  }
  private func appendDetails(to stack: NativeStack, in context: NativeViewContext) {
    func row(
      _ title: String, _ text: String, _ identifier: String, color: NativeColor = .primaryText
    ) {
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .start)
      line.append(
        contentLabel(title, font: context.font(.callout), color: .secondaryText), fixed: 82)
      line.append(
        contentLabel(text, font: context.font(.callout), color: color, selectable: true).named(
          "sandbox-panel-\(identifier)"), share: 1)
      stack.append(line)
    }
    row("State", state.statusLine, "state")
    if let details = state.details {
      row("Needs you", details, "details", color: Theme.attention.resolve(in: context))
    }
    if let error = state.error {
      row("Error", error, "error", color: Theme.failure.resolve(in: context))
    }
    row("Host", state.host.label, "host")
    row("Agent", state.runner.label, "agent")
    if let hint = state.hint { stack.append(context.formDetail(hint)) }
  }
}
