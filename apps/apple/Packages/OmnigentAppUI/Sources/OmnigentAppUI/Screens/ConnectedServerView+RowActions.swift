import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

extension SidebarModel {
  /// Keeps the current value readable from a native sheet's callbacks.
  func binding<Value>(_ field: ReferenceWritableKeyPath<SidebarModel, Value>) -> NativeValue<Value>
  {
    NativeValue(get: { self[keyPath: field] }, set: { self[keyPath: field] = $0 })
  }
}

extension ConnectedServerView {
  /// The second prompt can follow confirmation that archiving will stop a running agent.
  func presentSidebarAlerts(in context: NativeViewContext) {
    let model = sidebarModel
    if context.archiveRunningPrompt(
      model.binding(\.archiveRunningRequest),
      archive: { request in
        requestArchive(request.sessionIDs, archived: true, confirmedRunning: true)
      })
    {
      return
    }
    if context.projectDeleteRunningPrompt(
      model.binding(\.projectDeleteRunning),
      delete: { project in
        Task { await connection.sessionList.deleteProject(ProjectSummary(project)) }
      })
    {
      return
    }
    if context.archiveWorktreePrompt(model.binding(\.archiveRequest), choose: archiveAnswered) {
      return
    }
    context.sessionRenamePrompt(
      model.binding(\.renamingFromTab), text: model.binding(\.renameText)
    ) { summary, title in
      rename(summary.id, to: title)
    }
  }
}

/// The sidebar and header row actions that open a dialog first: Archive, which may ask about
/// the sessions' git worktrees, and Share.
extension ConnectedServerView {
  /// Archives `sessionIDs` (or restores them): first confirming when agents are still working,
  /// as the web does, then asking whether to delete their worktrees as Settings › Git says.
  func requestArchive(_ sessionIDs: [String], archived: Bool, confirmedRunning: Bool = false) {
    guard archived else {
      edit(.archive(sessionIDs, false))
      return
    }
    let rows = sessionIDs.compactMap {
      sidebarModel.paletteMatches.record($0, connection: connection)
    }
    let running = rows.count(where: Self.isWorking)
    if running > 0, !confirmedRunning {
      sidebarModel.archiveRunningRequest = ArchiveRunningRequest(
        sessionIDs: sessionIDs, runningCount: running)
      return
    }
    let worktrees = Set(
      rows.filter { $0.configuration?.gitBranch != nil }.map(\.id))
    let decision = ArchiveWorktreeDecision.resolve(
      worktreeSessionIDs: worktrees,
      cleanupSupported: connection.pages?.offered?.archiveWorktreeCleanup == true,
      preference: UserDefaults.standard.string(forKey: GitPreferences.deleteWorktreesOnArchiveKey))
    switch decision {
    case .archive(let deleting):
      edit(.archive(sessionIDs, true), deletingWorktrees: deleting)
    case .ask(let worktreeIDs):
      sidebarModel.archiveRequest = ArchiveWorktreeRequest(
        sessionIDs: sessionIDs, worktreeSessionIDs: worktreeIDs)
    }
  }

  /// A session whose agent is still working, as the web's `isSessionWorking`: running, waiting
  /// on an approval, or with background work.
  static func isWorking(_ sessionID: String, list: SessionListStore) -> Bool {
    guard let session = list.session(sessionID) else { return false }
    return isWorking(session)
  }

  private static func isWorking(_ session: OmnigentCoreFFI.SessionSummary) -> Bool {
    return session.status == .running || session.status == .needsResponse
      || session.pendingRequests > 0 || session.backgroundWorkRunning
  }

  /// The answer to the worktree question; remembering saves it to Settings › Git.
  func archiveAnswered(_ request: ArchiveWorktreeRequest, delete: Bool, remember: Bool) {
    if remember {
      UserDefaults.standard.set(
        delete ? "true" : "false", forKey: GitPreferences.deleteWorktreesOnArchiveKey)
    }
    edit(
      .archive(request.sessionIDs, true),
      deletingWorktrees: delete ? request.worktreeSessionIDs : [])
  }

  /// Share for the viewer's own sessions on a server with sharing; `nil` hides it. A server that
  /// turned sharing off keeps it, disabled with ``shareUnavailableReason``, as the web does.
  var shareAction: (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)? {
    guard ShareAdapter.offered(connection.pages?.offered) else { return nil }
    let connection = connection
    let model = sidebarModel
    return { summary in
      guard let store = connection.share(sessionID: summary.id) else { return }
      model.share = store
      Task { await store.load() }
    }
  }

  /// Why Share shows disabled: the server's admin turned sharing off.
  var shareUnavailableReason: String? {
    ShareAdapter.unavailableReason(connection.pages?.offered)
  }

  /// The Share sheet a sidebar row opened.
  var sidebarSharePresented: NativeValue<Bool> {
    let model = sidebarModel
    return NativeValue(get: { model.share != nil }, set: { if !$0 { model.share = nil } })
  }

  func sidebarShareSheet(_ store: ShareStore) -> ShareSheet {
    ShareSheet(
      state: ShareAdapter.state(
        store,
        link: SidebarAdapter.webURL(
          server: connection.connectedServer, sessionID: store.sessionID)),
      actions: ShareAdapter.actions(store, openAutomation: openAutomationSharing)
    ) { sidebarModel.share = nil }
  }
}
