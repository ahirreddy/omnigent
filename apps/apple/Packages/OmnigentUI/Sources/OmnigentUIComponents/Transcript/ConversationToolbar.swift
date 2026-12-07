import SwiftUI

extension EnvironmentValues {
  /// A tab host places the shown conversation's toolbar items itself (``KeptAliveTabs``), so
  /// switching between conversations updates the same items instead of replacing them.
  @Entry var hostsConversationToolbar = false
}

extension EnvironmentValues {
  /// The session's chat tab in the titlebar's strip carries the Chat / Terminal switch, as on
  /// a Mac; elsewhere the switch leads the toolbar's trailing items.
  @Entry var tabCarriesViewSwitch: Bool = {
    #if os(macOS)
      return true
    #else
      return false
    #endif
  }()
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
  let mode: Binding<SessionViewMode>
  let showsInspector: Binding<Bool>
  let dockedOverview: Binding<Bool>?
  let showsInfo: Binding<Bool>
  let showShare: () -> Void
  let titleMenu: AnyView

  // Reducing toolbar preferences through restored tabs should pass just one reference per frame.
  init(
    state: ConversationViewState, extras: ConversationExtras, offersTerminal: Bool,
    tabsInTitlebar: Bool, isRegular: Bool, hasHinge: Bool = false,
    usesVerticalSessionToolbar: Bool = false, harnessMenus: SessionHarnessMenus? = nil,
    tabCarriesViewSwitch: Bool = false, mode: Binding<SessionViewMode>,
    showsInspector: Binding<Bool>, dockedOverview: Binding<Bool>? = nil,
    showsInfo: Binding<Bool>, showShare: @escaping () -> Void, titleMenu: AnyView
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

/// The shown conversation's toolbar items, for the tab host to place.
struct ConversationToolbarKey: PreferenceKey {
  static let defaultValue: ConversationToolbarItems? = nil

  static func reduce(
    value: inout ConversationToolbarItems?, nextValue: () -> ConversationToolbarItems?
  ) {
    value = value ?? nextValue()
  }
}

/// The conversation's toolbar items.
struct ConversationToolbar: ToolbarContent {
  let items: ConversationToolbarItems

  var body: some ToolbarContent {
    #if os(iOS)
      if items.hasHinge {
        ToolbarItem(placement: .topBarTrailing) { PhoneSessionMenu(items: items) { EmptyView() } }
        if #available(iOS 27.1, *), items.usesVerticalSessionToolbar {
          ToolbarItem(placement: .topBarTrailing) {
            PhoneInspectorToggle(isPresented: items.showsInspector)
          }
          .axisBehavior(.verticalPreferred)
          .visibilityPriority(.low)
          if let menus = items.harnessMenus {
            SessionHarnessToolbar(menus: menus, sessionID: items.state.header.id)
          }
        }
      } else {
        standardItems
      }
    #else
      standardItems
    #endif
  }

  @ToolbarContentBuilder
  private var standardItems: some ToolbarContent {
    // The tabs hold the titlebar's middle, so the switch leads the trailing items there; at
    // compact width it leads the title menu, so the title stays.
    if items.offersTerminal, items.isRegular, !items.tabCarriesViewSwitch {
      ToolbarItem(placement: items.tabsInTitlebar ? .primaryAction : .principal) {
        ViewModePicker(mode: items.mode, status: items.state.terminal)
      }
    }
    if let split = items.terminalSplit {
      ToolbarItemGroup(placement: .primaryAction) { TerminalSplitToolbarItems(controls: split) }
    }
    ToolbarItemGroup(placement: .primaryAction) {
      let state = items.state
      let others = Self.otherViewers(state)
      if items.isRegular, !others.isEmpty { PresenceAvatars(viewers: others) }
      #if os(macOS)
        if let sandbox = state.sandbox {
          SandboxStatusControl(state: sandbox, actions: items.extras.sandbox)
        }
        if let browser = items.browserTarget {
          BrowserTargetChip(state: browser.state, choose: browser.choose)
        }
      #endif
      if let info = state.agentInfo, !(info.tools.isEmpty && info.policies.isEmpty) {
        Button("Agent info", systemImage: "info.circle") { items.showsInfo.wrappedValue.toggle() }
          .popover(isPresented: items.showsInfo) { AgentInfoPopover(info: info) }
          .help("Agent info")
          .accessibilityIdentifier("header-agent-info")
      }
      // The title menu's commands, Move session and Share among them, when the titlebar holds
      // the tabs.
      if items.tabsInTitlebar {
        SessionActionsButton { items.titleMenu }
      }
      // At compact width Share lives in the title menu; the top corner is out of thumb reach.
      if items.extras.share != nil, items.isRegular {
        Button("Share", systemImage: "person.badge.plus", action: items.showShare)
          .disabled(state.shareUnavailableReason != nil)
          .help(state.shareUnavailableReason ?? "Share this session")
          .accessibilityIdentifier("header-share")
      }
      // The web hides its cost chip on narrow screens.
      if items.isRegular {
        SessionCostChip(
          state: state, costs: items.extras.agentCosts, changes: items.extras.overviewChanges,
          docked: items.dockedOverview)
      }
      Button {
        items.showsInspector.wrappedValue.toggle()
      } label: {
        Label("Right panel", systemImage: "sidebar.trailing")
      }
      .keyboardShortcut(AppShortcuts.rightPanel)
      .help(
        items.showsInspector.wrappedValue
          ? "Hide the right panel (Option-Command-])" : "Show the right panel (Option-Command-])"
      )
      .accessibilityIdentifier("toggle-inspector")
    }
  }
}

#if os(iOS)
  extension EnvironmentValues {
    @Entry var usesPhoneTabMenu = false
  }

  enum PhoneTabSessionKey: PreferenceKey {
    static let defaultValue: ConversationToolbarItems? = nil
    static func reduce(
      value: inout ConversationToolbarItems?, nextValue: () -> ConversationToolbarItems?
    ) {
      value = value ?? nextValue()
    }
  }

  struct PhoneSessionMenu<WorkspaceActions: View>: View {
    let items: ConversationToolbarItems?
    @ViewBuilder var workspaceActions: () -> WorkspaceActions
    @Environment(\.offersSessionOverview) private var offersOverview
    @State private var showsOverview = false

    var body: some View {
      Menu {
        workspaceActions()
        if let items { sessionActions(items) }
      } label: {
        Label("More", systemImage: "ellipsis")
      }
      .menuIndicator(.hidden)
      .imageScale(.small)
      .tint(.primary)
      .accessibilityIdentifier("header-session-menu")
      .accessibilityValue(Text(items?.state.header.title ?? ""))
      .popover(isPresented: items?.showsInfo ?? .constant(false)) {
        if let info = items?.state.agentInfo { AgentInfoPopover(info: info) }
      }
      .popover(isPresented: $showsOverview) {
        if let items {
          SessionOverviewView(
            state: items.state, costs: items.extras.agentCosts,
            changes: items.extras.overviewChanges
          ) { showsOverview = false }
        }
      }
    }

    @ViewBuilder private func sessionActions(_ items: ConversationToolbarItems) -> some View {
      Section {
        if !items.usesVerticalSessionToolbar {
          PhoneInspectorToggle(isPresented: items.showsInspector)
          if let approval = items.harnessMenus?.approval { approval.toolbarButton }
          if items.mode.wrappedValue == .terminal,
            let configuration = items.harnessMenus?.configuration
          {
            Menu("Agent, model and effort", systemImage: "cpu") { configuration.menuContent }
          }
        }
        items.titleMenu
      } header: {
        Text("\(items.state.header.title) · \(SessionStatusLine(items.state).text)")
      }
      Section {
        if let split = items.terminalSplit { TerminalSplitToolbarItems(controls: split) }
        if items.extras.share != nil, items.state.summary == nil {
          Button("Share", systemImage: "person.badge.plus", action: items.showShare)
            .disabled(items.state.shareUnavailableReason != nil)
        }
        if let info = items.state.agentInfo, !(info.tools.isEmpty && info.policies.isEmpty) {
          Button("Agent info", systemImage: "info.circle") { items.showsInfo.wrappedValue = true }
        }
        if offersOverview {
          Button("Session overview", systemImage: "chart.bar") { showsOverview = true }
        }
      }
      let others = ConversationToolbar.otherViewers(items.state)
      if !others.isEmpty {
        Section("Also viewing") {
          ForEach(others) { Text($0.isIdle ? "\($0.name) (idle)" : $0.name) }
        }
      }
    }
  }
#endif

extension View {
  /// Shows the conversation's toolbar items, or hands them to the tab host that places them.
  /// - Parameter items: The items; `nil` shows none (a hidden tab, or a split's other pane).
  /// - Returns: The view.
  func conversationToolbar(_ items: ConversationToolbarItems?) -> some View {
    modifier(ConversationToolbarPlacement(items: items))
  }

  /// Places the toolbar items of the conversation its content shows, in one place for every
  /// tab, so switching tabs updates the items instead of removing and adding them.
  /// - Returns: The view.
  func hostsConversationToolbar() -> some View {
    environment(\.hostsConversationToolbar, true)
      .backgroundPreferenceValue(ConversationToolbarKey.self) { items in
        Color.clear
          .toolbar {
            if let items { ConversationToolbar(items: items) }
          }
          .accessibilityHidden(true)
      }
  }
}

private struct ConversationToolbarPlacement: ViewModifier {
  let items: ConversationToolbarItems?
  @Environment(\.hostsConversationToolbar) private var isHosted

  #if os(iOS)
    @Environment(\.usesPhoneTabMenu) private var sharedMenu
  #endif

  func body(content: Content) -> some View {
    #if os(iOS)
      placed(content, items: sharedMenu ? nil : items)
        .preference(key: PhoneTabSessionKey.self, value: sharedMenu ? items : nil)
    #else
      placed(content, items: items)
    #endif
  }

  @ViewBuilder private func placed(_ content: Content, items: ConversationToolbarItems?)
    -> some View
  {
    if isHosted {
      content.preference(key: ConversationToolbarKey.self, value: items)
    } else {
      content.toolbar {
        if let items { ConversationToolbar(items: items) }
      }
    }
  }
}
