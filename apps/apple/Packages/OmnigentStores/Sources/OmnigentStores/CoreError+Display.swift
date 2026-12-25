import Foundation
public import OmnigentCoreFFI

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
      self[keyPath: slot.items] = .loaded(page[keyPath: items])
      self[keyPath: slot.cursor] = page[keyPath: cursor]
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
  func coreCall<Value>(
    _ operation: (ClientCore) async throws -> Value
  ) async throws(CoreError) -> Value { try await mapCoreError { try await operation(core) } }
  func coreTry<Value>(
    _ operation: (ClientCore) async throws -> Value
  ) async -> Result<Value, CoreError> { await coreResult { try await operation(core) } }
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
