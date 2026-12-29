import CoreGraphics
public import Foundation
public import Observation
public import OmnigentCoreFFI

/// One Browser design tool request (Annotate, Draw) the outbox holds until it is sent.
nonisolated public struct DesignOutboxRequest: Identifiable, Hashable, Sendable {
  /// The tool that made it.
  public enum Tool: String, Hashable, Sendable, Codable { case annotate, draw }
  /// Where it stands.
  public enum Status: Hashable, Sendable {
    case waiting, sending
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
      (self.name, self.mediaType, self.data) = (name, mediaType, data)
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
      (self.tool, self.label, self.text, self.files) = (tool, label, text, files)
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
  let madeAt: Date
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
@Observable public final class DesignRequestOutbox {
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
  @ObservationIgnored private var drainTasks: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private var drainTokens: [String: UUID] = [:]
  /// An outbox over a connection's core, reading each session's turn from its open conversation.
  public convenience init(connection: ConnectionStore, storage: DesignOutboxStorage? = nil) {
    self.init(
      timing: .standard,
      isRunning: { [weak connection] in connection?.openConversation($0)?.isRunning ?? false },
      owner: { [weak connection] in
        connection?.connectedServer.map {
          DesignOutboxOwner(server: $0.baseUrl, account: $0.accountId)
        }
      }, storage: storage,
      deliver: { [weak connection] req in
        guard let core = connection?.core else {
          throw CoreError.InvalidState(message: "The server connection isn't ready.")
        }
        try await core.sendExternalMessage(
          sessionId: req.sessionID, text: req.text,
          files: req.files.map {
            ExternalAttachment(filename: $0.name, mediaType: $0.mediaType, data: $0.data)
          })
      })
    watchConnection(connection)
  }
  init(
    timing: Timing, isRunning: @escaping (String) -> Bool,
    owner: @escaping () -> DesignOutboxOwner?, storage: DesignOutboxStorage? = nil,
    now: @escaping () -> Date = Date.init,
    deliver: @escaping (DesignOutboxRequest) async throws -> Void
  ) {
    (self.timing, self.isRunning, self.owner) = (timing, isRunning, owner)
    (self.storage, self.now, self.deliver) = (storage, now, deliver)
  }
  isolated deinit {
    for task in drainTasks.values { task.cancel() }
    drainTasks.removeAll()
    drainTokens.removeAll()
  }
  private func watchConnection(_ connection: ConnectionStore) {
    withObservationTracking {
      _ = connection.connectedServer
    } onChange: { [weak self, weak connection] in
      Task { @MainActor [weak self, weak connection] in
        guard let self, let connection else { return }
        if connection.connectedServer != nil { self.drainWaiting() }
        self.watchConnection(connection)
      }
    }
  }
  /// The session's requests not yet sent.
  public func requests(in sessionID: String) -> [DesignOutboxRequest] {
    requests.filter { $0.sessionID == sessionID }
  }
  /// Hands a request to the outbox; it goes once its session is free.
  @discardableResult public func queue(
    _ message: DesignOutboxRequest.Message, to sessionID: String,
    outcome: @escaping (DesignOutboxOutcome) -> Void
  ) -> UUID {
    let req = DesignOutboxRequest(
      id: UUID(), sessionID: sessionID, tool: message.tool, label: message.label,
      text: message.text, files: message.files, madeAt: now(), status: .waiting, owner: owner())
    requests.append(req)
    outcomes[req.id] = outcome
    persisted(req.id)
    drain(sessionID)
    return req.id
  }
  private func requestIndex(_ id: UUID) -> Int? { requests.firstIndex { $0.id == id } }
  /// Sends a failed request again: the user's call, as one may have arrived.
  public func retry(_ id: UUID) {
    guard let idx = requestIndex(id), case .failed(_, true) = requests[idx].status else { return }
    requests[idx].status = .waiting
    persisted(id)
    drain(requests[idx].sessionID)
  }
  /// Drops a request that isn't on its way.
  public func remove(_ id: UUID) {
    guard let idx = requestIndex(id), requests[idx].status != .sending else { return }
    let sessionID = requests[idx].sessionID
    requests.remove(at: idx)
    outcomes[id] = nil
    persisted(id)
    if !hasWaitingRequest(in: sessionID), !hasSendingRequest(in: sessionID) {
      drainTokens[sessionID] = nil
      drainTasks.removeValue(forKey: sessionID)?.cancel()
    }
  }
  /// Resumes draining any sessions that still have waiting requests.
  public func drainWaiting() {
    guard owner() != nil else { return }
    for sessionID in Set(requests.filter { $0.status == .waiting }.map(\.sessionID)) {
      drain(sessionID)
    }
  }
  private func hasWaitingRequest(in sessionID: String) -> Bool {
    requests.contains { $0.sessionID == sessionID && $0.status == .waiting }
  }
  private func hasSendingRequest(in sessionID: String) -> Bool {
    requests.contains { $0.sessionID == sessionID && $0.status == .sending }
  }
  private func nextAction(for sessionID: String) -> DesignOutboxRequest? {
    while let idx = requests.firstIndex(where: { $0.sessionID == sessionID && $0.status == .waiting }) {
      guard let signedIn = owner() else { return nil }
      if let made = requests[idx].owner, made != signedIn {
        fail(requests[idx].id, Copy.accountChanged, canRetry: true)
        continue
      }
      requests[idx].owner = signedIn
      requests[idx].status = .sending
      persisted(requests[idx].id)
      return requests[idx]
    }
    return nil
  }
  private func finishAttempt(_ requestID: UUID, outcome: DesignOutboxAttempt) -> Bool {
    switch outcome {
    case .sent:
      requests.removeAll { $0.id == requestID }
      persisted(requestID)
      outcomes.removeValue(forKey: requestID)?(.sent)
      return true
    case .failed(let error):
      let failure = Self.failure(error)
      fail(requestID, failure.message, canRetry: failure.canRetry)
      return false
    case .stalled:
      fail(requestID, Copy.stalled, canRetry: true)
      return true
    }
  }
  private enum WaitStatus { case ready, keepWaiting, stop }
  private func drain(_ sessionID: String) {
    guard drainTasks[sessionID] == nil, hasWaitingRequest(in: sessionID), owner() != nil else { return }
    let (token, poll, turnStart) = (UUID(), timing.poll, timing.turnStart)
    drainTokens[sessionID] = token
    drainTasks[sessionID] = Task { [weak self] in
      defer {
        if let self, self.drainTokens[sessionID] == token {
          self.drainTokens[sessionID] = nil
          self.drainTasks[sessionID] = nil
        }
      }
      while !Task.isCancelled {
        let ready = await Self.wait(poll: poll) { [weak self] in
          guard let self, !Task.isCancelled else { return .stop }
          guard self.owner() != nil, self.hasWaitingRequest(in: sessionID) else { return .stop }
          return self.isRunning(sessionID) ? .keepWaiting : .ready
        }
        guard ready, !Task.isCancelled else { return }
        guard let next = self?.nextAction(for: sessionID) else { continue }
        guard let outcome = await self?.attempt(next) else { return }
        guard !Task.isCancelled, let shouldWaitForTurn = self?.finishAttempt(next.id, outcome: outcome) else {
          return
        }
        guard shouldWaitForTurn else { continue }
        guard self?.hasWaitingRequest(in: sessionID) == true else { return }
        _ = await Self.wait(poll: poll, atMost: turnStart) { [weak self] in
          guard let self, !Task.isCancelled else { return .stop }
          guard self.owner() != nil, self.hasWaitingRequest(in: sessionID) else { return .stop }
          return self.isRunning(sessionID) ? .ready : .keepWaiting
        }
      }
    }
  }
  private func fail(_ id: UUID, _ message: String, canRetry: Bool) {
    set(id, .failed(message, canRetry: canRetry))
    outcomes[id]?(.failed(message))
  }
  func set(_ id: UUID, _ status: DesignOutboxRequest.Status) {
    guard let idx = requestIndex(id) else { return }
    requests[idx].status = status
    requests[idx].isSlow = false
    persisted(id)
  }
  private static func wait(
    poll: Duration, atMost: Duration? = nil, check: @MainActor () -> WaitStatus
  ) async -> Bool {
    let clock = ContinuousClock()
    let deadline = atMost.map { clock.now + $0 }
    while true {
      switch check() {
      case .ready: return true
      case .stop: return false
      case .keepWaiting: break
      }
      if let deadline, clock.now >= deadline { return false }
      guard await sleepIfNotCancelled(for: poll) else { return false }
    }
  }
  static func failure(_ error: any Error) -> (message: String, canRetry: Bool) {
    let err = coreError(error)
    if case .Session(.messageDenied, _, _, _, _) = err { return (Copy.denied, false) }
    if err.isHostOffline { return (Copy.hostOffline, true) }
    if err.isDeliveryUncertain {
      return ("Couldn't tell whether this reached the agent (\(err.message)). \(Copy.look)", true)
    }
    return ("Couldn't send: \(err.message)", true)
  }
  func attempt(_ request: DesignOutboxRequest) async -> DesignOutboxAttempt {
    let (deliver, timing) = (deliver, timing)
    @MainActor final class Race {
      var pending: CheckedContinuation<DesignOutboxAttempt, Never>?
      var timers: [Task<Void, Never>] = []
      var delivery: Task<Void, Never>?
      var finished = false
      func start(_ cont: CheckedContinuation<DesignOutboxAttempt, Never>) {
        if finished { cont.resume(returning: .stalled) } else { pending = cont }
      }
      func finish(_ result: DesignOutboxAttempt) {
        guard !finished else { return }
        finished = true
        let cont = pending
        pending = nil
        for timer in timers { timer.cancel() }
        timers.removeAll()
        if case .stalled = result { delivery?.cancel() }
        cont?.resume(returning: result)
      }
      func cancel() {
        delivery?.cancel()
        finish(.stalled)
      }
    }
    let race = Race()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { cont in
        race.start(cont)
        guard !race.finished else { return }
        race.timers = [
          Task { [weak self] in
            if await sleepIfNotCancelled(for: timing.slow), let self,
              let idx = requestIndex(request.id), requests[idx].status == .sending
            {
              requests[idx].isSlow = true
            }
          }, Task { if await sleepIfNotCancelled(for: timing.stalled) { race.finish(.stalled) } },
        ]
        race.delivery = Task {
          do {
            try await deliver(request)
            race.finish(.sent)
          } catch { race.finish(.failed(error)) }
        }
      }
    } onCancel: {
      Task { @MainActor in race.cancel() }
    }
  }
  func persisted(_ id: UUID) {
    guard let storage else { return }
    if let idx = requestIndex(id) {
      let req = requests[idx]
      if let owner = req.owner { storage.save(req, owner: owner, holder: self) }
    } else {
      storage.delete(id)
    }
  }
  /// Brings back the signed-in account's requests kept from before the app last closed.
  public func restoreSaved() {
    guard let owner = owner() else { return }
    if let storage {
      let known = Set(requests.map(\.id))
      let restored = storage.adopt(owner: owner, holder: self).compactMap { saved in
        known.contains(saved.record.id) ? nil : Self.request(saved.record, files: saved.files)
      }
      if !restored.isEmpty {
        requests.insert(contentsOf: restored, at: 0)
        for req in restored { persisted(req.id) }
      }
    }
    drainWaiting()
  }
  private static func request(_ record: DesignOutboxRecord, files: [DesignOutboxRequest.File])
    -> DesignOutboxRequest
  {
    let status: DesignOutboxRequest.Status =
      switch record.status {
      case .waiting, .sending: .failed(Copy.restored, canRetry: true)
      case .failed: .failed(record.error ?? Copy.restored, canRetry: record.canRetry)
      }
    return DesignOutboxRequest(
      id: record.id, sessionID: record.sessionID, tool: record.tool, label: record.label,
      text: record.text, files: files, madeAt: record.savedAt, status: status, owner: record.owner)
  }
}
enum DesignOutboxAttempt {
  case sent
  case failed(any Error)
  case stalled
}
/// Who a design request belongs to: its server and the account signed in when it was made.
nonisolated public struct DesignOutboxOwner: Hashable, Sendable, Codable {
  /// The server's API root.
  public var server: String
  /// The account scope (server plus user), as the core names it.
  public var account: String
  /// Creates an owner.
  public init(server: String, account: String) { (self.server, self.account) = (server, account) }
}
/// The outbox's unsent design requests on disk (web `designOutboxStorage.ts`).
public final class DesignOutboxStorage {
  /// How old a saved request may be when a window restores: older ones, anyone's, go then.
  public static let lifetime: TimeInterval = 24 * 60 * 60
  /// The app's, under `Application Support/<bundle id>/design-outbox`.
  public static let shared: DesignOutboxStorage? = {
    do { return DesignOutboxStorage(folder: try URL.appSupportItem("design-outbox")) } catch {
      NSLog("Design requests are not kept across launches: %@", error.localizedDescription)
      return nil
    }
  }()
  /// The last failure to read or write, until the next success.
  public private(set) var lastError: String?
  private let (folder, now): (URL, () -> Date)
  private var records: [UUID: DesignOutboxRecord] = [:]
  private var isLoaded = false
  private var holders: [UUID: WeakHolder] = [:]
  private final class WeakHolder {
    weak var outbox: DesignRequestOutbox?
    init(_ outbox: DesignRequestOutbox) { self.outbox = outbox }
  }
  /// Storage in `folder`.
  public init(folder: URL, now: @escaping () -> Date = Date.init) {
    (self.folder, self.now) = (folder, now)
  }
  private var indexURL: URL { folder.appending(path: "index.json") }
  private func itemDir(_ id: UUID) -> URL { folder.appending(path: id.uuidString) }
  private func fileURL(_ id: UUID, _ idx: Int) -> URL { itemDir(id).appending(path: "\(idx)") }
  @discardableResult private func io<Value>(_ label: String, _ body: () throws -> Value) -> Value? {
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
        io(
          "A design request could not be saved",
          {
            try FileManager.default.createDirectory(
              at: itemDir(request.id), withIntermediateDirectories: true)
            for (idx, file) in request.files.enumerated() {
              try file.data.write(to: fileURL(request.id, idx), options: .atomic)
            }
            return ()
          }) != nil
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
  func adopt(owner: DesignOutboxOwner, holder: DesignRequestOutbox) -> [(
    record: DesignOutboxRecord, files: [DesignOutboxRequest.File]
  )] {
    var all = loaded()
    var adopted: [(record: DesignOutboxRecord, files: [DesignOutboxRequest.File])] = []
    let expired = now().addingTimeInterval(-Self.lifetime)
    for record in all.values.sorted(by: { $0.savedAt < $1.savedAt })
    where holders[record.id]?.outbox == nil {
      let drop =
        record.savedAt < expired || (record.owner.server == owner.server && record.owner != owner)
      if !drop, record.owner == owner,
        let files = io(
          "A saved design request could not be read",
          {
            try record.files.indices.map { idx in
              DesignOutboxRequest.File(
                name: record.files[idx].name, mediaType: record.files[idx].mediaType,
                data: try Data(contentsOf: fileURL(record.id, idx)))
            }
          })
      {
        adopted.append((record, files))
        holders[record.id] = WeakHolder(holder)
      } else if drop || record.owner == owner {
        all[record.id] = nil
        removeFiles(record.id)
      }
    }
    write(all)
    return adopted
  }
  private func loaded() -> [UUID: DesignOutboxRecord] {
    if isLoaded { return records }
    let read =
      FileManager.default.fileExists(atPath: indexURL.path())
      ? io("Saved design requests could not be read") {
        try JSONDecoder().decode([DesignOutboxRecord].self, from: Data(contentsOf: indexURL))
          .keyedFirst { ($0.id, $0) }
      } ?? [:] : [:]
    (records, isLoaded) = (read, true)
    return read
  }
  private func write(_ all: [UUID: DesignOutboxRecord]) {
    (records, isLoaded) = (all, true)
    io("Design requests could not be saved") {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try JSONEncoder().encode(all.values.sorted { $0.savedAt < $1.savedAt }).write(
        to: indexURL, options: .atomic)
      lastError = nil
    }
  }
  private func removeFiles(_ id: UUID) {
    let dir = itemDir(id)
    if FileManager.default.fileExists(atPath: dir.path()) {
      io("A design request's files could not be removed") {
        try FileManager.default.removeItem(at: dir)
      }
    }
  }
}
struct DesignOutboxRecord: Codable, Hashable {
  struct File: Codable, Hashable { var name, mediaType: String }
  enum Status: String, Codable { case waiting, sending, failed }
  var id: UUID
  var sessionID, label, text: String
  var owner: DesignOutboxOwner
  var tool: DesignOutboxRequest.Tool
  var files: [File]
  var status: Status
  var error: String?
  var canRetry: Bool
  var savedAt: Date
  init(_ request: DesignOutboxRequest, owner: DesignOutboxOwner, savedAt: Date) {
    (id, sessionID, self.owner, tool) = (request.id, request.sessionID, owner, request.tool)
    (label, text, self.savedAt) = (request.label, request.text, savedAt)
    files = request.files.map { File(name: $0.name, mediaType: $0.mediaType) }
    switch request.status {
    case .waiting: (status, error, canRetry) = (.waiting, nil, true)
    case .sending: (status, error, canRetry) = (.sending, nil, true)
    case .failed(let msg, let retry): (status, error, canRetry) = (.failed, msg, retry)
    }
  }
}
/// A chunk of a workspace video recording read by byte range.
nonisolated public struct WorkspaceVideoChunk: Hashable, Sendable {
  /// Raw video bytes starting at ``offset``.
  public var data: Data
  /// Byte offset of ``data`` within the video file.
  public var offset: UInt64
  /// Total video byte length when known.
  public var totalLength: UInt64?
  /// MIME content type accepted by AVFoundation.
  public var videoType: String?
  /// Creates a video chunk.
  public init(data: Data, offset: UInt64, totalLength: UInt64? = nil, videoType: String? = nil) {
    (self.data, self.offset, self.totalLength, self.videoType) = (
      data, offset, totalLength, videoType
    )
  }
}
/// Matches from a workspace path search for composer `@` mentions.
nonisolated public struct WorkspacePathSearchResult: Hashable, Sendable {
  /// Matching workspace entries.
  public var entries: [WorkspaceEntry]
  /// Whether results were truncated before covering the entire tree.
  public var truncated: Bool
  /// Creates a path search result.
  public init(entries: [WorkspaceEntry], truncated: Bool = false) {
    (self.entries, self.truncated) = (entries, truncated)
  }
}
/// One session environment's files for chat links, media previews, mentions, and overview stats.
@Observable public final class WorkspaceStore {
  /// The session.
  public let sessionID: String
  /// The environment, for example `default`.
  public let environmentID: String
  /// The environment, once ``loadEnvironment()`` read it.
  public internal(set) var environment: OmnigentCoreFFI.WorkspaceEnvironment?
  /// A successful detail without a root or a 404 confirms there is no workspace.
  public internal(set) var environmentIsAbsent = false
  @ObservationIgnored private var environmentRead: Task<Void, Never>?
  @ObservationIgnored private var checkedConnection: Int?
  /// The last failure outside a throwing call.
  public internal(set) var lastError: CoreError?
  @ObservationIgnored var ownerMayBrowse: () -> Bool = { false }
  @ObservationIgnored var sessionFolder: () -> String? = { nil }
  let core: ClientCore
  init(sessionID: String, environmentID: String, core: ClientCore) {
    (self.sessionID, self.environmentID, self.core) = (sessionID, environmentID, core)
  }
  /// Whether the viewer can request locations outside the working folder.
  public var canBrowseHost: Bool { ownerMayBrowse() }
  /// The session's working folder while its environment metadata loads.
  public var workingFolder: String? { environment?.root ?? sessionFolder() }
  private func browse(_ path: String) throws -> WorkspaceBrowseLocation {
    try core.workspaceBrowseLocation(
      sessionId: sessionID, environmentId: environmentID, path: path, allowHost: canBrowseHost)
  }
  /// One page of the directory `path`, in tree order.
  public func listDirectory(_ path: String, after cursor: String? = nil) async throws
    -> WorkspaceDirectoryPage
  { try await browse(path).list(after: cursor, limit: nil) }
  /// The whole file `path`, downloaded without the read cap.
  public func downloadBytes(_ path: String) async throws -> Data {
    try await browse(path).download(offset: nil, length: nil).bytes
  }
  /// `length` bytes of the video `path` from `offset`, with the type the player accepts it as.
  public func readVideo(_ path: String, offset: UInt64, length: UInt64) async throws
    -> WorkspaceVideoChunk
  {
    let part = try await browse(path).download(offset: offset, length: length)
    return WorkspaceVideoChunk(
      data: part.bytes, offset: part.offset, totalLength: part.totalLength,
      videoType: workspaceVideoType(contentType: part.contentType, path: path))
  }
  /// Files whose name or path contains `query`, anywhere in the environment.
  public func searchPaths(
    _ query: String, under folder: String = "", include: String = "", exclude: String = ""
  ) async throws -> WorkspacePathSearchResult {
    let res = try await browse(folder).search(
      query: query, include: splitWorkspaceGlobs(raw: include),
      exclude: splitWorkspaceGlobs(raw: exclude), limit: nil)
    return .init(entries: res.entries, truncated: res.truncated || res.hasMore)
  }
  /// The session's changed files, sorted by path, with totals.
  public func changes() async throws -> WorkspaceChanges {
    try await core.workspaceChanges(sessionId: sessionID, environmentId: environmentID)
  }
  /// Reads the environment, including its absolute root.
  public func loadEnvironment() async {
    if let environmentRead {
      await environmentRead.value
      return
    }
    let read = Task {
      defer { environmentRead = nil }
      checkedConnection = nil
      do {
        environment = try await core.workspaceEnvironment(
          sessionId: sessionID, environmentId: environmentID)
        (environmentIsAbsent, lastError) = (environment?.root == nil, nil)
      } catch {
        let failure = coreError(error)
        if case .Workspace(.unavailable, _, _) = failure {
          (environment, environmentIsAbsent) = (nil, true)
        }
        lastError = failure
      }
    }
    environmentRead = read
    await read.value
  }
  /// Checks the workspace once per connection generation.
  public func checkPanelEnvironment(reconnections: Int) async {
    guard checkedConnection != reconnections else { return }
    await loadEnvironment()
    if lastError == nil, !environmentIsAbsent { checkedConnection = reconnections }
  }
  /// Reads a chat image through the scope the session's server enforces.
  public func readChatImage(_ path: String) async throws -> Data {
    try await core.readChatImage(sessionId: sessionID, environmentId: environmentID, path: path)
  }
}
