import CryptoKit
public import Foundation
public import Observation
import OmnigentRemoteBrowser
public import OmnigentUIComponents

/// A window's saved page and session groups, including each group's local view.
public struct TabWindowState {
  /// The session or session-less page the window shows.
  public var page: SidebarDestination?
  /// Groups visited by this window, by session.
  public var groups: [String: TabGroupState]

  /// Records the current page and the groups visited in this window.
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

  /// Pairs the current tabs with their last change time.
  public init(snapshot: TabWindowSnapshot, changedAt: Date?) {
    self.snapshot = snapshot
    self.changedAt = changedAt
  }
}

/// Saves each account's tabs in Application Support. Windows share tab membership, while
/// selection and splits belong to each window. A fresh window starts with the latest group.
/// Debounced writes read the latest tab state and replace the saved file atomically.
/// Restored windows claim their saved page. New windows claim the most recent unclaimed page
/// from a previous launch. Closing a window drops its page and keeps the sessions' tabs.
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

// MARK: - Accounts

extension TabPersistence {
  /// The store under `Application Support/<bundle id>`.
  /// - Parameters:
  ///   - bundleID: The app's bundle id.
  ///   - isDemo: The app runs the offline demo server.
  /// - Returns: The store.
  /// - Throws: When Application Support cannot be located.
  public static func applicationSupport(bundleID: String, isDemo: Bool = false) throws
    -> TabPersistence
  {
    let base = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    return TabPersistence(directory: directory(in: base, bundleID: bundleID, isDemo: isDemo))
  }

  /// `<base>/<bundle id>/Tabs`, or `Demo Tabs` for the demo: its server URL is the local
  /// server's, whose saved tabs it must neither restore nor overwrite.
  static func directory(in base: URL, bundleID: String, isDemo: Bool) -> URL {
    base.appending(path: bundleID, directoryHint: .isDirectory)
      .appending(path: isDemo ? "Demo Tabs" : "Tabs", directoryHint: .isDirectory)
  }

  #if os(macOS)
    /// The only window left by the remembered account, without claiming its page before sign-in.
    public func savedWorkspace(for server: URL, defaults: UserDefaults) -> UUID? {
      let address = server.absoluteString
      guard let user = RememberedAccounts(defaults: defaults).user(for: address), !user.isEmpty,
        let file = load(Self.key(address, viewerID: user), server: address),
        file.server == address, file.windows.count == 1, let record = file.windows.first,
        record.launch != launch
      else { return nil }
      return record.window
    }
  #endif

  /// Ownerless history can only be attributed to the local runtime after it confirms its mode.
  @discardableResult
  func adoptSingleUserHistory(server: String, viewerID: String, confirmed: Bool) -> Bool {
    guard confirmed, viewerID == "local" else { return false }
    let key = Self.key(server, viewerID: viewerID)
    let legacyKey = Self.key(server)
    guard FileManager.default.fileExists(atPath: fileURL(legacyKey).path),
      var owned = load(key, server: server), !owned.adoptedLegacy,
      let legacy = load(legacyKey, server: server)
    else { return false }
    owned.sessions.merge(legacy.sessions) { existing, _ in existing }
    let known = Set(owned.windows.map(\.window))
    owned.windows += legacy.windows.filter { !known.contains($0.window) }
    owned.adoptedLegacy = true
    files[key] = owned
    scheduleSave(server: server, viewerID: viewerID)
    return true
  }

  /// Forgets sessions' tabs: the sessions were archived or deleted.
  /// - Parameters:
  ///   - sessionIDs: The sessions.
  ///   - server: The server's URL.
  ///   - viewerID: The owner of the saved tabs.
  public func removeSessions(_ sessionIDs: Set<String>, server: String, viewerID: String? = nil) {
    let key = Self.key(server, viewerID: viewerID)
    let now = Date()
    for id in sessionIDs { removedAt["\(key)/\(id)"] = now }
    guard var file = load(key, server: server) else { return }
    let before = file.sessions.count + file.unavailable.count
    for id in sessionIDs {
      file.sessions[id] = nil
      file.unavailable[id] = nil
      availablePeers["\(key)/\(id)"] = nil
    }
    files[key] = file
    if file.sessions.count + file.unavailable.count != before {
      scheduleSave(server: server, viewerID: viewerID)
    }
  }

  func retirePeer(_ window: UUID, in key: String) {
    guard let file = files[key] else { return }
    for id in file.unavailable.keys { availablePeers["\(key)/\(id)"]?.remove(window) }
  }

  /// Captures the affected pages before their live views detach, including pending edits in other windows.
  func suspendSessions(_ ids: Set<String>, window: UUID, server: String, viewerID: String) {
    let key = Self.key(server, viewerID: viewerID)
    guard var file = load(key, server: server) else { return }
    var changed = false
    for id in ids {
      let scope = "\(key)/\(id)"
      let suspended = file.unavailable[id] != nil
      if suspended, availablePeers[scope]?.remove(window) == nil { continue }
      var peers: Set<UUID> = []
      for (peer, provider) in groupProviders[key] ?? [:] where !suspended || peer == window {
        guard let group = provider(id) else { continue }
        if peer != window { peers.insert(peer) }
        merge(group, of: id, into: &file, key: key)
        let view = TabWindowView(group.snapshot)
        if let index = file.windows.firstIndex(where: { $0.window == peer }) {
          file.windows[index].views[id] = view
        } else {
          file.windows.append(
            TabWindowRecord(
              window: peer, launch: launch, savedAt: Date(),
              page: nil, views: [id: view]))
        }
      }
      if let record = file.sessions.removeValue(forKey: id) {
        file.unavailable[id] = record
        availablePeers[scope] = peers
      }
      if file.unavailable[id] != nil { changed = true }
    }
    guard changed else { return }
    files[key] = file
    scheduleSave(server: server, viewerID: viewerID)
  }

  /// Reconciles saved groups only against this account's live rows. An archived session stays closed.
  @discardableResult
  func reconcileUnavailable(_ listed: [String: Bool], server: String, viewerID: String) -> Bool {
    let key = Self.key(server, viewerID: viewerID)
    guard var file = load(key, server: server), !file.unavailable.isEmpty else { return false }
    var changed = false
    for (id, record) in file.unavailable {
      guard let archived = listed[id] else { continue }
      file.unavailable[id] = nil
      availablePeers["\(key)/\(id)"] = nil
      if archived {
        removedAt["\(key)/\(id)"] = Date()
      } else if !SessionTabGroups.isDefault(record.snapshot) {
        file.sessions[id] = record
      }
      changed = true
    }
    if changed {
      files[key] = file
      scheduleSave(server: server, viewerID: viewerID)
    }
    return changed
  }

  /// A file name for a server: a digest of its normalized URL.
  static func key(_ server: String, viewerID: String? = nil) -> String {
    var text = server.lowercased()
    while text.hasSuffix("/") { text.removeLast() }
    if let viewerID {
      // The core supplies canonical API roots. Server path and user id are case sensitive.
      var root = server
      while root.hasSuffix("/") { root.removeLast() }
      text = root + "\n" + viewerID
    }
    let digest = SHA256.hash(data: Data(text.utf8))
    return digest.prefix(12).map { byte in
      let hex = String(byte, radix: 16)
      return hex.count == 1 ? "0\(hex)" : hex
    }.joined()
  }
}

// MARK: - Tab File

/// One server's saved tabs: each session's group and each window's page. Format 1 saved whole
/// windows of tabs that spanned sessions; it is read by grouping them (``TabMigration``).
nonisolated struct TabFile: Codable, Sendable {
  var version: Int
  var adoptedLegacy = false
  /// The server, for people reading the file.
  var server: String
  var windows: [TabWindowRecord]
  /// Each session's tabs, by session id; a session showing just its chat has none.
  var sessions: [String: TabGroupRecord]

  /// Groups removed from the live list, available again only after the server lists the session.
  var unavailable: [String: TabGroupRecord] = [:]

  init(
    version: Int, server: String, windows: [TabWindowRecord] = [],
    sessions: [String: TabGroupRecord] = [:]
  ) {
    self.version = version
    self.server = server
    self.windows = windows
    self.sessions = sessions
  }

  private enum CodingKeys: String, CodingKey {
    case version, server, windows, sessions, unavailable, adoptedLegacy
  }

  func write(to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder.tabs.encode(self).write(to: url, options: .atomic)
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    adoptedLegacy = try container.decodeIfPresent(Bool.self, forKey: .adoptedLegacy) ?? false
    version = try container.decode(Int.self, forKey: .version)
    server = try container.decode(String.self, forKey: .server)
    guard version >= 2 else {
      let legacy = try container.decode([LegacyWindowRecord].self, forKey: .windows)
      (windows, sessions) = TabMigration.migrate(legacy)
      return
    }
    unavailable =
      try container.decodeIfPresent([String: TabGroupRecord].self, forKey: .unavailable) ?? [:]
    windows = try container.decodeIfPresent([TabWindowRecord].self, forKey: .windows) ?? []
    sessions =
      try container.decodeIfPresent([String: TabGroupRecord].self, forKey: .sessions) ?? [:]
  }
}

/// One window's page: the session or session-less page it showed.
nonisolated struct TabWindowRecord: Codable, Sendable, Equatable {
  var window: UUID
  /// The launch that wrote it; records from this launch are never adopted by another window.
  var launch: UUID
  var savedAt: Date
  /// A session's chat for a session, else the page; `nil` for nothing.
  var page: AppTabContent?
  var views: [String: TabWindowView] = [:]
}

nonisolated extension TabWindowRecord {
  private enum CodingKeys: String, CodingKey { case window, launch, savedAt, page, views }

  init(from decoder: any Decoder) throws {
    let data = try decoder.container(keyedBy: CodingKeys.self)
    window = try data.decode(UUID.self, forKey: .window)
    launch = try data.decode(UUID.self, forKey: .launch)
    savedAt = try data.decode(Date.self, forKey: .savedAt)
    page = try data.decodeIfPresent(AppTabContent.self, forKey: .page)
    views = (try? data.decode([String: TabWindowView].self, forKey: .views)) ?? [:]
  }
}

/// A restored window keeps its selection and panes while obtaining current shared tabs.
nonisolated struct TabWindowView: Equatable, Codable, Sendable {
  var selectedID: String?
  var split: TabSplitSnapshot?
  var layout: PaneLayout<String>?
  var alternatePanes: SavedTabPanes?
  var pages: [String: BrowserPage] = [:]

  struct BrowserPage: Equatable, Codable, Sendable {
    var id: UUID
    var title: String?
    var state: Data?
  }

  init(_ snapshot: TabWindowSnapshot) {
    selectedID = snapshot.selectedID
    split = snapshot.split
    layout = snapshot.layout
    alternatePanes = snapshot.alternatePanes
    for tab in snapshot.tabs {
      guard case .browser(let id) = tab.content else { continue }
      pages[tab.id] = BrowserPage(id: id, title: tab.title, state: tab.browserState)
    }
  }

  func restore(into snapshot: inout TabWindowSnapshot) {
    snapshot.selectedID = selectedID
    snapshot.split = split
    snapshot.layout = layout
    snapshot.alternatePanes = alternatePanes
    for index in snapshot.tabs.indices {
      guard case .browser = snapshot.tabs[index].content, let page = pages[snapshot.tabs[index].id]
      else { continue }
      snapshot.tabs[index].content = .browser(browserID: page.id)
      snapshot.tabs[index].title = page.title
      snapshot.tabs[index].browserState = page.state
    }
  }
}

/// One session's saved tabs.
nonisolated struct TabGroupRecord: Codable, Sendable {
  /// When the tabs last changed.
  var savedAt: Date
  var snapshot: TabWindowSnapshot
  /// Tabs that could not be decoded (a kind from a newer app), reported once on restore.
  var skipped: [String] = []

  init(savedAt: Date, snapshot: TabWindowSnapshot, skipped: [String] = []) {
    self.savedAt = savedAt
    self.snapshot = snapshot
    self.skipped = skipped
  }

  private enum CodingKeys: String, CodingKey {
    case savedAt
  }

  init(from decoder: any Decoder) throws {
    savedAt = try decoder.container(keyedBy: CodingKeys.self).decode(Date.self, forKey: .savedAt)
    (snapshot, skipped) = try LenientSnapshot.decode(from: decoder)
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(savedAt, forKey: .savedAt)
    try LenientSnapshot.encode(snapshot, to: encoder)
  }
}

/// A format-1 window: its tabs across sessions.
nonisolated struct LegacyWindowRecord: Decodable, Sendable {
  var window: UUID
  var launch: UUID
  var savedAt: Date
  var snapshot: TabWindowSnapshot
  var skipped: [String] = []

  private enum CodingKeys: String, CodingKey {
    case window, launch, savedAt
  }

  init(window: UUID, launch: UUID, savedAt: Date, snapshot: TabWindowSnapshot) {
    self.window = window
    self.launch = launch
    self.savedAt = savedAt
    self.snapshot = snapshot
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    window = try container.decode(UUID.self, forKey: .window)
    launch = try container.decode(UUID.self, forKey: .launch)
    savedAt = try container.decode(Date.self, forKey: .savedAt)
    (snapshot, skipped) = try LenientSnapshot.decode(from: decoder)
  }
}

/// A snapshot's keys, decoded so that a tab or split view from a newer app is skipped with the
/// reason instead of losing the rest.
nonisolated enum LenientSnapshot {
  private enum CodingKeys: String, CodingKey {
    case selectedID, tabs, closed, split, layout, alternatePanes, dismissedSideChats
  }

  static func decode(from decoder: any Decoder) throws -> (TabWindowSnapshot, [String]) {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let tabs = try container.decode([LenientTab].self, forKey: .tabs)
    let closed = try container.decodeIfPresent([LenientTab].self, forKey: .closed) ?? []
    let split = try container.decodeIfPresent(LenientSplit.self, forKey: .split)
    var snapshot = TabWindowSnapshot(
      tabs: tabs.compactMap(\.tab),
      selectedID: try container.decodeIfPresent(String.self, forKey: .selectedID),
      closed: closed.compactMap(\.tab), split: split?.split,
      layout: try? container.decode(PaneLayout<String>.self, forKey: .layout),
      dismissedSideChats: try container.decodeIfPresent(
        Set<String>.self, forKey: .dismissedSideChats)
        ?? Set(closed.compactMap { $0.tab?.content.discoverableChildID }))
    snapshot.alternatePanes = try? container.decode(SavedTabPanes.self, forKey: .alternatePanes)
    return (snapshot, (tabs + closed).compactMap(\.problem) + [split?.problem].compactMap { $0 })
  }

  static func encode(_ snapshot: TabWindowSnapshot, to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(snapshot.tabs, forKey: .tabs)
    try container.encodeIfPresent(snapshot.selectedID, forKey: .selectedID)
    try container.encode(snapshot.closed, forKey: .closed)
    if !snapshot.dismissedSideChats.isEmpty {
      try container.encode(snapshot.dismissedSideChats, forKey: .dismissedSideChats)
    }
    try container.encodeIfPresent(snapshot.alternatePanes, forKey: .alternatePanes)
    try container.encodeIfPresent(snapshot.layout, forKey: .layout)
    try container.encodeIfPresent(snapshot.split, forKey: .split)
  }
}

/// A split view that decodes to `nil` with the reason when it is from a newer layout version or
/// malformed, so the group still restores its tabs, in one pane.
nonisolated struct LenientSplit: Decodable {
  let split: TabSplitSnapshot?
  let problem: String?

  private enum CodingKeys: String, CodingKey {
    case version
  }

  init(from decoder: any Decoder) throws {
    do {
      let version = try decoder.container(keyedBy: CodingKeys.self)
        .decode(Int.self, forKey: .version)
      guard version <= TabSplitSnapshot.version else {
        split = nil
        problem = "the split view is from a newer version of the app"
        return
      }
      split = try TabSplitSnapshot(from: decoder)
      problem = nil
    } catch {
      split = nil
      problem = "the split view could not be read (\(error))"
    }
  }
}

/// A tab that decodes to `nil` with the reason when its kind is unknown, so one bad tab does
/// not lose the rest.
nonisolated private struct LenientTab: Decodable {
  let tab: AppTab?
  let problem: String?

  init(from decoder: any Decoder) throws {
    do {
      var decoded = try AppTab(from: decoder)
      // Private viewers used to include the local provider in their reserved tab id.
      if case .remoteBrowser(let sessionID, let id) = decoded.content,
        id.hasPrefix("session:"), id.hasSuffix("-chrome")
      {
        decoded.content = .remoteBrowser(
          sessionID: sessionID, tabID: RemoteBrowserTabs.sandboxTabID)
      }
      tab = decoded
      problem = nil
    } catch {
      tab = nil
      problem = String(describing: error)
    }
  }
}

nonisolated extension JSONEncoder {
  static var tabs: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }
}

extension JSONDecoder {
  static var tabs: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}

// MARK: - Tab Migration

/// Turns the tabs saved per window (format 1, when tabs spanned sessions) into per-session
/// groups and each window's page.
nonisolated enum TabMigration {
  /// One old window's tabs as session groups.
  struct Grouped: Equatable {
    /// What the window showed: its selected tab's session, or a session-less page.
    var page: AppTabContent?
    /// Each session's tabs.
    var groups: [String: TabWindowSnapshot]
  }

  /// Groups old windows' tabs by session. A session in several windows keeps the most recently
  /// saved window's tabs.
  /// - Parameter windows: The old windows.
  /// - Returns: Each window's page and each session's tabs.
  static func migrate(_ windows: [LegacyWindowRecord]) -> (
    windows: [TabWindowRecord], sessions: [String: TabGroupRecord]
  ) {
    var sessions: [String: TabGroupRecord] = [:]
    var records: [TabWindowRecord] = []
    for window in windows.sorted(by: { $0.savedAt > $1.savedAt }) {
      let grouped = group(window.snapshot)
      for (sessionID, snapshot) in grouped.groups where sessions[sessionID] == nil {
        let normalized = SessionTabGroups.normalized(snapshot, for: sessionID)
        guard !SessionTabGroups.isDefault(normalized) else { continue }
        sessions[sessionID] = TabGroupRecord(
          savedAt: window.savedAt, snapshot: normalized, skipped: window.skipped)
      }
      records.append(
        TabWindowRecord(
          window: window.window, launch: window.launch, savedAt: window.savedAt,
          page: grouped.page))
    }
    return (records, sessions)
  }

  /// One window's tabs by session. A browser tab joins the session of the tab before it in the
  /// strip (it opened from there), else of the first session tab after it; new-tab pages and
  /// session-less pages are dropped. The selection and the split stay where their tabs went.
  /// - Parameter snapshot: The window's tabs.
  /// - Returns: The window's page and the groups.
  static func group(_ snapshot: TabWindowSnapshot) -> Grouped {
    let owners = owners(of: snapshot.tabs)
    var groups: [String: TabWindowSnapshot] = [:]
    for tab in snapshot.tabs {
      guard let sessionID = owners[tab.id] else { continue }
      groups[sessionID, default: TabWindowSnapshot()].tabs.append(tab)
    }
    let selected = snapshot.tabs.first { $0.id == snapshot.selectedID }
    let page: AppTabContent? =
      selected.flatMap { owners[$0.id] }.map { .chat(sessionID: $0) }
      ?? selected.flatMap { $0.content.destination }.map(AppTabContent.init)
    for (sessionID, group) in groups {
      groups[sessionID] = arranged(group, from: snapshot, sessionID: sessionID, page: page)
    }
    return Grouped(page: page, groups: groups)
  }

  /// The session each tab goes to.
  private static func owners(of tabs: [AppTab]) -> [String: String] {
    var owners: [String: String] = [:]
    var previous: String?
    var waiting: [String] = []
    for tab in tabs {
      if let sessionID = tab.content.sessionID {
        owners[tab.id] = sessionID
        for id in waiting { owners[id] = sessionID }
        waiting = []
        previous = sessionID
      } else if case .browser = tab.content {
        if let previous { owners[tab.id] = previous } else { waiting.append(tab.id) }
      }
    }
    return owners
  }

  /// A group's selection, closed tabs and split, from the window's.
  private static func arranged(
    _ group: TabWindowSnapshot, from window: TabWindowSnapshot, sessionID: String,
    page: AppTabContent?
  ) -> TabWindowSnapshot {
    var group = group
    let ids = Set(group.tabs.map(\.id))
    let other = window.split?.otherSelectedID
    group.selectedID = [window.selectedID, other].compactMap(\.self).first(where: ids.contains)
    let isPageSession = page == .chat(sessionID: sessionID)
    group.closed = window.closed.filter { tab in
      tab.content.sessionID.map { $0 == sessionID } ?? isPageSession
    }
    if let split = window.split {
      let trailing = split.trailingIDs.filter(ids.contains)
      if !trailing.isEmpty, trailing.count < ids.count {
        group.split = TabSplitSnapshot(
          trailingIDs: trailing, focused: split.focused,
          otherSelectedID: other.flatMap { ids.contains($0) ? $0 : nil },
          fraction: split.fraction)
      }
    }
    return group
  }
}
