public import Foundation
import OSLog
import Observation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// The servers a window's sidebar switcher offers, and what switching does. The host owns the
/// windows, so it decides how a window moves to another server.
public struct ServerSwitching {
  /// Known servers (default, recent and the organization's), the current one included or not.
  public var servers: [URL]
  /// Moves this window to `url`.
  public var switchTo: @MainActor (URL) -> Void
  /// Connects another server.
  public var addServer: @MainActor () -> Void
  /// Opens server settings.
  public var openSettings: (@MainActor () -> Void)?
  /// The servers among `servers` that the user's organization provides.
  public var organizationServers: [URL]

  /// Creates the switcher.
  /// - Parameters:
  ///   - servers: Known servers.
  ///   - organizationServers: Those the organization provides ("Provided by your organization").
  ///   - switchTo: Moves the window.
  ///   - addServer: Connects another server.
  ///   - openSettings: Opens server settings.
  public init(
    servers: [URL], organizationServers: [URL] = [], switchTo: @escaping @MainActor (URL) -> Void,
    addServer: @escaping @MainActor () -> Void, openSettings: (@MainActor () -> Void)? = nil
  ) {
    self.servers = servers
    self.organizationServers = organizationServers
    self.switchTo = switchTo
    self.addServer = addServer
    self.openSettings = openSettings
  }

  /// The switcher's rows, one per server, ids normalized so the current server matches.
  var choices: [ServerChoice] {
    let organization = Set(organizationServers.map { ServerChoice.normalizedID($0.absoluteString) })
    var seen = Set<String>()
    return servers.compactMap { url in
      let id = ServerChoice.normalizedID(url.absoluteString)
      guard seen.insert(id).inserted else { return nil }
      return ServerChoice(
        id: id,
        name: ExecutionContext.serverDisplayName(name: nil, baseURL: url.absoluteString),
        url: url.absoluteString, isConnected: false, isOrganization: organization.contains(id))
    }
  }
}

extension ServerChoice {
  /// A server's id: its URL, lowercased, without a trailing slash.
  static func normalizedID(_ url: String) -> String {
    var text = url.lowercased()
    while text.hasSuffix("/") { text.removeLast() }
    return text
  }
}

/// The sidebar's state that outlives a view update: display options, the undo banner, and the
/// fork, share and archive-worktree dialogs.
@Observable
final class SidebarModel {
  let paletteMatches = PaletteSessionMatches()
  var display = SidebarDisplayDefaults.load()
  var savedViews = SidebarSavedViewStore.shared
  var savedViewName = ""
  var namingViewFor: String?
  var deletedView: DeletedSidebarView?
  /// How Pinned and each project sort their sessions, per server.
  let groupSorts: SidebarGroupSortStore
  var undo: SidebarUndo?
  /// The open Project settings sheet.
  var projectSettings: ProjectSettingsFlow?
  let fork = ForkFlow()
  /// The session a row's Share opened.
  var share: ShareStore?
  /// An archive waiting on whether to delete worktrees.
  var archiveRequest: ArchiveWorktreeRequest?
  /// An archive waiting on a confirmation that working agents stop.
  var archiveRunningRequest: ArchiveRunningRequest?
  /// A project delete waiting on a confirmation that working agents stop.
  var projectDeleteRunning: ProjectDeleteRunningRequest?
  /// The session a chat tab's menu is renaming.
  var renamingFromTab: OmnigentUIComponents.SessionSummary?
  var renameText = ""
  /// Family disclosures shared by windows showing the same account.
  let families: SidebarFamilyDisclosures
  /// The open Nests picker's search.
  var nestPicker: NestPickerFlow?

  init(
    groupSorts: SidebarGroupSortStore = SidebarGroupSortStore(),
    families: SidebarFamilyDisclosures = .shared
  ) {
    self.groupSorts = groupSorts
    self.families = families
  }

  /// Asks for a new title for a chat tab's session, as the session menu does.
  func askToRename(tabID: String, tabs: SessionTabGroups, list: SessionListStore) {
    guard let id = tabs.tab(tabID)?.sessionID, let summary = list.session(id) else { return }
    renameText = summary.title
    renamingFromTab = OmnigentUIComponents.SessionSummary(summary)
  }
}

// MARK: Actions

extension ConnectedServerView {
  /// The connected account when it can sign out: the sidebar's footer and Sign Out show only then.
  var signOutAccount: SignedInAccount? {
    guard case .connected(server: let account) = session.signIn.state.phase, account.canSignOut
    else { return nil }
    return account
  }

  /// The sidebar's search field, which the core matches.
  var searchBinding: Binding<String> {
    let list = connection.sessionList
    return Binding(get: { list.searchText }, set: { list.searchText = $0 })
  }

  var collapsedFamilies: Set<String> {
    get { sidebarModel.families[connection.sessionListAccountID] }
    nonmutating set { sidebarModel.families[connection.sessionListAccountID] = newValue }
  }

  var sidebarGroupingEnabled: Bool { connection.pages?.sidebarGroupingEnabled != false }

  var sidebarActions: SidebarActions {
    let model = sidebarModel
    var actions = SidebarActions(
      sessions: sessionListActions,
      setDisplay: { setDisplay($0) },
      setQuickFilter: { setQuickFilter($0) },
      undo: { banner in
        if case .deletedView = banner.kind, let deleted = model.deletedView,
          savedViewAccount == deleted.account
        {
          if !model.savedViews.save(deleted.view, in: deleted.account, at: deleted.index) {
            let problem =
              model.savedViews.problem(deleted.view.name, in: deleted.account)
              ?? "Couldn’t restore this view."
            connection.sessionList.reportFailure(.InvalidState(message: problem))
          }
          model.deletedView = nil
          return
        }
        guard let undo = model.undo else { return }
        model.undo = nil
        edit(undo.inverse, recordUndo: false)
        if let warning = undo.lostWorktreeWarning(now: .now) {
          connection.sessionList.reportFailure(.InvalidState(message: warning))
        }
      },
      dismissUndo: {
        model.undo = nil
        model.deletedView = nil
      },
      viewArchived: { setDisplay(model.display.with(show: .archived)) })
    actions.savedViews = savedViewActions
    if let serverSwitching {
      actions.switchServer = { choice in
        if let url = URL(string: choice.url) { serverSwitching.switchTo(url) }
      }
      actions.addServer = serverSwitching.addServer
      actions.openServerSettings = serverSwitching.openSettings
    }
    if signOutAccount != nil {
      let signIn = session.signIn.actions
      actions.signOut = { signIn.signOut() }
    }
    actions.setArchivedMany = { sessions, archived in
      requestArchive(sessions.map(\.id), archived: archived)
    }
    let list = connection.sessionList
    actions.moveMany = { sessions, project in
      move(sessions.map(\.id), to: project.map(ProjectSummary.init))
    }
    actions.canMoveTogether = { sessions in
      sessionsCanMoveTogether(sessions: sessions.compactMap { list.session($0.id) })
    }
    let account = connection.sessionListAccountID
    actions.setFamilyCollapsed = { key, collapsed in
      if collapsed {
        model.families[account].insert(key)
      } else {
        model.families[account].remove(key)
      }
    }
    actions.creatorLookup = SidebarAdapter.creatorLookup(connection)
    actions.dropSession = { session, action in drop(session, action) }
    actions.retryPages = { connection.reloadOfferedPages() }
    actions.live = SidebarAdapter.live(connection.sessionList, pages: connection.pages)
    let paging = connection.sessionList.paging
    actions.loadMoreSessions = { paging.loadMore() }
    actions.loadProjectPage = { project in paging.loadProject(ProjectSummary(project)) }
    actions.setOpenProjects = { folderIDs in paging.setOpenFolders(folderIDs) }
    actions.deleteGrid = { [tabs = session.tabs] in tabs.deleteGrid($0) }
    actions = withProjectActions(actions)
    if sidebarGroupingEnabled { return withGroupSortActions(actions) }
    actions.setDisplay = nil
    return actions
  }

  func paletteRow(_ id: String) -> SidebarRowContent? {
    sidebarModel.paletteMatches.row(id, connection: connection)
  }

  var sessionListActions: SessionListActions {
    let list = connection.sessionList
    let connection = connection
    let session = session
    let server = connection.connectedServer
    let selection = selectionBinding
    var openInWindow: (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)?
    if let open = openInNewWindow {
      openInWindow = { summary in open(summary.id) }
    }
    var actions = SessionListActions(
      setPinned: { summary, pinned in edit(.pin(summary.id, pinned)) },
      setArchived: { summary, archived in requestArchive([summary.id], archived: archived) },
      rename: { summary, title in rename(summary.id, to: title) },
      setUnread: { summary, unread in Task { await list.setUnread(summary.id, unread) } },
      share: shareAction,
      fork: { summary in beginSidebarFork(summary.id) },
      moveToProject: { summary, project in
        move(summary.id, to: project.map(ProjectSummary.init))
      },
      stop: { summary in Task { await list.stop(summary.id) } },
      delete: { summary in
        let automation = deletedAutomation(summary)
        removeSession(summary.id) { await list.delete($0, automation: automation) }
      },
      leave: { summary in removeSession(summary.id) { await list.leave($0) } },
      openInNewWindow: openInWindow,
      webURL: { SidebarAdapter.webURL(server: server, sessionID: $0.id) },
      newSession: { selection.wrappedValue = .newSession },
      retry: {
        if connection.isOffline { session.reconnect() } else { connection.refreshSessions() }
      })
    actions.deleteWithBranch = { summary, deleteBranch in
      let automation = deletedAutomation(summary)
      removeSession(summary.id) {
        await list.delete($0, deleteBranch: deleteBranch, automation: automation)
      }
    }
    actions.deletesSourceAutomations = connection.pages?.offered?.automations == true
    actions.isUnread = { list.isUnread($0) }
    actions.hasUnseenWhileMuted = { [connection] in connection.mutedUnseenIDs.contains($0) }
    // An older server would show the mute to every collaborator, so it is offered only where
    // the server keeps it per viewer.
    if connection.pages?.offered?.sessionMute == true {
      actions.setMuted = { summary, muted in setMuted(summary.id, muted) }
    }
    if NestedAgentGate.offered(connection) {
      actions.addNestedAgent = { addNestedAgent(beside: $0.id) }
    }
    actions.deleteNestedDraft = { deleteNestedDraft(rowID: $0.id) }
    if connection.pages?.offered?.sessionNestMoves == true {
      actions.moveToNest = { summary, destination in
        moveToNest(summary.id, destination: destination?.id)
      }
      actions.canJoinNests = NestedAgentGate.offered(connection)
      actions.searchNests = { openNestPicker(for: $0) }
    }
    // Split view holds two tabs of one session; another session goes beside it in a window
    // (Open in New Window), so the rows offer no Open in Split View.
    actions.shareUnavailableReason = shareUnavailableReason
    actions.createAutomation = AutomationsAdapter.createFromSession(
      connection, matches: sidebarModel.paletteMatches
    ) {
      selection.wrappedValue = .automations
    }
    let matches = sidebarModel.paletteMatches
    actions.offersCreateAutomation = { summary in
      AutomationsAdapter.offersAutomation(
        from: matches.record(summary.id, connection: connection, includingActivity: false))
    }
    actions.forkUnavailableReason = { summary in
      matches.record(summary.id, connection: connection, includingActivity: false).flatMap {
        forkUnavailableReason(source: $0)
      }
    }
    configureGridMenu(&actions)
    return actions
  }

  /// Saves the display options; Show > Archived is the archived list.
  func setDisplay(_ options: SessionDisplayOptions) {
    let list = connection.sessionList
    if options.show == .archived {
      list.filter = .archived
    } else if sidebarModel.display.show == .archived {
      list.filter = .all
    }
    sidebarModel.display = options
    SidebarDisplayDefaults.save(options)
  }

  /// A quick filter leaves the archived list.
  func setQuickFilter(_ filter: OmnigentUIComponents.SessionFilter?) {
    let model = sidebarModel
    if model.display.show == .archived { setDisplay(model.display.with(show: .all)) }
    connection.sessionList.filter = OmnigentCoreFFI.SessionFilter(filter ?? .all)
  }

  /// Previous and Next Session, and the pinned-session shortcuts, show the session's tabs.
  func showInPlace(_ sessionID: String) {
    selectionBinding.wrappedValue = .session(sessionID)
  }

  /// Previous and next session in the sidebar's order, wrapping at the ends as on the web. The
  /// order is read when the key is pressed, so a list update doesn't republish the menus.
  func navigation(from id: String) -> SessionCommandActions {
    guard connection.sessionList.hasSeveralVisible else { return SessionCommandActions() }
    var actions = SessionCommandActions()
    actions.previousSession = { stepSession(from: id, by: -1) }
    actions.nextSession = { stepSession(from: id, by: 1) }
    return actions
  }

  private func stepSession(from id: String, by offset: Int) {
    let order = SidebarNavigationOrder.sessionIDs(sidebarState)
    if let target = SidebarNavigationOrder.step(from: id, by: offset, in: order) {
      showInPlace(target)
    }
  }

  /// Control-Tab's recent-sessions switcher, opening its choice in place.
  var recentSessionsSwitching: RecentSessionsSwitching {
    // The open session is read when Control-Tab is pressed, so a page change doesn't render
    // the window again.
    let tabs = session.tabs
    return RecentSessionsSwitching(
      connection: connection, active: { tabs.currentSessionID }, visited: { tabs.recentSessions },
      sidebarOrder: { SidebarNavigationOrder.sessionIDs(sidebarState) }, open: showInPlace)
  }

  /// Control-Command-digit: the session at `index` among the sidebar's rows on screen.
  func openNumberedSession(_ index: Int) {
    let numbered = SidebarNavigationOrder.numberedIDs(sidebarState)
    guard numbered.indices.contains(index) else { return }
    showInPlace(numbered[index])
  }

  func report() {
    connection.setView(sessionID: session.tabs.viewedSessionID, focused: isWindowFocused)
  }
}

// MARK: Fork from the sidebar

extension ConnectedServerView {
  var sidebarForkPresented: Binding<Bool> {
    let flow = sidebarModel.fork
    return Binding(get: { flow.viewState != nil }, set: { if !$0 { flow.cancel() } })
  }

  /// The fork shows in the window, with its chat.
  var sidebarForkActions: ForkActions {
    let flow = sidebarModel.fork
    let tabs = session.tabs
    let list = connection.sessionList
    return flow.actions(
      open: { tabs.showChat($0) },
      report: { list.reportFailure(.InvalidState(message: $0)) })
  }

  /// Opens the fork sheet for a whole session, when this app can fork it.
  func beginSidebarFork(_ sessionID: String) {
    let connection = connection
    guard let source = sidebarModel.paletteMatches.record(sessionID, connection: connection) else {
      return
    }
    if let reason = forkUnavailableReason(source: source) {
      connection.sessionList.reportFailure(.InvalidState(message: reason))
      return
    }
    let flow = sidebarModel.fork
    Task {
      await flow.begin(
        ForkContext(source: source, upToResponseID: nil, kind: .session),
        requests: session.forkRequests,
        route: ForkResultRoute(
          open: { [tabs = session.tabs] in tabs.showChat($0) },
          report: { connection.sessionList.reportFailure(.InvalidState(message: $0)) }),
        makeStore: { connection.makeForkStore() })
    }
  }
}
