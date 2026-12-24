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

/// Saves each account's tabs in Application Support.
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

  /// The last failure.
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
  @ObservationIgnored var availablePeers: [String: Set<UUID>] = [:]
  @ObservationIgnored var groupProviders: [String: [UUID: GroupProvider]] = [:]
  @ObservationIgnored private var pending: [String: (server: String, task: Task<Void, Never>)] = [:]
  @ObservationIgnored private var failedWrites: [String: String] = [:]
  @ObservationIgnored private var claimed: Set<UUID> = []
  @ObservationIgnored private var servers: [String: String] = [:]
  @ObservationIgnored var removedAt: [String: Date] = [:]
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

  /// Claims a saved window for `window` on `server`.
  public func claim(window: UUID, server: String, viewerID: String? = nil) -> SidebarDestination? {
    let key = Self.key(server, viewerID: viewerID)
    guard var file = load(key, server: server) else { return nil }
    claimed.insert(window)
    if let own = file.windows.first(where: { $0.window == window }) {
      return own.page?.destination
    }
    let candidates = file.windows.filter { $0.launch != launch && !claimed.contains($0.window) }
    guard let adopted = candidates.max(by: { $0.savedAt < $1.savedAt }) else { return nil }
    file.windows.removeAll { $0.window == adopted.window }
    file.windows.append(
      TabWindowRecord(
        window: window, launch: launch, savedAt: adopted.savedAt, page: adopted.page,
        views: adopted.views))
    files[key] = file
    return adopted.page?.destination
  }

  /// A session's newest saved tabs: another open window's, or the file's.
  public func savedTabs(
    session sessionID: String, server: String, for window: UUID, viewerID: String? = nil
  ) -> TabWindowSnapshot? {
    let key = Self.key(server, viewerID: viewerID)
    let stored = load(key, server: server)
    guard stored?.unavailable[sessionID] == nil else { return nil }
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
    files[key]?.windows.first { $0.window == window }?.views[sessionID]?.restore(into: &snapshot)
    return snapshot
  }

  /// Registers a window's tabs for saving and saves them.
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

  /// Stops saving a window, after saving its tabs.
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
  public func scheduleSave(server: String, viewerID: String? = nil) {
    let key = Self.key(server, viewerID: viewerID)
    pending[key]?.task.cancel()
    let debounce = debounce
    let task = Task { [weak self] in
      guard (try? await Task.sleep(for: debounce)) != nil, let self, !Task.isCancelled else {
        return
      }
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
    let result = writer.sync { [persist] in Result { try persist(snapshot.file, url) } }
    didWrite(result, for: key, server: server, complete: snapshot.complete)
  }

  private func snapshotForWrite(_ key: String, server: String) -> (file: TabFile, complete: Bool)? {
    guard !unreadable.contains(key), var file = load(key, server: server) else { return nil }
    let now = Date()
    var complete = true
    for (window, provider) in providers[key] ?? [:] {
      let state: TabWindowState
      do { state = try provider() } catch {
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
          window: window, launch: launch, savedAt: now, page: state.page.map(AppTabContent.init),
          views: views))
    }
    Self.trim(&file.sessions, limit: Self.sessionLimit)
    Self.trim(&file.unavailable, limit: Self.sessionLimit) { availablePeers["\(key)/\($0)"] = nil }
    let retained = Set(file.sessions.keys).union(file.unavailable.keys)
    for index in file.windows.indices {
      file.windows[index].views = file.windows[index].views.filter { retained.contains($0.key) }
    }
    file.version = Self.version
    files[key] = file
    return (file, complete)
  }

  private static func trim(
    _ records: inout [String: TabGroupRecord], limit: Int, onDrop: (String) -> Void = { _ in }
  ) {
    guard records.count > limit else { return }
    for id in records.sorted(by: { $0.value.savedAt > $1.value.savedAt }).dropFirst(limit).map(
      \.key)
    {
      records[id] = nil
      onDrop(id)
    }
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

  func merge(
    _ group: TabGroupState, of sessionID: String, into file: inout TabFile, key: String
  ) {
    let merged = "\(key)/\(sessionID)"
    let newest = [
      file.sessions[sessionID]?.savedAt, file.unavailable[sessionID]?.savedAt,
      removedAt[merged], mergedAt[merged],
    ].compactMap(\.self).max()
    guard let changedAt = group.changedAt, changedAt > newest ?? .distantPast else { return }
    mergedAt[merged] = changedAt
    let record = TabGroupRecord(savedAt: changedAt, snapshot: group.snapshot)
    if file.unavailable[sessionID] != nil {
      file.unavailable[sessionID] = record
    } else {
      file.sessions[sessionID] = SessionTabGroups.isDefault(group.snapshot) ? nil : record
    }
  }

  func reportIssue(_ message: String) { report(message) }

  private func report(_ message: String, saving: Bool = false) {
    issue = Issue(description: message)
    issueIsFromSaving = saving
  }

  func fileURL(_ key: String) -> URL {
    directory.appending(path: "\(key).json", directoryHint: .notDirectory)
  }

  // MARK: Accounts

  /// The store under `Application Support/<bundle id>`.
  public static func applicationSupport(bundleID: String, isDemo: Bool = false) throws
    -> TabPersistence
  {
    let base = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    return TabPersistence(directory: directory(in: base, bundleID: bundleID, isDemo: isDemo))
  }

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

  @discardableResult
  func adoptSingleUserHistory(server: String, viewerID: String, confirmed: Bool) -> Bool {
    guard confirmed, viewerID == "local" else { return false }
    let (key, legacyKey) = (Self.key(server, viewerID: viewerID), Self.key(server))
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
    guard let ids = files[key]?.unavailable.keys else { return }
    for id in ids { availablePeers["\(key)/\(id)"]?.remove(window) }
  }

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
              window: peer, launch: launch, savedAt: Date(), page: nil, views: [id: view]))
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

  static func key(_ server: String, viewerID: String? = nil) -> String {
    let text: String
    if let viewerID {
      var root = server
      while root.hasSuffix("/") { root.removeLast() }
      text = root + "\n" + viewerID
    } else {
      text = ServerChoice.normalizedID(server)
    }
    return SHA256.hash(data: Data(text.utf8)).prefix(12).map {
      let hex = String($0, radix: 16)
      return $0 < 16 ? "0\(hex)" : hex
    }.joined()
  }
}

// MARK: - Tab File

nonisolated struct TabFile: Codable, Sendable {
  var version: Int
  var adoptedLegacy = false
  var server: String
  var windows: [TabWindowRecord] = []
  var sessions: [String: TabGroupRecord] = [:]
  var unavailable: [String: TabGroupRecord] = [:]

  func write(to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder.tabs.encode(self).write(to: url, options: .atomic)
  }
}

nonisolated extension TabFile {
  private enum CodingKeys: String, CodingKey {
    case version, server, windows, sessions, unavailable, adoptedLegacy
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    adoptedLegacy = try container.decodeIfPresent(Bool.self, forKey: .adoptedLegacy) ?? false
    version = try container.decode(Int.self, forKey: .version)
    server = try container.decode(String.self, forKey: .server)
    guard version >= 2 else {
      (windows, sessions) = TabMigration.migrate(
        try container.decode([LegacyWindowRecord].self, forKey: .windows))
      return
    }
    unavailable =
      try container.decodeIfPresent([String: TabGroupRecord].self, forKey: .unavailable) ?? [:]
    windows = try container.decodeIfPresent([TabWindowRecord].self, forKey: .windows) ?? []
    sessions =
      try container.decodeIfPresent([String: TabGroupRecord].self, forKey: .sessions) ?? [:]
  }
}

nonisolated struct TabWindowRecord: Codable, Sendable, Equatable {
  var window: UUID
  var launch: UUID
  var savedAt: Date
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
      if case .browser(let id) = tab.content {
        pages[tab.id] = BrowserPage(id: id, title: tab.title, state: tab.browserState)
      }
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

nonisolated struct TabGroupRecord: Codable, Sendable {
  var savedAt: Date
  var snapshot: TabWindowSnapshot
  var skipped: [String] = []
}

nonisolated extension TabGroupRecord {
  private enum CodingKeys: String, CodingKey { case savedAt }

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

nonisolated struct LegacyWindowRecord: Decodable, Sendable {
  var window: UUID
  var launch: UUID
  var savedAt: Date
  var snapshot: TabWindowSnapshot
  var skipped: [String] = []

  private enum CodingKeys: String, CodingKey { case window, launch, savedAt }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    window = try container.decode(UUID.self, forKey: .window)
    launch = try container.decode(UUID.self, forKey: .launch)
    savedAt = try container.decode(Date.self, forKey: .savedAt)
    (snapshot, skipped) = try LenientSnapshot.decode(from: decoder)
  }
}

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
    return (snapshot, (tabs + closed).compactMap(\.problem) + [split?.problem].compactMap(\.self))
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

nonisolated struct LenientSplit: Decodable {
  let split: TabSplitSnapshot?
  let problem: String?
  private enum CodingKeys: String, CodingKey { case version }

  init(from decoder: any Decoder) throws {
    do {
      let version = try decoder.container(keyedBy: CodingKeys.self)
        .decode(Int.self, forKey: .version)
      guard version <= TabSplitSnapshot.version else {
        (split, problem) = (nil, "the split view is from a newer version of the app")
        return
      }
      (split, problem) = (try TabSplitSnapshot(from: decoder), nil)
    } catch {
      (split, problem) = (nil, "the split view could not be read (\(error))")
    }
  }
}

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
      (tab, problem) = (decoded, nil)
    } catch {
      (tab, problem) = (nil, String(describing: error))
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

nonisolated enum TabMigration {
  struct Grouped: Equatable {
    var page: AppTabContent?
    var groups: [String: TabWindowSnapshot]
  }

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
