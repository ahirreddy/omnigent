import CoreGraphics
import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

@MainActor
final class PaletteAdapter {
  let session: ServerSession
  @NativeValue var selection: SidebarDestination?
  let sessionMatches: PaletteSessionMatches
  var savedViews: [SidebarSavedView]
  var savedViewActions: SidebarSavedViewActions?
  var windowTabs: WindowTabs?
  private let presenter = PalettePresentation()
  private let reviews = ReviewMenuSources()
  private let sidebarToggle = SidebarToggle()
  private var context = NativeViewContext()
  private var selectedCommands: SessionCommandActions?
  private var featureSheet: NativeSheet?
  private let featureWatch = NativeObservation()
  private var selectedPullRequestMenu: PullRequestTabCommands? {
    reviews.pullRequest(session.tabs.selected?.id)
  }
  private var selectedReview: ReviewMenuCommand? { reviews.review(session.tabs.selected?.id) }
  init(
    session: ServerSession, selection: NativeValue<SidebarDestination?>,
    sessionMatches: PaletteSessionMatches = PaletteSessionMatches(),
    savedViews: [SidebarSavedView] = [], savedViewActions: SidebarSavedViewActions? = nil,
    windowTabs: WindowTabs? = nil
  ) {
    (self.session, _selection, self.sessionMatches) = (session, selection, sessionMatches)
    (self.savedViews, self.savedViewActions, self.windowTabs) = (
      savedViews, savedViewActions, windowTabs
    )
  }
  func update(_ context: inout NativeViewContext) {
    if !AppPlatform.isMac { context.sidebarToggle = sidebarToggle }
    context.reviewMenuSources = reviews
    if let selectedCommands { context.sessionCommands = selectedCommands }
    let publish = context.workspaceCommands
    context.workspaceCommands = { [weak self] workspace in
      self?.selectedCommands = workspace?.sessionCommands
      self?.presenter.updateWorkspace(workspace)
      publish?(workspace)
    }
    presenter.update(
      context: &context,
      state: { [weak self] in
        self?.state ?? PaletteViewState(scope: "", sessions: [], servers: [], hasNextRequest: false)
      },
      actions: PaletteActions(
        perform: { [weak self] in self?.perform($0) },
        search: { [weak self] in await self?.searchServer($0, limit: $1) ?? PaletteSearchResults()
        },
        recent: { [weak self] in await self?.recentSessions(limit: $0) }))
    self.context = context
    featureWatch.bind { [session] in
      session.connection.pages?.quickPickEnabled == true
    } update: {
      [weak self] enabled in
      if !enabled { self?.featureSheet?.dismiss() }
    }
  }
  var state: PaletteViewState {
    let (connection, directory) = (session.connection, session.signIn.directory)
    let managed = directory.managed.map {
      PaletteEntry(
        id: $0.url, title: $0.displayName, detail: "Organization server", symbol: "server.rack",
        target: .server($0.url))
    }
    let managedURLs = Set(directory.managed.map(\.url))
    let recent =
      directory.serversAreForced
      ? []
      : directory.recentServers.filter { !managedURLs.contains($0) }.map {
        PaletteEntry(
          id: $0, title: URL(string: $0)?.host() ?? $0, detail: "Recent server",
          symbol: "server.rack", target: .server($0))
      }
    var state = PaletteViewState(
      scope: connection.connectedServer?.serverName ?? "Connected server",
      sessions: connection.sessionList.sessionsByID.values.sortedNewestFirst.map {
        entry($0, detail: nil, prefix: "session")
      },
      servers: managed + recent, hasNextRequest: !connection.sessionList.needsResponse.isEmpty)
    // Gated as the sidebar rows are, on what the server offers.
    state.quickPickAvailable = connection.pages?.featureDefault(.quickPick) != nil
    state.usesFuzzySearch = !state.quickPickAvailable || connection.pages?.quickPickEnabled == true
    state.showsPullRequests = windowTabs?.pullRequestLauncher() != nil
    state.pullRequestCommands = selectedPullRequestMenu?.entries ?? []
    (state.canFinishReview, state.canDiscardReview) = (
      selectedReview?.canFinish == true, selectedReview?.canDiscard == true
    )
    let offered = connection.pages?.offered
    (state.showsAutomations, state.showsWorkflows, state.showsUsage) = (
      offered?.automations == true, offered?.workflows == true, offered?.usage == true
    )
    (state.offersNestedAgents, state.offersTerminalSplit) = (
      NestedAgentGate.offered(connection), offered?.splittableTerminalView == true
    )
    if savedViewActions != nil { state.sidebarViewCommands = sidebarViewCommands }
    return state
  }
  private var sidebarViewCommands: [PaletteEntry] {
    var entries = [
      PaletteEntry(
        id: "save-sidebar-view", title: "Save sidebar view…", symbol: "bookmark",
        keywords: ["filter", "save view"], target: .sidebarView(.save))
    ]
    for view in savedViews {
      entries.append(
        PaletteEntry(
          id: "apply-sidebar-view-\(view.id)", title: "Sidebar view: \(view.name)",
          symbol: "bookmark", keywords: ["apply", "filter"], target: .sidebarView(.apply(view.id))))
      entries.append(
        PaletteEntry(
          id: "delete-sidebar-view-\(view.id)", title: "Delete sidebar view: \(view.name)",
          symbol: "trash", target: .sidebarView(.delete(view.id))))
    }
    return entries
  }
  func recentSessions(limit: Int) async -> PaletteSearchResults? {
    let list = session.connection.sessionList
    guard let rows = try? await list.paletteRecents(limit: UInt32(limit)) else { return nil }
    if !Task.isCancelled {
      sessionMatches.replace(rows, recent: true, connection: session.connection)
    }
    return PaletteSearchResults(titles: rows.map { entry($0, detail: nil, prefix: "session") })
  }
  func searchServer(_ query: String, limit: Int) async -> PaletteSearchResults {
    let list = session.connection.sessionList
    do {
      let titles = try await list.search(query, inMessages: false, limit: UInt32(limit))
      let content = try await list.search(query, inMessages: true, limit: UInt32(limit))
      if !Task.isCancelled {
        sessionMatches.replace(titles + content, recent: false, connection: session.connection)
      }
      var results = PaletteSearchResults(
        titles: titles.map { entry($0, detail: nil, prefix: "found") },
        messages: content.map { entry($0, detail: $0.preview, prefix: "message") })
      results.hasMore = titles.count >= limit || content.count >= limit
      return results
    } catch {
      return PaletteSearchResults(failure: error.message)
    }
  }
  private func entry(
    _ core: OmnigentCoreFFI.SessionSummary, detail: String?, prefix: String
  ) -> PaletteEntry {
    let summary = OmnigentUIComponents.SessionSummary(core)
    var entry = PaletteEntry(
      id: "\(prefix)-\(summary.id)", title: summary.title,
      detail: detail ?? "\(status(summary)) · \(summary.agentName) · \(summary.workspace)",
      symbol: detail == nil ? "bubble.left.and.text.bubble.right" : "text.magnifyingglass",
      target: .session(summary.id), breadcrumb: breadcrumb(summary, core: core))
    entry.archivedSession = summary.isArchived
    entry.keywords = [
      core.id, core.configuration?.gitBranch, core.agentName, core.pullRequest?.title,
    ].compactMap(\.self)
    if let request = core.pullRequest {
      entry.pullRequest = PalettePullRequest(
        number: request.number, url: request.url, repository: request.repository)
    }
    return entry
  }
  private func breadcrumb(
    _ summary: OmnigentUIComponents.SessionSummary, core: OmnigentCoreFFI.SessionSummary
  ) -> PaletteBreadcrumb? {
    guard summary.isNestedMember else { return nil }
    let list = session.connection.sessionList
    let project = zip(list.projects, list.members(of: [core])).first { !$0.1.isEmpty }?.0.name
    return .nested(
      summary, project: project, loadedTitle: { list.sessionWithoutActivity($0)?.title })
  }
  private func status(_ summary: OmnigentUIComponents.SessionSummary) -> String {
    if summary.isArchived { return "Archived" }
    return switch summary.status {
    case .needsResponse: "Needs you"
    case .running: "Working"
    case .idle: summary.failureMessage == nil ? "Ready" : "Failed"
    }
  }
  private static func destination(_ target: PaletteTarget) -> SidebarDestination? {
    switch target {
    case .newSession: .newSession
    case .inbox: .inbox
    case .automations: .automations
    case .workflows: .workflows
    case .usage: .usage
    case .session(let id): .session(id)
    default: nil
    }
  }
  private func nextRequest() {
    let ids = session.connection.sessionList.needsResponse.map(\.id)
    if let current = selection?.sessionID, let index = ids.firstIndex(of: current), !ids.isEmpty {
      selection = .session(ids[(index + 1) % ids.count])
    } else if let first = ids.first {
      selection = .session(first)
    }
  }
  private func featureCommand(_ target: PaletteTarget) {
    guard let pages = session.connection.pages else { return }
    if target == .enableQuickPick {
      pages.setOverride(.enabled, for: .quickPick)
    } else {
      guard pages.quickPickEnabled, featureSheet == nil else { return }
      featureSheet = context.presentSheet(
        "UI feature flags", size: CGSize(width: 500, height: 540),
        onDismiss: { [weak self] in self?.featureSheet = nil },
        content: { DeviceUIFeatureSheet(pages: pages).makeView(in: $0) })
    }
  }
  private func pullRequestCommand(_ target: PaletteTarget) {
    if case .pullRequestCommand(let choice) = target {
      selectedPullRequestMenu?.perform(choice)
    } else {
      selectedReview?.perform(target)
    }
  }
  func perform(_ target: PaletteTarget) {
    if let destination = Self.destination(target) {
      selection = destination
      return
    }
    switch target {
    case .featureOverrides, .enableQuickPick: featureCommand(target)
    case .pullRequestCommand, .finishReview, .discardReview: pullRequestCommand(target)
    case .sidebarView(let command): savedViewActions?.perform(command)
    case .pullRequests: windowTabs?.pullRequestLauncher()?()
    case .nextRequest: nextRequest()
    case .server(let url):
      selection = nil
      session.signIn.connect(url)
    case .settings, .searchSettings:
      context.openSettingsAt?(target == .settings ? .tab(SettingsNavigator.generalTab) : .search)
    case .toggleSidebar: toggleApplicationSidebar(sidebarToggle)
    case .newSession, .inbox, .automations, .workflows, .usage, .session, .findSession,
      .switchServer, .changes, .composer, .toggleTerminal, .toggleInspector, .focusedCommand,
      .pageCommand, .sessionCommand, .pickSession, .recentSessions:
      break
    }
  }
}

@MainActor
final class PaletteSessionMatches {
  typealias Record = OmnigentCoreFFI.SessionSummary
  private var account: String?
  private var search: [String: Record] = [:]
  private var recents: [String: Record] = [:]
  func replace(_ records: [Record], recent: Bool, connection: ConnectionStore) {
    let current = connection.connectedServer?.accountId
    if current != account { (search, recents, account) = ([:], [:], current) }
    let indexed = records.filter { connection.sessionList.session($0.id) == nil }.keyed(by: \.id)
    if recent { recents = indexed } else { search = indexed }
  }
  func record(_ id: String, connection: ConnectionStore, includingActivity: Bool = true) -> Record?
  {
    let list = connection.sessionList
    if let live = includingActivity ? list.session(id) : list.sessionWithoutActivity(id) {
      search.removeValue(forKey: id)
      recents.removeValue(forKey: id)
      return live
    }
    guard account == connection.connectedServer?.accountId else { return nil }
    return search[id] ?? recents[id]
  }
  func row(_ id: String, connection: ConnectionStore) -> SidebarRowContent? {
    guard let core = record(id, connection: connection) else { return nil }
    let (list, server) = (connection.sessionList, connection.connectedServer)
    let singleUser = server?.mode == .localSingleUser
    // A header without an owner proves ownership only with the server's owner permission (4).
    let ownerLevel = core.permissionLevel != nil && core.canArchive
    let unknown = !singleUser && core.owner == nil && !ownerLevel
    let owned = singleUser || (core.owner.map { $0 == list.viewerID } ?? ownerLevel)
    var info = SidebarAdapter.rowInfo(
      core, isOwned: owned, environments: list.hostEnvironments,
      lookup: list.sessionWithoutActivity)
    info.ownerIsUnknown = unknown
    let unread = list.session(id) == nil ? core.reportedUnseen : list.isUnread(id)
    return SidebarRowContent(
      session: SidebarAdapter.summary(core, attention: list.attention(of: id), list: list),
      info: info, isUnread: unread)
  }
}
