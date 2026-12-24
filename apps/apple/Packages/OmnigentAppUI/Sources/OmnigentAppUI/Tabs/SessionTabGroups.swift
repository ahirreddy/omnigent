public import Foundation
public import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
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

// MARK: - Keep Alive

extension SessionTabGroups {
  /// A tab of any session, with its session.
  /// - Parameter id: The tab.
  /// - Returns: The session and the tab.
  public func tab(_ id: String) -> (sessionID: String, tab: AppTab)? {
    // A titlebar status reader for the shown group need only observe that group's tabs.
    let shownID = recentSessions.first
    if let shownID, let tab = groups[shownID]?.tab(id) { return (shownID, tab) }
    for (sessionID, group) in groups where sessionID != shownID {
      if let tab = group.tab(id) { return (sessionID, tab) }
    }
    return nil
  }

  func readingPlace(for tab: AppTab) -> TranscriptReadingPlace? {
    guard tab.content.conversationID != nil, let owner = tab.content.sessionID else { return nil }
    if let place = readingPlaces[owner]?[tab.id] { return place }
    let place = TranscriptReadingPlace()
    readingPlaces[owner, default: [:]][tab.id] = place
    return place
  }

  /// The tabs whose content stays built: the shown tab and the most recently shown chats and
  /// side chats of the live sessions (``liveSessionIDs``), this session's or another's, `limit`
  /// conversations at most. A split session shows two tabs, one in each pane. A shown tab of
  /// another kind takes no conversation's place, and under a session-less page they all stay
  /// hidden, ready for the way back.
  /// - Parameter limit: The most conversations to keep, a shown one included.
  /// - Returns: The tabs, in a stable order (by session, then strip order).
  public func keptAlive(limit: Int = TabStore.keptAliveLimit) -> [AppTab] {
    var places = KeptPlaces(conversations: limit)
    var kept: Set<String> = []
    var owners: Set<String> = []
    if let sessionID = currentSessionID, let group = groups[sessionID] {
      owners.insert(sessionID)
      for tab in group.shownTabs {
        kept.insert(tab.id)
        places.take(tab.content)
      }
    }
    if !places.isFull {
      let live = liveSessionIDs
      for recent in recentTabs {
        if places.isFull { break }
        guard !kept.contains(recent.id), live.contains(recent.sessionID),
          let tab = groups[recent.sessionID]?.tab(recent.id), places.take(tab.content)
        else { continue }
        owners.insert(recent.sessionID)
        kept.insert(tab.id)
      }
    }
    return owners.sorted().flatMap { sessionID in
      groups[sessionID]?.tabs.filter { kept.contains($0.id) } ?? []
    }
  }
}

// MARK: - Previews

#if os(iOS)
  extension SessionTabGroups {
    /// The restored server and viewer determine which pictures may be retained.
    func replacePreviewScope() {
      previews.invalidate()
      previews = TabPreviewCapture(enabled: savedTabAccount != nil)
      for group in groups.values { group.previews = previews }
    }
  }
#endif

// MARK: - View Mode

/// A chat's Chat or Terminal choice, kept by its window so it outlasts the chat's view. Each
/// chat observes its own, so one chat's switch re-renders only that chat.
@Observable
final class SessionViewChoice {
  /// The choice; `nil` until the chat first shows its terminal view or the user chooses.
  var mode: SessionViewMode?
}

extension SessionTabGroups {
  func setTilingEnabled(_ enabled: Bool) {
    guard tilingEnabled != enabled else { return }
    tilingEnabled = enabled
    for store in groups.values { store.setTilingEnabled(enabled) }
  }

  /// A session's Chat or Terminal choice, for the window's life.
  /// - Parameter sessionID: The session (a side chat's own session for a side chat).
  /// - Returns: The choice.
  func viewChoice(_ sessionID: String) -> SessionViewChoice {
    if let choice = viewChoices[sessionID] { return choice }
    let choice = SessionViewChoice()
    viewChoices[sessionID] = choice
    return choice
  }

  /// Whether a session's chat shows its transcript or its agent's terminal.
  /// - Parameter sessionID: The session.
  /// - Returns: The mode; Chat until something chose.
  func viewMode(_ sessionID: String) -> SessionViewMode {
    viewChoice(sessionID).mode ?? .chat
  }

  /// Shows a session's chat as its transcript or its agent's terminal.
  /// - Parameters:
  ///   - mode: Chat or Terminal.
  ///   - sessionID: The session.
  func setViewMode(_ mode: SessionViewMode, for sessionID: String) {
    let choice = viewChoice(sessionID)
    if choice.mode != mode { choice.mode = mode }
  }

  /// Whether saved tabs were left on the agent's terminal, from when it had a tab of its own.
  nonisolated static func selectsHarness(_ snapshot: TabWindowSnapshot) -> Bool {
    snapshot.tabs.contains { $0.id == snapshot.selectedID && $0.content.kind == .agentTerminal }
  }
}

// MARK: - Lifecycle

/// Releases live pages when their session leaves the list. Only confirmed archives and explicit
/// user removals forget the saved layout. Returning sessions can recover their tabs.
struct SessionTabsLifecycle {
  let session: ServerSession

  func reconcile(_ latest: SessionPresence, known: inout SessionPresence) {
    let current = latest.account == known.account ? latest.holding(known) : latest
    defer { known = current }
    let tabs = session.tabs
    guard current.isLoaded, let account = current.account,
      account.server == tabs.savedTabAccount?.server,
      account.viewer == tabs.savedTabAccount?.viewer
    else { return }
    if current.live {
      let returned =
        known.live && known.account == account && known.loadRevision == current.loadRevision
        ? current.archivedByID.filter { known.archivedByID[$0.key] != $0.value }
        : current.archivedByID
      if !returned.isEmpty {
        tabs.reconcileListed(returned.filter { !current.departing.contains($0.key) })
      }
    }
    guard known.isLoaded, known.account == account else { return }
    let gone = Self.departed(previous: known.archivedByID, current: current.archivedByID)
    let archived = gone.filter { current.archivedByID[$0] == true }
    if !archived.isEmpty { tabs.removeSessions(archived) }
    let absent = gone.subtracting(archived)
    if !absent.isEmpty { tabs.suspendSessions(absent) }
  }

  func suspendMissing(_ missing: Set<String>) {
    guard !missing.isEmpty, let server = session.connection.connectedServer,
      server.baseUrl == session.tabs.savedTabAccount?.server,
      server.userId == session.tabs.savedTabAccount?.viewer
    else { return }
    session.tabs.suspendSessions(missing)
  }

  /// The open sessions the server says no longer exist.
  var missingSessions: Set<String> {
    let list = session.connection.sessionList
    let answers = session.openSessionIDs.compactMap { id in
      session.connection.openConversation(id).map { conversation in
        SessionAnswer(
          id: id, isClosed: conversation.isClosed,
          answeredNotFound: conversation.answeredNotFoundBeforeLoading)
      }
    }
    let listed = Set(
      answers.lazy.filter(\.answeredNotFound).map(\.id).filter {
        list.archivedByID[$0] != nil
      })
    return Self.missing(answers, isListLoaded: list.isLoaded, listed: listed)
  }

  /// A closed session is gone. A 404 alone can be a proxy whose backend is restarting, so it
  /// counts once a loaded list, read from the same server, doesn't have the session either.
  /// - Parameters:
  ///   - answers: What the server said about each open session.
  ///   - isListLoaded: Whether the session list has loaded.
  ///   - listed: The sessions in that list.
  /// - Returns: The sessions whose tabs should leave.
  static func missing(
    _ answers: [SessionAnswer], isListLoaded: Bool, listed: Set<String>
  ) -> Set<String> {
    Set(
      answers.filter { answer in
        if answer.isClosed { return true }
        return answer.answeredNotFound && isListLoaded && !listed.contains(answer.id)
      }
      .map(\.id))
  }

  /// Each known session's archived flag, once the list has loaded.
  var presence: SessionPresence {
    let list = session.connection.sessionList
    guard list.isLoaded else { return SessionPresence() }
    let connection = session.connection
    let account = connection.connectedServer.map {
      SessionPresence.Account(server: $0.baseUrl, viewer: $0.userId)
    }
    return SessionPresence(
      account: account, live: !connection.isShowingSavedList && !connection.isOffline,
      isLoaded: true, loadRevision: list.loadRevision,
      archivedByID: list.archivedByID,
      departing: list.departing)
  }

  /// The sessions deleted (gone from the list) or archived between two lists.
  /// - Parameters:
  ///   - previous: Archived flags by session id, before.
  ///   - current: Archived flags by session id, now.
  /// - Returns: The sessions whose tabs should leave.
  static func departed(previous: [String: Bool], current: [String: Bool]) -> Set<String> {
    Set(
      previous.compactMap { id, wasArchived in
        guard let isArchived = current[id] else { return id }
        return !wasArchived && isArchived ? id : nil
      })
  }
}

/// What the server said about one open session.
struct SessionAnswer: Equatable {
  var id: String
  /// The session was removed, or its stream gave up on repeated 404s.
  var isClosed: Bool
  /// It answered 404 before ever loading.
  var answeredNotFound: Bool
}

/// The session list as far as tabs care: whether it has loaded, and which sessions are archived.
struct SessionPresence: Equatable {
  struct Account: Equatable {
    var server: String
    var viewer: String
  }
  var account: Account?
  var live = false
  var isLoaded = false
  var loadRevision = 0
  var archivedByID: [String: Bool] = [:]
  /// Sessions leaving the list whose archive, delete or leave the server has not answered.
  var departing: Set<String> = []

  /// This presence with each departing session as `known` had it: its row left at the click,
  /// and its tabs stay until the server agrees. A refused one is back before it stops departing.
  func holding(_ known: Self) -> Self {
    var held = self
    for id in departing { held.archivedByID[id] = known.archivedByID[id] }
    return held
  }
}

extension SessionTabGroups {
  /// A list removal can be transient. Release live pages and keep their account-scoped restore state.
  func suspendSessions(_ sessionIDs: Set<String>) {
    onUnavailable?(sessionIDs)
    let shown = page?.sessionID
    if let grid = currentGrid, !sessionIDs.isDisjoint(with: grid.sessions) { show(nil) }
    discardGroups(sessionIDs, release: releaseGroup)
    if page == nil, let shown, sessionIDs.contains(shown) { displacedSession = shown }
  }

  func reconcileListed(_ listed: [String: Bool]) {
    if onListed?(listed) == true { restoreUntouchedGroups() }
    guard let id = displacedSession, let archived = listed[id] else { return }
    displacedSession = nil
    if page == nil, !archived { show(.session(id)) }
  }
}

// MARK: - Session Grids

/// A desktop grid belongs to one confirmed server account. Its sessions keep their own chats.
nonisolated struct SessionGrid: Codable, Equatable, Identifiable {
  let id: String
  var name: String?
  var layout: PaneLayout<String>
  var terminalSessions: Set<String> = []
  var showsWorkspace = false
  var lastActive: String

  var sessions: [String] { layout.keys }

  func title(_ sessionTitle: (String) -> String?) -> String {
    name ?? sessions.map { sessionTitle($0) ?? $0 }.joined(separator: " + ")
  }
}

/// Shared between windows so an edit to one grid can't overwrite another window's edits.
@Observable
final class SessionGridLibrary {
  static let shared = SessionGridLibrary()
  private let defaults: UserDefaults
  private var accounts: [String: [SessionGrid]] = [:]

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  func load(_ account: String) {
    guard accounts[account] == nil else { return }
    let saved =
      defaults.data(forKey: key(account)).flatMap {
        try? JSONDecoder().decode([SessionGrid].self, from: $0)
      } ?? []
    accounts[account] = saved.filter {
      $0.layout.isValid && (2...4).contains($0.sessions.count)
        && $0.sessions.contains($0.lastActive)
    }
  }

  func grids(_ account: String?) -> [SessionGrid] { account.flatMap { accounts[$0] } ?? [] }

  func add(_ grid: SessionGrid, to account: String) {
    load(account)
    accounts[account, default: []].append(grid)
    save(account)
  }

  func update(_ id: String, in account: String, _ edit: (inout SessionGrid) -> Void) {
    guard var rows = accounts[account], let index = rows.firstIndex(where: { $0.id == id }) else {
      return
    }
    edit(&rows[index])
    guard accounts[account] != rows else { return }
    accounts[account] = rows
    save(account)
  }

  func remove(_ id: String, from account: String) {
    accounts[account]?.removeAll { $0.id == id }
    save(account)
  }

  private func key(_ account: String) -> String { "OmnigentSessionGrids.\(account)" }

  private func save(_ account: String) {
    guard let rows = accounts[account], let data = try? JSONEncoder().encode(rows) else { return }
    defaults.set(data, forKey: key(account))
  }
}

extension SessionTabGroups {
  var savedGrids: [SessionGrid] { gridLibrary.grids(gridAccount) }

  var currentGrid: SessionGrid? {
    guard let id = currentGridID else { return nil }
    return savedGrids.first { $0.id == id }
  }

  func useGrids(account: String?) {
    if let account { gridLibrary.load(account) }
    guard gridAccount != account else { return }
    gridAccount = account
    restoreGridCells()
  }

  func restoreGridCells() {
    guard let grid = currentGrid else { return }
    for id in grid.sessions {
      _ = group(id)
      setViewMode(grid.terminalSessions.contains(id) ? .terminal : .chat, for: id)
    }
    chrome(grid.lastActive).panel.startsShown(grid.showsWorkspace)
  }

  func stepGridCell(_ step: Int) {
    guard let grid = currentGrid, let active = currentSessionID,
      let index = grid.sessions.firstIndex(of: active)
    else { return }
    focusGridCell(grid.sessions[(index + step + grid.sessions.count) % grid.sessions.count])
  }

  /// Place a second session beside the active chat, or split a cell in the active grid.
  func gridSplit(_ added: String, beside target: String, edge: TabPaneEdge) {
    guard let account = gridAccount, target != added else { return }
    if let grid = currentGrid {
      guard grid.sessions.contains(target), !grid.sessions.contains(added), grid.sessions.count < 4
      else { return }
      _ = group(added)
      let terminal = viewMode(added) == .terminal
      gridLibrary.update(grid.id, in: account) {
        $0.layout = $0.layout.splitting(target, with: added, axis: edge.axis, before: edge.isBefore)
        $0.lastActive = added
        if terminal { $0.terminalSessions.insert(added) }
      }
      focusGridCell(added)
    } else {
      guard currentSessionID == target else { return }
      let id = UUID().uuidString
      let terminals = Set([target, added].filter { viewMode($0) == .terminal })
      gridLibrary.add(
        SessionGrid(
          id: id,
          layout: PaneLayout.pane(target).splitting(
            target, with: added, axis: edge.axis, before: edge.isBefore),
          terminalSessions: terminals, showsWorkspace: chrome(target).panel.isShown,
          lastActive: added), to: account)
      show(.grid(id))
    }
  }

  func focusGridCell(_ id: String) {
    guard let grid = currentGrid, let account = gridAccount, grid.sessions.contains(id) else {
      return
    }
    let shown = currentSessionID.map { chrome($0).panel.isShown } ?? grid.showsWorkspace
    gridFocus = id
    let destination = chrome(id).panel
    destination.startsShown(shown)
    gridLibrary.update(grid.id, in: account) {
      $0.lastActive = id
      $0.showsWorkspace = destination.isShown
    }
  }

  /// Moving a cell to the center swaps positions; its edges split the new neighbor.
  func moveGridCell(_ source: String, beside target: String, edge: TabPaneEdge?) {
    guard let grid = currentGrid, source != target, grid.sessions.contains(target) else { return }
    arrangeGrid(grid.id, layout: grid.layout.moving(source, to: target, edge: edge), focus: source)
  }

  /// Keep a grid edit tied to the grid whose preview the user opened.
  func arrangeGrid(_ id: String, layout: PaneLayout<String>, focus: String) {
    guard let grid = currentGrid, grid.id == id, let account = gridAccount,
      layout.isValid, Set(layout.keys) == Set(grid.sessions), grid.sessions.contains(focus)
    else { return }
    gridLibrary.update(id, in: account) { $0.layout = layout }
    focusGridCell(focus)
  }

  func removeGridCell(_ id: String) {
    guard let grid = currentGrid else { return }
    trimGrid(grid, removing: [id])
  }

  /// Archived or deleted sessions leave every saved grid for this viewer.
  func trimGrids(removing ids: Set<String>) {
    for grid in savedGrids where !ids.isDisjoint(with: grid.sessions) {
      trimGrid(grid, removing: ids)
    }
  }

  private func trimGrid(_ grid: SessionGrid, removing ids: Set<String>) {
    guard let account = gridAccount else { return }
    let remaining = ids.reduce(Optional(grid.layout)) { $0?.removing($1) }
    let shown = page == .grid(grid.id)
    guard let remaining, remaining.keys.count >= 2 else {
      if shown { show(remaining?.keys.first.map(SidebarDestination.session)) }
      forgetGrid(grid.id, from: account)
      return
    }
    let closingFocus = shown ? currentSessionID.flatMap { ids.contains($0) ? $0 : nil } : nil
    let active = remaining.focus(retaining: closingFocus ?? grid.lastActive, from: grid.layout)
    var showsWorkspace = grid.showsWorkspace
    if let closingFocus {
      gridFocus = active
      let destination = chrome(active).panel
      destination.startsShown(chrome(closingFocus).panel.isShown)
      showsWorkspace = destination.isShown
    }
    gridLibrary.update(grid.id, in: account) {
      $0.layout = remaining
      $0.lastActive = active
      $0.showsWorkspace = showsWorkspace
      $0.terminalSessions.subtract(ids)
    }
  }

  func deleteGrid(_ id: String) {
    guard let account = gridAccount else { return }
    if currentGrid?.id == id { show(currentSessionID.map(SidebarDestination.session)) }
    forgetGrid(id, from: account)
  }

  func renameGrid(_ id: String, to name: String) {
    guard let account = gridAccount else { return }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    gridLibrary.update(id, in: account) { $0.name = trimmed.isEmpty ? nil : trimmed }
  }
}
