public import Foundation
public import OmnigentPlatform

extension NativeViewContext {
  /// The window shows its session's toolbar controls and right panel around its tabs
  /// (``SessionChrome``), so a conversation inside shows neither.
  var hostsSessionChrome: Bool {
    get { self[HostsSessionChromeOption.self] }
    set { self[HostsSessionChromeOption.self] = newValue }
  }

  private enum HostsSessionChromeOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

/// A session's toolbar controls (Agent info, the session menu, Share and the right-panel
/// toggle, with the Chat / Terminal switch where no tab carries it) and its right panel, with
/// what they act on.
public struct SessionChrome {
  let state: ConversationViewState
  let extras: ConversationExtras
  let actions: ConversationActions
  let mode: NativeValue<SessionViewMode>
  let showsInspector: NativeValue<Bool>
  let inspectorWidth: NativeValue<CGFloat?>?
  let inspectorTab: NativeValue<InspectorTab>
  let fork: NativeValue<ForkViewState?>
  var harnessMenus: SessionHarnessMenus?

  /// Creates the chrome.
  /// - Parameters:
  ///   - state: The session's conversation; its rows are not read.
  ///   - extras: The session menu, the right panel's content and Share.
  ///   - actions: What the right panel opens.
  ///   - mode: Chat or Terminal.
  ///   - showsInspector: Whether the right panel shows.
  ///   - inspectorWidth: The width the user last chose for this session's right panel.
  ///   - inspectorTab: The right panel's tab.
  ///   - fork: The Fork dialog's state; non-`nil` shows it.
  public init(
    state: ConversationViewState, extras: ConversationExtras, actions: ConversationActions,
    mode: NativeValue<SessionViewMode>, showsInspector: NativeValue<Bool>,
    inspectorWidth: NativeValue<CGFloat?>? = nil,
    inspectorTab: NativeValue<InspectorTab>, fork: NativeValue<ForkViewState?>
  ) {
    self.state = state
    self.extras = extras
    self.actions = actions
    self.mode = mode
    self.showsInspector = showsInspector
    self.inspectorWidth = inspectorWidth
    self.inspectorTab = inspectorTab
    self.fork = fork
  }
}
extension SessionChrome {
  /// Shows the right panel on `tab`, setting aside any open file or diff.
  func showPanel(_ tab: InspectorTab) {
    if let show = extras.showPanelTab {
      show(tab)
    } else {
      inspectorTab.wrappedValue = tab
      extras.slots.visibleDocuments?.showPanel()
      showsInspector.wrappedValue = true
    }
  }

  var creatorAction: TabMenuEntry.Item? {
    guard let open = actions.openSession, let creator = extras.menuContext.createdBy,
      !creator.id.isEmpty, creator.id != state.header.id
    else { return nil }
    var item = TabMenuEntry.Item(
      title: "Go to Creating Session", symbol: "arrow.turn.up.backward",
      identifier: "session-created-by"
    ) { open(creator.id) }
    item.subtitle = SessionOrigin.name(
      creator.title?.trimmingCharacters(in: .whitespacesAndNewlines))
    return item
  }

  func appendSessionActions(
    to menu: inout [TabMenuEntry], in context: NativeViewContext,
    showLogs: @escaping @MainActor () -> Void
  ) {
    if let route = extras.switchHost {
      menu.append(
        .action(
          .init(
            title: "Switch Host…", symbol: "arrow.left.arrow.right",
            identifier: "header-switch-host"
          ) { [context] in
            HostMoveSheet.present(route.kind, actions: route.actions, in: context)
          }))
    }
    if let export = extras.exportTranscript {
      menu.append(
        .action(
          .init(
            title: "Export…", symbol: "square.and.arrow.down",
            identifier: "header-export-conversation", run: export)))
    }
    if extras.executionLogs != nil {
      menu.append(
        .action(
          .init(
            title: "Execution Logs", symbol: "doc.text.magnifyingglass",
            identifier: "header-execution-logs", run: showLogs)))
    }
    if let open = actions.openSession, let parent = state.parentSessionID ?? state.sideChatSourceID
    {
      menu.append(
        .action(.init(title: "Go to Parent Session", symbol: "chevron.backward") { open(parent) })
      )
    }
  }
}

extension NativeViewContext {
  /// Publishes the selected session’s title and status to the window header.
  public var sessionTitle: (@MainActor (String, String) -> Void)? {
    get { self[SessionTitleKey.self] }
    set { self[SessionTitleKey.self] = newValue }
  }

  private enum SessionTitleKey: NativeContextKey {
    static let defaultValue: (@MainActor (String, String) -> Void)? = nil
  }
}

extension SessionRowMenu.Entry {
  var toolbarItem: TabMenuEntry {
    switch self {
    case .action(let title, let symbol, let enabled, let reason, let help, _, let perform):
      .action(
        .init(title: title, symbol: symbol, help: reason ?? help, enabled: enabled, run: perform))
    case .submenu(let title, let symbol, let children):
      .submenu(title, children().map(\.toolbarItem), symbol: symbol)
    case .divider: .divider
    case .label(let text): .action(.init(title: text, enabled: false) {})
    }
  }
}
