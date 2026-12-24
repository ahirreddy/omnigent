import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

/// Where an extension page's navigation leads in the app.
struct ExtensionNavigationRoutes {
  /// Shows a destination: another of the extension's pages, or a session.
  var show: @MainActor (SidebarDestination) -> Void
  /// Opens New session, filed into a project when given.
  var newSession: @MainActor (ProjectSummary?) -> Void
  /// Opens a web page the host handed the extension.
  var openExternal: @MainActor (URL) -> Void
}

/// The host methods of one extension, as the web's `useExtensionHostServices` implements them:
/// navigation, the theme, the user's storage, the caller's sessions and projects, and a session's
/// pull request. Parameters and results are checked and shaped by the core; reads of the session
/// list and pull requests are spaced 100 ms apart, and storage writes 25 ms apart.
@MainActor
final class LiveExtensionHostServices: ExtensionHostServices {
  let extensionItem: Extension
  let connection: ConnectionStore
  private let routes: ExtensionNavigationRoutes
  private let storage: ExtensionUserStorage?
  /// Whether the app shows dark; the page's controller answers.
  var isDark: @MainActor () -> Bool = { false }
  /// The pull request pages handed to the extension: the only external pages it may open.
  var externalURLs: Set<String> = []
  let sessionReads = ExtensionCallSpacing(interval: .milliseconds(100))
  let pullRequestReads = ExtensionCallSpacing(interval: .milliseconds(100))
  private let storageWrites = ExtensionCallSpacing(interval: .milliseconds(25))

  init(
    extensionItem: Extension, connection: ConnectionStore, routes: ExtensionNavigationRoutes,
    storage: ExtensionUserStorage?
  ) {
    self.extensionItem = extensionItem
    self.connection = connection
    self.routes = routes
    self.storage = storage
  }

  func perform(_ method: String, params: String?) async throws -> String {
    switch method {
    case "theme.getCurrent", "theme.subscribe":
      return extensionThemeResult(dark: isDark())
    case "sessions.getCached":
      return try cachedSessions(params)
    case "sessions.listPage":
      return try await sessionPage(params)
    case "sessions.pullRequest":
      return try await pullRequest(params)
    case "projects.list":
      return extensionProjectsResult(projects: try await projects().map(Self.projectRow))
    case "projects.create":
      return try await createProject(params)
    default:
      return try await method.hasPrefix("storage.")
        ? storageCall(method, params: params) : navigate(method, params: params)
    }
  }

  /// `navigation.*`: each answers `null` once it has gone where it was asked.
  private func navigate(_ method: String, params: String?) async throws -> String {
    switch method {
    case "navigation.openPage":
      let route = try extensionPageRoute(paramsJson: params, pages: extensionItem.pages)
      routes.show(.extensionPage(extensionID: extensionItem.id, route: route))
    case "navigation.openSession":
      routes.show(.session(try extensionSessionId(paramsJson: params)))
    case "navigation.openNewSession":
      try await openNewSession(params)
    case "navigation.openExternal":
      let url = try extensionExternalUrl(paramsJson: params)
      guard externalURLs.contains(url), let target = URL(string: url) else {
        throw ExtensionHostFault.Failed(
          code: "PermissionDenied", message: "URL was not provided by the host")
      }
      routes.openExternal(target)
    default:
      throw Self.notFound
    }
    return "null"
  }

  /// `storage.user.*`: a value read, or `null` once written or removed.
  private func storageCall(_ method: String, params: String?) async throws -> String {
    switch method {
    case "storage.user.get":
      return try userStorage().get(try extensionStorageKey(paramsJson: params)) ?? "null"
    case "storage.user.set":
      let write = try extensionStorageWrite(paramsJson: params)
      let storage = try userStorage()
      try await storageWrites.run { try storage.set(write) }
    case "storage.user.delete":
      let key = try extensionStorageKey(paramsJson: params)
      let storage = try userStorage()
      try await storageWrites.run { storage.delete(key) }
    default:
      throw Self.notFound
    }
    return "null"
  }

  private static let notFound = ExtensionHostFault.Failed(
    code: "MethodNotFound", message: "Host method is not available")

  private func userStorage() throws -> ExtensionUserStorage {
    guard let storage else {
      throw ExtensionHostFault.Failed(
        code: "Unavailable",
        message: "Extension storage requires resolved user and server identities")
    }
    return storage
  }

  private func openNewSession(_ params: String?) async throws {
    guard let projectID = try extensionNewSessionProject(paramsJson: params) else {
      routes.newSession(nil)
      return
    }
    // The new-session page files into a project by its summary, so resolve the id here.
    guard let project = try await projects().first(where: { $0.id == projectID }) else {
      throw ExtensionHostFault.Failed(code: "InvalidParams", message: "Project not found")
    }
    routes.newSession(project)
  }

  /// The caller's projects: the sidebar's, else a read.
  private func projects() async throws -> [ProjectSummary] {
    let listed = connection.sessionList.projects
    if !listed.isEmpty { return listed }
    guard let core = connection.core else { throw Self.unavailable("Project list") }
    do {
      return try await core.projects()
    } catch {
      throw ExtensionHostFault.Failed(code: "HostError", message: "Project list request failed")
    }
  }

  private func createProject(_ params: String?) async throws -> String {
    let name = try extensionProjectName(paramsJson: params)
    guard let core = connection.core else { throw Self.unavailable("Project creation") }
    let project: ProjectSummary
    do {
      project = try await core.createProject(name: name)
    } catch {
      let detail = String(ConnectionStore.describe(error).prefix(200))
      throw ExtensionHostFault.Failed(
        code: "HostError", message: "Project could not be created: \(detail)")
    }
    // The sidebar lists projects too; read them again so the new one shows there.
    let list = connection.sessionList
    Task { await list.loadProjects() }
    return try extensionProjectResult(project: Self.projectRow(project))
  }

  private static func projectRow(_ project: ProjectSummary) -> ExtensionProjectRow {
    ExtensionProjectRow(id: project.id, name: project.name, icon: project.icon)
  }

  static func unavailable(_ what: String) -> ExtensionHostFault {
    .Failed(code: "Unavailable", message: "\(what) is unavailable")
  }
}

/// Runs calls one at a time, each starting at least `interval` after the one before ended, as
/// the web's limiters space the session list, pull request and storage calls.
@MainActor
final class ExtensionCallSpacing {
  private let interval: Duration
  private var tail: Task<Void, Never>?
  private var lastEnded: ContinuousClock.Instant?

  init(interval: Duration) {
    self.interval = interval
  }

  /// Runs `operation` after the calls before it, spaced by the interval.
  func run<Value>(_ operation: @MainActor () async throws -> Value) async throws -> Value {
    let previous = tail
    let (done, finish) = AsyncStream<Void>.makeStream()
    tail = Task { for await _ in done {} }
    defer {
      lastEnded = .now
      finish.finish()
    }
    await previous?.value
    if let lastEnded {
      let wait = interval - (ContinuousClock.now - lastEnded)
      if wait > .zero { try await Task.sleep(for: wait) }
    }
    try Task.checkCancellation()
    return try await operation()
  }
}

// MARK: - Sessions

/// `sessions.*`: the caller's sessions as the app lists them, a page of the server's list, and a
/// session's pull request.
extension LiveExtensionHostServices {
  /// The first sessions the sidebar already lists, newest change first; `null` before the list
  /// is read, or for a page after the first.
  func cachedSessions(_ params: String?) throws -> String {
    let request = try extensionSessionPageRequest(paramsJson: params)
    let list = connection.sessionList
    guard request.after == nil, list.isLoaded else { return "null" }
    let rows = list.sessionsByID.values
      .filter { !$0.isArchived }
      .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
      .map { Self.row($0, unread: list.unreadIDs.contains($0.id)) }
    return extensionCachedSessionsResult(rows: rows, limit: request.limit)
  }

  /// A page of the server's list, with this app's unread marks.
  func sessionPage(_ params: String?) async throws -> String {
    let request = try extensionSessionPageRequest(paramsJson: params)
    guard let core = connection.core else { throw Self.unavailable("Session list") }
    let list = connection.sessionList
    return try await sessionReads.run {
      var page = try await core.extensionSessionRows(request: request)
      page.rows = page.rows.map { row in
        var row = row
        row.unread = list.unreadIDs.contains(row.id)
        return row
      }
      return try extensionSessionPageResult(page: page)
    }
  }

  /// The session's pull request, live from its host; while the host is offline, the one the
  /// server last stored, once it knows. Its page becomes one the extension may open.
  func pullRequest(_ params: String?) async throws -> String {
    let sessionID = try extensionSessionId(paramsJson: params)
    guard let core = connection.core else { throw Self.unavailable("Pull request") }
    let found = try await pullRequestReads.run {
      try await Self.readPullRequest(core, sessionID: sessionID)
    }
    guard let found else { return "null" }
    let result = extensionPullRequestResult(
      number: found.number, title: found.title, state: found.state, url: found.url)
    if result != "null" { externalURLs.insert(found.url) }
    return result
  }

  private struct FoundPullRequest {
    let number: UInt64
    let title: String
    let state: String
    let url: String
  }

  private static func readPullRequest(
    _ core: ClientCore, sessionID: String
  ) async throws -> FoundPullRequest? {
    do {
      let info = try await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
      guard case .ready = info.availability, let detail = info.pullRequest else { return nil }
      return FoundPullRequest(
        number: detail.number, title: detail.title, state: wireState(detail.status),
        url: detail.url)
    } catch let error as CoreError where error.isHostOffline {
      // The host is offline: answer with what the server stored, once it has imported them.
      let stored = try await core.sessionPullRequests(sessionId: sessionID)
      guard let first = stored.pullRequests.first else {
        if stored.synced { return nil }
        throw error
      }
      guard first.status != .unknown else { throw error }
      return FoundPullRequest(
        number: first.number, title: first.title ?? "", state: wireState(first.status),
        url: first.url)
    }
  }

  /// The provider's state as the web hands it on (`OPEN`, `MERGED`, `CLOSED`).
  private static func wireState(_ status: PullRequestStatus) -> String {
    switch status {
    case .open, .draft: "OPEN"
    case .merged: "MERGED"
    case .closed: "CLOSED"
    case .unknown: "UNKNOWN"
    }
  }

  /// A listed session as an extension sees it.
  static func row(_ session: OmnigentCoreFFI.SessionSummary, unread: Bool) -> ExtensionSessionRow {
    let status: String =
      switch session.status {
      case .needsResponse: "waiting"
      case .running: "running"
      case .idle: session.failureMessage == nil ? "idle" : "failed"
      }
    return ExtensionSessionRow(
      id: session.id, title: session.title, titleProvisional: false, status: status,
      unread: unread, workspace: session.workspace.isEmpty ? nil : session.workspace,
      gitBranch: nil, projectId: session.projectId, createdAt: Double(session.createdAt),
      updatedAt: Double(session.updatedAt))
  }
}
