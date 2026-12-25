public import Foundation
public import Observation
public import OmnigentCoreFFI
import OmnigentServices

extension CoreError {
  /// The core's user-facing text for this failure. It never carries a credential.
  public var message: String {
    if isRunnerUnavailable, !requiresSignIn {
      return "Can’t reach the session’s host. Check that the host is online and try again."
    }
    switch self {
    case .InvalidUrl(let message), .Decode(let message), .Watch(let message), .Sync(let message),
      .ConfigurationRead(let message), .RowOps(let message), .Settings(let message),
      .DeepLink(let message), .Notification(let message), .Entropy(let message),
      .Attachment(let message), .InvalidState(let message), .MessageCache(let message):
      return message
    case .Transport(_, let message): return "Could not reach the server: \(message)"
    case .HttpStatus(let status, let body):
      let snippet = body.trimmed.prefix(200)
      return snippet.isEmpty
        ? "Server responded with HTTP \(status)"
        : "Server responded with HTTP \(status): \(snippet)"
    case .Session(_, let message, _, _, _), .Auth(_, _, let message, _), .Oidc(_, _, let message),
      .Link(_, let message, _), .ManagedConfig(let message, _, _), .SecureStore(let message, _),
      .Workspace(_, let message, _), .Terminal(_, let message, _),
      .RemoteBrowser(_, let message, _):
      return message
    case .Databricks(let kind, let message, _):
      return message.isEmpty && kind == .cancelled ? "Sign-in was cancelled." : message
    }
  }
  /// Whether the user must sign in again.
  public var requiresSignIn: Bool {
    switch self {
    case .Session(_, _, _, let requiresSignIn, _), .Link(_, _, let requiresSignIn),
      .Workspace(_, _, let requiresSignIn), .Terminal(_, _, let requiresSignIn),
      .RemoteBrowser(_, _, let requiresSignIn), .Databricks(_, _, let requiresSignIn):
      return requiresSignIn
    case .Auth(_, let failure, _, _), .Oidc(_, let failure, _):
      return failure == .signInRequired || failure == .expired
    default: return false
    }
  }
  /// Whether this is a cancellation the user caused, which shows no message.
  public var isCancellation: Bool {
    switch self {
    case .Databricks(.cancelled, _, _), .Oidc(.cancelled, _, _): true
    default: false
    }
  }
  /// Whether the server refused a message because the session's host is offline.
  public var isHostOffline: Bool {
    if case .Session(.hostOffline, _, _, _, _) = self { true } else { false }
  }
  /// Whether the session's stream or snapshot answered 404.
  public var isSessionNotFound: Bool {
    switch self {
    case .Session(.sessionNotFound, _, _, _, _), .Link(.notFound, _, _): true
    default: false
    }
  }
  /// Whether a terminal or remote-browser read found the session's runner offline (HTTP 503).
  public var isRunnerUnavailable: Bool {
    switch self {
    case .Terminal(.runnerUnavailable, _, _), .RemoteBrowser(.runnerUnavailable, _, _): true
    default: false
    }
  }
  /// Whether a write may have landed; the user must review before sending again.
  public var isDeliveryUncertain: Bool {
    if case .Session(_, _, _, _, let uncertain) = self { uncertain } else { false }
  }
}
nonisolated func coreError(_ error: any Error) -> CoreError {
  (error as? CoreError) ?? .InvalidState(message: String(describing: error))
}
func mapCoreError<Value>(_ operation: () async throws -> Value) async throws(CoreError) -> Value {
  do { return try await operation() } catch { throw coreError(error) }
}
func coreResult<Value>(_ operation: () async throws -> Value) async -> Result<Value, CoreError> {
  do { return .success(try await operation()) } catch { return .failure(coreError(error)) }
}
func setIfChanged<Root: AnyObject, Value: Equatable>(
  on object: Root, _ keyPath: ReferenceWritableKeyPath<Root, Value>, to value: Value
) { if object[keyPath: keyPath] != value { object[keyPath: keyPath] = value } }
struct LoadOptions: OptionSet {
  let rawValue: Int
  static let keepExisting = Self(rawValue: 1 << 0)
  static let skipIfLoaded = Self(rawValue: 1 << 1)
  static let skipIfLoading = Self(rawValue: 1 << 2)
  static let keepOnError = Self(rawValue: 1 << 3)
  static let once: Self = [.skipIfLoaded, .skipIfLoading]
}
extension CreationLoad {
  /// Whether a read is in flight.
  public var isLoading: Bool { if case .loading = self { true } else { false } }
  /// The failure, when the load failed.
  public var error: CoreError? { if case .failed(let error) = self { error } else { nil } }
  var isLoaded: Bool { if case .loaded = self { true } else { false } }
  static func fetch(_ operation: () async throws -> Value) async -> Self {
    do { return .loaded(try await operation()) } catch { return .failed(coreError(error)) }
  }
  static func fetchOptional(_ operation: () async throws -> Value?) async -> Self? {
    do { return try await operation().map(Self.loaded) } catch { return .failed(coreError(error)) }
  }
}
private func shouldSkipLoad<Value>(_ current: CreationLoad<Value>?, _ options: LoadOptions) -> Bool
{
  (options.contains(.skipIfLoaded) && current?.isLoaded == true)
    || (options.contains(.skipIfLoading) && current?.isLoading == true)
}
func shouldWriteLoad<Value>(
  _ result: CreationLoad<Value>, over current: CreationLoad<Value>?, _ options: LoadOptions
) -> Bool {
  if options.contains(.keepOnError), !result.isLoaded, current?.isLoaded == true { return false }
  return current != result
}
func loadSlot<Root: AnyObject, Value>(
  on store: Root, _ keyPath: ReferenceWritableKeyPath<Root, CreationLoad<Value>>,
  options: LoadOptions = [], generation: ReferenceWritableKeyPath<Root, Int>? = nil,
  _ operation: () async throws -> Value
) async {
  let current = store[keyPath: keyPath]
  guard !shouldSkipLoad(current, options) else { return }
  let ticket: Int? = generation.map {
    store[keyPath: $0] += 1
    return store[keyPath: $0]
  }
  if !options.contains(.keepExisting) || !current.isLoaded { store[keyPath: keyPath] = .loading }
  let result = await CreationLoad.fetch(operation)
  if let generation, store[keyPath: generation] != ticket { return }
  if shouldWriteLoad(result, over: store[keyPath: keyPath], options) {
    store[keyPath: keyPath] = result
  }
}
@MainActor protocol CoreBackedStore: AnyObject { var core: ClientCore { get } }
extension CoreBackedStore {
  func loadSlot<Value>(
    _ keyPath: ReferenceWritableKeyPath<Self, CreationLoad<Value>>, options: LoadOptions = [],
    generation: ReferenceWritableKeyPath<Self, Int>? = nil,
    _ operation: (ClientCore) async throws -> Value
  ) async {
    await OmnigentStores.loadSlot(on: self, keyPath, options: options, generation: generation) {
      try await operation(core)
    }
  }
  func loadEntry<Key: Hashable, Value>(
    _ keyPath: ReferenceWritableKeyPath<Self, [Key: CreationLoad<Value>]>, for key: Key,
    options: LoadOptions = [], _ operation: (ClientCore) async throws -> Value
  ) async {
    let current = self[keyPath: keyPath][key]
    guard !shouldSkipLoad(current, options) else { return }
    if !options.contains(.keepExisting) || current?.isLoaded != true {
      self[keyPath: keyPath][key] = .loading
    }
    let result = await CreationLoad.fetch { try await operation(core) }
    if shouldWriteLoad(result, over: self[keyPath: keyPath][key], options) {
      self[keyPath: keyPath][key] = result
    }
  }
  @discardableResult func performSaving<Value>(
    busy: ReferenceWritableKeyPath<Self, Bool>, error: ReferenceWritableKeyPath<Self, CoreError?>,
    rejectIfBusy: Bool = false, _ operation: (ClientCore) async throws -> Value
  ) async -> Value? {
    if rejectIfBusy, self[keyPath: busy] { return nil }
    (self[keyPath: busy], self[keyPath: error]) = (true, nil)
    defer { self[keyPath: busy] = false }
    do { return try await operation(core) } catch let caught {
      self[keyPath: error] = coreError(caught)
      return nil
    }
  }
  @discardableResult func withBusy<Key: Hashable, Value>(
    _ busy: ReferenceWritableKeyPath<Self, Set<Key>>, key: Key,
    error: ReferenceWritableKeyPath<Self, CoreError?>? = nil,
    _ operation: (ClientCore) async throws -> Value
  ) async -> Value? {
    guard self[keyPath: busy].insert(key).inserted else { return nil }
    defer { self[keyPath: busy].remove(key) }
    do { return try await operation(core) } catch let caught {
      if let error { self[keyPath: error] = coreError(caught) }
      return nil
    }
  }
  @discardableResult func runCatching<Value>(
    error: ReferenceWritableKeyPath<Self, CoreError?>,
    _ operation: (ClientCore) async throws -> Value
  ) async -> Value? {
    do {
      let value = try await operation(core)
      if self[keyPath: error] != nil { self[keyPath: error] = nil }
      return value
    } catch let caught {
      self[keyPath: error] = coreError(caught)
      return nil
    }
  }
  func loadFirstPage<Page, Item: Sendable & Equatable>(
    _ slot: PagedSlot<Self, Item>, items: KeyPath<Page, [Item]>, cursor: KeyPath<Page, String?>,
    _ fetch: (ClientCore) async throws -> Page
  ) async {
    if self[keyPath: slot.items].value == nil { self[keyPath: slot.items] = .loading }
    do {
      let page = try await fetch(core)
      (self[keyPath: slot.items], self[keyPath: slot.cursor]) = (
        .loaded(page[keyPath: items]), page[keyPath: cursor]
      )
    } catch { self[keyPath: slot.items] = .failed(coreError(error)) }
  }
  func loadNextPage<Page, Item: Sendable & Equatable, ID: Hashable>(
    _ slot: PagedSlot<Self, Item>, id: (Item) -> ID, items: KeyPath<Page, [Item]>,
    cursor: KeyPath<Page, String?>, _ fetch: (ClientCore, String) async throws -> Page
  ) async {
    guard let token = self[keyPath: slot.cursor], !self[keyPath: slot.loading] else { return }
    self[keyPath: slot.loading] = true
    defer { self[keyPath: slot.loading] = false }
    do {
      let page = try await fetch(core, token)
      self[keyPath: slot.items] = .loaded(
        (self[keyPath: slot.items].value ?? []).appendingUnseen(page[keyPath: items], by: id))
      let next = page[keyPath: cursor]
      self[keyPath: slot.cursor] = next == token ? nil : next
    } catch { self[keyPath: slot.error] = coreError(error) }
  }
  func coreCall<Value>(_ operation: (ClientCore) async throws -> Value) async throws(CoreError)
    -> Value
  { try await mapCoreError { try await operation(core) } }
  func coreTry<Value>(_ operation: (ClientCore) async throws -> Value) async -> Result<
    Value, CoreError
  > { await coreResult { try await operation(core) } }
}
struct PagedSlot<Root: AnyObject, Item: Sendable & Equatable> {
  let items: ReferenceWritableKeyPath<Root, CreationLoad<[Item]>>
  let cursor: ReferenceWritableKeyPath<Root, String?>
  let loading: ReferenceWritableKeyPath<Root, Bool>
  let error: ReferenceWritableKeyPath<Root, CoreError?>
}
nonisolated func sleepUnlessCancelled(for duration: Duration) async {
  do { try await Task.sleep(for: duration) } catch {
    assert(error is CancellationError, "Task.sleep threw an unexpected error: \(error)")
  }
}
nonisolated func sleepIfNotCancelled(for duration: Duration) async -> Bool {
  await sleepUnlessCancelled(for: duration)
  return !Task.isCancelled
}
extension String {
  nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
  nonisolated static func skillsWarning(_ warnings: [String]) -> String? {
    warnings.isEmpty ? nil : "Some skills could not be read: \(warnings.joined(separator: "; "))"
  }
  nonisolated static func skillsUnavailable(_ error: any Error) -> String {
    "Skills are unavailable: \(coreError(error).message)"
  }
}
extension URL {
  static func appSupportItem(
    _ name: String, bundleIdentifier: String? = Bundle.main.bundleIdentifier
  ) throws -> URL {
    try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    ).appending(path: bundleIdentifier ?? "Omnigent").appending(path: name)
  }
}
extension UserDefaults {
  func decodeJSON<Value: Decodable>(_ type: Value.Type, forKey key: String) -> Value? {
    data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
  }
}
extension Set {
  nonisolated mutating func set(_ member: Element, present: Bool) {
    if present { insert(member) } else { remove(member) }
  }
  nonisolated mutating func set(_ members: some Sequence<Element>, present: Bool) {
    if present { formUnion(members) } else { subtract(members) }
  }
}
extension Array {
  nonisolated mutating func appendCapped(_ element: Element, limit: Int) {
    append(element)
    if count > limit { removeFirst(count - limit) }
  }
  func appendingUnseen<ID: Hashable>(_ incoming: [Element], by id: (Element) -> ID) -> [Element] {
    let known = Set(map(id))
    return self + incoming.filter { !known.contains(id($0)) }
  }
}
extension Sequence {
  func keyedFirst<Key: Hashable, Value>(_ pair: (Element) -> (Key, Value)) -> [Key: Value] {
    Dictionary(map(pair), uniquingKeysWith: { first, _ in first })
  }
}
extension ConnectionStore {
  /// A user-facing description of a failure.
  public static func describe(_ error: any Error) -> String { coreError(error).message }
}
/// One failure surfaced as state, with where it happened.
public struct CoreIssue: Identifiable, Equatable, Sendable {
  /// Unique within the process.
  public let id: Int
  /// Where it happened.
  public let scope: ErrorScope
  /// The failure.
  public let error: CoreError
}
extension HostConfig {
  /// This build's policy.
  public static var app: HostConfig { app(databricks: nil) }
  /// This build's policy, with the Databricks OAuth client read from the bundle.
  public static func app(databricks: DatabricksOAuthSettings?) -> HostConfig {
    #if DEBUG
      let policy = UrlPolicy.development
    #else
      let policy = UrlPolicy.release
    #endif
    #if os(macOS)
      let redirect: OidcRedirect = .loopback(path: "/oauth/callback")
    #else
      let redirect: OidcRedirect = .privateScheme(redirectUri: "ai.omnigent.ios:/oauth/callback")
    #endif
    return HostConfig(
      urlPolicy: policy, oidcRedirect: redirect, databricks: databricks,
      cacheDirectory: MessageCacheDirectory.prepared()?.path(percentEncoded: false),
      timezone: TimeZone.current.identifier)
  }
}
extension AuthMode {
  /// A short user-facing name for the sign-in mode.
  public var displayName: String {
    switch self {
    case .oidc: "OpenID Connect"
    case .accounts: "Accounts"
    case .header: "Header"
    case .custom: "Custom"
    case .unauthenticated: "None"
    case .unknown(let value): "Unknown (\(value))"
    }
  }
}
/// Whether the server can be reached: the one state every connection warning shows.
public enum ConnectionReachability: Equatable, Sendable {
  case online
  case reconnecting(reason: CoreError, failures: UInt32)
  case offline
  case unreachable(CoreError)
  /// Whether a warning is on screen.
  public var isDisrupted: Bool { self != .online }
}
enum ReachabilitySignal: Equatable {
  case reachable, unsettled
  case disrupted(ConnectionReachability)
}
struct ConnectionRecovery: Equatable {
  private(set) var server: String?
  private(set) var disruption: ConnectionReachability?
  var reachability: ConnectionReachability { disruption ?? .online }
  mutating func observe(server: String?, signal: ReachabilitySignal) -> Bool {
    let normalized = server.map(Self.normalized)
    if normalized != self.server { (self.server, disruption) = (normalized, nil) }
    guard normalized != nil else { return false }
    switch signal {
    case .reachable:
      guard disruption != nil else { return false }
      disruption = nil
      return true
    case .unsettled: return false
    case .disrupted(let reachability):
      disruption = reachability
      return false
    }
  }
  static func normalized(_ server: String) -> String {
    var trimmed = server.lowercased()
    for scheme in ["https://", "http://"] where trimmed.hasPrefix(scheme) {
      trimmed.removeFirst(scheme.count)
    }
    while trimmed.hasSuffix("/") { trimmed.removeLast() }
    return trimmed
  }
}
/// The connection's reachability, as every warning shows it.
@Observable public final class ConnectionHealth {
  /// How long "Reconnected" shows.
  public static let reconnectedNoticeDuration: Duration = .seconds(2)
  /// What the connection warnings show.
  public private(set) var reachability: ConnectionReachability = .online
  /// "Reconnected" shows: the connection came back after a disruption the user could see.
  public private(set) var showsReconnected = false
  /// How many times the connection came back; a read keyed on it runs again.
  public private(set) var reconnections = 0
  /// The disruption that lasted long enough to show in the window.
  public private(set) var visibleDisruption: ConnectionReachability?
  @ObservationIgnored var warningDelay: Duration = .seconds(4)
  @ObservationIgnored private var warningTask: Task<Void, Never>?
  @ObservationIgnored private var recovery = ConnectionRecovery()
  @ObservationIgnored var noticeDuration = ConnectionHealth.reconnectedNoticeDuration
  @ObservationIgnored private var noticeTask: Task<Void, Never>?
  /// Creates a health with nothing observed.
  public init() {}
  isolated deinit {
    warningTask?.cancel()
    noticeTask?.cancel()
  }
  func observe(server: String?, signal: ReachabilitySignal) -> Bool {
    let (before, recovered) = (recovery, recovery.observe(server: server, signal: signal))
    setIfChanged(on: self, \.reachability, to: recovery.reachability)
    let wasVisible = visibleDisruption != nil
    if before.server != recovery.server || !reachability.isDisrupted {
      warningTask?.cancel()
      (warningTask, visibleDisruption) = (nil, nil)
    }
    if reachability.isDisrupted {
      scheduleWarning()
      hideReconnected()
    } else if recovery.server != before.server {
      hideReconnected()
    }
    guard recovered else { return false }
    reconnections += 1
    if wasVisible { showReconnected() }
    return true
  }
  private func scheduleWarning() {
    if visibleDisruption != nil || warningDelay == .zero || reachability == .offline {
      visibleDisruption = reachability
    } else if warningTask == nil {
      warningTask = scheduleAfter(warningDelay) { store in
        if store.reachability.isDisrupted { store.visibleDisruption = store.reachability }
        store.warningTask = nil
      }
    }
  }
  private func showReconnected() {
    showsReconnected = true
    noticeTask?.cancel()
    noticeTask = scheduleAfter(noticeDuration) { $0.showsReconnected = false }
  }
  private func scheduleAfter(
    _ delay: Duration, _ action: @escaping @MainActor (ConnectionHealth) -> Void
  ) -> Task<Void, Never> {
    Task { [weak self] in
      guard await sleepIfNotCancelled(for: delay), let self else { return }
      action(self)
    }
  }
  private func hideReconnected() {
    noticeTask?.cancel()
    noticeTask = nil
    setIfChanged(on: self, \.showsReconnected, to: false)
  }
}
/// What a supervision notification is about. Each kind has its own toggle in Settings.
nonisolated public enum SupervisionKind: String, CaseIterable, Hashable, Sendable {
  case approval, question, completed, failed
}
/// A notification category: which actions the notification offers.
nonisolated public enum SupervisionCategory: String, CaseIterable, Hashable, Sendable {
  case approval = "omnigent.approval"
  case approvalWithReply = "omnigent.approval.reply"
  case question = "omnigent.question"
  case update = "omnigent.update"
  /// The actions, in the order they show.
  public var actions: [SupervisionAction] {
    switch self {
    case .approval: [.approve, .deny]
    case .approvalWithReply: [.approve, .deny, .reply]
    case .question: [.reply]
    case .update: []
    }
  }
  /// The category for `card`: what the notification can answer without opening the app.
  public static func of(_ card: DecisionCard) -> Self {
    switch card.kind {
    case .approval: card.acceptsFeedback ? .approvalWithReply : .approval
    case .choice: .question
    case .form(let fields): SupervisionReply.singleTextField(fields) == nil ? .update : .question
    case .externalPage, .unsupported: .update
    }
  }
}
/// A notification action button.
nonisolated public enum SupervisionAction: String, CaseIterable, Hashable, Sendable {
  case approve = "omnigent.approve"
  case deny = "omnigent.deny"
  case reply = "omnigent.reply"
}
/// What a supervision notification carries in `userInfo["omnigent"]`.
nonisolated public struct SupervisionPayload: Hashable, Sendable {
  /// The `userInfo` key.
  public static let userInfoKey = "omnigent"
  /// The only version this client reads.
  public static let version = 1
  static let maximumIdentifierLength = 256
  /// The canonical server URL the request belongs to.
  public var serverURL: String
  /// The session the decision is resolved through (it carries the card).
  public var sessionID: String
  /// The session a tap opens: the parent, for a sub-agent's request.
  public var openSessionID: String
  /// The pending decision, for an actionable notification.
  public var decisionID: String?
  /// What happened.
  public var kind: SupervisionKind
  /// Creates a payload.
  public init(
    serverURL: String, sessionID: String, openSessionID: String? = nil, decisionID: String?,
    kind: SupervisionKind
  ) {
    (self.serverURL, self.sessionID, self.openSessionID, self.decisionID, self.kind) = (
      serverURL, sessionID, openSessionID ?? sessionID, decisionID, kind
    )
  }
  /// The payload as strings, for the Mac's notification center.
  public var context: [String: String] {
    var context = [
      "server_url": serverURL, "session_id": sessionID, "open_session_id": openSessionID,
      "kind": kind.rawValue,
    ]
    context["decision_id"] = decisionID
    return context
  }
  /// The `userInfo` dictionary.
  public var userInfo: [String: any Sendable] {
    var payload: [String: any Sendable] = context
    payload["version"] = Self.version
    return [Self.userInfoKey: payload]
  }
  /// Reads ``context``.
  public init(context: [String: String]) throws(SupervisionError) {
    var payload: [String: Any] = context
    payload["version"] = Self.version
    try self.init(userInfo: [Self.userInfoKey: payload])
  }
  /// Reads a payload written by ``userInfo`` or sent by a server.
  public init(userInfo: [AnyHashable: Any]) throws(SupervisionError) {
    guard let payload = userInfo[Self.userInfoKey] as? [String: Any]
    else { throw .malformedPayload("no omnigent payload") }
    guard payload["version"] as? Int == Self.version
    else { throw .malformedPayload("unsupported version") }
    guard let serverURL = payload["server_url"] as? String, URL(string: serverURL) != nil
    else { throw .malformedPayload("no server_url") }
    guard let rawKind = payload["kind"] as? String, let kind = SupervisionKind(rawValue: rawKind)
    else { throw .malformedPayload("unknown kind") }
    let openSessionID: String? =
      if let raw = payload["open_session_id"] {
        try Self.identifier(raw, field: "open_session_id")
      } else { nil }
    let decisionID: String? =
      if let raw = payload["decision_id"] {
        try Self.identifier(raw, field: "decision_id")
      } else { nil }
    self.init(
      serverURL: serverURL,
      sessionID: try Self.identifier(payload["session_id"], field: "session_id"),
      openSessionID: openSessionID, decisionID: decisionID, kind: kind)
  }
  private static func identifier(_ value: Any?, field: String) throws(SupervisionError) -> String {
    guard let value = value as? String, !value.isEmpty, value.count <= maximumIdentifierLength,
      value.unicodeScalars.allSatisfy({
        $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_")
      })
    else { throw .malformedPayload("invalid \(field)") }
    return value
  }
}
/// What a supervision notification shows.
nonisolated public struct SupervisionContent: Hashable, Sendable {
  static let maximumTitleLength = 80
  /// Request identifier; a newer notification for the same request replaces the older one.
  public var identifier: String
  /// Groups a session's notifications (a sub-agent's go with its parent).
  public var threadIdentifier: String
  /// The session title.
  public var title: String
  /// A fixed line for the kind.
  public var body: String
  /// The actions offered.
  public var category: SupervisionCategory
  /// Routing identifiers.
  public var payload: SupervisionPayload
  /// The notification for one pending decision.
  public static func decision(
    _ card: DecisionCard, serverURL: String, sessionID: String, openSessionID: String,
    sessionTitle: String?
  ) -> Self {
    let category = SupervisionCategory.of(card)
    let kind: SupervisionKind = if case .approval = card.kind { .approval } else { .question }
    let body =
      switch category {
      case .approval, .approvalWithReply: "Waiting for your approval"
      case .question: "Has a question for you"
      case .update: "Needs your input in Omnigent"
      }
    return Self(
      identifier: "\(serverURL)/d/\(card.id)",
      threadIdentifier: thread(serverURL: serverURL, sessionID: openSessionID),
      title: title(sessionTitle), body: body, category: category,
      payload: SupervisionPayload(
        serverURL: serverURL, sessionID: sessionID, openSessionID: openSessionID,
        decisionID: card.id, kind: kind))
  }
  /// The notification for a turn that finished or failed.
  public static func turnEnded(
    _ kind: SupervisionKind, serverURL: String, sessionID: String, sessionTitle: String?
  ) -> Self {
    Self(
      identifier: "\(serverURL)/c/\(sessionID)/turn",
      threadIdentifier: thread(serverURL: serverURL, sessionID: sessionID),
      title: title(sessionTitle),
      body: kind == .failed ? "Stopped with an error" : "Finished and ready for you",
      category: .update,
      payload: SupervisionPayload(
        serverURL: serverURL, sessionID: sessionID, decisionID: nil, kind: kind))
  }
  /// Tells the user an action from a notification did not happen.
  public static func failure(
    _ error: SupervisionError, payload: SupervisionPayload, sessionTitle: String?
  ) -> Self {
    Self(
      identifier: "\(payload.serverURL)/c/\(payload.sessionID)/failure",
      threadIdentifier: thread(serverURL: payload.serverURL, sessionID: payload.openSessionID),
      title: title(sessionTitle), body: error.message, category: .update,
      payload: SupervisionPayload(
        serverURL: payload.serverURL, sessionID: payload.sessionID,
        openSessionID: payload.openSessionID, decisionID: nil, kind: payload.kind))
  }
  static func thread(serverURL: String, sessionID: String) -> String {
    "\(serverURL)/c/\(sessionID)"
  }
  static func title(_ sessionTitle: String?) -> String {
    let trimmed = sessionTitle?.trimmed ?? ""
    guard !trimmed.isEmpty else { return "Omnigent" }
    return trimmed.count > maximumTitleLength
      ? String(trimmed.prefix(maximumTitleLength - 1)) + "\u{2026}" : trimmed
  }
}
/// Why a notification action or a supervision notification failed.
nonisolated public enum SupervisionError: Error, Hashable, Sendable {
  case malformedPayload(String)
  case notConnected, requestGone, actionNotOffered, emptyReply, replyDoesNotMatch, needsApp,
    authenticationFailed
  case failed(String)
  /// For display in a follow-up notification. Never includes the request's text.
  public var message: String {
    switch self {
    case .malformedPayload: "This notification can't be answered. Open Omnigent instead."
    case .notConnected: "Not signed in to this server. Open Omnigent to answer."
    case .requestGone: "This request was already answered."
    case .actionNotOffered, .needsApp: "Open Omnigent to answer this request."
    case .emptyReply: "The reply was empty. Open Omnigent to answer."
    case .replyDoesNotMatch: "The reply didn't match an option. Open Omnigent to answer."
    case .authenticationFailed: "Not approved: authentication failed."
    case .failed(let message): "Couldn't answer: \(message)"
    }
  }
}
/// Turns a text reply into a decision answer.
nonisolated public enum SupervisionReply {
  /// The answer for `text` on `card`.
  public static func response(for card: DecisionCard, text: String) throws(SupervisionError)
    -> DecisionResponse
  {
    let reply = text.trimmed
    guard !reply.isEmpty else { throw .emptyReply }
    switch card.kind {
    case .approval:
      guard card.acceptsFeedback else { throw .actionNotOffered }
      return .declineWithFeedback(feedback: reply)
    case .choice(_, let options):
      if let option = options.first(where: {
        $0.compare(reply, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
      }) {
        return .answer(value: option)
      }
      if let number = Int(reply), options.indices.contains(number - 1) {
        return .answer(value: options[number - 1])
      }
      throw .replyDoesNotMatch
    case .form(let fields):
      guard let field = singleTextField(fields) else { throw .needsApp }
      return .form(values: [field.key: .text(value: reply)])
    case .externalPage, .unsupported: throw .needsApp
    }
  }
  static func singleTextField(_ fields: [FormField]) -> FormField? {
    guard fields.count == 1, let field = fields.first, field.kind == .text, !field.isSecret
    else { return nil }
    return field
  }
}
/// The core calls supervision needs: the decisions a session waits on now, and answering one.
public protocol SupervisionDecisionSource: AnyObject {
  var supervisedServerURL: String? { get }
  func pendingDecisions(sessionID: String) async throws(SupervisionError) -> [DecisionCard]
  func resolve(sessionID: String, decisionID: String, response: DecisionResponse)
    async throws(SupervisionError)
}
/// Runs a notification's Approve, Deny or Reply.
public enum SupervisionActionRouter {
  /// Performs `action` on the request `payload` names.
  @discardableResult public static func perform(
    _ action: SupervisionAction, text: String?, payload: SupervisionPayload,
    source: any SupervisionDecisionSource
  ) async throws(SupervisionError) -> DecisionResponse {
    guard let decisionID = payload.decisionID else { throw .actionNotOffered }
    guard let server = source.supervisedServerURL, ServerURLMatch.same(server, payload.serverURL)
    else { throw .notConnected }
    let cards = try await source.pendingDecisions(sessionID: payload.sessionID)
    guard let card = cards.first(where: { $0.id == decisionID && !$0.answered })
    else { throw .requestGone }
    guard SupervisionCategory.of(card).actions.contains(action) else { throw .actionNotOffered }
    let response = try response(for: action, card: card, text: text)
    try await source.resolve(
      sessionID: payload.sessionID, decisionID: decisionID, response: response)
    return response
  }
  static func response(for action: SupervisionAction, card: DecisionCard, text: String?)
    throws(SupervisionError) -> DecisionResponse
  {
    switch action {
    case .approve: .approve
    case .deny: .decline
    case .reply: try SupervisionReply.response(for: card, text: text ?? "")
    }
  }
}
nonisolated enum ServerURLMatch {
  static func same(_ lhs: String, _ rhs: String) -> Bool { normalized(lhs) == normalized(rhs) }
  private static func normalized(_ url: String) -> String {
    var value = url.lowercased()
    while value.hasSuffix("/") { value.removeLast() }
    return value
  }
}
/// Requests already notified, so the live path and the background poll each notify a request once.
nonisolated public struct SupervisionLedger: Hashable, Sendable {
  /// Most entries kept.
  public static let capacity = 512
  /// Entries, oldest first.
  public private(set) var entries: [String]
  /// Creates a ledger.
  public init(entries: [String] = []) { self.entries = Array(entries.suffix(Self.capacity)) }
  /// Records `content` and reports whether it is new.
  public mutating func admit(_ content: SupervisionContent) -> Bool {
    guard !entries.contains(content.identifier) else { return false }
    entries.appendCapped(content.identifier, limit: Self.capacity)
    return true
  }
  /// Forgets `content`, for example after a failed post, so a later pass tries again.
  public mutating func forget(_ content: SupervisionContent) {
    entries.removeAll { $0 == content.identifier }
  }
}
/// Which supervision notifications the user wants (Settings › Notifications on iPhone and iPad).
@Observable public final class SupervisionPreferences {
  static let prefix = "omnigent.supervision.notify."
  @ObservationIgnored private let defaults: UserDefaults
  private var enabled: [SupervisionKind: Bool]
  /// Reads the preferences. Every kind is on by default.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    enabled = Dictionary(
      uniqueKeysWithValues: SupervisionKind.allCases.map {
        ($0, defaults.object(forKey: Self.prefix + $0.rawValue) as? Bool ?? true)
      })
  }
  /// Whether `kind` notifies.
  public func isEnabled(_ kind: SupervisionKind) -> Bool { enabled[kind] ?? true }
  /// Turns `kind` on or off.
  public func set(_ kind: SupervisionKind, enabled isEnabled: Bool) {
    enabled[kind] = isEnabled
    defaults.set(isEnabled, forKey: Self.prefix + kind.rawValue)
  }
}
/// Builds the notifications for what needs the user on one server.
public enum SupervisionNotifier {
  /// One notification per request `sessionID` waits on, read fresh through the core.
  public static func decisions(
    in sessionID: String, openSessionID: String, sessionTitle: String?,
    source: any SupervisionDecisionSource, isEnabled: (SupervisionKind) -> Bool
  ) async throws(SupervisionError) -> [SupervisionContent] {
    guard let server = source.supervisedServerURL else { throw .notConnected }
    let cards = try await source.pendingDecisions(sessionID: sessionID)
    return cards.filter { !$0.answered }.map {
      SupervisionContent.decision(
        $0, serverURL: server, sessionID: sessionID, openSessionID: openSessionID,
        sessionTitle: sessionTitle)
    }.filter { isEnabled($0.payload.kind) }
  }
}
extension ConnectionStore: SupervisionDecisionSource {
  /// The canonical URL of the server.
  public var supervisedServerURL: String? { connectedServer?.baseUrl ?? discovery?.baseUrl }
  /// The decisions `sessionID` waits on now, through the core.
  public func pendingDecisions(sessionID: String) async throws(SupervisionError) -> [DecisionCard] {
    try await supervisionCall { try await $0.pendingDecisions(sessionId: sessionID) }
  }
  /// Answers `decisionID` through the core, which re-checks it first.
  public func resolve(sessionID: String, decisionID: String, response: DecisionResponse)
    async throws(SupervisionError)
  {
    try await supervisionCall {
      try await $0.resolveDecision(sessionId: sessionID, decisionId: decisionID, response: response)
    }
  }
  private func supervisionCall<Value>(_ body: (ClientCore) async throws -> Value)
    async throws(SupervisionError) -> Value
  {
    guard let core else { throw .notConnected }
    do { return try await body(core) } catch { throw Self.supervisionError(error) }
  }
  static func supervisionError(_ error: any Error) -> SupervisionError {
    let error = coreError(error)
    if error.requiresSignIn { return .notConnected }
    if case .Session(.notConnected, _, _, _, _) = error { return .notConnected }
    return .failed(error.message)
  }
}
