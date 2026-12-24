internal import Darwin
internal import Foundation
internal import Synchronization
internal import os

/// Shares Chromium's one DevTools pipe among several agent connections, and keeps each inside
/// its scope (an Omnigent session's tabs).
///
/// Message ids are renumbered upstream and restored on the way back. A CDP session belongs to the
/// connection that attached it (its child sessions too), and only that connection sees its
/// traffic. The multiplexer runs target discovery itself and shows each connection only the
/// targets in its scope, plus popups they opened. A connection may attach only to those, and
/// methods that reach the whole profile (the cookie jar, cache, downloads, passkeys, the browser
/// itself) are refused; the runner's proxy enforces the same rules (`policy.py`), so this is
/// the second line.
nonisolated final class DevToolsMultiplexer: Sendable {
  typealias ClientID = UInt64

  /// One agent connection.
  struct Client: Sendable {
    let scope: String
    let send: @Sendable (Data) -> Void
    let close: @Sendable () -> Void
    var discovering = false
    var announced: Set<String> = []
    var rootSessions: Set<String> = []
  }

  struct Pending: Sendable {
    /// `nil` for the multiplexer's own requests.
    let client: ClientID?
    let originalID: Int
    let attachTarget: String?
    var method: String?
    var session: String?
  }

  struct TargetInfo: Sendable {
    let openerID: String?
    let json: Data
    var url: String?
  }

  struct State: Sendable {
    var nextClientID: ClientID = 1
    var nextUpstreamID = 1
    var clients: [ClientID: Client] = [:]
    var pending: [Int: Pending] = [:]
    var sessionOwners: [String: ClientID] = [:]
    var pendingAttaches: [String: [ClientID]] = [:]
    var targets: [String: TargetInfo] = [:]
    var scopes: [String: Set<String>] = [:]
    /// Whether agents may reach extension pages, frames and content-script worlds.
    var allowsExtensions = false
    /// Each session's target, where known.
    var sessionTargets: [String: String] = [:]
    /// The execution contexts each session may name: page worlds it was shown or created.
    var knownContexts: [String: Set<Int>] = [:]
    var knownUniqueContexts: Set<String> = []
    /// Targets the app itself is attaching to (`appRequest`); their sessions have no client.
    var appAttaches: Set<String> = []
  }

  /// One request from a connection.
  struct Request {
    let client: ClientID
    let id: Int
    let method: String
    let params: [String: Any]
    let session: String?
    let message: [String: Any]
  }

  private static let outOfScope =
    "That target is not one of this session's tabs, or a popup one of them opened."
  private static let openerDepth = 8

  private let sendUpstream: @Sendable (Data) -> Void
  let state = Mutex(State())
  /// The app's own requests (`appRequest`) waiting for their replies, by upstream id.
  private let appWaiters = Mutex<[Int: CheckedContinuation<Data, any Error>]>([:])

  /// Creates a multiplexer.
  /// - Parameter sendUpstream: Writes one message to Chromium's pipe.
  init(sendUpstream: @escaping @Sendable (Data) -> Void) {
    self.sendUpstream = sendUpstream
  }

  /// Turns on target discovery upstream. Call once, when the first agent arrives.
  func start() {
    state.withLock { state in
      internalCommand(&state, "Target.setDiscoverTargets", ["discover": true])
    }
  }

  /// How many agent connections are open.
  var clientCount: Int { state.withLock { $0.clients.count } }

  /// Adds a connection limited to `scope`.
  /// - Parameters:
  ///   - scope: Whose targets it may use, e.g. an Omnigent session id.
  ///   - send: Delivers one message to the connection.
  ///   - close: Closes the connection, when the browser goes away.
  /// - Returns: The connection's id.
  func addClient(
    scope: String, send: @escaping @Sendable (Data) -> Void,
    close: @escaping @Sendable () -> Void
  ) -> ClientID {
    state.withLock { state in
      let id = state.nextClientID
      state.nextClientID += 1
      state.clients[id] = Client(scope: scope, send: send, close: close)
      return id
    }
  }

  /// Forgets a closed connection and detaches its sessions upstream.
  func removeClient(_ id: ClientID) {
    state.withLock { state in
      guard let client = state.clients.removeValue(forKey: id) else { return }
      for session in client.rootSessions.sorted() {
        internalCommand(&state, "Target.detachFromTarget", ["sessionId": session])
      }
      state.sessionOwners = state.sessionOwners.filter { $0.value != id }
      forgetSessions(&state, keeping: Set(state.sessionOwners.keys))
      for (target, waiting) in state.pendingAttaches {
        state.pendingAttaches[target] = waiting.filter { $0 != id }
      }
    }
  }

  /// Sets the targets `scope` may use, and shows connections in it the ones they now may.
  func setScope(_ scope: String, targets: Set<String>) {
    state.withLock { state in
      state.scopes[scope] = targets
      announceAllowed(&state, scope: scope)
    }
  }

  /// Adds one target to `scope`, e.g. a tab just opened for its agent.
  func addToScope(_ scope: String, target: String) {
    state.withLock { state in
      state.scopes[scope, default: []].insert(target)
      announceAllowed(&state, scope: scope)
    }
  }

  /// Handles one message from connection `id`.
  func clientMessage(_ id: ClientID, _ data: Data) {
    state.withLock { state in
      guard let client = state.clients[id] else { return }
      let message = Self.object(data)
      guard let requestID = message["id"] as? Int else {
        DevToolsGate.log.error("An agent sent the DevTools gate a message without a numeric id.")
        return
      }
      let session = message["sessionId"] as? String
      guard let method = message["method"] as? String else {
        Self.reply(client, requestID, session, error: "The message names no method.")
        return
      }
      let request = Request(
        client: id, id: requestID, method: method,
        params: message["params"] as? [String: Any] ?? [:], session: session, message: message)
      let refusal =
        session == nil ? browserRequest(&state, request) : sessionRequest(&state, request)
      if let refusal { Self.reply(client, requestID, session, error: refusal) }
    }
  }

  /// Handles one message from Chromium.
  func upstreamMessage(_ data: Data) {
    state.withLock { state in
      var message = Self.object(data)
      guard !message.isEmpty else {
        DevToolsGate.log.error("Chromium's DevTools pipe sent a message that is not a JSON object.")
        return
      }
      if let id = message["id"] as? Int {
        response(&state, id, &message)
      } else if let method = message["method"] as? String {
        let params = message["params"] as? [String: Any] ?? [:]
        if let session = message["sessionId"] as? String {
          sessionEvent(&state, method, params, session: session, data: data)
        } else {
          browserEvent(&state, method, params, data: data)
        }
      }
    }
  }

  /// Closes every connection: the browser is gone.
  func upstreamClosed() {
    let clients = state.withLock { state in
      defer {
        let allowsExtensions = state.allowsExtensions
        state = State()
        state.allowsExtensions = allowsExtensions
      }
      return Array(state.clients.values)
    }
    for client in clients { client.close() }
    failAppRequests()
  }
}

// MARK: Requests

nonisolated extension DevToolsMultiplexer {
  /// Mirrors `REFUSED_DOMAINS` in `omnigent/runner/browser_devtools/policy.py`.
  private static let refusedDomains: Set<String> = [
    "Autofill", "Extensions", "PWA", "Tethering", "WebAuthn",
  ]
  /// Mirrors `REFUSED_METHODS` in `omnigent/runner/browser_devtools/policy.py`.
  static let refusedMethods: Set<String> = [
    "Browser.close", "Browser.crash", "Browser.crashGpuProcess", "Browser.grantPermissions",
    "Browser.resetPermissions", "Browser.setDownloadBehavior", "Browser.setPermission",
    "Network.clearBrowserCache", "Network.clearBrowserCookies", "Network.deleteCookies",
    "Network.getAllCookies", "Network.setCookie", "Network.setCookies",
    "Page.setDownloadBehavior", "Storage.clearCookies", "Storage.clearDataForOrigin",
    "Storage.clearDataForStorageKey", "Storage.getCookies", "Storage.setCookies",
    "Target.attachToBrowserTarget", "Target.createBrowserContext",
    "Target.disposeBrowserContext", "Target.exposeDevToolsProtocol", "Target.openDevTools",
    "Target.sendMessageToTarget", "Target.setRemoteLocations",
  ]

  /// Whether `method` is refused on every session because it reaches beyond the tab.
  static func isRefused(_ method: String) -> Bool {
    refusedMethods.contains(method)
      || refusedDomains.contains(String(method.prefix { $0 != "." }))
  }

  /// Handles a browser-level request; returns why it is refused, if it is.
  private func browserRequest(_ state: inout State, _ request: Request) -> String? {
    guard let client = state.clients[request.client] else { return nil }
    switch request.method {
    case "Target.setDiscoverTargets":
      setDiscoverTargets(&state, request)
    case "Target.getTargets":
      let infos = state.targets.keys.sorted().filter { allowed(state, $0, client.scope) }
        .compactMap { state.targets[$0].map { Self.object($0.json) } }
      Self.reply(client, request.id, nil, result: ["targetInfos": infos])
    case "Target.attachToTarget":
      if let refusal = checkAttach(state, request.params, client.scope) { return refusal }
      if let target = request.params["targetId"] as? String {
        state.pendingAttaches[target, default: []].append(request.client)
        forward(&state, request, attachTarget: target)
      }
    case "Target.detachFromTarget", "Target.getTargetInfo":
      if let refusal = checkTargetParams(state, request, client.scope) { return refusal }
      forward(&state, request)
    case "Browser.getVersion", "Target.getBrowserContexts":
      forward(&state, request)
    default:
      return "\(request.method) is not available through this Mac's browser gate."
    }
    return nil
  }

  /// Discovery is emulated: the multiplexer discovers for everyone and shows each connection its
  /// scope's targets.
  private func setDiscoverTargets(_ state: inout State, _ request: Request) {
    guard var client = state.clients[request.client] else { return }
    client.discovering = request.params["discover"] as? Bool == true
    if !client.discovering { client.announced = [] }
    state.clients[request.client] = client
    Self.reply(client, request.id, nil, result: [:])
    if client.discovering { announceAllowed(&state, scope: client.scope) }
  }

  /// Handles a request on a page session; returns why it is refused, if it is.
  private func sessionRequest(_ state: inout State, _ request: Request) -> String? {
    guard let client = state.clients[request.client], let session = request.session else {
      return nil
    }
    guard state.sessionOwners[session] == request.client else {
      return "No session with given id: \(session)"
    }
    if Self.isRefused(request.method) {
      return "\(request.method) is not available to agents: it reaches beyond this session's tabs."
    }
    if let refusal = checkPageTargetMethod(state, request, client.scope) { return refusal }
    if let refusal = extensionRefusal(state, request) { return refusal }
    forward(&state, request)
    return nil
  }

  /// Allows the page-session `Target` and `Browser` calls that stay inside the scope.
  private func checkPageTargetMethod(_ state: State, _ request: Request, _ scope: String)
    -> String?
  {
    let domain = request.method.prefix { $0 != "." }
    guard domain == "Target" || domain == "Browser" else { return nil }
    switch request.method {
    case "Target.setAutoAttach", "Browser.getVersion":
      return nil
    case "Target.attachToTarget":
      return checkAttach(state, request.params, scope)
    case "Target.detachFromTarget", "Target.getTargetInfo":
      return checkTargetParams(state, request, scope)
    default:
      return "\(request.method) is not available on a page through this Mac's browser gate."
    }
  }

  private func checkAttach(_ state: State, _ params: [String: Any], _ scope: String) -> String? {
    guard let target = params["targetId"] as? String, allowed(state, target, scope) else {
      return Self.outOfScope
    }
    return params["flatten"] as? Bool == true ? nil : "Only flatten mode attach is supported."
  }

  /// Checks the `targetId` and `sessionId` a Target method names, when it names them.
  private func checkTargetParams(_ state: State, _ request: Request, _ scope: String) -> String? {
    if let target = request.params["targetId"] as? String, !allowed(state, target, scope) {
      return Self.outOfScope
    }
    if let session = request.params["sessionId"] as? String,
      state.sessionOwners[session] != request.client
    {
      return "No session with given id: \(session)"
    }
    return nil
  }

  private func forward(_ state: inout State, _ request: Request, attachTarget: String? = nil) {
    let upstreamID = state.nextUpstreamID
    state.nextUpstreamID += 1
    var renumbered = request.message
    renumbered["id"] = upstreamID
    guard let data = Self.data(renumbered) else { return }
    state.pending[upstreamID] = Pending(
      client: request.client, originalID: request.id, attachTarget: attachTarget,
      method: request.method, session: request.session)
    sendUpstream(data)
  }

  // MARK: Helpers

  /// Whether `target` is in `scope`, or a popup opened (directly or not) by one that is.
  func allowed(_ state: State, _ target: String, _ scope: String) -> Bool {
    if !state.allowsExtensions, Self.isExtensionURL(state.targets[target]?.url) { return false }
    let inScope = state.scopes[scope] ?? []
    var current: String? = target
    for _ in 0..<Self.openerDepth {
      guard let id = current else { return false }
      if inScope.contains(id) { return true }
      current = state.targets[id]?.openerID
    }
    return false
  }

  /// Shows `scope`'s discovering connections every allowed target they have not seen.
  private func announceAllowed(_ state: inout State, scope: String) {
    for (id, client) in state.clients where client.scope == scope && client.discovering {
      for target in state.targets.keys.sorted()
      where !client.announced.contains(target) && allowed(state, target, scope) {
        guard let info = state.targets[target],
          let event = Self.data([
            "method": "Target.targetCreated", "params": ["targetInfo": Self.object(info.json)],
          ])
        else { continue }
        state.clients[id]?.announced.insert(target)
        client.send(event)
      }
    }
  }

  static func reply(_ client: Client, _ requestID: Int, _ session: String?, result: [String: Any]) {
    var message: [String: Any] = ["id": requestID, "result": result]
    if let session { message["sessionId"] = session }
    if let encoded = Self.data(message) { client.send(encoded) }
  }

  static func reply(_ client: Client, _ requestID: Int, _ session: String?, error: String) {
    var message: [String: Any] = ["id": requestID, "error": ["code": -32_000, "message": error]]
    if let session { message["sessionId"] = session }
    if let encoded = Self.data(message) { client.send(encoded) }
  }

  /// The JSON object in `data`; empty when it holds none.
  static func object(_ data: Data) -> [String: Any] {
    let parsed = try? JSONSerialization.jsonObject(with: data)
    return parsed as? [String: Any] ?? [:]
  }

  static func data(_ object: [String: Any]) -> Data? {
    try? JSONSerialization.data(withJSONObject: object)
  }
}

/// Why one of the app's own DevTools requests got no reply.
nonisolated enum AppRequestError: Error, Equatable {
  /// The browser's pipe closed first.
  case browserGone
  /// Chromium answered with something that is not a JSON object.
  case malformedReply
  /// No reply within the time allowed.
  case timedOut
}

// MARK: The multiplexer's and the app's own requests

nonisolated extension DevToolsMultiplexer {
  /// Sends a request of the multiplexer's own, whose reply nobody reads (failures are logged).
  private func internalCommand(
    _ state: inout State, _ method: String, _ params: [String: Any], session: String? = nil
  ) {
    let upstreamID = state.nextUpstreamID
    state.nextUpstreamID += 1
    var message: [String: Any] = ["id": upstreamID, "method": method, "params": params]
    if let session { message["sessionId"] = session }
    guard let data = Self.data(message) else { return }
    state.pending[upstreamID] = Pending(client: nil, originalID: 0, attachTarget: nil)
    sendUpstream(data)
  }

  /// Fails every app request still waiting: the browser is gone.
  private func failAppRequests() {
    let waiters = appWaiters.withLock { waiters in
      defer { waiters = [:] }
      return Array(waiters.values)
    }
    for waiter in waiters { waiter.resume(throwing: AppRequestError.browserGone) }
  }

  /// Sends one DevTools request on the app's behalf, outside every agent's scope, and returns
  /// Chromium's reply (`result` or `error`).
  /// - Parameters:
  ///   - method: The method.
  ///   - params: Its parameters.
  ///   - session: A session the app attached, or nil for the browser.
  ///   - timeout: How long to wait for the reply.
  /// - Returns: The reply object.
  /// - Throws: `AppRequestError` when there is no reply.
  func appRequest(
    _ method: String, _ params: [String: Any] = [:], session: String? = nil,
    timeout: Duration = .seconds(10)
  ) async throws -> [String: Any] {
    let id = state.withLock { state in
      defer { state.nextUpstreamID += 1 }
      return state.nextUpstreamID
    }
    var message: [String: Any] = ["id": id, "method": method, "params": params]
    if let session { message["sessionId"] = session }
    guard let data = Self.data(message) else { throw AppRequestError.malformedReply }
    let attachTarget = method == "Target.attachToTarget" ? params["targetId"] as? String : nil
    let reply: Data = try await withCheckedThrowingContinuation { continuation in
      appWaiters.withLock { $0[id] = continuation }
      state.withLock { state in
        state.pending[id] = Pending(client: nil, originalID: 0, attachTarget: nil, method: method)
        if let attachTarget { state.appAttaches.insert(attachTarget) }
      }
      sendUpstream(data)
      Task { [weak self] in
        do {
          try await Task.sleep(for: timeout)
        } catch {
          return  // Never cancelled; nothing to expire.
        }
        self?.expireAppRequest(id)
      }
    }
    return Self.object(reply)
  }

  /// Fails a request that is still waiting.
  private func expireAppRequest(_ id: Int) {
    guard let waiter = appWaiters.withLock({ $0.removeValue(forKey: id) }) else { return }
    state.withLock { _ = $0.pending.removeValue(forKey: id) }
    waiter.resume(throwing: AppRequestError.timedOut)
  }
  // MARK: Extensions
  // Keeps agents out of browser extensions unless the user allows it. An extension's pages,
  // frames and content-script worlds hold its privileges (every site's cookies, its storage, its
  // service worker), so an agent driving a tab could borrow them. With the shield up an agent
  // cannot attach to or keep using an extension page or frame, navigate to one, see a content
  // script's world, or name an execution context it was not shown as a page world.

  /// Whether `url` is an extension's page or resource.
  private static func isExtensionURL(_ url: String?) -> Bool {
    url?.lowercased().hasPrefix("chrome-extension:") == true
  }

  /// Lets agents reach extensions, or (the default) keeps them out.
  func setAllowsExtensions(_ allowed: Bool) {
    state.withLock { $0.allowsExtensions = allowed }
  }

  /// Whether agents may reach extensions.
  var allowsExtensions: Bool { state.withLock { $0.allowsExtensions } }

  /// Why a page-session request must be refused to keep agents out of extensions, if it must.
  private func extensionRefusal(_ state: State, _ request: Request) -> String? {
    guard !state.allowsExtensions, let session = request.session else { return nil }
    if let target = state.sessionTargets[session],
      Self.isExtensionURL(state.targets[target]?.url), request.method != "Target.detachFromTarget"
    {
      return "This page belongs to a browser extension; agents may not use it."
    }
    if request.method == "Page.navigate", Self.isExtensionURL(request.params["url"] as? String) {
      return "Agents may not open browser extension pages."
    }
    let known = state.knownContexts[session] ?? []
    for key in ["contextId", "executionContextId"] {
      if let context = request.params[key] as? Int, !known.contains(context) {
        return "Execution context \(context) is not one of this page's worlds."
      }
    }
    if let unique = request.params["uniqueContextId"] as? String,
      !state.knownUniqueContexts.contains(unique)
    {
      return "That execution context is not one of this page's worlds."
    }
    return nil
  }

  /// Remembers the world a `Page.createIsolatedWorld` made, so the agent may use it.
  private func noteCreatedWorld(_ state: inout State, _ pending: Pending, _ message: [String: Any]) {
    guard pending.method == "Page.createIsolatedWorld", let session = pending.session,
      let context = (message["result"] as? [String: Any])?["executionContextId"] as? Int
    else { return }
    state.knownContexts[session, default: []].insert(context)
  }

  /// Records page worlds and withholds what belongs to extensions. Returns true when the event
  /// must not reach the agent.
  private func withholdsExtensionEvent(
    _ state: inout State, _ method: String, _ params: [String: Any], session: String
  ) -> Bool {
    if Self.worldEvents.contains(method) {
      return noteWorld(&state, method, params, session: session)
    }
    if method == "Target.attachedToTarget" {
      return withholdsExtensionChild(&state, params, parent: session)
    }
    guard !state.allowsExtensions else { return false }
    if let target = state.sessionTargets[session], Self.isExtensionURL(state.targets[target]?.url) {
      return method != "Target.detachedFromTarget"
    }
    // Console messages and exceptions from a content script's world name a hidden context.
    let details = params["exceptionDetails"] as? [String: Any]
    let context = params["executionContextId"] as? Int ?? details?["executionContextId"] as? Int
    if let context {
      return !(state.knownContexts[session] ?? []).contains(context)
    }
    return false
  }

  /// Runtime's events about execution contexts.
  private static let worldEvents: Set<String> = [
    "Runtime.executionContextCreated", "Runtime.executionContextsCleared",
    "Runtime.executionContextDestroyed",
  ]

  /// Keeps `knownContexts` current from one of `worldEvents`. Returns whether it is withheld.
  private func noteWorld(
    _ state: inout State, _ method: String, _ params: [String: Any], session: String
  ) -> Bool {
    switch method {
    case "Runtime.executionContextCreated":
      let context = params["context"] as? [String: Any] ?? [:]
      if Self.isExtensionURL(context["origin"] as? String) {
        return !state.allowsExtensions
      }
      if let id = context["id"] as? Int { state.knownContexts[session, default: []].insert(id) }
      if let unique = context["uniqueId"] as? String { state.knownUniqueContexts.insert(unique) }
      return false
    case "Runtime.executionContextsCleared":
      state.knownContexts[session] = []
      return false
    default:  // Runtime.executionContextDestroyed
      guard let id = params["executionContextId"] as? Int,
        state.knownContexts[session]?.remove(id) == nil
      else { return false }
      return !state.allowsExtensions
    }
  }

  /// Records an auto-attached child's target; detaches and hides it when it is an extension's.
  private func withholdsExtensionChild(
    _ state: inout State, _ params: [String: Any], parent: String
  ) -> Bool {
    let info = params["targetInfo"] as? [String: Any] ?? [:]
    guard let child = params["sessionId"] as? String else { return false }
    if let target = info["targetId"] as? String { state.sessionTargets[child] = target }
    guard !state.allowsExtensions, Self.isExtensionURL(info["url"] as? String) else {
      return false
    }
    state.sessionTargets[child] = nil
    internalCommand(&state, "Target.detachFromTarget", ["sessionId": child], session: parent)
    return true
  }

  /// Drops what the multiplexer knows about sessions that are gone.
  private func forgetSessions(_ state: inout State, keeping live: Set<String>) {
    state.sessionTargets = state.sessionTargets.filter { live.contains($0.key) }
    state.knownContexts = state.knownContexts.filter { live.contains($0.key) }
  }

  // MARK: Upstream

  func response(_ state: inout State, _ id: Int, _ message: inout [String: Any]) {
    guard let pending = state.pending.removeValue(forKey: id) else { return }
    if let waiter = appWaiters.withLock({ $0.removeValue(forKey: id) }) {
      if let data = Self.data(message) {
        waiter.resume(returning: data)
      } else {
        waiter.resume(throwing: AppRequestError.malformedReply)
      }
      return
    }
    guard let clientID = pending.client else {
      if let error = message["error"] as? [String: Any] {
        let reason = String(describing: error["message"] ?? "unknown")
        DevToolsGate.log.info("A DevTools gate request failed: \(reason, privacy: .public)")
      }
      return
    }
    if let target = pending.attachTarget {
      settleAttach(&state, clientID, target, message)
    }
    noteCreatedWorld(&state, pending, message)
    guard let client = state.clients[clientID] else { return }
    message["id"] = pending.originalID
    if let data = Self.data(message) { client.send(data) }
  }

  /// Records the session an attach made, or drops the waiting entry of one that failed.
  private func settleAttach(
    _ state: inout State, _ clientID: ClientID, _ target: String, _ message: [String: Any]
  ) {
    let session = (message["result"] as? [String: Any])?["sessionId"] as? String
    if let session, state.clients[clientID] != nil {
      state.sessionOwners[session] = clientID
      state.sessionTargets[session] = target
      state.clients[clientID]?.rootSessions.insert(session)
    } else if let index = state.pendingAttaches[target]?.firstIndex(of: clientID) {
      state.pendingAttaches[target]?.remove(at: index)
    }
  }

  private func sessionEvent(
    _ state: inout State, _ method: String, _ params: [String: Any], session: String, data: Data
  ) {
    guard let owner = state.sessionOwners[session], let client = state.clients[owner] else {
      return
    }
    if withholdsExtensionEvent(&state, method, params, session: session) { return }
    let child = params["sessionId"] as? String
    if method == "Target.attachedToTarget", let child { state.sessionOwners[child] = owner }
    client.send(data)
    if method == "Target.detachedFromTarget", let child {
      state.sessionOwners[child] = nil
      forgetSessions(&state, keeping: Set(state.sessionOwners.keys))
    }
  }

  private func browserEvent(_ state: inout State, _ method: String, _ params: [String: Any], data: Data) {
    switch method {
    case "Target.targetCreated", "Target.targetInfoChanged":
      targetInfoEvent(&state, params, data: data)
    case "Target.targetDestroyed", "Target.targetCrashed":
      targetGoneEvent(&state, params, destroyed: method == "Target.targetDestroyed", data: data)
    case "Target.attachedToTarget":
      attachedEvent(&state, params, data: data)
    case "Target.detachedFromTarget":
      guard let session = params["sessionId"] as? String,
        let owner = state.sessionOwners.removeValue(forKey: session)
      else { return }
      forgetSessions(&state, keeping: Set(state.sessionOwners.keys))
      state.clients[owner]?.rootSessions.remove(session)
      state.clients[owner]?.send(data)
    default:
      break
    }
  }

  private func targetInfoEvent(_ state: inout State, _ params: [String: Any], data: Data) {
    guard let info = params["targetInfo"] as? [String: Any],
      let target = info["targetId"] as? String, let json = Self.data(info)
    else { return }
    state.targets[target] = TargetInfo(
      openerID: info["openerId"] as? String, json: json, url: info["url"] as? String)
    for (id, client) in state.clients
    where client.discovering && allowed(state, target, client.scope) {
      state.clients[id]?.announced.insert(target)
      client.send(data)
    }
  }

  private func targetGoneEvent(
    _ state: inout State, _ params: [String: Any], destroyed: Bool, data: Data
  ) {
    guard let target = params["targetId"] as? String else { return }
    for (id, client) in state.clients where client.announced.contains(target) {
      if destroyed { state.clients[id]?.announced.remove(target) }
      client.send(data)
    }
    if destroyed { state.targets[target] = nil }
  }

  private func attachedEvent(_ state: inout State, _ params: [String: Any], data: Data) {
    guard let session = params["sessionId"] as? String,
      let target = (params["targetInfo"] as? [String: Any])?["targetId"] as? String
    else { return }
    if state.appAttaches.remove(target) != nil { return }
    guard let owner = state.pendingAttaches[target]?.first, let client = state.clients[owner]
    else {
      // Nobody asked for this attach; do not leave it open.
      internalCommand(&state, "Target.detachFromTarget", ["sessionId": session])
      return
    }
    state.pendingAttaches[target]?.removeFirst()
    state.sessionOwners[session] = owner
    state.sessionTargets[session] = target
    state.clients[owner]?.rootSessions.insert(session)
    client.send(data)
  }
}

/// Chromium's `--remote-debugging-pipe`: the host reads DevTools commands on its fd 3 and writes
/// replies and events on its fd 4, each message a JSON text ended by a NUL byte. Only the app
/// holds the other ends, so no other process can reach the browser through it.
nonisolated final class DevToolsPipe: Sendable {
  /// The descriptors to hand the host, keyed by their number there. Close them after the spawn.
  let childDescriptors: [Int32: Int32]

  private let commandsWrite: Int32
  private let repliesRead: Int32
  private let writes = DispatchQueue(label: "ai.omnigent.weblayer.devtools-pipe.write")
  private let state = Mutex(PipeState())

  private struct PipeState {
    var childEndsOpen = true
    var closed = false
    var started = false
  }

  /// Opens both pipes.
  /// - Throws: `.launchFailed` when the process is out of descriptors.
  init() throws(WebLayerError) {
    let commands = try Self.makePipe()
    let replies: (read: Int32, write: Int32)
    do {
      replies = try Self.makePipe()
    } catch {
      Darwin.close(commands.read)
      Darwin.close(commands.write)
      throw error
    }
    commandsWrite = commands.write
    repliesRead = replies.read
    childDescriptors = [3: commands.read, 4: replies.write]
    // A host that exited turns a write into EPIPE instead of a SIGPIPE that ends the app.
    _ = fcntl(commandsWrite, F_SETNOSIGPIPE, 1)
  }

  deinit {
    closeChildEnds()
    shutDown()
  }

  /// Closes the app's copies of the host's ends, once the host holds them.
  func closeChildEnds() {
    let open = state.withLock { state in
      defer { state.childEndsOpen = false }
      return state.childEndsOpen
    }
    guard open else { return }
    for descriptor in childDescriptors.values { Darwin.close(descriptor) }
  }

  /// Starts reading. `onMessage` gets each message, in order, on a private thread; `onClose`
  /// runs once when the host's end closes or reading fails.
  func start(
    onMessage: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable () -> Void
  ) {
    let first = state.withLock { state in
      defer { state.started = true }
      return !state.started && !state.closed
    }
    guard first else { return }
    let descriptor = repliesRead
    // The reader owns its descriptor: closing it under a blocked read could hand the number to
    // another file. It returns once the host's end closes.
    Thread.detachNewThread {
      Self.read(descriptor, onMessage: onMessage)
      Darwin.close(descriptor)
      onClose()
    }
  }

  /// Queues one message for the host.
  /// - Parameter message: A JSON text without the NUL terminator.
  func send(_ message: Data) {
    let descriptor = commandsWrite
    writes.async { [weak self] in
      guard let self, !state.withLock({ $0.closed }) else { return }
      var framed = message
      framed.append(0)
      if !Self.writeAll(framed, to: descriptor) {
        DevToolsGate.log.error("Writing to the DevTools pipe failed: errno \(errno)")
      }
    }
  }

  /// Closes the app's ends. The host sees its pipe close and Chromium shuts down, so this is
  /// only for a host that is gone.
  func shutDown() {
    let (wasOpen, reading) = state.withLock { state in
      defer { state.closed = true }
      return (!state.closed, state.started)
    }
    guard wasOpen else { return }
    writes.async { [commandsWrite] in Darwin.close(commandsWrite) }
    if !reading { Darwin.close(repliesRead) }
  }

  private static func makePipe() throws(WebLayerError) -> (read: Int32, write: Int32) {
    var descriptors: [Int32] = [-1, -1]
    guard unsafe pipe(&descriptors) == 0 else {
      throw .launchFailed("DevTools pipe: errno \(errno)")
    }
    // Close-on-exec in the app, so nothing else it spawns inherits them.
    for descriptor in descriptors { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
    return (descriptors[0], descriptors[1])
  }

  private static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
    var offset = 0
    while offset < data.count {
      let written = unsafe data.withUnsafeBytes { bytes in
        unsafe Darwin.write(
          descriptor, bytes.baseAddress?.advanced(by: offset), bytes.count - offset)
      }
      if written < 0 {
        if errno == EINTR { continue }
        return false
      }
      offset += written
    }
    return true
  }

  private static func read(_ descriptor: Int32, onMessage: @Sendable (Data) -> Void) {
    var pending = Data()
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
      let count = buffer.withUnsafeMutableBytes { bytes in
        unsafe Darwin.read(descriptor, bytes.baseAddress, bytes.count)
      }
      if count < 0, errno == EINTR { continue }
      guard count > 0 else { return }
      var start = 0
      for index in 0..<count where buffer[index] == 0 {
        pending.append(contentsOf: buffer[start..<index])
        onMessage(pending)
        pending = Data()
        start = index + 1
      }
      pending.append(contentsOf: buffer[start..<count])
    }
  }
}

/// Agents' DevTools access to one running host: Chromium's pipe, the multiplexer that shares it,
/// and the loopback gate in front. Lives as long as the host process.
nonisolated final class DevToolsBridge: Sendable {
  let pipe: DevToolsPipe
  let multiplexer: DevToolsMultiplexer
  let gate: DevToolsGate
  private let discovering = Mutex(false)

  init(pipe: DevToolsPipe, idleTimeout: Duration) {
    self.pipe = pipe
    let multiplexer = DevToolsMultiplexer { [weak pipe] message in pipe?.send(message) }
    self.multiplexer = multiplexer
    gate = DevToolsGate(multiplexer: multiplexer, idleTimeout: idleTimeout)
  }

  /// Reads the pipe; the gate shuts when the host's end closes.
  func startReading() {
    pipe.start(
      onMessage: { [multiplexer] message in multiplexer.upstreamMessage(message) },
      onClose: { [multiplexer, gate] in
        gate.shutDown()
        multiplexer.upstreamClosed()
      })
  }

  /// Opens the gate if needed and returns `scope`'s endpoint.
  func endpoint(scope: String) async throws(WebLayerError) -> AgentDevToolsEndpoint {
    let first = discovering.withLock { started in
      defer { started = true }
      return !started
    }
    if first { multiplexer.start() }
    return try await gate.endpoint(scope: scope)
  }

  func shutDown() {
    gate.shutDown()
    multiplexer.upstreamClosed()
    pipe.shutDown()
  }
}

/// Agent DevTools: a loopback endpoint the app opens only on request, behind per-scope secrets.
extension Session {
  /// The host's DevTools pipe when `configuration.agentDevTools` is on, with its switch added
  /// to `arguments`.
  func makeDevToolsPipe(arguments: inout [String]) throws(WebLayerError) -> DevToolsPipe? {
    guard configuration.agentDevTools else { return nil }
    let pipe = try DevToolsPipe()
    arguments.append("--owl-devtools-pipe")
    return pipe
  }

  /// Starts serving `pipe` once the host holds its ends.
  func adoptDevToolsPipe(_ pipe: DevToolsPipe?) {
    guard let pipe else { return }
    pipe.closeChildEnds()
    let bridge = DevToolsBridge(pipe: pipe, idleTimeout: configuration.agentDevToolsIdleTimeout)
    bridge.multiplexer.setAllowsExtensions(agentsMayUseExtensions)
    bridge.startReading()
    devTools = bridge
  }

  /// Opens the agent DevTools gate if needed and returns `scope`'s endpoint. The endpoint's path
  /// holds a secret: hand it only to `scope`'s owner and never log it.
  /// - Parameter scope: Whose tabs the connection may use, e.g. an Omnigent session id.
  /// - Returns: The endpoint.
  /// - Throws: `.notReady` before Chromium runs, `.devToolsFailed` when this session was started
  ///   without `agentDevTools` or no loopback port can be opened.
  public func agentDevToolsEndpoint(scope: String) async throws(WebLayerError)
    -> AgentDevToolsEndpoint
  {
    guard isReady else { throw .notReady }
    guard let devTools else {
      throw .devToolsFailed(method: "gate", message: "This browser runs without agent DevTools.")
    }
    return try await devTools.endpoint(scope: scope)
  }

  /// Sets the targets `scope`'s connections may use: its tabs' DevTools target ids.
  public func setAgentDevToolsScope(_ scope: String, targets: Set<String>) {
    devTools?.multiplexer.setScope(scope, targets: targets)
  }

  /// Lets `scope`'s connections use one more target, e.g. a tab just opened for its agent.
  public func addAgentDevToolsTarget(_ target: String, scope: String) {
    devTools?.multiplexer.addToScope(scope, target: target)
  }

  /// Closes the gate and its connections now, e.g. when the user turns agent browsing off.
  public func closeAgentDevToolsEndpoint() {
    devTools?.gate.close()
  }

  /// Whether the agent DevTools gate is listening.
  public var isAgentDevToolsListening: Bool {
    devTools?.gate.isListening ?? false
  }
}
