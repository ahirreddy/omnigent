public import Foundation
public import Observation
public import OmnigentUIComponents

/// A window's tabs, scoped per session. Each session owns a ``TabStore``: its primary chat, side
/// chats, terminals and the browser tabs opened from it. The window shows one page:
/// a session, with its tabs in the strip, or a session-less page (New Session, Inbox, Canvas,
/// Automations, Usage) without a strip. Returning to a session restores its tabs and selection.
///
/// A session's group is made the first time it shows here, from its saved tabs (``loadSaved``,
/// which may be another window's) or with just its primary chat, and stays for the window's
/// life. The few most recently shown sessions stay open (``liveSessionIDs``), and their recently
/// shown chats stay built (``keptAlive(limit:)``), so switching back is immediate.
@Observable
public final class SessionTabGroups {
  /// How many recently shown sessions stay open (conversation, terminals, workspace) unless a
  /// window says otherwise: the session groups a Mac window's owner moves among, each a stream
  /// from the server, and fewer where memory is tighter.
  public static let liveLimit: Int = {
    #if os(macOS)
      return 6
    #else
      return 3
    #endif
  }()

  #if os(iOS)
    var previews = TabPreviewCapture(enabled: false)
  #endif

  /// How many recently shown sessions this window keeps open.
  @ObservationIgnored public var liveLimit = SessionTabGroups.liveLimit

  /// What the window shows: a session's tabs or a session-less page; `nil` for nothing.
  public private(set) var page: SidebarDestination? {
    didSet {
      let grid: String? = if case .grid(let id) = page { id } else { nil }
      if grid != currentGridID { currentGridID = grid }
    }
  }
  /// The grid the window shows. Sidebar rows observe it independently of ordinary navigation.
  private(set) var currentGridID: String?
  @ObservationIgnored var tilingEnabled = InterfacePreferences.read(
    InterfacePreferences.tabTilingKey)
  /// Each session's tabs, made the first time the session shows in this window.
  public private(set) var groups: [String: TabStore] = [:]
  /// Sessions in the order they were last shown, the most recent first.
  public private(set) var recentSessions: [String] = []
  /// The pages Back and Forward step through. It changes only with ``page``, which views
  /// already observe.
  @ObservationIgnored public private(set) var history = PageHistory()
  /// The session a project board's quick view shows beside its lanes; it stays open meanwhile.
  public var quickViewSessionID: String?
  /// Sessions whose agent holds one of their browser tabs over DevTools. They stay open, so the
  /// agent's directory requests (which arrive on the session's stream) keep being answered.
  public var agentHeldSessions: Set<String> = []
  /// Tabs in the order they were last shown, across sessions, the most recent first.
  @ObservationIgnored private(set) var recentTabs: [(id: String, sessionID: String)] = []
  /// Each chat's Chat or Terminal choice, by session (see ``viewChoice(_:)``).
  @ObservationIgnored var viewChoices: [String: SessionViewChoice] = [:]
  /// Reading positions belong to individual tabs in this window and account.
  @ObservationIgnored var readingPlaces: [String: [String: TranscriptReadingPlace]] = [:]
  /// Each session's toolbar and right-panel state, by session (see ``chrome(_:)``).
  @ObservationIgnored var chromes: [String: SessionChromeState] = [:]

  var sideChatStopFailure: String?
  @ObservationIgnored var stopSideChat: (@MainActor (String) async -> Bool)?
  /// Reads a session's saved tabs when its group is made.
  @ObservationIgnored public var loadSaved: (@MainActor (String) -> TabWindowSnapshot?)?
  /// Whether a browser page is already shown by another window, so a group made from saved tabs
  /// gives that tab a page of its own.
  @ObservationIgnored public var pageInUse: (@MainActor (UUID) -> Bool)?
  /// Called after the page or a group changes, with the group's session.
  @ObservationIgnored public var onChange: (@MainActor (String?) -> Void)?
  @ObservationIgnored var shareTabs: (@MainActor (String, SharedTabChange) -> Void)?
  @ObservationIgnored var savedTabAccount: (server: String, viewer: String)? {
    didSet {
      #if os(iOS)
        if oldValue?.server != savedTabAccount?.server
          || oldValue?.viewer != savedTabAccount?.viewer
        {
          replacePreviewScope()
        }
      #endif
    }
  }
  @ObservationIgnored var receivingSharedTabs = false
  @ObservationIgnored var releaseOnReset: (@MainActor (AppTab) -> Void)?
  /// Called with sessions whose groups left (archived or deleted), so their saved tabs go too.
  @ObservationIgnored public var onRemove: (@MainActor (Set<String>) -> Void)?
  @ObservationIgnored var displacedSession: String?
  @ObservationIgnored var onUnavailable: (@MainActor (Set<String>) -> Void)?
  @ObservationIgnored var onListed: (@MainActor ([String: Bool]) -> Bool)?
  /// See ``TabStore/willClose``; applies to every group.
  @ObservationIgnored public var willClose: (@MainActor (AppTab) -> AppTab)? {
    didSet { for group in groups.values { group.willClose = willClose } }
  }

  var gridLibrary = SessionGridLibrary.shared
  var gridAccount: String?
  var gridFocus: String?

  /// Creates an empty window.
  public init() {}

  /// The shown session's tabs; `nil` on a session-less page.
  public var current: TabStore? { currentSessionID.flatMap { groups[$0] } }

  /// The shown session.
  public var currentSessionID: String? {
    guard let grid = currentGrid else { return page?.sessionID }
    return gridFocus.flatMap { grid.sessions.contains($0) ? $0 : nil } ?? grid.lastActive
  }

  /// The tabs of the session shown last: the shown session's, and still that session's under a
  /// session-less page, so the titlebar's strip has nothing to read when a page covers it.
  public var lastShown: TabStore? { recentSessions.first.flatMap { groups[$0] } }

  /// The selected tab of the shown session.
  public var selected: AppTab? { current?.selected }

  /// Sessions to keep open: the shown one and the most recently shown others, with the side
  /// chats their built tabs show.
  public var liveSessionIDs: Set<String> {
    let recent = recentSessions.prefix(liveLimit)
    var live = recent.reduce(into: Set(recent)) { live, sessionID in
      live.formUnion(groups[sessionID]?.liveSessionIDs ?? [])
    }
    if let quickViewSessionID { live.insert(quickViewSessionID) }
    return live.union(agentHeldSessions).union(currentGrid?.sessions ?? [])
  }

  // MARK: Showing

  /// Shows a page: a session's tabs (made on first show) or a session-less page.
  /// - Parameter destination: The page; `nil` shows nothing.
  public func show(_ destination: SidebarDestination?) {
    if let sessionID = destination?.sessionID { _ = group(sessionID) }
    guard page != destination else { return }
    displacedSession = nil
    if let page { history.leave(page) }
    present(destination)
  }

  /// Goes back to the page shown before this one (Command-[).
  public func goBack() {
    if let target = history.goBack(from: page) { present(target) }
  }

  /// Goes forward to the page Back left (Command-]).
  public func goForward() {
    if let target = history.goForward(from: page) { present(target) }
  }

  private func present(_ destination: SidebarDestination?) {
    if let sessionID = destination?.sessionID { _ = group(sessionID) }
    // A quick view belongs to the board it opened on.
    #if os(iOS)
      if destination != page, let id = current?.selectedID { previews.capture(id) }
    #endif
    quickViewSessionID = nil
    page = destination
    gridFocus = currentGrid?.lastActive
    restoreGridCells()
    if let sessionID = destination?.sessionID { noteShown(sessionID) }
    onChange?(nil)
  }

  /// Leaves the shown session for the most recently shown other one, keeping its tabs: it is
  /// being archived, and the server has not answered yet.
  /// - Parameter sessionIDs: The sessions on their way out.
  /// - Returns: Whether the window was showing one of them.
  @discardableResult
  public func showAway(from sessionIDs: Set<String>) -> Bool {
    guard let shown = currentSessionID, sessionIDs.contains(shown) else { return false }
    show(recentSessions.first { !sessionIDs.contains($0) }.map(SidebarDestination.session))
    return true
  }

  /// Shows a session with its primary chat selected, as links to its conversation do.
  /// - Parameter sessionID: The session.
  public func showChat(_ sessionID: String) {
    group(sessionID).open(.chat(sessionID: sessionID))
    show(.session(sessionID))
  }

  /// Opens content in its session. Browser and new-tab pages use the currently shown session.
  /// - Parameters:
  ///   - content: What to open.
  ///   - select: Select the tab and show its session.
  ///   - title: A title to show before the content is built.
  ///   - browserState: Browser restore state.
  ///   - browserLinkSessionID: The nested conversation whose browser page opened this tab.
  /// - Returns: The tab, or `nil` for a page or when no session is shown to hold it.
  @discardableResult
  public func open(
    _ content: AppTabContent, select: Bool = true, title: String? = nil,
    browserState: Data? = nil, browserLinkSessionID: String? = nil
  ) -> AppTab? {
    if !Self.belongsInGroup(content), let destination = content.destination {
      show(destination)
      return nil
    }
    guard let sessionID = content.sessionID ?? currentSessionID else { return nil }
    let tab = group(sessionID).open(
      content, select: select, title: title, browserState: browserState,
      browserLinkSessionID: browserLinkSessionID)
    if select { show(.session(sessionID)) }
    return tab
  }

  /// Selects a tab of any session and shows that session.
  /// - Parameter id: The tab.
  public func select(_ id: String) {
    guard let (sessionID, _) = tab(id) else { return }
    groups[sessionID]?.select(id)
    show(.session(sessionID))
  }

  /// Shows other content in a tab of any session, in place (a new side chat's tab once the side
  /// chat exists).
  /// - Parameters:
  ///   - id: The tab.
  ///   - content: What it shows now.
  public func replace(_ id: String, with content: AppTabContent) {
    guard let (sessionID, _) = tab(id) else { return }
    groups[sessionID]?.replace(id, with: content)
  }

  /// Closes a tab of any session.
  /// - Parameter id: The tab.
  public func close(_ id: String) {
    guard let (sessionID, _) = tab(id) else { return }
    groups[sessionID]?.close(id)
  }

  /// A session's group, made from its saved tabs when it has none yet.
  /// - Parameter sessionID: The session.
  /// - Returns: The group.
  public func group(_ sessionID: String) -> TabStore {
    if let group = groups[sessionID] { return group }
    let loaded = loadSaved?(sessionID)
    // Tabs saved on the agent's terminal, when it had a tab of its own: the chat shows it.
    if let loaded, Self.selectsHarness(loaded) { setViewMode(.terminal, for: sessionID) }
    var saved = Self.normalized(loaded ?? TabWindowSnapshot(), for: sessionID)
    if let pageInUse { saved = Self.reassigningPages(saved, inUse: pageInUse) }
    let group = TabStore(saved, tilingEnabled: tilingEnabled)
    #if os(iOS)
      group.previews = previews
    #endif
    group.willClose = willClose
    group.stopSideChat = stopSideChat
    observe(group, sessionID: sessionID)
    groups[sessionID] = group
    return group
  }

  // MARK: Removing

  /// Removes sessions' groups without remembering them: the sessions were archived or deleted.
  /// A removed shown session gives way to the most recently shown other one.
  /// - Parameter sessionIDs: The sessions.
  public func removeSessions(_ sessionIDs: Set<String>) {
    if let displacedSession, sessionIDs.contains(displacedSession) { self.displacedSession = nil }
    trimGrids(removing: sessionIDs)
    discardGroups(sessionIDs, release: retire)
    onRemove?(sessionIDs)
  }

  func discardGroups(_ sessionIDs: Set<String>, release: (TabStore) -> Void) {
    for sessionID in sessionIDs {
      readingPlaces[sessionID] = nil
      if let group = groups.removeValue(forKey: sessionID) { release(group) }
    }
    recentSessions.removeAll(where: sessionIDs.contains)
    history.remove(sessions: sessionIDs)
    viewChoices = viewChoices.filter { !sessionIDs.contains($0.key) }
    chromes = chromes.filter { !sessionIDs.contains($0.key) }
    if let shown = currentSessionID, sessionIDs.contains(shown) {
      page = recentSessions.first.map(SidebarDestination.session)
      onChange?(nil)
    }
  }

  func forgetGrid(_ id: String, from account: String) {
    gridLibrary.remove(id, from: account)
    history.remove(sessions: [], grids: [id])
  }

  /// Drops every group and the page, closing their pages, when the window moves to another
  /// server. Sessions keep their saved tabs.
  public func reset() {
    #if os(iOS)
      previews.clear()
    #endif
    displacedSession = nil
    let previous = groups
    groups = [:]
    for group in previous.values { releaseGroup(group) }
    recentSessions = []
    readingPlaces = [:]
    recentTabs = []
    viewChoices = [:]
    chromes = [:]
    gridFocus = nil
    if page != nil { page = nil }
  }

  // MARK: Internals

  func groupChanged(_ sessionID: String) {
    if sessionID == currentSessionID, let current { noteShownTabs(of: current, in: sessionID) }
    onChange?(sessionID)
  }

  /// Puts a session's shown tabs first in ``recentTabs``: a split's other pane counts as
  /// shown as recently as the focused one, so both stay built when another session shows.
  private func noteShownTabs(of group: TabStore, in sessionID: String) {
    for tab in group.shownTabs.reversed() { noteTab(tab.id, in: sessionID) }
  }

  private func noteShown(_ sessionID: String) {
    let group = group(sessionID)
    if recentSessions.first != sessionID {
      // A session that closed has nothing built: its hidden tabs wait until they show.
      if !liveSessionIDs.contains(sessionID) {
        recentTabs.removeAll { $0.sessionID == sessionID }
      }
      recentSessions.removeAll { $0 == sessionID }
      recentSessions.insert(sessionID, at: 0)
    }
    noteShownTabs(of: group, in: sessionID)
  }

  private func noteTab(_ id: String, in sessionID: String) {
    guard recentTabs.first?.id != id || recentTabs.first?.sessionID != sessionID else { return }
    recentTabs.removeAll { $0.id == id }
    recentTabs.insert((id, sessionID), at: 0)
    if recentTabs.count > 32 { recentTabs.removeLast(recentTabs.count - 32) }
  }
}

extension SessionTabGroups {
  /// Whether a tab of this kind lives in a session's group: the session's own tabs, browser
  /// pages and the new-tab page. Session-less pages show at full size instead, and the agent's
  /// terminal shows in the session's chat.
  nonisolated static func belongsInGroup(_ content: AppTabContent) -> Bool {
    switch content {
    case .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage, .project,
      .grid,
      .extensionPage, .harness:
      false
    case .newTab, .chat, .terminal, .sideChat, .sideChatSession, .subagent, .browser,
      .agentBrowser, .remoteBrowser, .pullRequest:
      true
    }
  }

  /// Saved tabs fit for `sessionID`'s group: its own tabs, the tabs of the side chats and
  /// sub-agents shown there, browser and new-tab pages, with its
  /// primary chat (added first among the unpinned tabs when missing) and a valid selection.
  /// - Parameters:
  ///   - snapshot: The saved tabs.
  ///   - sessionID: The group's session.
  /// - Returns: The tabs to make the group with.
  nonisolated static func normalized(_ snapshot: TabWindowSnapshot, for sessionID: String)
    -> TabWindowSnapshot
  {
    // A side chat's or sub-agent's own tabs (its terminals) stay beside its tab.
    let children = Set(
      snapshot.tabs.filter { $0.content.sessionID == sessionID }
        .compactMap(\.content.conversationID))
    let fits = { (content: AppTabContent) in
      guard belongsInGroup(content) else { return false }
      guard let owner = content.sessionID, owner != sessionID else { return true }
      return children.contains(owner) && !content.isPrimaryChat
    }
    let chat = AppTabContent.chat(sessionID: sessionID)
    var hasChat = false
    var tabs = snapshot.tabs.filter { tab in
      guard fits(tab.content) else { return false }
      guard tab.content == chat else { return true }
      defer { hasChat = true }
      return !hasChat
    }
    if !hasChat {
      tabs.insert(
        AppTab(id: "primary-chat-\(sessionID)", content: chat),
        at: tabs.firstIndex { !$0.isPinned } ?? tabs.count)
    }
    let selected = snapshot.selectedID.flatMap { id in tabs.first { $0.id == id }?.id }
    var normalized = TabWindowSnapshot(
      tabs: tabs, selectedID: selected ?? tabs.first { $0.content == chat }?.id,
      closed: snapshot.closed.filter { fits($0.content) && !$0.content.isPrimaryChat },
      split: snapshot.split, layout: snapshot.layout,
      dismissedSideChats: snapshot.dismissedSideChats)
    normalized.alternatePanes = snapshot.alternatePanes
    return normalized
  }
}
