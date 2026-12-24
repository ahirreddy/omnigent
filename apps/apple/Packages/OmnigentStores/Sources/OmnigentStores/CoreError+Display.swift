import Foundation
public import OmnigentCoreFFI

extension CoreError {
  /// The core's user-facing text for this failure. It never carries a credential.
  public var message: String {
    if isRunnerUnavailable, !requiresSignIn {
      return "Can’t reach the session’s host. Check that the host is online and try again."
    }
    switch self {
    case .InvalidUrl(let message), .Decode(let message), .Watch(let message),
      .Sync(let message), .ConfigurationRead(let message), .RowOps(let message),
      .Settings(let message), .DeepLink(let message), .Notification(let message),
      .Entropy(let message), .Attachment(let message), .InvalidState(let message),
      .MessageCache(let message):
      return message
    case .Transport(_, let message):
      return "Could not reach the server: \(message)"
    case .HttpStatus(let status, let body):
      let snippet = body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)
      return snippet.isEmpty
        ? "Server responded with HTTP \(status)"
        : "Server responded with HTTP \(status): \(snippet)"
    case .Session(_, let message, _, _, _), .Auth(_, _, let message, _),
      .Oidc(_, _, let message), .Link(_, let message, _),
      .ManagedConfig(let message, _, _), .SecureStore(let message, _),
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
    default:
      return false
    }
  }

  /// Whether this is a cancellation the user caused, which shows no message.
  public var isCancellation: Bool {
    if case .Databricks(.cancelled, _, _) = self { return true }
    if case .Oidc(.cancelled, _, _) = self { return true }
    return false
  }

  /// Whether the server refused a message because the session's host is offline; nothing was
  /// recorded, so it can be sent again once the host is back.
  public var isHostOffline: Bool {
    if case .Session(let kind, _, _, _, _) = self { return kind == .hostOffline }
    return false
  }

  /// Whether the session's stream or snapshot answered 404: the session may no longer exist,
  /// though a proxy also answers 404 while its backend restarts.
  public var isSessionNotFound: Bool {
    switch self {
    case .Session(let kind, _, _, _, _): kind == .sessionNotFound
    case .Link(let kind, _, _): kind == .notFound
    default: false
    }
  }

  /// Whether a terminal or remote-browser read found the session's runner offline (HTTP 503
  /// `runner_unavailable`): the runner sleeps until the next message relaunches it.
  public var isRunnerUnavailable: Bool {
    switch self {
    case .Terminal(let kind, _, _): kind == .runnerUnavailable
    case .RemoteBrowser(let kind, _, _): kind == .runnerUnavailable
    default: false
    }
  }

  /// Whether a write may have landed; the user must review before sending again.
  public var isDeliveryUncertain: Bool {
    if case .Session(_, _, _, _, let deliveryUncertain) = self { return deliveryUncertain }
    return false
  }
}

/// Converts anything a core call throws into a ``CoreError``, keeping unexpected errors visible.
func coreError(_ error: any Error) -> CoreError {
  if let error = error as? CoreError { return error }
  return .InvalidState(message: String(describing: error))
}

/// Runs an async core call, mapping any thrown error to ``CoreError``.
func mapCoreError<Value>(_ operation: () async throws -> Value) async throws(CoreError) -> Value {
  do {
    return try await operation()
  } catch {
    throw coreError(error)
  }
}

/// Runs an async core call and returns its typed ``Result``.
func coreResult<Value>(_ operation: () async throws -> Value) async -> Result<Value, CoreError> {
  do {
    return .success(try await operation())
  } catch {
    return .failure(coreError(error))
  }
}

/// Options controlling how ``loadSlot(on:_:options:_:)`` and ``loadEntry(on:_:for:options:_:)``
/// handle existing state before fetching.
struct LoadOptions: OptionSet {
  let rawValue: Int
  /// Keeps a previously loaded value visible instead of showing `.loading` on reload.
  static let keepExisting = Self(rawValue: 1 << 0)
  /// Returns without fetching when already `.loaded`.
  static let skipIfLoaded = Self(rawValue: 1 << 1)
  /// Returns without fetching when already `.loading`.
  static let skipIfLoading = Self(rawValue: 1 << 2)
  /// Skips both `.loading` and `.loaded` states (load once, retrying failures).
  static let once: Self = [.skipIfLoaded, .skipIfLoading]
}

extension CreationLoad {
  var isLoaded: Bool {
    if case .loaded = self { return true }
    return false
  }

  static func fetch(_ operation: () async throws -> Value) async -> Self {
    do {
      return .loaded(try await operation())
    } catch {
      return .failed(coreError(error))
    }
  }
}

func loadSlot<Root: AnyObject, Value>(
  on store: Root,
  _ keyPath: ReferenceWritableKeyPath<Root, CreationLoad<Value>>,
  options: LoadOptions = [],
  _ operation: () async throws -> Value
) async {
  let current = store[keyPath: keyPath]
  if options.contains(.skipIfLoaded), current.isLoaded { return }
  if options.contains(.skipIfLoading), current.isLoading { return }
  if !options.contains(.keepExisting) || !current.isLoaded { store[keyPath: keyPath] = .loading }
  let result = await CreationLoad.fetch(operation)
  store[keyPath: keyPath] = result
}

func loadEntry<Root: AnyObject, Key: Hashable, Value>(
  on store: Root,
  _ keyPath: ReferenceWritableKeyPath<Root, [Key: CreationLoad<Value>]>,
  for key: Key,
  options: LoadOptions = [],
  _ operation: () async throws -> Value
) async {
  let current = store[keyPath: keyPath][key]
  if options.contains(.skipIfLoaded), current?.isLoaded == true { return }
  if options.contains(.skipIfLoading), current?.isLoading == true { return }
  if !options.contains(.keepExisting) || current?.isLoaded != true {
    store[keyPath: keyPath][key] = .loading
  }
  let result = await CreationLoad.fetch(operation)
  store[keyPath: keyPath][key] = result
}

extension ConnectionStore {
  /// A user-facing description of a failure.
  public static func describe(_ error: any Error) -> String {
    coreError(error).message
  }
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
