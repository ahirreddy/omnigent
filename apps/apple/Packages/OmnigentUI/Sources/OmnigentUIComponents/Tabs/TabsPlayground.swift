import Observation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The playground's "tabs" scenario: the shell with a strip of every tab kind (a pinned chat
/// that needs you, a running chat, the agent's terminal, a shell with activity, a side chat, a
/// loading browser page with audio, an agent's browser and the new-tab page), all working on
/// sample data. The chats are their sessions' primary chats, so they have no close button, and
/// any tab opens in a split view from its context menu, View > Show Split View or a drag.
public struct TabsPlayground {
  let model: TabsPlaygroundModel

  /// Creates the scenario.
  /// - Parameter split: Start with the chat and the docs page side by side.
  public init(split: Bool = false) {
    model = TabsPlaygroundModel(split: split)
  }

  /// Builds the interactive tab workspace.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let surface = PlaygroundShell()
    surface.show(self, in: context)
    return surface
  }

  /// Refreshes the workspace from the current scenario.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PlaygroundShell)?.show(self, in: context)
  }
}

private final class PlaygroundShell: NativeSlot {
  private let observation = NativeObservation()
  private let search = NativeValue<String>.local("")
  private let selection = NativeValue<SidebarDestination?>.local(nil)
  private let detail = NativeSlot()
  private var split: NativeView?

  func show(_ scenario: TabsPlayground, in context: NativeViewContext) {
    observation.observe { [weak self] in self?.refresh(scenario, in: context) }
  }

  private func refresh(_ scenario: TabsPlayground, in context: NativeViewContext) {
    let model = scenario.model
    var context = context
    context.tabCommands = model.commands
    let destination = NativeValue<SidebarDestination?>(
      get: { [selection] in selection.value },
      set: { [selection] next in
        selection.value = next
        if case .session(let key) = next { model.openChat(key) }
      })
    let shell = AppShell(
      sidebar: PreviewData.sidebar, selection: destination, searchText: search,
      actions: SidebarActions(sessions: SessionListActions()),
      tabs: (model.state, model.actions)
    ) { [detail] _, _ in detail }
    if let content {
      shell.update(content, in: context)
    } else {
      content = shell.makeView(in: context)
    }
    if let current = model.state.selected {
      let keys = [model.split?.leadingID, model.split?.trailingID, current.id].compactMap { $0 }
      let tabs = model.tabs.filter { keys.contains($0.id) }
      let source = TabSplitView(
        tabs, shownID: current.id, split: model.split, actions: model.actions
      ) { tab, context in
        scenario.page(tab, in: context)
      }
      if let split {
        source.update(split, in: context)
      } else {
        split = source.makeView(in: context)
      }
      detail.content = split
    } else {
      split = nil
      detail.content = NewTabPage(state: NewTabPageState(), actions: NewTabPageActions()).makeView(
        in: context)
    }
  }
}

extension TabsPlayground {
  fileprivate func page(_ tab: TabItemState, in context: NativeViewContext) -> NativeView {
    switch tab.kind {
    case .chat:
      ConversationScreen(
        state: PreviewData.shellConversation, composer: PreviewData.sessionComposer,
        draft: .constant(""), showsInspector: .constant(false),
        actions: ConversationActions(), composerActions: ComposerActions(send: {})
      ).makeView(in: context)
    case .terminal, .agentTerminal:
      SampleTerminal(title: tab.title, isAgent: tab.kind == .agentTerminal).makeView(in: context)
    case .sideChat:
      SideChatTabView(
        state: SideChatTabState(
          phase: .loaded(
            question: "Why does the refresh test flake on CI?",
            answer: """
              The test waits on a fixed 50 ms timer, but the CI runners are slower. \
              Waiting for the refresh event instead removes the race.
              """),
          sessionTitle: "Refactor token refresh and add tests"),
        openConversation: { model.openChat(PreviewData.sessionID) }
      ).makeView(in: context)
    case .browser, .agentBrowser:
      SamplePage(tab: tab).makeView(in: context)
    case .pullRequest: contentLabel(TabKind.pullRequest.label, font: context.font(.body))
    case .remoteBrowser:
      context.remoteBrowserPreview?() ?? SamplePage(tab: tab).makeView(in: context)
    case .newTab, .newSession, .inbox, .canvas, .automations, .workflows, .usage, .project, .grid,
      .extensionPage:
      NewTabPage(state: TabsPlaygroundModel.newTabState, actions: newTabActions).makeView(
        in: context)
    }
  }
}

extension TabsPlayground {
  fileprivate var newTabActions: NewTabPageActions {
    NewTabPageActions(
      newSideChat: { model.replaceSelected(.sideChat, "Side chat 1") },
      newTerminal: { name in model.replaceSelected(.terminal, name ?? "zsh") },
      openBrowser: { model.replaceSelected(.browser, "Omnigent") },
      openRemoteBrowser: { _ in model.replaceSelected(.remoteBrowser, "example.com") })
  }
}

/// Sample tabs, mutated like the app's tab store.
@Observable
final class TabsPlaygroundModel {
  var tabs: [TabItemState] = [
    TabItemState(
      id: "pinned", kind: .chat, title: "Release checklist", status: .needsYou, isPinned: true),
    TabsPlaygroundModel.chatTab,
    TabItemState(
      id: "agent", kind: .agentTerminal, title: "Refactor token refresh (agent)",
      status: .running, canDuplicate: false),
    TabItemState(
      id: "zsh", kind: .terminal, title: "zsh \u{2014} client-core", subtitle: "Refactor",
      status: .terminalActivity, canDuplicate: false),
    TabItemState(
      id: "side", kind: .sideChat, title: "Why does the refresh test flake?", status: .unread),
    TabItemState(
      id: "docs", kind: .browser, title: "Omnigent Docs", status: .loading, isPlayingAudio: true,
      link: URL(string: "https://omnigent.ai/docs")),
    TabItemState(
      id: "agent-web", kind: .agentBrowser, title: "Agent Browser", subtitle: "Fix flaky SSE",
      isReadOnly: true, canDuplicate: false),
    TabItemState(
      id: "remote-web", kind: .remoteBrowser, title: "example.com", subtitle: "Fix flaky SSE",
      canDuplicate: false),
    TabItemState(id: "new", kind: .newTab, title: "New Tab", canDuplicate: false),
  ]
  /// `OMNIGENT_PLAYGROUND_TAB=<id>` starts on another tab (for example `remote-web`).
  var selectedID: String? = ProcessInfo.processInfo.environment["OMNIGENT_PLAYGROUND_TAB"] ?? "chat"
  /// The split view, when the scenario shows two panes.
  var split: TabSplitState?

  /// The sample tabs, the docs page beside the chat when `split`.
  init(split: Bool = false) {
    tabs = tabs.map(Self.grouped)
    if split { show("docs", in: .trailing) }
    if split { focus(.leading) }
  }

  /// The chats lead their sessions' tabs and cannot close.
  private static func grouped(_ tab: TabItemState) -> TabItemState {
    var tab = tab
    switch tab.id {
    case "pinned": tab.groupID = "release"
    case "chat", "agent", "zsh", "side", "agent-web", "remote-web":
      tab.groupID = PreviewData.sessionID
    default: break
    }
    tab.leadsGroup = tab.kind == .chat
    tab.isClosable = !tab.leadsGroup
    if tab.leadsGroup { tab.canDuplicate = false }
    return tab
  }

  /// The sample session's new-tab page: two declared terminals and two browser profiles.
  static var newTabState: NewTabPageState {
    NewTabPageState(
      sessionTitle: PreviewData.sessions.first?.title, canOpenBrowser: true,
      terminals: .declared(["zsh", "bash"]), remoteBrowserProfiles: ["default", "work"])
  }

  /// The running chat, with the conversation's status line as its tooltip.
  static var chatTab: TabItemState {
    var tab = TabItemState(
      id: "chat", kind: .chat, title: "Refactor token refresh and add tests", status: .running)
    tab.statusDetail = SessionStatusLine(PreviewData.shellConversation).text
    return tab
  }
  var closed: [TabItemState] = []

  var state: TabsState {
    TabsState(
      tabs: tabs, selectedID: selectedID, recentlyClosed: closed.reversed(), split: split)
  }

  var actions: TabActions {
    var actions = TabActions(
      select: select, close: close, newTab: newTab, move: move, setPinned: setPinned,
      duplicate: duplicate, closeOthers: closeOthers, closeToRight: closeToRight)
    if !closed.isEmpty {
      actions.reopenClosed = reopen
      actions.reopenTab = reopen(id:)
    }
    actions.moveToNewWindow = close
    actions.newTabMenu = { self.newTabMenu }
    addSplit(to: &actions)
    return actions
  }

  /// The + button's menu: the sample session's launchers, each in a new tab.
  var newTabMenu: NewTabOptions {
    NewTabOptions(
      state: Self.newTabState,
      actions: NewTabPageActions(
        newSideChat: { self.open(.sideChat, "Side chat 1") },
        newTerminal: { self.open(.terminal, $0 ?? "zsh") },
        openBrowser: { self.open(.browser, "Omnigent") },
        openRemoteBrowser: { _ in self.open(.remoteBrowser, "example.com") }))
  }

  /// Opens a sample tab of a kind after the selected one.
  func open(_ kind: TabKind, _ title: String) {
    add(TabItemState(id: UUID().uuidString, kind: kind, title: title, canDuplicate: false))
  }

  var commands: TabCommandActions {
    var commands = TabCommandActions(newTab: newTab, selectTab: select(position:))
    if let selectedID, tabs.first(where: { $0.id == selectedID })?.isClosable == true {
      commands.closeTab = { self.close(selectedID) }
    }
    if !closed.isEmpty { commands.reopenClosedTab = reopen }
    commands.selectNextTab = { self.cycle(1) }
    commands.selectPreviousTab = { self.cycle(-1) }
    commands.count = tabs.count
    addSplit(to: &commands)
    return commands
  }

  func select(_ id: String) {
    if let split, let pane = tabs.first(where: { $0.id == id })?.pane, pane != split.focused {
      focus(pane)
    }
    selectedID = id
    syncSplit()
  }

  func select(position: Int) {
    guard !tabs.isEmpty else { return }
    let index = position >= 8 ? tabs.count - 1 : position
    if tabs.indices.contains(index) { selectedID = tabs[index].id }
  }

  func newTab() {
    add(TabItemState(id: UUID().uuidString, kind: .newTab, title: "New Tab", canDuplicate: false))
  }

  func duplicate(_ id: String) {
    guard var copy = tabs.first(where: { $0.id == id }) else { return }
    copy.id = UUID().uuidString
    add(copy)
  }

  func closeOthers(_ id: String) {
    for tab in tabs where tab.id != id && !tab.isPinned { close(tab.id) }
  }

  func closeToRight(_ id: String) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    for tab in tabs[(index + 1)...] where !tab.isPinned { close(tab.id) }
  }

  func openChat(_ sessionID: String) {
    let title = PreviewData.sessions.first { $0.id == sessionID }?.title ?? "Session"
    if let existing = tabs.first(where: { $0.kind == .chat && $0.title == title }) {
      selectedID = existing.id
    } else {
      add(TabItemState(id: UUID().uuidString, kind: .chat, title: title))
    }
  }

  func replaceSelected(_ kind: TabKind, _ title: String) {
    guard let index = tabs.firstIndex(where: { $0.id == selectedID }) else { return }
    tabs[index].kind = kind
    tabs[index].title = title
  }

  private func add(_ tab: TabItemState) {
    var tab = tab
    tab.pane = split?.focused
    let index = (tabs.firstIndex { $0.id == selectedID }).map { $0 + 1 } ?? tabs.count
    tabs.insert(tab, at: max(index, tabs.count { $0.isPinned }))
    selectedID = tab.id
    syncSplit()
  }

  func close(_ id: String) {
    guard let index = tabs.firstIndex(where: { $0.id == id }), tabs[index].isClosable else {
      return
    }
    let pane = tabs[index].pane
    closed.append(tabs.remove(at: index))
    leave(id, pane: pane, at: index)
  }

  func reopen() {
    guard let id = closed.last?.id else { return }
    reopen(id: id)
  }

  func reopen(id: String) {
    guard let index = closed.lastIndex(where: { $0.id == id }) else { return }
    add(closed.remove(at: index))
  }

  func move(_ id: String, to index: Int) {
    guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
    let tab = tabs.remove(at: from)
    let pinned = tabs.count { $0.isPinned }
    let bounds = tab.isPinned ? 0...pinned : pinned...tabs.count
    tabs.insert(tab, at: min(max(index, bounds.lowerBound), bounds.upperBound))
  }

  func setPinned(_ id: String, _ pinned: Bool) {
    guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
    var tab = tabs.remove(at: from)
    tab.isPinned = pinned
    tabs.insert(tab, at: tabs.count { $0.isPinned })
  }

  private func cycle(_ step: Int) {
    guard !tabs.isEmpty else { return }
    let current = tabs.firstIndex { $0.id == selectedID } ?? 0
    selectedID = tabs[(current + step + tabs.count) % tabs.count].id
  }
}

/// A shell's look, for the scenario.
