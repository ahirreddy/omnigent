public import Foundation
public import Observation
import OmnigentCoreFFI

/// One Browser design tool request (Annotate, Draw) the outbox holds until it is sent.
nonisolated public struct DesignOutboxRequest: Identifiable, Hashable, Sendable {
  /// The tool that made it.
  public enum Tool: String, Hashable, Sendable, Codable {
    case annotate
    case draw
  }

  /// Where it stands.
  public enum Status: Hashable, Sendable {
    case waiting
    case sending
    case failed(String, canRetry: Bool)
  }

  /// A file it carries.
  public struct File: Hashable, Sendable {
    /// The file name.
    public var name: String
    /// The media type.
    public var mediaType: String
    /// The bytes.
    public var data: Data

    /// Creates a file.
    public init(name: String, mediaType: String, data: Data) {
      self.name = name
      self.mediaType = mediaType
      self.data = data
    }
  }

  /// What a request sends, and its name for the list.
  public struct Message: Hashable, Sendable {
    /// The tool that made it.
    public var tool: Tool
    /// A one-line name for the list (`Annotate p "Hello"`).
    public var label: String
    /// The message.
    public var text: String
    /// Its files (its screenshot).
    public var files: [File]

    /// Creates a message.
    public init(tool: Tool, label: String, text: String, files: [File]) {
      self.tool = tool
      self.label = label
      self.text = text
      self.files = files
    }
  }

  /// Identity.
  public let id: UUID
  /// The session it goes to.
  public let sessionID: String
  /// The tool that made it.
  public let tool: Tool
  /// A one-line name for the list (`Annotate p "Hello"`).
  public let label: String
  /// The message.
  public let text: String
  /// The files it carries (its screenshot).
  public let files: [File]
  /// When it was made.
  public let madeAt: Date
  /// Where it stands.
  public internal(set) var status: Status
  /// Sending, and the server hasn't answered for a while.
  public internal(set) var isSlow = false
  /// The account signed in when it was made; `nil` until one is known.
  public internal(set) var owner: DesignOutboxOwner?
}

/// How a request ended, for the page that made it.
nonisolated public enum DesignOutboxOutcome: Hashable, Sendable {
  case sent
  case failed(String)
}

/// The Browser design tools' outbox (web `designOutbox.ts`).
@Observable
public final class DesignRequestOutbox {
  /// Wording the web's outbox uses.
  public enum Copy {
    /// The page's notice once a request is sent.
    public static let sent = "Sent to agent."
    /// A request a policy blocked.
    public static let denied = "A policy blocked this request, so it wasn't sent."
    /// A request refused because the session's host is offline.
    public static let hostOffline =
      "The session's host is offline, so this wasn't sent. Retry once it's back."
    /// What to do about a request that may have arrived.
    public static let look = "Look in the chat: if it isn't there, Retry sends it."
    /// A request kept from before the app last closed.
    public static let restored =
      "The app closed before this was confirmed sent, so it may have reached the agent. \(look)"
    /// A request another account would send.
    public static let accountChanged =
      "Another account is signed in now, so this wasn't sent. Sign back in as the account that made it to Retry, or Remove it."
    /// A send the server never answered.
    public static let stalled =
      "The server didn't answer, so this may have reached the agent. \(look)"
  }

  /// How long the outbox waits for the session.
  public struct Timing: Sendable {
    /// Between looks at whether the session is free.
    public var poll: Duration
    /// The longest a sent request waits for its turn to start before the next one goes.
    public var turnStart: Duration
    /// How long a send runs before the outbox says the server is slow.
    public var slow: Duration = .seconds(60)
    /// How long a send runs before the outbox stops waiting on it: it may still have arrived.
    public var stalled: Duration = .seconds(180)

    /// The web's timings.
    public static let standard = Self(poll: .milliseconds(250), turnStart: .seconds(15))
  }

  /// Every request not yet sent, oldest first.
  public private(set) var requests: [DesignOutboxRequest] = []

  @ObservationIgnored let deliver: (DesignOutboxRequest) async throws -> Void
  @ObservationIgnored private let isRunning: (String) -> Bool
  @ObservationIgnored let timing: Timing
  @ObservationIgnored let owner: () -> DesignOutboxOwner?
  @ObservationIgnored let storage: DesignOutboxStorage?
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private var outcomes: [UUID: (DesignOutboxOutcome) -> Void] = [:]
  @ObservationIgnored private var draining: Set<String> = []

  /// An outbox over a connection's core, reading each session's turn from its open conversation.
  public convenience init(connection: ConnectionStore, storage: DesignOutboxStorage? = nil) {
    self.init(
      timing: .standard,
      isRunning: { [weak connection] in connection?.openConversation($0)?.isRunning ?? false },
      owner: { [weak connection] in
        connection?.connectedServer.map {
          DesignOutboxOwner(server: $0.baseUrl, account: $0.accountId)
        }
      },
      storage: storage,
      deliver: { [weak connection] request in
        guard let core = connection?.core else {
          throw CoreError.InvalidState(message: "The server connection isn't ready.")
        }
        try await core.sendExternalMessage(
          sessionId: request.sessionID, text: request.text,
          files: request.files.map {
            ExternalAttachment(filename: $0.name, mediaType: $0.mediaType, data: $0.data)
          })
      })
  }

  init(
    timing: Timing, isRunning: @escaping (String) -> Bool,
    owner: @escaping () -> DesignOutboxOwner?, storage: DesignOutboxStorage? = nil,
    now: @escaping () -> Date = Date.init,
    deliver: @escaping (DesignOutboxRequest) async throws -> Void
  ) {
    self.timing = timing
    self.isRunning = isRunning
    self.owner = owner
    self.storage = storage
    self.now = now
    self.deliver = deliver
  }

  /// The session's requests not yet sent.
  public func requests(in sessionID: String) -> [DesignOutboxRequest] {
    requests.filter { $0.sessionID == sessionID }
  }

  /// Hands a request to the outbox; it goes once its session is free.
  @discardableResult
  public func queue(
    _ message: DesignOutboxRequest.Message, to sessionID: String,
    outcome: @escaping (DesignOutboxOutcome) -> Void
  ) -> UUID {
    let request = DesignOutboxRequest(
      id: UUID(), sessionID: sessionID, tool: message.tool, label: message.label,
      text: message.text, files: message.files, madeAt: now(), status: .waiting,
      owner: owner())
    requests.append(request)
    outcomes[request.id] = outcome
    persisted(request.id)
    drain(sessionID)
    return request.id
  }

  private func requestIndex(_ id: UUID) -> Int? { requests.firstIndex { $0.id == id } }

  /// Sends a failed request again: the user's call, as one may have arrived.
  public func retry(_ id: UUID) {
    guard let index = requestIndex(id), case .failed(_, true) = requests[index].status else {
      return
    }
    requests[index].status = .waiting
    persisted(id)
    drain(requests[index].sessionID)
  }

  /// Drops a request that isn't on its way.
  public func remove(_ id: UUID) {
    guard let index = requestIndex(id), requests[index].status != .sending else { return }
    requests.remove(at: index)
    outcomes[id] = nil
    persisted(id)
  }

  private func drain(_ sessionID: String) {
    guard !draining.contains(sessionID) else { return }
    draining.insert(sessionID)
    Task {
      await sendWaiting(in: sessionID)
      draining.remove(sessionID)
    }
  }

  private func sendWaiting(in sessionID: String) async {
    while let next = requests.first(where: { $0.sessionID == sessionID && $0.status == .waiting }) {
      guard await wait(until: { !self.isRunning(sessionID) && self.owner() != nil }) else {
        return
      }
      guard let index = requests.firstIndex(where: { $0.id == next.id && $0.status == .waiting }),
        let signedIn = owner()
      else { continue }
      if let made = requests[index].owner, made != signedIn {
        fail(next.id, Copy.accountChanged, canRetry: true)
        continue
      }
      requests[index].owner = signedIn
      requests[index].status = .sending
      persisted(next.id)
      switch await attempt(requests[index]) {
      case .sent:
        requests.removeAll { $0.id == next.id }
        persisted(next.id)
        outcomes.removeValue(forKey: next.id)?(.sent)
      case .failed(let error):
        let failure = Self.failure(error)
        fail(next.id, failure.message, canRetry: failure.canRetry)
        continue
      case .stalled:
        // Its post may still land: the next one waits as if this one was sent.
        fail(next.id, Copy.stalled, canRetry: true)
      }
      // Its turn starts and ends before the next one goes, so that one doesn't steer it.
      _ = await wait(until: { self.isRunning(sessionID) }, atMost: timing.turnStart)
    }
  }

  private func fail(_ id: UUID, _ message: String, canRetry: Bool) {
    set(id, .failed(message, canRetry: canRetry))
    outcomes[id]?(.failed(message))
  }

  func set(_ id: UUID, _ status: DesignOutboxRequest.Status) {
    guard let index = requestIndex(id) else { return }
    requests[index].status = status
    requests[index].isSlow = false
    persisted(id)
  }

  private func markSlow(_ id: UUID) {
    guard let index = requestIndex(id), requests[index].status == .sending else { return }
    requests[index].isSlow = true
  }

  private func insertRestored(_ restored: [DesignOutboxRequest]) {
    requests.insert(contentsOf: restored, at: 0)
  }

  private func wait(until condition: () -> Bool, atMost: Duration? = nil) async -> Bool {
    let clock = ContinuousClock()
    let deadline = atMost.map { clock.now + $0 }
    while !condition() {
      if let deadline, clock.now >= deadline { return false }
      guard await sleepIfNotCancelled(for: timing.poll) else { return false }
    }
    return true
  }

  static func failure(_ error: any Error) -> (message: String, canRetry: Bool) {
    let error = coreError(error)
    if case .Session(.messageDenied, _, _, _, _) = error { return (Copy.denied, false) }
    if error.isHostOffline { return (Copy.hostOffline, true) }
    if error.isDeliveryUncertain {
      return ("Couldn't tell whether this reached the agent (\(error.message)). \(Copy.look)", true)
    }
    return ("Couldn't send: \(error.message)", true)
  }
}

// MARK: - Saved

enum DesignOutboxAttempt {
  case sent
  case failed(any Error)
  case stalled
}

private final class DesignOutboxAttemptRace {
  var continuation: CheckedContinuation<DesignOutboxAttempt, Never>?
  var timers: [Task<Void, Never>] = []
  var delivery: Task<Void, Never>?

  func finish(_ result: DesignOutboxAttempt) {
    guard let continuation else { return }
    self.continuation = nil
    for timer in timers { timer.cancel() }
    if case .stalled = result { delivery?.cancel() }
    continuation.resume(returning: result)
  }
}

extension DesignRequestOutbox {
  func attempt(_ request: DesignOutboxRequest) async -> DesignOutboxAttempt {
    let race = DesignOutboxAttemptRace()
    let deliver = deliver
    let timing = timing
    return await withCheckedContinuation { continuation in
      race.continuation = continuation
      race.timers = [
        Task { [weak self] in
          guard await sleepIfNotCancelled(for: timing.slow) else { return }
          self?.markSlow(request.id)
        },
        Task {
          guard await sleepIfNotCancelled(for: timing.stalled) else { return }
          race.finish(.stalled)
        },
      ]
      race.delivery = Task {
        do {
          try await deliver(request)
          race.finish(.sent)
        } catch {
          race.finish(.failed(error))
        }
      }
    }
  }

  func persisted(_ id: UUID) {
    guard let storage else { return }
    guard let request = requests.first(where: { $0.id == id }) else {
      storage.delete(id)
      return
    }
    guard let owner = request.owner else { return }
    storage.save(request, owner: owner, holder: self)
  }

  /// Brings back the signed-in account's requests kept from before the app last closed.
  public func restoreSaved() {
    guard let storage, let owner = owner() else { return }
    let known = Set(requests.map(\.id))
    let restored = storage.adopt(owner: owner, holder: self).compactMap { saved in
      known.contains(saved.record.id) ? nil : Self.request(saved.record, files: saved.files)
    }
    guard !restored.isEmpty else { return }
    insertRestored(restored)
    for request in restored { persisted(request.id) }
  }

  private static func request(
    _ record: DesignOutboxRecord, files: [DesignOutboxRequest.File]
  ) -> DesignOutboxRequest {
    let status: DesignOutboxRequest.Status =
      switch record.status {
      case .waiting, .sending: .failed(Copy.restored, canRetry: true)
      case .failed: .failed(record.error ?? Copy.restored, canRetry: record.canRetry)
      }
    return DesignOutboxRequest(
      id: record.id, sessionID: record.sessionID, tool: record.tool, label: record.label,
      text: record.text, files: files, madeAt: record.savedAt, status: status,
      owner: record.owner)
  }
}

// MARK: - DesignOutboxStorage

/// Who a design request belongs to: its server and the account signed in when it was made.
nonisolated public struct DesignOutboxOwner: Hashable, Sendable, Codable {
  /// The server's API root.
  public var server: String
  /// The account scope (server plus user), as the core names it.
  public var account: String

  /// Creates an owner.
  public init(server: String, account: String) {
    self.server = server
    self.account = account
  }
}

/// The outbox's unsent design requests on disk (web `designOutboxStorage.ts`).
public final class DesignOutboxStorage {
  /// How old a saved request may be when a window restores: older ones, anyone's, go then.
  public static let lifetime: TimeInterval = 24 * 60 * 60

  /// The app's, under `Application Support/<bundle id>/design-outbox`.
  public static let shared: DesignOutboxStorage? = {
    do {
      let support = try FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      let folder = support.appending(path: Bundle.main.bundleIdentifier ?? "Omnigent")
      return DesignOutboxStorage(folder: folder.appending(path: "design-outbox"))
    } catch {
      NSLog("Design requests are not kept across launches: %@", error.localizedDescription)
      return nil
    }
  }()

  /// The last failure to read or write, until the next success.
  public private(set) var lastError: String?

  private let folder: URL
  private let now: () -> Date
  private var records: [UUID: DesignOutboxRecord] = [:]
  private var isLoaded = false
  private var holders: [UUID: WeakHolder] = [:]

  private final class WeakHolder {
    weak var outbox: DesignRequestOutbox?
    init(_ outbox: DesignRequestOutbox) { self.outbox = outbox }
  }

  /// Storage in `folder`.
  public init(folder: URL, now: @escaping () -> Date = Date.init) {
    self.folder = folder
    self.now = now
  }

  private var indexURL: URL { folder.appending(path: "index.json") }

  private func fileURL(_ id: UUID, _ index: Int) -> URL {
    folder.appending(path: id.uuidString).appending(path: "\(index)")
  }

  @discardableResult
  private func io<Value>(_ label: String, _ body: () throws -> Value) -> Value? {
    do { return try body() } catch {
      lastError = "\(label): \(error.localizedDescription)"
      return nil
    }
  }

  func save(_ request: DesignOutboxRequest, owner: DesignOutboxOwner, holder: DesignRequestOutbox) {
    var all = loaded()
    let savedAt = all[request.id]?.savedAt ?? request.madeAt
    if all[request.id] == nil {
      guard
        io("A design request could not be saved", {
          try FileManager.default.createDirectory(
            at: folder.appending(path: request.id.uuidString), withIntermediateDirectories: true)
          for (index, file) in request.files.enumerated() {
            try file.data.write(to: fileURL(request.id, index), options: .atomic)
          }
          return true
        }) == true
      else { return }
    }
    all[request.id] = DesignOutboxRecord(request, owner: owner, savedAt: savedAt)
    holders[request.id] = WeakHolder(holder)
    write(all)
  }

  func delete(_ id: UUID) {
    var all = loaded()
    holders[id] = nil
    guard all.removeValue(forKey: id) != nil else { return }
    removeFiles(id)
    write(all)
  }

  func adopt(owner: DesignOutboxOwner, holder: DesignRequestOutbox)
    -> [(record: DesignOutboxRecord, files: [DesignOutboxRequest.File])]
  {
    var all = loaded()
    let expired = now().addingTimeInterval(-Self.lifetime)
    var adopted: [(record: DesignOutboxRecord, files: [DesignOutboxRequest.File])] = []
    for record in all.values.sorted(by: { $0.savedAt < $1.savedAt }) {
      let held = holders[record.id]?.outbox
      let othersHere = record.owner.server == owner.server && record.owner != owner
      if held == nil, record.savedAt < expired || othersHere {
        all[record.id] = nil
        removeFiles(record.id)
        continue
      }
      guard record.owner == owner, held == nil else { continue }
      let files = io("A saved design request could not be read") {
        try record.files.indices.map { index in
          DesignOutboxRequest.File(
            name: record.files[index].name, mediaType: record.files[index].mediaType,
            data: try Data(contentsOf: fileURL(record.id, index)))
        }
      }
      if let files {
        adopted.append((record, files))
        holders[record.id] = WeakHolder(holder)
      } else {
        all[record.id] = nil
        removeFiles(record.id)
      }
    }
    write(all)
    return adopted
  }

  private func loaded() -> [UUID: DesignOutboxRecord] {
    if isLoaded { return records }
    var read: [UUID: DesignOutboxRecord] = [:]
    if FileManager.default.fileExists(atPath: indexURL.path()) {
      read =
        io("Saved design requests could not be read") {
          try JSONDecoder().decode([DesignOutboxRecord].self, from: Data(contentsOf: indexURL))
            .keyedFirst { ($0.id, $0) }
        } ?? [:]
    }
    records = read
    isLoaded = true
    return read
  }

  private func write(_ all: [UUID: DesignOutboxRecord]) {
    records = all
    isLoaded = true
    io("Design requests could not be saved") {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let list = all.values.sorted { $0.savedAt < $1.savedAt }
      try JSONEncoder().encode(list).write(to: indexURL, options: .atomic)
      lastError = nil
    }
  }

  private func removeFiles(_ id: UUID) {
    let requestFolder = folder.appending(path: id.uuidString)
    guard FileManager.default.fileExists(atPath: requestFolder.path()) else { return }
    io("A design request's files could not be removed") {
      try FileManager.default.removeItem(at: requestFolder)
    }
  }
}

struct DesignOutboxRecord: Codable, Hashable {
  struct File: Codable, Hashable {
    var name: String
    var mediaType: String
  }

  enum Status: String, Codable {
    case waiting
    case sending
    case failed
  }

  var id: UUID
  var sessionID: String
  var owner: DesignOutboxOwner
  var tool: DesignOutboxRequest.Tool
  var label: String
  var text: String
  var files: [File]
  var status: Status
  var error: String?
  var canRetry: Bool
  var savedAt: Date

  init(_ request: DesignOutboxRequest, owner: DesignOutboxOwner, savedAt: Date) {
    id = request.id
    sessionID = request.sessionID
    self.owner = owner
    tool = request.tool
    label = request.label
    text = request.text
    files = request.files.map { File(name: $0.name, mediaType: $0.mediaType) }
    switch request.status {
    case .waiting: (status, error, canRetry) = (.waiting, nil, true)
    case .sending: (status, error, canRetry) = (.sending, nil, true)
    case .failed(let message, let retry): (status, error, canRetry) = (.failed, message, retry)
    }
    self.savedAt = savedAt
  }
}
