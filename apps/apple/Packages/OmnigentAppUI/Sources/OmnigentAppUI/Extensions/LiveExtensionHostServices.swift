import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

struct ExtensionNavigationRoutes {
  var show: @MainActor (SidebarDestination) -> Void
  var newSession: @MainActor (ProjectSummary?) -> Void
  var openExternal: @MainActor (URL) -> Void
}

@MainActor
final class LiveExtensionHostServices: ExtensionHostServices {
  let extensionItem: Extension
  let connection: ConnectionStore
  private let routes: ExtensionNavigationRoutes
  private let storage: ExtensionUserStorage?
  var isDark: @MainActor () -> Bool = { false }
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
    case "theme.getCurrent", "theme.subscribe": extensionThemeResult(dark: isDark())
    case "sessions.getCached": try cachedSessions(params)
    case "sessions.listPage": try await sessionPage(params)
    case "sessions.pullRequest": try await pullRequest(params)
    case "projects.list":
      extensionProjectsResult(projects: try await projects().map(Self.projectRow))
    case "projects.create": try await createProject(params)
    default:
      try await method.hasPrefix("storage.")
        ? storageCall(method, params: params) : navigate(method, params: params)
    }
  }

  private func navigate(_ method: String, params: String?) async throws -> String {
    switch method {
    case "navigation.openPage":
      routes.show(
        .extensionPage(
          extensionID: extensionItem.id,
          route: try extensionPageRoute(paramsJson: params, pages: extensionItem.pages)))
    case "navigation.openSession":
      routes.show(.session(try extensionSessionId(paramsJson: params)))
    case "navigation.openNewSession":
      try await openNewSession(params)
    case "navigation.openExternal":
      let url = try extensionExternalUrl(paramsJson: params)
      guard externalURLs.contains(url), let target = URL(string: url) else {
        throw Self.fault("PermissionDenied", "URL was not provided by the host")
      }
      routes.openExternal(target)
    default:
      throw Self.fault("MethodNotFound", "Host method is not available")
    }
    return "null"
  }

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
      throw Self.fault("MethodNotFound", "Host method is not available")
    }
    return "null"
  }

  private static func fault(_ code: String, _ message: String) -> ExtensionHostFault {
    .Failed(code: code, message: message)
  }

  private func userStorage() throws -> ExtensionUserStorage {
    guard let storage else {
      throw Self.fault(
        "Unavailable", "Extension storage requires resolved user and server identities")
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
      throw Self.fault("InvalidParams", "Project not found")
    }
    routes.newSession(project)
  }

  private func projects() async throws -> [ProjectSummary] {
    let listed = connection.sessionList.projects
    if !listed.isEmpty { return listed }
    guard let core = connection.core else { throw Self.unavailable("Project list") }
    do { return try await core.projects() } catch {
      throw Self.fault("HostError", "Project list request failed")
    }
  }

  private func createProject(_ params: String?) async throws -> String {
    let name = try extensionProjectName(paramsJson: params)
    guard let core = connection.core else { throw Self.unavailable("Project creation") }
    let project: ProjectSummary
    do { project = try await core.createProject(name: name) } catch {
      throw Self.fault(
        "HostError",
        "Project could not be created: \(String(ConnectionStore.describe(error).prefix(200)))")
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
    fault("Unavailable", "\(what) is unavailable")
  }

  // MARK: Sessions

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

  func pullRequest(_ params: String?) async throws -> String {
    let sessionID = try extensionSessionId(paramsJson: params)
    guard let core = connection.core else { throw Self.unavailable("Pull request") }
    guard
      let found = try await pullRequestReads.run({
        try await Self.readPullRequest(core, sessionID: sessionID)
      })
    else { return "null" }
    let result = extensionPullRequestResult(
      number: found.number, title: found.title, state: found.state, url: found.url)
    if result != "null" { externalURLs.insert(found.url) }
    return result
  }

  private static func readPullRequest(
    _ core: ClientCore, sessionID: String
  ) async throws -> (number: UInt64, title: String, state: String, url: String)? {
    do {
      let info = try await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
      guard case .ready = info.availability, let detail = info.pullRequest else { return nil }
      return (detail.number, detail.title, wireState(detail.status), detail.url)
    } catch let error as CoreError where error.isHostOffline {
      // The host is offline: answer with what the server stored, once it has imported them.
      let stored = try await core.sessionPullRequests(sessionId: sessionID)
      guard let first = stored.pullRequests.first else {
        if stored.synced { return nil }
        throw error
      }
      guard first.status != .unknown else { throw error }
      return (first.number, first.title ?? "", wireState(first.status), first.url)
    }
  }

  private static func wireState(_ status: PullRequestStatus) -> String {
    switch status {
    case .open, .draft: "OPEN"
    case .merged: "MERGED"
    case .closed: "CLOSED"
    case .unknown: "UNKNOWN"
    }
  }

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

@MainActor
final class ExtensionCallSpacing {
  private let interval: Duration
  private var tail: Task<Void, Never>?
  private var lastEnded: ContinuousClock.Instant?

  init(interval: Duration) { self.interval = interval }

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
