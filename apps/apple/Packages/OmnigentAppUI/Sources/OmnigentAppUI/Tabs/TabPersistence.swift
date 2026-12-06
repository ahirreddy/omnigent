public import Foundation
public import Observation
public import OmnigentUIComponents

/// A window's saved page and session groups, including each group's local view.
public struct TabWindowState {
  /// The session or session-less page the window shows.
  public var page: SidebarDestination?
  /// Groups visited by this window, by session.
  public var groups: [String: TabGroupState]

  /// Creates a state.
  /// - Parameters:
  ///   - page: The page.
  ///   - groups: Changed groups.
  public init(page: SidebarDestination?, groups: [String: TabGroupState] = [:]) {
    self.page = page
    self.groups = groups
  }
}

/// One session's tabs in a window, and when they last changed (`nil`: untouched since made).
public struct TabGroupState {
  /// The tabs.
  public var snapshot: TabWindowSnapshot
  /// When they last changed.
  public var changedAt: Date?

  /// Creates a state.
  /// - Parameters:
  ///   - snapshot: The tabs.
  ///   - changedAt: The last change.
  public init(snapshot: TabWindowSnapshot, changedAt: Date?) {
    self.snapshot = snapshot
    self.changedAt = changedAt
  }
}

/// Saves each session's tabs and each window's page, one JSON file per account under Application
/// Support, so a relaunch restores them. A session's tabs are shared across its account: the window
/// changing their membership updates other open groups. Selection and split layout belong to
/// each window. A fresh window starts with the newest available group.
///
/// Writes are atomic and debounced. A window registers a provider, read when the write happens
/// (so browser pages save their latest state), and claims a saved page when it opens: its own
/// record when SwiftUI restored the window, else the most recent record from a previous launch
/// that no open window has claimed. Closing a window drops its page, never sessions' tabs.
@Observable
public final class TabPersistence {
  /// A save or restore failure, shown in the tab strip.
  public struct Issue: Error, Hashable, Sendable, CustomStringConvertible {
    /// What failed, for the user.
    public let description: String
  }

  /// Reads a window's tabs at write time; a throw keeps the window's previous records.
  public typealias Provider = @MainActor () throws -> TabWindowState
  /// Reads one session's tabs in a window, `nil` when the window has none for it.
  public typealias GroupProvider = @MainActor (String) -> TabGroupState?

  /// The file's format version; newer files are not read (and not overwritten).
  public static let version = 2
  /// How many sessions' tabs are kept; the least recently changed go first.
  public static let sessionLimit = 300

  /// The last failure. A save failure clears with the next complete write; a restore failure
  /// stays for the launch.
  public private(set) var issue: Issue?
  @ObservationIgnored private var issueIsFromSaving = false

  @ObservationIgnored private let directory: URL
  @ObservationIgnored private let debounce: Duration
  typealias Write = @Sendable (TabFile, URL) throws -> Void
  @ObservationIgnored private let persist: Write
  @ObservationIgnored private let writer = DispatchQueue(
    label: "ai.omnigent.tabs.writer", qos: .utility)
  @ObservationIgnored let launch = UUID()
  @ObservationIgnored var files: [String: TabFile] = [:]
  @ObservationIgnored private var unreadable: Set<String> = []
  @ObservationIgnored private var providers: [String: [UUID: Provider]] = [:]
  @ObservationIgnored var sharedReceivers:
    [String: [UUID: @MainActor (String, SharedTabChange) -> Void]] = [:]
  /// Windows that still hold a live group after a peer lost its session row, by account and session.
  @ObservationIgnored var availablePeers: [String: Set<UUID>] = [:]
  @ObservationIgnored var groupProviders: [String: [UUID: GroupProvider]] = [:]
  @ObservationIgnored private var pending: [String: (server: String, task: Task<Void, Never>)] =
    [:]
  /// Failed account writes wait for a new save or lifecycle flush.
  @ObservationIgnored private var failedWrites: [String: String] = [:]
  @ObservationIgnored private var claimed: Set<UUID> = []
  @ObservationIgnored private var servers: [String: String] = [:]
  /// Sessions archived or deleted this launch, and when, so a window's older copy is not saved.
  @ObservationIgnored var removedAt: [String: Date] = [:]
  /// When each session's saved tabs last changed, by file and session, also for those saved as
  /// none (just the chat), so an older copy in another window never wins.
  @ObservationIgnored private var mergedAt: [String: Date] = [:]

  /// Saves per-server files in `directory` after changes settle for `debounce`.
  public convenience init(directory: URL, debounce: Duration = .milliseconds(400)) {
    self.init(directory: directory, debounce: debounce) { try $0.write(to: $1) }
  }

  init(directory: URL, debounce: Duration, persist: @escaping Write) {
    self.directory = directory
    self.debounce = debounce
    self.persist = persist
  }

  /// Claims a saved window for `window` on `server`: its own record if there is one, otherwise
  /// the newest unclaimed record from an earlier launch.
  /// - Parameters:
  ///   - window: The window's stable id.
  ///   - server: The server's URL.
  ///   - viewerID: The owner of the saved tabs.
  /// - Returns: The page the window showed, or `nil` for a fresh window.
  public func claim(window: UUID, server: String, viewerID: String? = nil) -> SidebarDestination? {
    let key = Self.key(server, viewerID: viewerID)
    guard var file = load(key, server: server) else { return nil }
    claimed.insert(window)
    if let own = file.windows.first(where: { $0.window == window }) {
      return own.page?.destination
    }
    let candidates = file.windows.filter { $0.launch != launch && !claimed.contains($0.window) }
    guard let adopted = candidates.max(by: { $0.savedAt < $1.savedAt }) else { return nil }
    // The record moves to this window's id.
    file.windows.removeAll { $0.window == adopted.window }
    file.windows.append(
      TabWindowRecord(
        window: window, launch: launch, savedAt: adopted.savedAt, page: adopted.page,
        views: adopted.views))
    files[key] = file
    return adopted.page?.destination
  }

  /// A session's newest saved tabs: another open window's, or the file's.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - server: The server's URL.
  ///   - window: The window asking, whose own tabs are not read.
  ///   - viewerID: The owner of the saved tabs.
  /// - Returns: The tabs, or `nil` when the session has none saved.
  public func savedTabs(
    session sessionID: String, server: String, for window: UUID, viewerID: String? = nil
  )
    -> TabWindowSnapshot?
  {
    let key = Self.key(server, viewerID: viewerID)
    let stored = load(key, server: server)
    guard stored?.unavailable[sessionID] == nil else { return nil }
    // A session saved as just its chat, or removed, counts with no tabs.
    let cleared = [mergedAt["\(key)/\(sessionID)"], removedAt["\(key)/\(sessionID)"]].compactMap(
      \.self
    ).max()
    var newest: (snapshot: TabWindowSnapshot?, date: Date)? = cleared.map { (nil, $0) }
    if var file = stored, let record = file.sessions[sessionID],
      record.savedAt >= newest?.date ?? .distantPast
    {
      newest = (record.snapshot, record.savedAt)
      if !record.skipped.isEmpty {
        report("Some saved tabs could not be restored: \(record.skipped.joined(separator: "; ")).")
        file.sessions[sessionID]?.skipped = []
        files[key] = file
      }
    }
    for (other, provider) in groupProviders[key] ?? [:] where other != window {
      guard let live = provider(sessionID) else { continue }
      let date = live.changedAt ?? .distantPast
      if newest.map({ date > $0.date }) ?? true { newest = (live.snapshot, date) }
    }
    guard var snapshot = newest?.snapshot else { return nil }
    let view = files[key]?.windows.first { $0.window == window }?.views[sessionID]
    view?.restore(into: &snapshot)
    return snapshot
  }

  /// Registers a window's tabs for saving and saves them.
  /// - Parameters:
  ///   - window: The window's id.
  ///   - server: The server's URL.
  ///   - viewerID: The owner of the saved tabs.
  ///   - snapshot: Reads the window's tabs at write time.
  ///   - group: Reads one of the window's session groups, for other windows.
  public func register(
    window: UUID, server: String, viewerID: String? = nil, snapshot: @escaping Provider,
    group: @escaping GroupProvider = { _ in nil }
  ) {
    let key = Self.key(server, viewerID: viewerID)
    claimed.insert(window)
    servers[key] = server
    providers[key, default: [:]][window] = snapshot
    groupProviders[key, default: [:]][window] = group
    scheduleSave(server: server, viewerID: viewerID)
  }

  /// Stops saving a window, after saving its tabs. Closing the window (`keepRecord` false) also
  /// drops its page; sessions keep their tabs either way.
  /// - Parameters:
  ///   - window: The window's id.
  ///   - server: The server's URL.
  ///   - keepRecord: Keep the window's page for the next launch.
  ///   - viewerID: The owner of the saved tabs.
  public func unregister(window: UUID, server: String, keepRecord: Bool, viewerID: String? = nil) {
    unregister(
      window: window, key: Self.key(server, viewerID: viewerID), server: server,
      keepRecord: keepRecord)
  }

  private func unregister(window: UUID, key: String, server: String, keepRecord: Bool) {
    write(key, server: server)
    retirePeer(window, in: key)
    providers[key]?[window] = nil
    groupProviders[key]?[window] = nil
    sharedReceivers[key]?[window] = nil
    claimed.remove(window)
    if !keepRecord, var file = load(key, server: server) {
      file.windows.removeAll { $0.window == window }
      files[key] = file
      write(key, server: server)
    }
  }

  /// Saves `server`'s windows after the debounce interval.
  /// - Parameters:
  ///   - server: The server's URL.
  ///   - viewerID: The owner of the saved tabs.
  public func scheduleSave(server: String, viewerID: String? = nil) {
    let key = Self.key(server, viewerID: viewerID)
    pending[key]?.task.cancel()
    let debounce = debounce
    let task = Task { [weak self] in
      do {
        try await Task.sleep(for: debounce)
      } catch {
        // Cancelled by a newer change, which schedules its own write.
        return
      }
      guard let self, !Task.isCancelled else { return }
      guard let snapshot = snapshotForWrite(key, server: server) else {
        pending[key] = nil
        return
      }
      let url = fileURL(key)
      let result = await withCheckedContinuation { continuation in
        writer.async { [persist] in
          continuation.resume(returning: Result { try persist(snapshot.file, url) })
        }
      }
      // A newer save or lifecycle flush owns the result for this account.
      guard !Task.isCancelled else { return }
      pending[key] = nil
      didWrite(result, for: key, server: server, complete: snapshot.complete)
    }
    pending[key] = (server, task)
  }

  /// A window closed for good: saves its tabs, stops saving it and drops its page.
  /// - Parameter window: The window's id.
  public func windowClosed(_ window: UUID) {
    for (key, windows) in providers where windows[window] != nil {
      if let server = servers[key] {
        unregister(window: window, key: key, server: server, keepRecord: false)
      }
    }
  }

  /// Writes every pending change now, for example when the app quits or moves to the background.
  public func flush() {
    let accounts = failedWrites.merging(pending.mapValues(\.server)) { _, scheduled in scheduled }
    for (key, server) in accounts { write(key, server: server) }
  }
}

extension TabPersistence {

  func load(_ key: String, server: String) -> TabFile? {
    if let file = files[key] { return file }
    if unreadable.contains(key) { return nil }
    let url = fileURL(key)
    guard FileManager.default.fileExists(atPath: url.path) else {
      let file = TabFile(version: Self.version, server: server)
      files[key] = file
      return file
    }
    do {
      let file = try JSONDecoder.tabs.decode(TabFile.self, from: Data(contentsOf: url))
      guard file.version <= Self.version else {
        unreadable.insert(key)
        report("Saved tabs are from a newer version of the app and were not restored.")
        return nil
      }
      files[key] = file
      return file
    } catch {
      // Leave the file alone so a fix can still read it; this launch starts without tabs.
      unreadable.insert(key)
      report("Saved tabs could not be read: \(error.localizedDescription)")
      return nil
    }
  }

  private func write(_ key: String, server: String) {
    pending.removeValue(forKey: key)?.task.cancel()
    guard let snapshot = snapshotForWrite(key, server: server) else { return }
    let url = fileURL(key)
    // The final snapshot must reach disk after any autosave already submitted.
    let result = writer.sync { [persist] in Result { try persist(snapshot.file, url) } }
    didWrite(result, for: key, server: server, complete: snapshot.complete)
  }

  private func snapshotForWrite(_ key: String, server: String) -> (file: TabFile, complete: Bool)? {
    guard !unreadable.contains(key), var file = load(key, server: server) else { return nil }
    let now = Date()
    var complete = true
    for (window, provider) in providers[key] ?? [:] {
      let state: TabWindowState
      do {
        state = try provider()
      } catch {
        report("Some tabs could not be saved: \(error.localizedDescription)", saving: true)
        complete = false
        continue
      }
      var views = file.windows.first { $0.window == window }?.views ?? [:]
      for (id, group) in state.groups {
        guard
          file.unavailable[id] == nil || availablePeers["\(key)/\(id)"]?.contains(window) == true
        else { continue }
        merge(group, of: id, into: &file, key: key)
        views[id] = TabWindowView(group.snapshot)
      }
      file.windows.removeAll { $0.window == window }
      file.windows.append(
        TabWindowRecord(
          window: window, launch: launch, savedAt: now,
          page: state.page.map(AppTabContent.init), views: views))
    }
    if file.sessions.count > Self.sessionLimit {
      let oldest = file.sessions.sorted { $0.value.savedAt > $1.value.savedAt }
        .dropFirst(Self.sessionLimit).map(\.key)
      for id in oldest { file.sessions[id] = nil }
    }
    if file.unavailable.count > Self.sessionLimit {
      let oldest = file.unavailable.sorted { $0.value.savedAt > $1.value.savedAt }.dropFirst(
        Self.sessionLimit)
      for (id, _) in oldest {
        file.unavailable[id] = nil
        availablePeers["\(key)/\(id)"] = nil
      }
    }
    let retained = Set(file.sessions.keys).union(file.unavailable.keys)
    for index in file.windows.indices {
      file.windows[index].views = file.windows[index].views.filter { retained.contains($0.key) }
    }
    file.version = Self.version
    files[key] = file
    return (file, complete)
  }

  private func didWrite(
    _ result: Result<Void, any Error>, for key: String, server: String, complete: Bool
  ) {
    switch result {
    case .success:
      failedWrites[key] = nil
      if complete, failedWrites.isEmpty, issueIsFromSaving { issue = nil }
    case .failure(let error):
      failedWrites[key] = server
      report("Tabs could not be saved: \(error.localizedDescription)", saving: true)
    }
  }

  /// Saves a window's group when it changed after the saved one; a group showing just its chat
  /// leaves no record.
  func merge(
    _ group: TabGroupState, of sessionID: String, into file: inout TabFile, key: String
  ) {
    let merged = "\(key)/\(sessionID)"
    let newest = [
      file.sessions[sessionID]?.savedAt, file.unavailable[sessionID]?.savedAt,
      removedAt[merged], mergedAt[merged],
    ]
    .compactMap(\.self).max()
    guard let changedAt = group.changedAt, changedAt > newest ?? .distantPast else { return }
    mergedAt[merged] = changedAt
    let record = TabGroupRecord(savedAt: changedAt, snapshot: group.snapshot)
    if file.unavailable[sessionID] != nil {
      file.unavailable[sessionID] = record
    } else {
      file.sessions[sessionID] = SessionTabGroups.isDefault(group.snapshot) ? nil : record
    }
  }

  /// Shows a tab problem found outside the store, for example a page that did not close cleanly.
  /// - Parameter message: What went wrong.
  func reportIssue(_ message: String) {
    report(message)
  }

  private func report(_ message: String, saving: Bool = false) {
    issue = Issue(description: message)
    issueIsFromSaving = saving
  }

  func fileURL(_ key: String) -> URL {
    directory.appending(path: "\(key).json", directoryHint: .notDirectory)
  }
}
