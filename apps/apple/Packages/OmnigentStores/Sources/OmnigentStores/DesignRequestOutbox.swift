import CoreGraphics
public import Foundation
public import Observation
public import OmnigentCoreFFI
public import OmnigentWorkspaceUI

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
      }, storage: storage,
      deliver: { [weak connection] request in
        guard let core = connection?.core
        else { throw CoreError.InvalidState(message: "The server connection isn't ready.") }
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
    (self.timing, self.isRunning, self.owner) = (timing, isRunning, owner)
    (self.storage, self.now, self.deliver) = (storage, now, deliver)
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
    let request = DesignOutboxRequest(
      id: UUID(), sessionID: sessionID, tool: message.tool, label: message.label,
      text: message.text, files: message.files, madeAt: now(), status: .waiting, owner: owner())
    requests.append(request)
    outcomes[request.id] = outcome
    persisted(request.id)
    drain(sessionID)
    return request.id
  }
  private func requestIndex(_ id: UUID) -> Int? { requests.firstIndex { $0.id == id } }
  /// Sends a failed request again: the user's call, as one may have arrived.
  public func retry(_ id: UUID) {
    guard let index = requestIndex(id), case .failed(_, true) = requests[index].status
    else { return }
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
    guard draining.insert(sessionID).inserted else { return }
    Task {
      await sendWaiting(in: sessionID)
      draining.remove(sessionID)
    }
  }
  private func sendWaiting(in sessionID: String) async {
    while let next = requests.first(where: { $0.sessionID == sessionID && $0.status == .waiting }) {
      guard await wait(until: { !self.isRunning(sessionID) && self.owner() != nil }) else { return }
      guard let index = requests.firstIndex(where: { $0.id == next.id && $0.status == .waiting }),
        let signedIn = owner()
      else { continue }
      if let made = requests[index].owner, made != signedIn {
        fail(next.id, Copy.accountChanged, canRetry: true)
        continue
      }
      (requests[index].owner, requests[index].status) = (signedIn, .sending)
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
      case .stalled: fail(next.id, Copy.stalled, canRetry: true)
      }
      // Wait for this turn to start so the next request does not steer it.
      _ = await wait(until: { self.isRunning(sessionID) }, atMost: timing.turnStart)
    }
  }
  private func fail(_ id: UUID, _ message: String, canRetry: Bool) {
    set(id, .failed(message, canRetry: canRetry))
    outcomes[id]?(.failed(message))
  }
  func set(_ id: UUID, _ status: DesignOutboxRequest.Status) {
    guard let index = requestIndex(id) else { return }
    (requests[index].status, requests[index].isSlow) = (status, false)
    persisted(id)
  }
  private func markSlow(_ id: UUID) {
    if let index = requestIndex(id), requests[index].status == .sending {
      requests[index].isSlow = true
    }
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
  func attempt(_ request: DesignOutboxRequest) async -> DesignOutboxAttempt {
    let race = DesignOutboxAttemptRace()
    let (deliver, timing) = (deliver, timing)
    return await withCheckedContinuation { continuation in
      race.continuation = continuation
      race.timers = [
        Task { [weak self] in
          if await sleepIfNotCancelled(for: timing.slow) { self?.markSlow(request.id) }
        },
        Task {
          if await sleepIfNotCancelled(for: timing.stalled) { race.finish(.stalled) }
        },
      ]
      race.delivery = Task {
        do {
          try await deliver(request)
          race.finish(.sent)
        } catch { race.finish(.failed(error)) }
      }
    }
  }
  func persisted(_ id: UUID) {
    guard let storage else { return }
    guard let request = requests.first(where: { $0.id == id }) else {
      storage.delete(id)
      return
    }
    if let owner = request.owner { storage.save(request, owner: owner, holder: self) }
  }
  /// Brings back the signed-in account's requests kept from before the app last closed.
  public func restoreSaved() {
    guard let storage, let owner = owner() else { return }
    let known = Set(requests.map(\.id))
    let restored = storage.adopt(owner: owner, holder: self).compactMap { saved in
      known.contains(saved.record.id) ? nil : Self.request(saved.record, files: saved.files)
    }
    guard !restored.isEmpty else { return }
    requests.insert(contentsOf: restored, at: 0)
    for request in restored { persisted(request.id) }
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
    (self.folder, self.now) = (folder, now)
  }
  private var indexURL: URL { folder.appending(path: "index.json") }
  private func fileURL(_ id: UUID, _ index: Int) -> URL {
    folder.appending(path: id.uuidString).appending(path: "\(index)")
  }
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
              at: folder.appending(path: request.id.uuidString), withIntermediateDirectories: true)
            for (index, file) in request.files.enumerated() {
              try file.data.write(to: fileURL(request.id, index), options: .atomic)
            }
            return true
          }) == true
      else { return }
    }
    (all[request.id], holders[request.id]) = (
      DesignOutboxRecord(request, owner: owner, savedAt: savedAt), WeakHolder(holder)
    )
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
    let read: [UUID: DesignOutboxRecord] =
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
    let requestFolder = folder.appending(path: id.uuidString)
    if FileManager.default.fileExists(atPath: requestFolder.path()) {
      io("A design request's files could not be removed") {
        try FileManager.default.removeItem(at: requestFolder)
      }
    }
  }
}
struct DesignOutboxRecord: Codable, Hashable {
  struct File: Codable, Hashable {
    var name: String
    var mediaType: String
  }
  enum Status: String, Codable { case waiting, sending, failed }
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
    (id, sessionID, self.owner, tool) = (request.id, request.sessionID, owner, request.tool)
    (label, text, self.savedAt) = (request.label, request.text, savedAt)
    files = request.files.map { File(name: $0.name, mediaType: $0.mediaType) }
    switch request.status {
    case .waiting: (status, error, canRetry) = (.waiting, nil, true)
    case .sending: (status, error, canRetry) = (.sending, nil, true)
    case .failed(let message, let retry): (status, error, canRetry) = (.failed, message, retry)
    }
  }
}
/// One session environment's files for the workspace views, backed by the core.
@Observable public final class WorkspaceStore: WorkspaceDataSource {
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
  /// Bumped when the server invalidated the changed files: views showing them should reload.
  public private(set) var changesRevision = 0
  /// The changed files the core re-read on the last invalidation.
  public private(set) var lastChangedFiles: ChangedFilesUpdate?
  /// The last failure outside a data-source call (environment read, absolute location).
  public internal(set) var lastError: CoreError?
  /// The signed-in user, who may edit and delete their own comments.
  @ObservationIgnored public var viewerID: () -> String? = { nil }
  var comparisonServer: String?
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
  /// Resolves a missing working folder when the Files panel opens.
  public func prepareFolderNavigation() async {
    if workingFolder?.hasPrefix("/") != true { await loadEnvironment() }
  }
  private func browse(_ path: String) throws -> WorkspaceBrowseLocation {
    try core.workspaceBrowseLocation(
      sessionId: sessionID, environmentId: environmentID, path: path, allowHost: canBrowseHost)
  }
  func changedFilesInvalidated(environmentID: String, update: ChangedFilesUpdate) {
    guard environmentID == self.environmentID else { return }
    (lastChangedFiles, changesRevision) = (update, changesRevision + 1)
  }
  /// One page of the directory `path`, in tree order.
  public func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure)
    -> OmnigentWorkspaceUI.DirectoryPage
  {
    try await call { try await browse(path).list(after: cursor, limit: nil) }
  }
  /// The file `path` and its preview.
  public func readFile(_ path: String) async throws(WorkspaceFailure)
    -> OmnigentWorkspaceUI.WorkspaceFile
  {
    await WorkspaceMapping.file(try await call { try await browse(path).file() })
  }
  /// Where text selected in an HTML file's preview is in its source, as the core matches it.
  public func htmlSourceRange(of selected: String, occurrence: Int, in html: String) -> Range<
    UInt64
  >? {
    OmnigentCoreFFI.htmlSourceRange(
      source: html, selected: selected, occurrence: UInt64(clamping: max(0, occurrence))
    ).map { $0.startIndex..<max($0.startIndex, $0.endIndex) }
  }
  /// The file `path`'s bytes as the server returned them, binary files included.
  public func fileContents(_ path: String) async throws(WorkspaceFailure)
    -> OmnigentWorkspaceUI.WorkspaceFileContents
  {
    let file = try await call { try await browse(path).bytes() }
    return .init(path: file.path, data: file.bytes, truncated: file.truncated)
  }
  /// The whole file `path`, downloaded without the read cap.
  public func download(_ path: String) async throws(WorkspaceFailure)
    -> OmnigentWorkspaceUI.WorkspaceFileContents
  {
    let file = try await call { try await browse(path).download(offset: nil, length: nil) }
    return .init(path: file.path, data: file.bytes)
  }
  /// `length` bytes of the video `path` from `offset`, with the type the player accepts it as.
  public func readVideo(_ path: String, offset: UInt64, length: UInt64)
    async throws(WorkspaceFailure) -> WorkspaceVideoChunk
  {
    let part = try await call { try await browse(path).download(offset: offset, length: length) }
    return WorkspaceVideoChunk(
      data: part.bytes, offset: part.offset, totalLength: part.totalLength,
      videoType: workspaceVideoType(contentType: part.contentType, path: path))
  }
  /// The chapters of the recording `path`, from its `.chapters.vtt` file; none without one.
  public func videoChapters(_ path: String) async -> VideoChapters {
    let chaptersPath = videoChaptersPath(path: path)
    guard let file = try? await browse(chaptersPath).file(), case .text(let text) = file.preview,
      !text.clipped, !text.serverTruncated
    else { return .none }
    let chapters = parseVideoChapters(text: text.text).map {
      OmnigentWorkspaceUI.VideoChapter(time: $0.time, end: $0.end, title: $0.title)
    }
    return VideoChapters(file: chapters.isEmpty ? nil : chaptersPath, chapters: chapters)
  }
  /// Files whose name or path contains `query`, anywhere in the environment.
  public func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
    async throws(WorkspaceFailure) -> OmnigentWorkspaceUI.PathSearchResult
  {
    let result = try await call {
      try await browse(folder).search(
        query: query, include: splitWorkspaceGlobs(raw: include),
        exclude: splitWorkspaceGlobs(raw: exclude), limit: nil)
    }
    return .init(entries: result.entries, truncated: result.truncated || result.hasMore)
  }
  /// Lines whose text matches `query`, grouped by file.
  public func searchContent(_ query: OmnigentWorkspaceUI.ContentSearchQuery)
    async throws(WorkspaceFailure) -> OmnigentWorkspaceUI.ContentSearchResult
  {
    try await call {
      try await core.searchWorkspaceContent(
        sessionId: sessionID, environmentId: environmentID, query: query)
    }
  }
  /// The session's changed files, sorted by path, with totals.
  public func changes() async throws(WorkspaceFailure) -> OmnigentWorkspaceUI.ChangesList {
    try await call {
      try await core.workspaceChanges(sessionId: sessionID, environmentId: environmentID)
    }
  }
  /// The diff of the changed file `path`.
  public func diff(_ path: String) async throws(WorkspaceFailure) -> OmnigentWorkspaceUI.FileDiff {
    try await call {
      try await core.workspaceFileDiff(
        sessionId: sessionID, environmentId: environmentID, path: path)
    }
  }
  /// Saves an edit of `path`; with `base` the core first checks nobody else changed the file.
  public func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure)
    -> FileSaveResult
  {
    switch try await call({ try await browse(path).save(content: text, base: base) }) {
    case .saved: .saved
    case .conflict(let latest): .conflict(latest: latest)
    }
  }
  /// The review comments on `path`, open and sent, each with the line of `text` it starts on.
  public func comments(on path: String, text: String) async throws(WorkspaceFailure)
    -> [OmnigentWorkspaceUI.FileCommentLine]
  {
    let comments = try await call { try await core.sessionComments(sessionId: sessionID) }
    let viewer = viewerID()
    return fileCommentLines(comments: comments, path: path, text: text).map { line in
      var comment = OmnigentWorkspaceUI.FileCommentLine(
        id: line.comment.id, line: line.line, body: line.comment.body,
        anchor: line.comment.anchor.map(anchorDisplayText), author: line.comment.author,
        createdAt: Date(timeIntervalSince1970: TimeInterval(line.comment.createdAt)),
        isOpen: line.comment.isOpen,
        canModify: line.comment.author == nil || line.comment.author == viewer)
      if let start = line.comment.startIndex, let end = line.comment.endIndex, start < end {
        comment.sourceRange = start..<end
      }
      comment.pdfMark = line.comment.anchor.flatMap(decodePdfAnchor).map {
        PdfMark(
          page: Int($0.page),
          rects: $0.rects.map { CGRect(x: $0.x, y: $0.y, width: $0.w, height: $0.h) })
      }
      comment.htmlOccurrence = line.htmlOccurrence.map { Int(clamping: $0) }
      return comment
    }
  }
  // swiftlint:disable discouraged_optional_boolean
  /// Edits, resolves (`open` false) or reopens a comment.
  public func updateComment(_ id: String, body: String?, open: Bool?) async throws(WorkspaceFailure)
  {
    _ = try await call {
      try await core.updateSessionComment(
        sessionId: sessionID, commentId: id, body: body, open: open)
    }
  }
  // swiftlint:enable discouraged_optional_boolean
  /// Deletes a comment.
  public func deleteComment(_ id: String) async throws(WorkspaceFailure) {
    try await call { try await core.deleteSessionComment(sessionId: sessionID, commentId: id) }
  }
  /// Sends comments to the agent as one message; the core reopens them when it fails.
  public func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure) {
    _ = try await call { try await core.sendCommentsToAgent(sessionId: sessionID, commentIds: ids) }
  }
  /// Leaves a review comment on `span`.
  public func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {
    let pdf = span.pdfMark.map { mark in
      encodePdfAnchor(
        anchor: PdfCommentAnchor(
          page: UInt32(clamping: mark.page),
          rects: mark.rects.map {
            PdfCommentRect(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height)
          }, text: span.text))
    }
    _ = try await call {
      try await core.addSessionComment(
        sessionId: sessionID, path: span.path, body: body,
        startIndex: pdf?.startIndex ?? span.start, endIndex: pdf?.endIndex ?? span.end,
        anchor: pdf?.anchorContent ?? span.text)
    }
  }
  /// The absolute location of `path` under the environment's root.
  public func absoluteLocation(of path: String) -> String? {
    do {
      if path.hasPrefix("/") { return canBrowseHost ? try browse(path).displayPath() : nil }
      guard let root = environment?.root else { return nil }
      return try OmnigentCoreFFI.absoluteLocation(root: root, path: path)
    } catch {
      lastError = coreError(error)
      return nil
    }
  }
  func call<Value>(_ body: () async throws -> Value) async throws(WorkspaceFailure) -> Value {
    do { return try await body() } catch { throw Self.failure(coreError(error)) }
  }
  /// The workspace view's failure for a core error, keeping its kind and the core's text.
  public static func failure(_ error: CoreError) -> WorkspaceFailure {
    if case .Workspace(let kind, let message, _) = error {
      return WorkspaceFailure(kind, message: message)
    }
    return WorkspaceFailure(error.requiresSignIn ? .notConnected : .server, message: error.message)
  }
  /// Preferences belong to the server, account, session and environment.
  public var comparisonPreferenceKey: String? {
    guard let comparisonServer else { return nil }
    let parts = [
      comparisonServer, viewerID() ?? "", sessionID, environmentID, environment?.root ?? "",
    ]
    return "workspace.gitComparison." + parts.map { "\($0.utf8.count).\($0)" }.joined()
  }
  /// Methods granted to this viewer for the host workspace.
  public func comparisonCapabilities() async throws(WorkspaceFailure) -> WorkspaceComparisonFeatures
  {
    guard environmentID == "default" else { return .init() }
    let result = try await call {
      try await core.workspaceComparisonCapabilities(sessionId: sessionID)
    }
    return .init(
      branchPoint: result.branchPoint, revisions: result.revisions, refs: result.suggestions.refs,
      commits: result.suggestions.commits)
  }
  /// List and read the committed objects named in this specific snapshot.
  public func comparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
    -> WorkspaceComparisonResult
  {
    let listing = try await call {
      try await core.workspaceComparisonListing(
        sessionId: sessionID, base: choice.base, head: choice.head)
    }
    return WorkspaceComparisonResult(
      files: listing.changedFiles(), title: listing.comparisonTitle(),
      workingCopy: listing.workingCopyHead()
    ) { path throws(WorkspaceFailure) in
      try await self.call {
        try await self.core.workspaceComparisonDiff(
          sessionId: self.sessionID, listing: listing, path: path)
      }
    }
  }
  /// Suggestions requested when the revision picker opens.
  public func revisionSuggestions(commits: Bool) async throws(WorkspaceFailure)
    -> [WorkspaceRevision]
  {
    try await call {
      try await core.workspaceRevisionSuggestions(sessionId: sessionID, commits: commits)
    }.map { WorkspaceRevision(revision: $0.revision, subject: $0.subject) }
  }
  /// Reads the environment, including its absolute root (for Reveal and Copy Path).
  public func loadEnvironment() async {
    if let environmentRead {
      await environmentRead.value
      return
    }
    let read = Task { await readEnvironment() }
    environmentRead = read
    await read.value
  }
  /// Checks the workspace when a panel opens or its connection recovers.
  public func checkPanelEnvironment(reconnections: Int) async {
    guard checkedConnection != reconnections else { return }
    await loadEnvironment()
    if lastError == nil, !environmentIsAbsent { checkedConnection = reconnections }
  }
  private func readEnvironment() async {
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
  /// Reads a chat image through the scope the session's server enforces.
  public func readChatImage(_ path: String) async throws(WorkspaceFailure) -> Data {
    try await call {
      try await core.readChatImage(sessionId: sessionID, environmentId: environmentID, path: path)
    }
  }
  /// The table of a data file's unsaved text, as the core parses it.
  public func dataTable(_ text: String, path: String) -> DataTablePreview? {
    workspaceDataTable(text: text, path: path).map(WorkspaceMapping.dataTable)
  }
  /// Reads the push location for the session's primary workspace.
  public func repositoryLink(for path: String) async -> RepositoryFileLink? {
    guard environmentID == "default",
      let link = try? await core.workspaceFileLink(sessionId: sessionID, path: path)
    else { return nil }
    return switch link {
    case .available(let url): URL(string: url).map(RepositoryFileLink.available)
    case .unavailable(let reason): .unavailable(reason)
    }
  }
}
/// Converts core file payloads that need off-main-actor parsing into view-layer previews.
nonisolated public enum WorkspaceMapping {
  @concurrent static func file(_ file: OmnigentCoreFFI.WorkspaceFile) async
    -> OmnigentWorkspaceUI.WorkspaceFile
  {
    .init(
      path: file.path, byteCount: file.byteCount, preview: preview(file.preview),
      dataTable: file.dataTable.map(dataTable))
  }
  static func preview(_ preview: OmnigentCoreFFI.FilePreview) -> OmnigentWorkspaceUI.FilePreview {
    switch preview {
    case .text(let text): return .text(text)
    case .image(let format, let data): return .image(format: format, data: data)
    case .pdf(let data, let truncated): return .pdf(data: data, truncated: truncated)
    case .model(let format, let data, let truncated):
      return .model(format: format, data: data, truncated: truncated)
    case .spreadsheet(let format, let data, let truncated):
      let kind: OmnigentWorkspaceUI.SpreadsheetFormat = format == .xlsx ? .xlsx : .parquet
      return .spreadsheet(
        format: kind,
        preview: SpreadsheetReader.read(
          data, format: kind, truncated: truncated, decompressLZO: workspaceDecompressLzo
        ) { spreadsheetTable($0) })
    case .video: return .video
    case .binary(let reason, _): return .binary(reason: reason)
    }
  }
  static func dataTable(_ table: WorkspaceDataTable) -> DataTablePreview {
    let columns = table.columns.enumerated().map { index, column in
      let type: DataColumnType =
        switch column.columnType {
        case .number: .number
        case .date: .date
        case .text: .text
        }
      return DataTableColumn(id: index, name: column.name, type: type, ranks: column.ranks)
    }
    return DataTablePreview(
      columns: columns, rows: table.rows, totalRows: Int(clamping: table.totalRows),
      totalColumns: Int(clamping: table.totalColumns), encoding: table.encoding,
      textCut: table.textCut, truncated: table.truncated)
  }
  static func spreadsheetTable(_ records: SpreadsheetRecords) -> DataTablePreview? {
    workspaceDataTableFromRecords(
      records: records.records, totalRows: UInt64(clamping: records.totalRows),
      totalColumns: UInt64(clamping: records.totalColumns), description: records.description,
      textCut: records.textCut
    ).map { table in
      var preview = dataTable(table)
      preview.format = table.description
      return preview
    }
  }
  /// Identity shim preserved for callers migrating off mapped `FileDiff` conversions.
  public static func fileDiff(_ diff: OmnigentCoreFFI.FileDiff) -> OmnigentWorkspaceUI.FileDiff {
    diff
  }
}
