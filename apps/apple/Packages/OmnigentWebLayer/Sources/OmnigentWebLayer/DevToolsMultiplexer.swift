internal import Darwin
internal import Foundation
internal import Synchronization
internal import os

nonisolated final class DevToolsMultiplexer: Sendable {
  typealias ClientID = UInt64
  struct Client: Sendable {
    let scope: String
    let send: @Sendable (Data) -> Void
    let close: @Sendable () -> Void
    var discovering = false
    var announced: Set<String> = []
    var rootSessions: Set<String> = []
  }
  struct Pending: Sendable {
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
    var allowsExtensions = false
    var sessionTargets: [String: String] = [:]
    var knownContexts: [String: Set<Int>] = [:]
    var knownUniqueContexts: Set<String> = []
    var appAttaches: Set<String> = []
  }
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
  private static let refusedDomains: Set<String> = [
    "Autofill", "Extensions", "PWA", "Tethering", "WebAuthn"]
  static let refusedMethods: Set<String> = [
    "Browser.close", "Browser.crash", "Browser.crashGpuProcess", "Browser.grantPermissions",
    "Browser.resetPermissions", "Browser.setDownloadBehavior", "Browser.setPermission",
    "Network.clearBrowserCache", "Network.clearBrowserCookies", "Network.deleteCookies",
    "Network.getAllCookies", "Network.setCookie", "Network.setCookies",
    "Page.setDownloadBehavior", "Storage.clearCookies", "Storage.clearDataForOrigin",
    "Storage.clearDataForStorageKey", "Storage.getCookies", "Storage.setCookies",
    "Target.attachToBrowserTarget", "Target.createBrowserContext",
    "Target.disposeBrowserContext", "Target.exposeDevToolsProtocol", "Target.openDevTools",
    "Target.sendMessageToTarget", "Target.setRemoteLocations"]
  private static let worldEvents: Set<String> = [
    "Runtime.executionContextCreated", "Runtime.executionContextsCleared",
    "Runtime.executionContextDestroyed"]
  private let sendUpstream: @Sendable (Data) -> Void
  let state = Mutex(State())
  private let appWaiters = Mutex<[Int: CheckedContinuation<Data, any Error>]>([:])
  init(sendUpstream: @escaping @Sendable (Data) -> Void) { self.sendUpstream = sendUpstream }
  func start() {
    state.withLock { internalCommand(&$0, "Target.setDiscoverTargets", ["discover": true]) }
  }
  var clientCount: Int { state.withLock { $0.clients.count } }
  func setAllowsExtensions(_ allowed: Bool) { state.withLock { $0.allowsExtensions = allowed } }
  var allowsExtensions: Bool { state.withLock { $0.allowsExtensions } }
  func addClient(scope: String, send: @escaping @Sendable (Data) -> Void,
    close: @escaping @Sendable () -> Void) -> ClientID {
    state.withLock { state in
      let id = state.nextClientID
      state.nextClientID += 1
      state.clients[id] = Client(scope: scope, send: send, close: close)
      return id
    }
  }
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
  func setScope(_ scope: String, targets: Set<String>) {
    state.withLock { state in
      state.scopes[scope] = targets
      announceAllowed(&state, scope: scope)
    }
  }
  func addToScope(_ scope: String, target: String) {
    state.withLock { state in
      state.scopes[scope, default: []].insert(target)
      announceAllowed(&state, scope: scope)
    }
  }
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
      let request = Request(client: id, id: requestID, method: method,
        params: message["params"] as? [String: Any] ?? [:], session: session, message: message)
      let refusal = session == nil ? browserRequest(&state, request) : sessionRequest(&state, request)
      if let refusal { Self.reply(client, requestID, session, error: refusal) }
    }
  }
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
        } else { browserEvent(&state, method, params, data: data) }
      }
    }
  }
  func upstreamClosed() {
    let clients = state.withLock { state in
      defer {
        let allows = state.allowsExtensions
        state = State()
        state.allowsExtensions = allows
      }
      return Array(state.clients.values)
    }
    for client in clients { client.close() }
    let waiters = appWaiters.withLock { waiters in
      defer { waiters = [:] }
      return Array(waiters.values)
    }
    for waiter in waiters { waiter.resume(throwing: AppRequestError.browserGone) }
  }
  static func isRefused(_ method: String) -> Bool {
    refusedMethods.contains(method) || refusedDomains.contains(String(method.prefix { $0 != "." }))
  }
  private func browserRequest(_ state: inout State, _ request: Request) -> String? {
    guard let client = state.clients[request.client] else { return nil }
    switch request.method {
    case "Target.setDiscoverTargets":
      var updated = client
      updated.discovering = request.params["discover"] as? Bool == true
      if !updated.discovering { updated.announced = [] }
      state.clients[request.client] = updated
      Self.reply(updated, request.id, nil, result: [:])
      if updated.discovering { announceAllowed(&state, scope: updated.scope) }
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
    case "Browser.getVersion", "Target.getBrowserContexts": forward(&state, request)
    default: return "\(request.method) is not available through this Mac's browser gate."
    }
    return nil
  }
  private func sessionRequest(_ state: inout State, _ request: Request) -> String? {
    guard let client = state.clients[request.client], let session = request.session else { return nil }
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
  private func checkPageTargetMethod(_ state: State, _ request: Request, _ scope: String) -> String? {
    let domain = request.method.prefix { $0 != "." }
    guard domain == "Target" || domain == "Browser" else { return nil }
    switch request.method {
    case "Target.setAutoAttach", "Browser.getVersion": return nil
    case "Target.attachToTarget": return checkAttach(state, request.params, scope)
    case "Target.detachFromTarget", "Target.getTargetInfo":
      return checkTargetParams(state, request, scope)
    default: return "\(request.method) is not available on a page through this Mac's browser gate."
    }
  }
  private func checkAttach(_ state: State, _ params: [String: Any], _ scope: String) -> String? {
    guard let target = params["targetId"] as? String, allowed(state, target, scope) else {
      return Self.outOfScope
    }
    return params["flatten"] as? Bool == true ? nil : "Only flatten mode attach is supported."
  }
  private func checkTargetParams(_ state: State, _ request: Request, _ scope: String) -> String? {
    if let target = request.params["targetId"] as? String, !allowed(state, target, scope) {
      return Self.outOfScope
    }
    if let session = request.params["sessionId"] as? String,
      state.sessionOwners[session] != request.client
    { return "No session with given id: \(session)" }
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
  private func announceAllowed(_ state: inout State, scope: String) {
    for (id, client) in state.clients where client.scope == scope && client.discovering {
      for target in state.targets.keys.sorted()
      where !client.announced.contains(target) && allowed(state, target, scope) {
        guard let info = state.targets[target], let event = Self.data([
            "method": "Target.targetCreated", "params": ["targetInfo": Self.object(info.json)]])
        else { continue }
        state.clients[id]?.announced.insert(target)
        client.send(event)
      }
    }
  }
  static func reply(_ client: Client, _ requestID: Int, _ session: String?, result: [String: Any]) {
    sendReply(client, requestID, session, key: "result", value: result)
  }
  static func reply(_ client: Client, _ requestID: Int, _ session: String?, error: String) {
    sendReply(client, requestID, session, key: "error", value: ["code": -32_000, "message": error])
  }
  private static func sendReply(
    _ client: Client, _ requestID: Int, _ session: String?, key: String, value: [String: Any]) {
    var message: [String: Any] = ["id": requestID, key: value]
    if let session { message["sessionId"] = session }
    if let encoded = Self.data(message) { client.send(encoded) }
  }
  static func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
  }
  static func data(_ object: [String: Any]) -> Data? {
    try? JSONSerialization.data(withJSONObject: object)
  }
  private static func requestData(id: Int, method: String, params: [String: Any], session: String?
  ) -> Data? {
    var message: [String: Any] = ["id": id, "method": method, "params": params]
    if let session { message["sessionId"] = session }
    return Self.data(message)
  }
  private func internalCommand(
    _ state: inout State, _ method: String, _ params: [String: Any], session: String? = nil) {
    let upstreamID = state.nextUpstreamID
    state.nextUpstreamID += 1
    guard let data = Self.requestData(id: upstreamID, method: method, params: params, session: session)
    else { return }
    state.pending[upstreamID] = Pending(client: nil, originalID: 0, attachTarget: nil)
    sendUpstream(data)
  }
  func appRequest(_ method: String, _ params: [String: Any] = [:], session: String? = nil,
    timeout: Duration = .seconds(10)) async throws -> [String: Any] {
    let id = state.withLock { state in
      defer { state.nextUpstreamID += 1 }
      return state.nextUpstreamID
    }
    guard let data = Self.requestData(id: id, method: method, params: params, session: session)
    else { throw AppRequestError.malformedReply }
    let attachTarget = method == "Target.attachToTarget" ? params["targetId"] as? String : nil
    let reply: Data = try await withCheckedThrowingContinuation { continuation in
      appWaiters.withLock { $0[id] = continuation }
      state.withLock { state in
        state.pending[id] = Pending(client: nil, originalID: 0, attachTarget: nil, method: method)
        if let attachTarget { state.appAttaches.insert(attachTarget) }
      }
      sendUpstream(data)
      Task { [weak self] in
        guard (try? await Task.sleep(for: timeout)) != nil else { return }
        self?.expireAppRequest(id)
      }
    }
    return Self.object(reply)
  }
  private func expireAppRequest(_ id: Int) {
    guard let waiter = appWaiters.withLock({ $0.removeValue(forKey: id) }) else { return }
    state.withLock { _ = $0.pending.removeValue(forKey: id) }
    waiter.resume(throwing: AppRequestError.timedOut)
  }
  private static func isExtensionURL(_ url: String?) -> Bool {
    url?.lowercased().hasPrefix("chrome-extension:") == true
  }
  private func extensionRefusal(_ state: State, _ request: Request) -> String? {
    guard !state.allowsExtensions, let session = request.session else { return nil }
    if let target = state.sessionTargets[session],
      Self.isExtensionURL(state.targets[target]?.url), request.method != "Target.detachFromTarget"
    { return "This page belongs to a browser extension; agents may not use it." }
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
    { return "That execution context is not one of this page's worlds." }
    return nil
  }
  private func withholdsExtensionEvent(
    _ state: inout State, _ method: String, _ params: [String: Any], session: String) -> Bool {
    if Self.worldEvents.contains(method) { return noteWorld(&state, method, params, session: session) }
    if method == "Target.attachedToTarget" {
      let info = params["targetInfo"] as? [String: Any] ?? [:]
      guard let child = params["sessionId"] as? String else { return false }
      if let target = info["targetId"] as? String { state.sessionTargets[child] = target }
      guard !state.allowsExtensions, Self.isExtensionURL(info["url"] as? String) else { return false }
      state.sessionTargets[child] = nil
      internalCommand(&state, "Target.detachFromTarget", ["sessionId": child], session: session)
      return true
    }
    guard !state.allowsExtensions else { return false }
    if let target = state.sessionTargets[session], Self.isExtensionURL(state.targets[target]?.url) {
      return method != "Target.detachedFromTarget"
    }
    let details = params["exceptionDetails"] as? [String: Any]
    if let context = params["executionContextId"] as? Int ?? details?["executionContextId"] as? Int {
      return !(state.knownContexts[session] ?? []).contains(context)
    }
    return false
  }
  private func noteWorld(
    _ state: inout State, _ method: String, _ params: [String: Any], session: String) -> Bool {
    switch method {
    case "Runtime.executionContextCreated":
      let context = params["context"] as? [String: Any] ?? [:]
      if Self.isExtensionURL(context["origin"] as? String) { return !state.allowsExtensions }
      if let id = context["id"] as? Int { state.knownContexts[session, default: []].insert(id) }
      if let unique = context["uniqueId"] as? String { state.knownUniqueContexts.insert(unique) }
      return false
    case "Runtime.executionContextsCleared":
      state.knownContexts[session] = []
      return false
    default:
      guard let id = params["executionContextId"] as? Int,
        state.knownContexts[session]?.remove(id) == nil else { return false }
      return !state.allowsExtensions
    }
  }
  private func forgetSessions(_ state: inout State, keeping live: Set<String>) {
    state.sessionTargets = state.sessionTargets.filter { live.contains($0.key) }
    state.knownContexts = state.knownContexts.filter { live.contains($0.key) }
  }
  func response(_ state: inout State, _ id: Int, _ message: inout [String: Any]) {
    guard let pending = state.pending.removeValue(forKey: id) else { return }
    if let waiter = appWaiters.withLock({ $0.removeValue(forKey: id) }) {
      if let data = Self.data(message) { waiter.resume(returning: data) } else {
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
      let session = (message["result"] as? [String: Any])?["sessionId"] as? String
      if let session, state.clients[clientID] != nil {
        (state.sessionOwners[session], state.sessionTargets[session]) = (clientID, target)
        state.clients[clientID]?.rootSessions.insert(session)
      } else if let index = state.pendingAttaches[target]?.firstIndex(of: clientID) {
        state.pendingAttaches[target]?.remove(at: index)
      }
    }
    if pending.method == "Page.createIsolatedWorld", let session = pending.session,
      let context = (message["result"] as? [String: Any])?["executionContextId"] as? Int
    { state.knownContexts[session, default: []].insert(context) }
    guard let client = state.clients[clientID] else { return }
    message["id"] = pending.originalID
    if let data = Self.data(message) { client.send(data) }
  }
  private func sessionEvent(
    _ state: inout State, _ method: String, _ params: [String: Any], session: String, data: Data) {
    guard let owner = state.sessionOwners[session], let client = state.clients[owner] else { return }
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
      guard let info = params["targetInfo"] as? [String: Any],
        let target = info["targetId"] as? String, let json = Self.data(info) else { return }
      state.targets[target] = TargetInfo(
        openerID: info["openerId"] as? String, json: json, url: info["url"] as? String)
      for (id, client) in state.clients where client.discovering && allowed(state, target, client.scope) {
        state.clients[id]?.announced.insert(target)
        client.send(data)
      }
    case "Target.targetDestroyed", "Target.targetCrashed":
      guard let target = params["targetId"] as? String else { return }
      let destroyed = method == "Target.targetDestroyed"
      for (id, client) in state.clients where client.announced.contains(target) {
        if destroyed { state.clients[id]?.announced.remove(target) }
        client.send(data)
      }
      if destroyed { state.targets[target] = nil }
    case "Target.attachedToTarget":
      guard let session = params["sessionId"] as? String,
        let target = (params["targetInfo"] as? [String: Any])?["targetId"] as? String
      else { return }
      if state.appAttaches.remove(target) != nil { return }
      guard let owner = state.pendingAttaches[target]?.first, let client = state.clients[owner] else {
        internalCommand(&state, "Target.detachFromTarget", ["sessionId": session])
        return
      }
      state.pendingAttaches[target]?.removeFirst()
      (state.sessionOwners[session], state.sessionTargets[session]) = (owner, target)
      state.clients[owner]?.rootSessions.insert(session)
      client.send(data)
    case "Target.detachedFromTarget":
      guard let session = params["sessionId"] as? String,
        let owner = state.sessionOwners.removeValue(forKey: session) else { return }
      forgetSessions(&state, keeping: Set(state.sessionOwners.keys))
      state.clients[owner]?.rootSessions.remove(session)
      state.clients[owner]?.send(data)
    default: break
    }
  }
}
nonisolated enum AppRequestError: Error, Equatable {
  case browserGone
  case malformedReply
  case timedOut
}
nonisolated final class DevToolsPipe: Sendable {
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
  init() throws(WebLayerError) {
    let commands = try Self.makePipe()
    let replies: (read: Int32, write: Int32)
    do { replies = try Self.makePipe() } catch {
      Darwin.close(commands.read)
      Darwin.close(commands.write)
      throw error
    }
    (commandsWrite, repliesRead, childDescriptors) = (
      commands.write, replies.read, [3: commands.read, 4: replies.write])
    _ = fcntl(commandsWrite, F_SETNOSIGPIPE, 1)
  }
  deinit {
    closeChildEnds()
    shutDown()
  }
  func closeChildEnds() {
    let open = state.withLock { state in
      defer { state.childEndsOpen = false }
      return state.childEndsOpen
    }
    if open { for descriptor in childDescriptors.values { Darwin.close(descriptor) } }
  }
  func start(onMessage: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable () -> Void
  ) {
    let first = state.withLock { state in
      defer { state.started = true }
      return !state.started && !state.closed
    }
    guard first else { return }
    let descriptor = repliesRead
    Thread.detachNewThread {
      Self.read(descriptor, onMessage: onMessage)
      Darwin.close(descriptor)
      onClose()
    }
  }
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
nonisolated final class DevToolsBridge: Sendable {
  let pipe: DevToolsPipe
  let multiplexer: DevToolsMultiplexer
  let gate: DevToolsGate
  private let discovering = Mutex(false)
  init(pipe: DevToolsPipe, idleTimeout: Duration) {
    self.pipe = pipe
    let multiplexer = DevToolsMultiplexer { [weak pipe] in pipe?.send($0) }
    self.multiplexer = multiplexer
    gate = DevToolsGate(multiplexer: multiplexer, idleTimeout: idleTimeout)
  }
  func startReading() {
    pipe.start(onMessage: { [multiplexer] in multiplexer.upstreamMessage($0) },
      onClose: { [multiplexer, gate] in
        gate.shutDown()
        multiplexer.upstreamClosed()
      })
  }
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
extension Session {
  func makeDevToolsPipe(arguments: inout [String]) throws(WebLayerError) -> DevToolsPipe? {
    guard configuration.agentDevTools else { return nil }
    let pipe = try DevToolsPipe()
    arguments.append("--owl-devtools-pipe")
    return pipe
  }
  func adoptDevToolsPipe(_ pipe: DevToolsPipe?) {
    guard let pipe else { return }
    pipe.closeChildEnds()
    let bridge = DevToolsBridge(pipe: pipe, idleTimeout: configuration.agentDevToolsIdleTimeout)
    bridge.multiplexer.setAllowsExtensions(agentsMayUseExtensions)
    bridge.startReading()
    devTools = bridge
  }
  /// Opens the agent DevTools gate if needed and returns `scope`'s secret endpoint.
  public func agentDevToolsEndpoint(scope: String) async throws(WebLayerError)
    -> AgentDevToolsEndpoint {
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
  public func closeAgentDevToolsEndpoint() { devTools?.gate.close() }
  /// Whether the agent DevTools gate is listening.
  public var isAgentDevToolsListening: Bool { devTools?.gate.isListening ?? false }
}
