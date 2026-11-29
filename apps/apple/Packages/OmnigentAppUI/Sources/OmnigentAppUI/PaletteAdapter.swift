import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// Palette data and navigation over the connected window's existing stores.
struct PaletteAdapter: ViewModifier {
  let session: ServerSession
  @Binding var selection: SidebarDestination?
  var sessionMatches = PaletteSessionMatches()
  var savedViews: [SidebarSavedView] = []
  var savedViewActions: SidebarSavedViewActions?
  var windowTabs: WindowTabs?
  @State private var showsFeatureOverrides = false
  @State private var reviewCommands: [String: ReviewMenuCommand] = [:]
  @State private var pullRequestMenus: [String: PullRequestTabCommands] = [:]
  private var selectedPullRequestMenu: PullRequestTabCommands? {
    session.tabs.selected.flatMap { pullRequestMenus[$0.id] }
  }
  private var selectedReview: ReviewMenuCommand? {
    session.tabs.selected.flatMap { reviewCommands[$0.id] }
  }
  @Environment(\.openSettingsAt) private var openSettingsAt
  #if os(iOS)
    @State private var sidebarToggle = SidebarToggle()
  #endif

  func body(content: Content) -> some View {
    #if os(iOS)
      let content = content.environment(\.sidebarToggle, sidebarToggle)
    #endif
    return content.commandPalette(
      state: { state },
      actions: PaletteActions(
        perform: perform, search: searchServer(_:limit:), recent: recentSessions)
    )
    .sheet(isPresented: $showsFeatureOverrides) {
      if let pages = session.connection.pages, pages.quickPickEnabled == true {
        DeviceUIFeatureSheet(pages: pages)
      }
    }
    .onChange(of: session.connection.pages?.quickPickEnabled) { _, enabled in
      if enabled != true { showsFeatureOverrides = false }
    }
    .onPreferenceChange(PullRequestTabCommandsPreference.self) { pullRequestMenus = $0 }
    .onPreferenceChange(ReviewMenuPreference.self) { reviewCommands = $0 }
  }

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
      showsFeatureOverrides = pages.quickPickEnabled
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
      openSettingsAt?(target == .settings ? .tab(SettingsNavigator.generalTab) : .search)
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
