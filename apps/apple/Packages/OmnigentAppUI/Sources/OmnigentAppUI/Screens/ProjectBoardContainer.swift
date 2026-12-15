import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension ProjectBoardView: PageContent {}

/// A project's board over the session list: the core files the project's loaded sessions into
/// lanes and cards, its folder's pages load as the board shows, each card's reply preview is read
/// once per finished turn, and new sessions are outlined for a moment. With boards off (the
/// server or Settings), the project's New session page opens instead, as the web's project link.
struct ProjectBoardContainer: PageAdapter {
  let session: ServerSession
  let folderID: String
  /// The sidebar's project and session actions, for the header's and cards' menus.
  let sidebarActions: SidebarActions
  /// The row details each card shows.
  let details: Set<SessionRowDetail>
  /// Opens a session in full.
  let open: @MainActor (String) -> Void
  /// Opens the project's full New session page (phones, and boards turned off).
  let newSession: @MainActor (SessionProject) -> Void
  /// A session's chat, for the quick view.
  let chat: (String) -> NativeView

  var local = BoardState()
  var identity: AnyHashable { Owner(session: ObjectIdentifier(session), folderID: folderID) }

  private struct Owner: Hashable {
    let session: ObjectIdentifier
    let folderID: String
  }

  @Observable final class BoardState {
    var filter = ""
    var isComposerShown = false
    let arrivals = ProjectBoardArrivals()
    @ObservationIgnored var previews: ProjectBoardPreviews?
    @ObservationIgnored var showing = false

    @ObservationIgnored lazy var boardsOn = StoredPreference(
      InterfacePreferences.projectBoardKey, default: true)
    @ObservationIgnored lazy var harness = StoredPreference(
      InterfacePreferences.harnessIconKey, default: HarnessIconStyle.default)
  }

  private var list: SessionListStore { session.connection.sessionList }

  func render(in page: PageAdapterContent<Self>) {
    let offered = session.connection.pages?.offered
    let project = list.projects.first { projectFolderId(project: $0) == folderID }
    if let project, offered?.projectKanban == true, local.boardsOn.value {
      let status = list.paging.projects[folderID]
      if page.isVisible, !local.showing {
        local.showing = true
        list.paging.setBoardShown(folderID, true)
        if status?.isLoaded != true { list.paging.loadProject(project) }
      }
      page.show(board(project, in: page))
      return
    }
    stop()
    if let project, offered != nil {
      page.load("new session", key: folderID) { newSession(ProjectBoardAdapter.folder(project)) }
    } else if offered != nil, list.projectSortMode != nil || list.projectsError != nil {
      page.unavailable(
        "Project Not Found", symbol: "folder.badge.questionmark",
        message: "It may have been renamed or deleted.")
      return
    }
    page.show(LoadingCaptionView(title: "Opening the project\u{2026}"))
  }

  func stop() {
    guard local.showing else { return }
    local.showing = false
    list.paging.setBoardShown(folderID, false)
    session.tabs.quickViewSessionID = nil
  }

  private func board(
    _ project: ProjectSummary, in page: PageAdapterContent<Self>
  ) -> ProjectBoardView {
    let folder = ProjectBoardAdapter.folder(project)
    let previews = local.previews ?? ProjectBoardPreviews(core: session.connection.core)
    local.previews = previews
    let filter = local.filter
    let board = ProjectBoardAdapter.board(
      project: project, list: list, filter: filter, previews: previews.previews)
    var state = ProjectBoardViewState(
      project: folder, columns: board.columns,
      phase: ProjectBoardAdapter.phase(folderID, paging: list.paging))
    let pages = list.paging.projects[folderID]
    state.hasMore = pages?.isLoaded == true && pages?.hasMoreAfter == true
    state.isLoadingMore = pages?.isLoaded == true && pages?.isLoading == true
    state.filter = filter
    state.details = details
    state.harnessIcon = local.harness.value
    if page.isVisible, state.phase == .loaded {
      local.arrivals.update(board.sessionIDs, sessions: board.sessions)
    }
    state.arrivals = local.arrivals.highlighted
    state.quickViewID = session.tabs.quickViewSessionID
    state.isComposerShown = local.isComposerShown
    state.projects = list.projects.map(ProjectBoardAdapter.folder)
    let context = page.context
    #if os(iOS)
      let compact = page.traitCollection.horizontalSizeClass == .compact
    #else
      let compact = false
    #endif
    return ProjectBoardView(
      state: state,
      actions: actions(project, folder: folder, previews: previews, compact: compact),
      projectActions: sidebarActions,
      composer: {
        NewSessionContainer(
          connection: session.connection, open: { _ in local.isComposerShown = false },
          project: project, isFloating: true
        ).makeView(in: context)
      }, quickView: chat)
  }

  private func actions(
    _ project: ProjectSummary, folder: SessionProject,
    previews: ProjectBoardPreviews, compact: Bool
  ) -> ProjectBoardActions {
    let tabs = session.tabs
    let list = list
    let open = open
    var actions = ProjectBoardActions { id in
      tabs.quickViewSessionID = nil
      open(id)
    }
    if !compact {
      actions.quickView = { tabs.quickViewSessionID = $0 }
    }
    actions.setFilter = { local.filter = $0 }
    actions.accepts = { from, to in
      boardDropAction(from: ProjectBoardAdapter.lane(from), to: ProjectBoardAdapter.lane(to)) != nil
    }
    let setUnread: @MainActor (ProjectBoardCard, Bool) -> Void = { card, unread in
      for id in ProjectBoardAdapter.readMarks(card, unread: unread, list: list) {
        Task { await list.setUnread(id, unread) }
      }
    }
    actions.setUnread = setUnread
    actions.drop = { card, lane in
      let action = boardDropAction(
        from: ProjectBoardAdapter.lane(card.lane), to: ProjectBoardAdapter.lane(lane))
      guard let action else { return }
      setUnread(card, action == .markUnread)
    }
    actions.loadPreview = { card in
      await previews.load(
        card.id, updatedAt: card.session.updatedAt, isWorking: card.session.attention == .working)
    }
    actions.loadMore = { list.paging.loadProject(project) }
    actions.retry = { list.paging.loadProject(project) }
    // A phone has no room over the lanes; New session opens the project's full composer.
    let newSession = newSession
    if compact {
      actions.toggleComposer = { newSession(folder) }
    } else {
      actions.toggleComposer = { local.isComposerShown.toggle() }
    }
    actions.sessions = sidebarActions.sessions
    return actions
  }
}

/// The sessions that just joined a board, outlined for two seconds as the web's.
@Observable
final class ProjectBoardArrivals {
  /// The cards outlined now.
  private(set) var highlighted: Set<String> = []
  /// The sessions on the board since it first loaded.
  @ObservationIgnored private var known: Set<String> = []
  /// The board loaded: sessions new to it since are arrivals.
  @ObservationIgnored private var isLoaded = false

  /// How long a new card stays outlined.
  static let duration: Duration = .seconds(2)

  /// Notes the board's sessions now: those new to it and created within the last minute
  /// (the core's rule) are outlined. Sessions present when it first loads are not.
  func update(_ ids: Set<String>, sessions: [OmnigentCoreFFI.SessionSummary]) {
    guard isLoaded else {
      isLoaded = true
      known = ids
      return
    }
    guard !ids.isSubset(of: known) else { return }
    let now = Int64(Date().timeIntervalSince1970)
    let arrived = Set(boardArrivals(sessions: sessions, knownIds: Array(known), now: now))
    known.formUnion(ids)
    guard !arrived.isEmpty else { return }
    highlighted.formUnion(arrived)
    Task { [weak self] in
      do {
        try await Task.sleep(for: Self.duration)
      } catch {
        // Cancelled with its window: nothing is left to outline.
        return
      }
      self?.highlighted.subtract(arrived)
    }
  }
}
