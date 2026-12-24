import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#endif

/// Palette data and navigation over the connected window's existing stores.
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
  private var context = NativeViewContext()
  private var selectedCommands: SessionCommandActions?
  private var featureSheet: NativeSheet?
  private let featureWatch = NativeObservation()

  private var selectedPullRequestMenu: PullRequestTabCommands? {
    reviews.pullRequest(session.tabs.selected?.id)
  }
  private var selectedReview: ReviewMenuCommand? {
    reviews.review(session.tabs.selected?.id)
  }
  #if os(iOS)
    private let sidebarToggle = SidebarToggle()
  #endif

  init(
    session: ServerSession, selection: NativeValue<SidebarDestination?>,
    sessionMatches: PaletteSessionMatches = PaletteSessionMatches(),
    savedViews: [SidebarSavedView] = [], savedViewActions: SidebarSavedViewActions? = nil,
    windowTabs: WindowTabs? = nil
  ) {
    self.session = session
    _selection = selection
    self.sessionMatches = sessionMatches
    self.savedViews = savedViews
    self.savedViewActions = savedViewActions
    self.windowTabs = windowTabs
  }

  func update(_ context: inout NativeViewContext) {
    #if os(iOS)
      context.sidebarToggle = sidebarToggle
    #endif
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
    } update: { [weak self] enabled in
      if !enabled { self?.featureSheet?.dismiss() }
    }
  }

}

extension PaletteAdapter {
  var state: PaletteViewState {
    let connection = session.connection
    let directory = session.signIn.directory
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
      sessions: connection.sessionList.sessionsByID.values.sorted {
        $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt
      }
      .map {
        entry($0, detail: nil, prefix: "session")
      }, servers: managed + recent,
      hasNextRequest: !connection.sessionList.needsResponse.isEmpty)
    // Gated as the sidebar rows are, on what the server offers.
    state.quickPickAvailable = connection.pages?.featureDefault(.quickPick) != nil
    state.usesFuzzySearch = !state.quickPickAvailable || connection.pages?.quickPickEnabled == true
    state.showsPullRequests = windowTabs?.pullRequestLauncher() != nil
    state.pullRequestCommands = selectedPullRequestMenu?.entries ?? []
    state.canFinishReview = selectedReview?.canFinish == true
    state.canDiscardReview = selectedReview?.canDiscard == true
    state.showsAutomations = connection.pages?.offered?.automations == true
    state.showsWorkflows = connection.pages?.offered?.workflows == true
    state.showsUsage = connection.pages?.offered?.usage == true
    state.offersNestedAgents = NestedAgentGate.offered(connection)
    state.offersTerminalSplit = connection.pages?.offered?.splittableTerminalView == true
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
          symbol: "bookmark",
          keywords: ["apply", "filter"], target: .sidebarView(.apply(view.id))))
      entries.append(
        PaletteEntry(
          id: "delete-sidebar-view-\(view.id)", title: "Delete sidebar view: \(view.name)",
          symbol: "trash",
          target: .sidebarView(.delete(view.id))))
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

  /// Server matches: titles, and message content ("In messages") with its snippet.
  func searchServer(_ query: String, limit: Int) async -> PaletteSearchResults {
    let list = session.connection.sessionList
    do {
      let titles = try await list.search(query, inMessages: false, limit: UInt32(limit))
      let content = try await list.search(query, inMessages: true, limit: UInt32(limit))
      if !Task.isCancelled {
        sessionMatches.replace(titles + content, recent: false, connection: session.connection)
      }
      var results = PaletteSearchResults(
        titles: titles.map { summary in
          entry(summary, detail: nil, prefix: "found")
        },
        messages: content.map { summary in
          entry(summary, detail: summary.preview, prefix: "message")
        })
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
    ].compactMap {
      $0
    }
    if let request = core.pullRequest {
      entry.pullRequest = PalettePullRequest(
        number: request.number, url: request.url, repository: request.repository)
    }
    return entry
  }

  /// A nested session's breadcrumb, as the web's search rows: its project folder, then the
  /// session it is nested under.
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
    // The web badges archived matches.
    if summary.isArchived { return "Archived" }
    return switch summary.status {
    case .needsResponse: "Needs you"
    case .running: "Working"
    case .idle: summary.failureMessage == nil ? "Ready" : "Failed"
    }
  }

  /// The sidebar destination a palette entry opens, if it is one.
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
    case .toggleSidebar:
      #if os(macOS)
        // The split view's own toggle, as View > Show Sidebar sends it.
        NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
      #else
        sidebarToggle()
      #endif
    case .newSession, .inbox, .automations, .workflows, .usage, .session, .findSession,
      .switchServer,
      .changes, .composer, .toggleTerminal, .toggleInspector, .focusedCommand, .pageCommand,
      .sessionCommand, .pickSession, .recentSessions:
      break
    }
  }
}

// MARK: - Session Matches

/// The current search and recents can name sessions outside the sidebar, including archived ones.
@MainActor
final class PaletteSessionMatches {
  typealias Record = OmnigentCoreFFI.SessionSummary
  private var account: String?
  private var search: [String: Record] = [:]
  private var recents: [String: Record] = [:]

  func replace(_ records: [Record], recent: Bool, connection: ConnectionStore) {
    let current = connection.connectedServer?.accountId
    if current != account {
      search = [:]
      recents = [:]
      account = current
    }
    let matches = records.filter { connection.sessionList.session($0.id) == nil }
    let indexed = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    if recent { recents = indexed } else { search = indexed }
  }

  func record(_ id: String, connection: ConnectionStore, includingActivity: Bool = true) -> Record?
  {
    let list = connection.sessionList
    let live = includingActivity ? list.session(id) : list.sessionWithoutActivity(id)
    if let live {
      search.removeValue(forKey: id)
      recents.removeValue(forKey: id)
      return live
    }
    guard account == connection.connectedServer?.accountId else { return nil }
    return search[id] ?? recents[id]
  }

  func row(_ id: String, connection: ConnectionStore) -> SidebarRowContent? {
    guard let core = record(id, connection: connection) else { return nil }
    let list = connection.sessionList
    let server = connection.connectedServer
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
