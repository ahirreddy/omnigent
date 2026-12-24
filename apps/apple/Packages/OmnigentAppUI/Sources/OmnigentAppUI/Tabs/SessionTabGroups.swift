public import Foundation
public import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
public import OmnigentUIComponents

#if !os(iOS)
  @MainActor
  final class TabPreviewCapture {
    init(enabled: Bool = false) {}
    func capture(_ id: String) {}
    func forget(_ id: String) {}
    func clear() {}
    func invalidate() {}
    func removePictures() {}
  }
#endif

/// A window's tabs, scoped per session.
@Observable
public final class SessionTabGroups {
  /// How many recently shown sessions stay open unless a window says otherwise.
  public static let liveLimit = AppPlatform.isMac ? 6 : 3

  var previews = TabPreviewCapture(enabled: false)

  /// How many recently shown sessions this window keeps open.
  @ObservationIgnored public var liveLimit = SessionTabGroups.liveLimit

  /// What the window shows: a session's tabs or a session-less page; `nil` for nothing.
  public private(set) var page: SidebarDestination? {
    didSet {
      let grid: String? = if case .grid(let id) = page { id } else { nil }
      if grid != currentGridID { currentGridID = grid }
    }
  }
  private(set) var currentGridID: String?
  @ObservationIgnored var tilingEnabled = InterfacePreferences.read(
    InterfacePreferences.tabTilingKey)
  /// Each session's tabs, made the first time the session shows in this window.
  public private(set) var groups: [String: TabStore] = [:]
  /// Sessions in the order they were last shown, the most recent first.
  public private(set) var recentSessions: [String] = []
  /// The pages Back and Forward step through.
  @ObservationIgnored public private(set) var history = PageHistory()
  /// The session a project board's quick view shows beside its lanes; it stays open meanwhile.
  public var quickViewSessionID: String?
  /// Sessions whose agent holds one of their browser tabs over DevTools.
  public var agentHeldSessions: Set<String> = []
  @ObservationIgnored private(set) var recentTabs: [(id: String, sessionID: String)] = []
  @ObservationIgnored var viewChoices: [String: SessionViewChoice] = [:]
  @ObservationIgnored var readingPlaces: [String: [String: TranscriptReadingPlace]] = [:]
  @ObservationIgnored var chromes: [String: SessionChromeState] = [:]

  var sideChatStopFailure: String?
  @ObservationIgnored var stopSideChat: (@MainActor (String) async -> Bool)?
  /// Reads a session's saved tabs when its group is made.
  @ObservationIgnored public var loadSaved: (@MainActor (String) -> TabWindowSnapshot?)?
  /// Whether a browser page is already shown by another window.
  @ObservationIgnored public var pageInUse: (@MainActor (UUID) -> Bool)?
  /// Called after the page or a group changes, with the group's session.
  @ObservationIgnored public var onChange: (@MainActor (String?) -> Void)?
  @ObservationIgnored var shareTabs: (@MainActor (String, SharedTabChange) -> Void)?
  @ObservationIgnored var savedTabAccount: (server: String, viewer: String)? {
    didSet {
      if oldValue?.server != savedTabAccount?.server || oldValue?.viewer != savedTabAccount?.viewer
      {
        replacePreviewScope()
      }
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

  /// The tabs of the session shown last.
  public var lastShown: TabStore? { recentSessions.first.flatMap { groups[$0] } }

  /// The selected tab of the shown session.
  public var selected: AppTab? { current?.selected }

  /// Sessions to keep open.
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
    if destination != page, let id = current?.selectedID { previews.capture(id) }
    quickViewSessionID = nil
    page = destination
    gridFocus = currentGrid?.lastActive
    restoreGridCells()
    if let sessionID = destination?.sessionID { noteShown(sessionID) }
    onChange?(nil)
  }

  /// Leaves the shown session for the most recently shown other one, keeping its tabs.
  @discardableResult
  public func showAway(from sessionIDs: Set<String>) -> Bool {
    guard let shown = currentSessionID, sessionIDs.contains(shown) else { return false }
    show(recentSessions.first { !sessionIDs.contains($0) }.map(SidebarDestination.session))
    return true
  }

  /// Shows a session with its primary chat selected, as links to its conversation do.
  public func showChat(_ sessionID: String) {
    group(sessionID).open(.chat(sessionID: sessionID))
    show(.session(sessionID))
  }

  /// Opens content in its session. Browser and new-tab pages use the currently shown session.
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
  public func select(_ id: String) {
    guard let (sessionID, _) = tab(id) else { return }
    groups[sessionID]?.select(id)
    show(.session(sessionID))
  }

  /// Shows other content in a tab of any session, in place.
  public func replace(_ id: String, with content: AppTabContent) {
    guard let (sessionID, _) = tab(id) else { return }
    groups[sessionID]?.replace(id, with: content)
  }

  /// Closes a tab of any session.
  public func close(_ id: String) {
    guard let (sessionID, _) = tab(id) else { return }
    groups[sessionID]?.close(id)
  }

  /// A session's group, made from its saved tabs when it has none yet.
  public func group(_ sessionID: String) -> TabStore {
    if let group = groups[sessionID] { return group }
    let loaded = loadSaved?(sessionID)
    // Tabs saved on the agent's terminal, when it had a tab of its own: the chat shows it.
    if let loaded, Self.selectsHarness(loaded) { setViewMode(.terminal, for: sessionID) }
    var saved = Self.normalized(loaded ?? TabWindowSnapshot(), for: sessionID)
    if let pageInUse { saved = Self.reassigningPages(saved, inUse: pageInUse) }
    let group = TabStore(saved, tilingEnabled: tilingEnabled)
    group.previews = previews
    group.willClose = willClose
    group.stopSideChat = stopSideChat
    observe(group, sessionID: sessionID)
    groups[sessionID] = group
    return group
  }

  // MARK: Removing

  /// Removes sessions' groups without remembering them: the sessions were archived or deleted.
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

  /// Drops every group and the page, closing their pages, when the window moves to another server.
  public func reset() {
    previews.clear()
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

  private func noteShownTabs(of group: TabStore, in sessionID: String) {
    for tab in group.shownTabs.reversed() { noteTab(tab.id, in: sessionID) }
  }

  private func noteShown(_ sessionID: String) {
    let group = group(sessionID)
    if recentSessions.first != sessionID {
      // A session that closed has nothing built: its hidden tabs wait until they show.
      if !liveSessionIDs.contains(sessionID) { recentTabs.removeAll { $0.sessionID == sessionID } }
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

  nonisolated static func belongsInGroup(_ content: AppTabContent) -> Bool {
    switch content {
    case .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage, .project,
      .grid, .extensionPage, .harness:
      false
    default: true
    }
  }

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

  // MARK: Keep Alive

  /// A tab of any session, with its session.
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

  /// The tabs whose content stays built.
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
      for recent in recentTabs where !places.isFull {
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

  func replacePreviewScope() {
    previews.invalidate()
    previews = TabPreviewCapture(enabled: savedTabAccount != nil)
    for group in groups.values { group.previews = previews }
  }

  func setTilingEnabled(_ enabled: Bool) {
    guard tilingEnabled != enabled else { return }
    tilingEnabled = enabled
    for store in groups.values { store.setTilingEnabled(enabled) }
  }

  func viewChoice(_ sessionID: String) -> SessionViewChoice {
    if let choice = viewChoices[sessionID] { return choice }
    let choice = SessionViewChoice()
    viewChoices[sessionID] = choice
    return choice
  }

  func viewMode(_ sessionID: String) -> SessionViewMode { viewChoice(sessionID).mode ?? .chat }

  func setViewMode(_ mode: SessionViewMode, for sessionID: String) {
    let choice = viewChoice(sessionID)
    if choice.mode != mode { choice.mode = mode }
  }

  nonisolated static func selectsHarness(_ snapshot: TabWindowSnapshot) -> Bool {
    snapshot.tabs.contains { $0.id == snapshot.selectedID && $0.content.kind == .agentTerminal }
  }

  func matchesSavedAccount(server: String, viewer: String) -> Bool {
    savedTabAccount?.server == server && savedTabAccount?.viewer == viewer
  }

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

@Observable
final class SessionViewChoice {
  var mode: SessionViewMode?
}

// MARK: - Lifecycle

struct SessionTabsLifecycle {
  let session: ServerSession

  func reconcile(_ latest: SessionPresence, known: inout SessionPresence) {
    let current = latest.account == known.account ? latest.holding(known) : latest
    defer { known = current }
    let tabs = session.tabs
    guard current.isLoaded, let account = current.account,
      tabs.matchesSavedAccount(server: account.server, viewer: account.viewer)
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
      session.tabs.matchesSavedAccount(server: server.baseUrl, viewer: server.userId)
    else { return }
    session.tabs.suspendSessions(missing)
  }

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

  static func departed(previous: [String: Bool], current: [String: Bool]) -> Set<String> {
    Set(
      previous.compactMap { id, wasArchived in
        guard let isArchived = current[id] else { return id }
        return !wasArchived && isArchived ? id : nil
      })
  }
}

struct SessionAnswer: Equatable {
  var id: String
  var isClosed: Bool
  var answeredNotFound: Bool
}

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
  var departing: Set<String> = []

  func holding(_ known: Self) -> Self {
    var held = self
    for id in departing { held.archivedByID[id] = known.archivedByID[id] }
    return held
  }
}

// MARK: - Session Grids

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
    let shows = inheritGridWorkspace(
      to: id, shown: currentSessionID.map { chrome($0).panel.isShown } ?? grid.showsWorkspace)
    gridLibrary.update(grid.id, in: account) {
      $0.lastActive = id
      $0.showsWorkspace = shows
    }
  }

  private func inheritGridWorkspace(to id: String, shown: Bool) -> Bool {
    gridFocus = id
    let destination = chrome(id).panel
    destination.startsShown(shown)
    return destination.isShown
  }

  func moveGridCell(_ source: String, beside target: String, edge: TabPaneEdge?) {
    guard let grid = currentGrid, source != target, grid.sessions.contains(target) else { return }
    arrangeGrid(grid.id, layout: grid.layout.moving(source, to: target, edge: edge), focus: source)
  }

  func arrangeGrid(_ id: String, layout: PaneLayout<String>, focus: String) {
    guard let grid = currentGrid, grid.id == id, let account = gridAccount,
      layout.isValid, Set(layout.keys) == Set(grid.sessions), grid.sessions.contains(focus)
    else { return }
    gridLibrary.update(id, in: account) { $0.layout = layout }
    focusGridCell(focus)
  }

  func removeGridCell(_ id: String) {
    if let grid = currentGrid { trimGrid(grid, removing: [id]) }
  }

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
    let showsWorkspace =
      closingFocus.map { inheritGridWorkspace(to: active, shown: chrome($0).panel.isShown) }
      ?? grid.showsWorkspace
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
