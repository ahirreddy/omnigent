import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeViewContext {
  /// A tab host places the shown conversation's toolbar items itself (``KeptAliveTabs``), so
  /// switching between conversations updates the same items instead of replacing them.
  var hostsConversationToolbar: Bool {
    get { self[HostsConversationToolbarOption.self] }
    set { self[HostsConversationToolbarOption.self] = newValue }
  }

  private enum HostsConversationToolbarOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

extension NativeViewContext {
  /// The session's chat tab in the titlebar's strip carries the Chat / Terminal switch, as on
  /// a Mac; elsewhere the switch leads the toolbar's trailing items.
  var tabCarriesViewSwitch: Bool {
    get { self[TabCarriesViewSwitchOption.self] }
    set { self[TabCarriesViewSwitchOption.self] = newValue }
  }

  private enum TabCarriesViewSwitchOption: NativeContextKey {
    static let defaultValue: Bool = {
      #if os(macOS)
        return true
      #else
        return false
      #endif
    }()
  }
}

/// The conversation's toolbar items and what they act on: Agent info, the session menu, Share
/// and the right-panel toggle, led by the Chat / Terminal switch where no tab carries it.
final class ConversationToolbarItems {
  let state: ConversationViewState
  let extras: ConversationExtras
  let offersTerminal: Bool
  let tabsInTitlebar: Bool
  let isRegular: Bool
  let hasHinge: Bool
  let usesVerticalSessionToolbar: Bool
  let harnessMenus: SessionHarnessMenus?
  /// The session's chat tab carries the Chat / Terminal switch, so the toolbar has none.
  let tabCarriesViewSwitch: Bool
  let mode: NativeValue<SessionViewMode>
  let showsInspector: NativeValue<Bool>
  let dockedOverview: NativeValue<Bool>?
  let showsInfo: NativeValue<Bool>
  let showShare: @MainActor () -> Void
  let titleMenu: @MainActor () -> [TabMenuEntry]
  let creatorAction: TabMenuEntry.Item?

  var creatorShortcut: TabMenuEntry.Item? {
    #if os(macOS)
      guard state.sideChatSourceID == nil, state.parentSessionID == nil else { return nil }
      return creatorAction
    #else
      return nil
    #endif
  }

  // Reducing toolbar preferences through restored tabs should pass just one reference per frame.
  init(
    state: ConversationViewState, extras: ConversationExtras, offersTerminal: Bool,
    tabsInTitlebar: Bool, isRegular: Bool, hasHinge: Bool = false,
    usesVerticalSessionToolbar: Bool = false, harnessMenus: SessionHarnessMenus? = nil,
    tabCarriesViewSwitch: Bool = false, mode: NativeValue<SessionViewMode>,
    showsInspector: NativeValue<Bool>, dockedOverview: NativeValue<Bool>? = nil,
    showsInfo: NativeValue<Bool>, showShare: @escaping @MainActor () -> Void,
    creatorAction: TabMenuEntry.Item? = nil,
    titleMenu: @escaping @MainActor () -> [TabMenuEntry]
  ) {
    self.state = state
    self.extras = extras
    self.offersTerminal = offersTerminal
    self.tabsInTitlebar = tabsInTitlebar
    self.isRegular = isRegular
    self.hasHinge = hasHinge
    self.usesVerticalSessionToolbar = usesVerticalSessionToolbar
    self.harnessMenus = harnessMenus
    self.tabCarriesViewSwitch = tabCarriesViewSwitch
    self.mode = mode
    self.showsInspector = showsInspector
    self.dockedOverview = dockedOverview
    self.showsInfo = showsInfo
    self.showShare = showShare
    self.creatorAction = creatorAction
    self.titleMenu = titleMenu
  }

  /// The browser chip's state and action, where the server offers the agent browser.
  var browserTarget: (state: BrowserTargetState, choose: @MainActor (BrowserTargetChoice) -> Void)?
  {
    guard let state = state.browserTarget, let choose = extras.chooseBrowserTarget else {
      return nil
    }
    return (state, choose)
  }

  /// The split actions, while the Terminal view shows at regular width.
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

/// Keep the sandbox control and any open popover mounted across status changes.
private final class ConversationControls: NativeSlot {
  private let line = NativeStack(.horizontal, spacing: 6, alignment: .center)
  private let infoPopover = PullRequestPopover()
  private var sandboxView: NativeView?

  func show(_ items: ConversationToolbarItems, in context: NativeViewContext) {
    content = line
    var views = [NativeView]()
    #if os(iOS)
      if items.hasHinge {
        if !context.usesPhoneTabMenu {
          views.append(PhoneSessionMenu(items: items).makeView(in: context))
        }
        line.setViews(views)
        return
      }
    #endif
    appendTools(to: &views, for: items, in: context)
    appendSessionActions(to: &views, for: items, in: context)
    let panel = ContentAction(
      "Right panel", symbol: "sidebar.trailing", iconOnly: true, in: context
    ) {
      items.showsInspector.value.toggle()
    }
    #if os(macOS)
      panel.keyEquivalent = AppShortcuts.rightPanel.key.input
      panel.keyEquivalentModifierMask = AppShortcuts.rightPanel.modifiers
    #endif
    panel.explain(
      items.showsInspector.value
        ? "Hide the right panel (Option-Command-])" : "Show the right panel (Option-Command-])")
    views.append(panel.named("toggle-inspector"))
    #if os(macOS)
      line.spacing = WorkspaceToolbarIcon.gap
      line.setViews(views.map(WorkspaceToolbarIcon.slot))
    #else
      line.setViews(views)
    #endif
  }

  private func appendTools(
    to views: inout [NativeView], for items: ConversationToolbarItems, in context: NativeViewContext
  ) {
    let state = items.state
    if items.offersTerminal, items.isRegular, !items.tabCarriesViewSwitch {
      views.append(ViewModePicker(mode: items.mode, status: state.terminal).makeView(in: context))
    }
    if let split = items.terminalSplit {
      views.append(TerminalSplitToolbarItems(controls: split).makeView(in: context))
    }
    let others = ConversationToolbar.otherViewers(state)
    if items.isRegular, !others.isEmpty {
      views.append(PresenceAvatars(viewers: others).makeView(in: context))
    }
    #if os(macOS)
      if let sandbox = state.sandbox {
        let config = SandboxStatusControl(state: sandbox, actions: items.extras.sandbox)
        if let sandboxView {
          config.update(sandboxView, in: context)
        } else {
          sandboxView = config.makeView(in: context)
        }
        if let sandboxView { views.append(sandboxView) }
      } else {
        sandboxView = nil
      }
      if let browser = items.browserTarget {
        views.append(
          BrowserTargetChip(state: browser.state, choose: browser.choose).makeView(in: context))
      }
    #endif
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
    #if os(macOS)
      if let creator = items.creatorShortcut {
        let label = creator.subtitle.map { "Created by \($0)" } ?? creator.title
        let button = ContentAction(
          label, symbol: creator.symbol, iconOnly: true, in: context, action: creator.run)
        button.identify(creator.identifier)
        button.setAccessibilityHelp(creator.title)
        views.append(button)
      }
      let showsMenu = items.tabsInTitlebar
    #else
      let showsMenu = items.tabsInTitlebar || items.creatorAction != nil
    #endif
    if showsMenu {
      views.append(SessionActionsButton(actions: items.titleMenu).makeView(in: context))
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
          state: state, costs: items.extras.agentCosts,
          changes: items.extras.overviewChanges, docked: items.dockedOverview
        ).makeView(in: context))
    }
  }
}

#if os(iOS)
  extension NativeViewContext {
    var usesPhoneTabMenu: Bool {
      get { self[UsesPhoneTabMenuOption.self] }
      set { self[UsesPhoneTabMenuOption.self] = newValue }
    }

    private enum UsesPhoneTabMenuOption: NativeContextKey {
      static let defaultValue: Bool = false
    }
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
      menu.tintColor = .label
      menu.accessibilityValue = items?.state.header.title
      return menu.named("header-session-menu")
    }

    private func toolbarEntries(_ items: ConversationToolbarItems) -> [TabMenuEntry] {
      var entries: [TabMenuEntry] = []
      entries.append(PhoneInspectorToggle(isPresented: items.showsInspector).menuEntry)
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
        let viewers: [TabMenuEntry] = others.map { viewer in
          .action(
            .init(title: viewer.isIdle ? "\(viewer.name) (idle)" : viewer.name, enabled: false) {})
        }
        entries.append(.submenu("Also viewing", viewers, symbol: "person.2"))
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
#endif
