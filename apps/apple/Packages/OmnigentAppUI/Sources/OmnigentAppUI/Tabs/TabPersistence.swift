import CryptoKit
public import Foundation
public import OSLog
public import Observation
import OmnigentPlatform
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
    (self.page, self.groups) = (page, groups)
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
    (self.snapshot, self.changedAt) = (snapshot, changedAt)
  }
}
/// Saves each account's tabs in Application Support.
@Observable public final class TabPersistence {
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
    (self.directory, self.debounce, self.persist) = (directory, debounce, persist)
  }
  /// Claims a saved window for `window` on `server`.
  public func claim(window: UUID, server: String, viewerID: String? = nil) -> SidebarDestination? {
    let key = Self.key(server, viewerID: viewerID)
    guard var file = load(key, server: server) else { return nil }
    claimed.insert(window)
    if let own = file.windows.first(where: { $0.window == window }) { return own.page?.destination }
    guard
      let adopted = file.windows.filter({ $0.launch != launch && !claimed.contains($0.window) })
        .max(by: { $0.savedAt < $1.savedAt })
    else { return nil }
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
    let scope = "\(key)/\(sessionID)"
    let stored = load(key, server: server)
    guard stored?.unavailable[sessionID] == nil else { return nil }
    var newest: (snapshot: TabWindowSnapshot?, date: Date)? = [mergedAt[scope], removedAt[scope]]
      .compactMap(\.self).max().map { (nil, $0) }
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
    guard !keepRecord, var file = load(key, server: server) else { return }
    file.windows.removeAll { $0.window == window }
    files[key] = file
    write(key, server: server)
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
    for (key, server) in failedWrites.merging(pending.mapValues(\.server), uniquingKeysWith: { $1 })
    {
      write(key, server: server)
    }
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
    var ok = true
    for (window, provider) in providers[key] ?? [:] {
      let state: TabWindowState
      do { state = try provider() } catch {
        report("Some tabs could not be saved: \(error.localizedDescription)", saving: true)
        ok = false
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
    return (file, ok)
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
  func merge(_ group: TabGroupState, of sessionID: String, into file: inout TabFile, key: String) {
    let merged = "\(key)/\(sessionID)"
    let newest = [
      file.sessions[sessionID]?.savedAt, file.unavailable[sessionID]?.savedAt, removedAt[merged],
      mergedAt[merged],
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
    (issue, issueIsFromSaving) = (Issue(description: message), saving)
  }
  func fileURL(_ key: String) -> URL {
    directory.appending(path: "\(key).json", directoryHint: .notDirectory)
  }
  /// The `UserDefaults` key overriding the tabs directory (for tests and UI tests).
  public static let directoryDefaultsKey = "OmnigentTabsDirectory"
  /// Opens the configured tab store, checking ``directoryDefaultsKey`` before Application Support.
  public static func openDefault(
    defaults: UserDefaults = .standard,
    bundleID: String,
    isDemo: Bool = false,
    logger: Logger
  ) -> TabPersistence? {
    if let directory = defaults.string(forKey: Self.directoryDefaultsKey) {
      return TabPersistence(directory: URL(filePath: directory))
    }
    do {
      return try Self.applicationSupport(bundleID: bundleID, isDemo: isDemo)
    } catch {
      logger.error("Tabs will not be saved: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }
  /// The store under `Application Support/<bundle id>`.
  public static func applicationSupport(bundleID: String, isDemo: Bool = false) throws
    -> TabPersistence
  {
    let base = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    return TabPersistence(directory: directory(in: base, bundleID: bundleID, isDemo: isDemo))
  }
  static func directory(in base: URL, bundleID: String, isDemo: Bool) -> URL {
    base.appending(path: bundleID, directoryHint: .isDirectory).appending(
      path: isDemo ? "Demo Tabs" : "Tabs", directoryHint: .isDirectory)
  }
  #if os(macOS)
    /// The only window left by the remembered account, without claiming its page before sign-in.
    public func savedWorkspace(for server: URL, defaults: UserDefaults) -> UUID? {
      let address = server.absoluteString
      guard let user = RememberedAccounts(defaults: defaults).user(for: address), !user.isEmpty,
        let file = load(Self.key(address, viewerID: user), server: address), file.server == address,
        file.windows.count == 1, let record = file.windows.first, record.launch != launch
      else { return nil }
      return record.window
    }
  #endif
  @discardableResult func adoptSingleUserHistory(server: String, viewerID: String, confirmed: Bool)
    -> Bool
  {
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
    save(owned, for: key, server: server, viewerID: viewerID)
    return true
  }
  private func save(_ file: TabFile, for key: String, server: String, viewerID: String?) {
    files[key] = file
    scheduleSave(server: server, viewerID: viewerID)
  }
  /// Forgets sessions' tabs: the sessions were archived or deleted.
  public func removeSessions(_ sessionIDs: Set<String>, server: String, viewerID: String? = nil) {
    let (key, now) = (Self.key(server, viewerID: viewerID), Date())
    for id in sessionIDs { removedAt["\(key)/\(id)"] = now }
    guard var file = load(key, server: server) else { return }
    let before = file.sessions.count + file.unavailable.count
    for id in sessionIDs {
      (file.sessions[id], file.unavailable[id], availablePeers["\(key)/\(id)"]) = (nil, nil, nil)
    }
    files[key] = file
    if file.sessions.count + file.unavailable.count != before {
      scheduleSave(server: server, viewerID: viewerID)
    }
  }
  func retirePeer(_ window: UUID, in key: String) {
    for id in files[key]?.unavailable.keys ?? [:].keys {
      availablePeers["\(key)/\(id)"]?.remove(window)
    }
  }
  func suspendSessions(_ ids: Set<String>, window: UUID, server: String, viewerID: String) {
    let key = Self.key(server, viewerID: viewerID)
    guard var file = load(key, server: server) else { return }
    var changed = false
    for id in ids {
      let (scope, suspended) = ("\(key)/\(id)", file.unavailable[id] != nil)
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
        (file.unavailable[id], availablePeers[scope]) = (record, peers)
      }
      if file.unavailable[id] != nil { changed = true }
    }
    if changed { save(file, for: key, server: server, viewerID: viewerID) }
  }
  @discardableResult func reconcileUnavailable(
    _ listed: [String: Bool], server: String, viewerID: String
  ) -> Bool {
    let key = Self.key(server, viewerID: viewerID)
    guard var file = load(key, server: server), !file.unavailable.isEmpty else { return false }
    var changed = false
    for (id, record) in file.unavailable {
      guard let archived = listed[id] else { continue }
      (file.unavailable[id], availablePeers["\(key)/\(id)"]) = (nil, nil)
      if archived {
        removedAt["\(key)/\(id)"] = Date()
      } else if !SessionTabGroups.isDefault(record.snapshot) {
        file.sessions[id] = record
      }
      changed = true
    }
    if changed { save(file, for: key, server: server, viewerID: viewerID) }
    return changed
  }
  static func key(_ server: String, viewerID: String? = nil) -> String {
    let text: String =
      if let viewerID {
        server.replacingOccurrences(of: #"/+$"#, with: "", options: .regularExpression) + "\n"
          + viewerID
      } else { ServerChoice.normalizedID(server) }
    return SHA256.hash(data: Data(text.utf8)).prefix(12).lowerHexString
  }
}
nonisolated struct TabFile: Codable, Sendable {
  var version: Int
  var adoptedLegacy = false
  var server: String
  var windows: [TabWindowRecord] = []
  var sessions: [String: TabGroupRecord] = [:]
  var unavailable: [String: TabGroupRecord] = [:]
  private enum CodingKeys: String, CodingKey {
    case version, server, windows, sessions, unavailable, adoptedLegacy
  }
  init(version: Int, server: String) { (self.version, self.server) = (version, server) }
  init(from decoder: any Decoder) throws {
    let box = try decoder.container(keyedBy: CodingKeys.self)
    adoptedLegacy = try box.decodeIfPresent(Bool.self, forKey: .adoptedLegacy) ?? false
    version = try box.decode(Int.self, forKey: .version)
    server = try box.decode(String.self, forKey: .server)
    guard version >= 2 else {
      (windows, sessions) = TabMigration.migrate(
        try box.decode([LegacyWindowRecord].self, forKey: .windows))
      return
    }
    unavailable =
      try box.decodeIfPresent([String: TabGroupRecord].self, forKey: .unavailable) ?? [:]
    windows = try box.decodeIfPresent([TabWindowRecord].self, forKey: .windows) ?? []
    sessions = try box.decodeIfPresent([String: TabGroupRecord].self, forKey: .sessions) ?? [:]
  }
  func write(to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder.tabs.encode(self).write(to: url, options: .atomic)
  }
}
nonisolated struct TabWindowRecord: Codable, Sendable, Equatable {
  var window, launch: UUID
  var savedAt: Date
  var page: AppTabContent?
  var views: [String: TabWindowView] = [:]
  private enum CodingKeys: String, CodingKey { case window, launch, savedAt, page, views }
  init(
    window: UUID, launch: UUID, savedAt: Date, page: AppTabContent?,
    views: [String: TabWindowView] = [:]
  ) {
    (self.window, self.launch, self.savedAt) = (window, launch, savedAt)
    (self.page, self.views) = (page, views)
  }
  init(from decoder: any Decoder) throws {
    let box = try decoder.container(keyedBy: CodingKeys.self)
    window = try box.decode(UUID.self, forKey: .window)
    launch = try box.decode(UUID.self, forKey: .launch)
    savedAt = try box.decode(Date.self, forKey: .savedAt)
    page = try box.decodeIfPresent(AppTabContent.self, forKey: .page)
    views = (try? box.decode([String: TabWindowView].self, forKey: .views)) ?? [:]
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
  init(_ snap: TabWindowSnapshot) {
    (selectedID, split, layout) = (snap.selectedID, snap.split, snap.layout)
    alternatePanes = snap.alternatePanes
    for tab in snap.tabs {
      if case .browser(let id) = tab.content {
        pages[tab.id] = BrowserPage(id: id, title: tab.title, state: tab.browserState)
      }
    }
  }
  func restore(into snap: inout TabWindowSnapshot) {
    (snap.selectedID, snap.split, snap.layout) = (selectedID, split, layout)
    snap.alternatePanes = alternatePanes
    for idx in snap.tabs.indices {
      guard case .browser = snap.tabs[idx].content, let page = pages[snap.tabs[idx].id] else {
        continue
      }
      snap.tabs[idx].content = .browser(browserID: page.id)
      (snap.tabs[idx].title, snap.tabs[idx].browserState) = (page.title, page.state)
    }
  }
}
nonisolated struct TabGroupRecord: Codable, Sendable {
  var savedAt: Date
  var snapshot: TabWindowSnapshot
  var skipped: [String] = []
  private enum CodingKeys: String, CodingKey { case savedAt }
  init(savedAt: Date, snapshot: TabWindowSnapshot, skipped: [String] = []) {
    (self.savedAt, self.snapshot, self.skipped) = (savedAt, snapshot, skipped)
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
nonisolated struct LegacyWindowRecord: Decodable, Sendable {
  var window, launch: UUID
  var savedAt: Date
  var snapshot: TabWindowSnapshot
  var skipped: [String] = []
  private enum CodingKeys: String, CodingKey { case window, launch, savedAt }
  init(from decoder: any Decoder) throws {
    let box = try decoder.container(keyedBy: CodingKeys.self)
    window = try box.decode(UUID.self, forKey: .window)
    launch = try box.decode(UUID.self, forKey: .launch)
    savedAt = try box.decode(Date.self, forKey: .savedAt)
    (snapshot, skipped) = try LenientSnapshot.decode(from: decoder)
  }
}
nonisolated enum LenientSnapshot {
  private enum CodingKeys: String, CodingKey {
    case selectedID, tabs, closed, split, layout, alternatePanes, dismissedSideChats
  }
  static func decode(from decoder: any Decoder) throws -> (TabWindowSnapshot, [String]) {
    let box = try decoder.container(keyedBy: CodingKeys.self)
    let tabs = try box.decode([LenientTab].self, forKey: .tabs)
    let closed = try box.decodeIfPresent([LenientTab].self, forKey: .closed) ?? []
    let split = try box.decodeIfPresent(LenientSplit.self, forKey: .split)
    var snap = TabWindowSnapshot(
      tabs: tabs.compactMap(\.tab),
      selectedID: try box.decodeIfPresent(String.self, forKey: .selectedID),
      closed: closed.compactMap(\.tab), split: split?.split,
      layout: try? box.decode(PaneLayout<String>.self, forKey: .layout),
      dismissedSideChats: try box.decodeIfPresent(Set<String>.self, forKey: .dismissedSideChats)
        ?? Set(closed.compactMap { $0.tab?.content.discoverableChildID }))
    snap.alternatePanes = try? box.decode(SavedTabPanes.self, forKey: .alternatePanes)
    return (snap, (tabs + closed).compactMap(\.problem) + [split?.problem].compactMap(\.self))
  }
  static func encode(_ snap: TabWindowSnapshot, to encoder: any Encoder) throws {
    var box = encoder.container(keyedBy: CodingKeys.self)
    try box.encode(snap.tabs, forKey: .tabs)
    try box.encodeIfPresent(snap.selectedID, forKey: .selectedID)
    try box.encode(snap.closed, forKey: .closed)
    if !snap.dismissedSideChats.isEmpty {
      try box.encode(snap.dismissedSideChats, forKey: .dismissedSideChats)
    }
    try box.encodeIfPresent(snap.alternatePanes, forKey: .alternatePanes)
    try box.encodeIfPresent(snap.layout, forKey: .layout)
    try box.encodeIfPresent(snap.split, forKey: .split)
  }
}
nonisolated struct LenientSplit: Decodable {
  let split: TabSplitSnapshot?
  let problem: String?
  private enum CodingKeys: String, CodingKey { case version }
  init(from decoder: any Decoder) throws {
    do {
      let version = try decoder.container(keyedBy: CodingKeys.self).decode(
        Int.self, forKey: .version)
      guard version <= TabSplitSnapshot.version else {
        (split, problem) = (nil, "the split view is from a newer version of the app")
        return
      }
      (split, problem) = (try TabSplitSnapshot(from: decoder), nil)
    } catch { (split, problem) = (nil, "the split view could not be read (\(error))") }
  }
}
nonisolated private struct LenientTab: Decodable {
  let tab: AppTab?
  let problem: String?
  init(from decoder: any Decoder) throws {
    do {
      var decoded = try AppTab(from: decoder)
      if case .remoteBrowser(let sessionID, let id) = decoded.content, id.hasPrefix("session:"),
        id.hasSuffix("-chrome")
      {
        decoded.content = .remoteBrowser(
          sessionID: sessionID, tabID: RemoteBrowserTabs.sandboxTabID)
      }
      (tab, problem) = (decoded, nil)
    } catch { (tab, problem) = (nil, String(describing: error)) }
  }
}
nonisolated extension JSONEncoder {
  static var tabs: JSONEncoder {
    let enc = JSONEncoder()
    (enc.outputFormatting, enc.dateEncodingStrategy) = ([.prettyPrinted, .sortedKeys], .iso8601)
    return enc
  }
}
extension JSONDecoder {
  static var tabs: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}
nonisolated enum TabMigration {
  struct Grouped: Equatable {
    var page: AppTabContent?
    var groups: [String: TabWindowSnapshot]
  }
  static func migrate(_ windows: [LegacyWindowRecord]) -> (
    windows: [TabWindowRecord], sessions: [String: TabGroupRecord]
  ) {
    var (sessions, records): ([String: TabGroupRecord], [TabWindowRecord]) = ([:], [])
    for window in windows.sorted(by: { $0.savedAt > $1.savedAt }) {
      let grouped = group(window.snapshot)
      for (sessionID, snapshot) in grouped.groups where sessions[sessionID] == nil {
        let normalized = SessionTabGroups.normalized(snapshot, for: sessionID)
        if !SessionTabGroups.isDefault(normalized) {
          sessions[sessionID] = TabGroupRecord(
            savedAt: window.savedAt, snapshot: normalized, skipped: window.skipped)
        }
      }
      records.append(
        TabWindowRecord(
          window: window.window, launch: window.launch, savedAt: window.savedAt, page: grouped.page)
      )
    }
    return (records, sessions)
  }
  static func group(_ snapshot: TabWindowSnapshot) -> Grouped {
    var (owners, previous, waiting): ([String: String], String?, [String]) = ([:], nil, [])
    for tab in snapshot.tabs {
      if let sessionID = tab.content.sessionID {
        owners[tab.id] = sessionID
        for id in waiting { owners[id] = sessionID }
        (waiting, previous) = ([], sessionID)
      } else if case .browser = tab.content {
        if let previous { owners[tab.id] = previous } else { waiting.append(tab.id) }
      }
    }
    var groups: [String: TabWindowSnapshot] = [:]
    for tab in snapshot.tabs {
      if let sessionID = owners[tab.id] {
        groups[sessionID, default: TabWindowSnapshot()].tabs.append(tab)
      }
    }
    let (selected, other) = (
      snapshot.tabs.first { $0.id == snapshot.selectedID }, snapshot.split?.otherSelectedID
    )
    let page: AppTabContent? =
      selected.flatMap { owners[$0.id] }.map { .chat(sessionID: $0) }
      ?? selected.flatMap { $0.content.destination }.map(AppTabContent.init)
    for (sessionID, var group) in groups {
      let ids = Set(group.tabs.map(\.id))
      group.selectedID = [snapshot.selectedID, other].compactMap(\.self).first(where: ids.contains)
      let isPageSession = page == .chat(sessionID: sessionID)
      group.closed = snapshot.closed.filter {
        $0.content.sessionID.map { $0 == sessionID } ?? isPageSession
      }
      if let split = snapshot.split {
        let trailing = split.trailingIDs.filter(ids.contains)
        if !trailing.isEmpty, trailing.count < ids.count {
          group.split = TabSplitSnapshot(
            trailingIDs: trailing, focused: split.focused,
            otherSelectedID: other.flatMap { ids.contains($0) ? $0 : nil }, fraction: split.fraction
          )
        }
      }
      groups[sessionID] = group
    }
    return Grouped(page: page, groups: groups)
  }
}
struct SharedTabChange {
  var removed, positioned, dismissed: Set<String>
  var order: [String]
  var content: [String: AppTab]
  var pins: [String: Bool]
  var closed: [AppTab]
  init?(from before: TabWindowSnapshot, to after: TabWindowSnapshot) {
    let stackChanged = before.closed != after.closed
    let dismissalChanged = before.dismissedSideChats != after.dismissedSideChats
    guard before.tabs != after.tabs || stackChanged || dismissalChanged else { return nil }
    (closed, dismissed) = (after.closed, after.dismissedSideChats)
    let previous = before.tabs.keyed(by: \.id)
    order = after.tabs.map(\.id)
    let (beforeIDs, remaining) = (before.tabs.map(\.id), Set(order))
    removed = Set(beforeIDs).subtracting(remaining)
    positioned = remaining.subtracting(previous.keys)
    // Changing panes regroups the local strip. Only explicit order edits move existing peers.
    let common = remaining.intersection(previous.keys)
    let oldTrailing = Set(before.split?.trailingIDs ?? []).intersection(common)
    let newTrailing = Set(after.split?.trailingIDs ?? []).intersection(common)
    if oldTrailing == newTrailing, beforeIDs != order {
      for case .insert(_, let id, _) in order.difference(from: beforeIDs).insertions {
        positioned.insert(id)
      }
    }
    (content, pins) = ([:], [:])
    for tab in after.tabs {
      if previous[tab.id]?.content != tab.content { content[tab.id] = tab }
      if let old = previous[tab.id], old.isPinned != tab.isPinned { pins[tab.id] = tab.isPinned }
    }
    guard
      !removed.isEmpty || !positioned.isEmpty || !content.isEmpty || !pins.isEmpty || stackChanged
        || dismissalChanged
    else { return nil }
  }
}
extension TabStore {
  func receive(_ change: SharedTabChange, release: (AppTab) -> Void) {
    for index in tabs.indices.reversed() where change.removed.contains(tabs[index].id) {
      let tab = tabs[index]
      if closingShell == tab.id { closingShell = nil }
      release(tab)
      remove(at: index, remember: false, retiring: false, notify: false)
    }
    for index in tabs.indices {
      let id = tabs[index].id
      if let replacement = change.content[id] {
        previews?.forget(id)
        release(tabs[index])
        finishRemoteBrowserLaunch(id)
        clearRemoteBrowserLaunchError(id)
        tabs[index] = Self.copyForWindow(replacement)
      }
      if let pinned = change.pins[id] { tabs[index].isPinned = pinned }
    }
    if !change.positioned.isEmpty {
      var following: String?
      for id in change.order.reversed() {
        if change.positioned.contains(id) {
          let existing = tabs.firstIndex { $0.id == id }.map { tabs.remove(at: $0) }
          if let tab = existing ?? change.content[id].map(Self.copyForWindow) {
            let index = following.flatMap { next in tabs.firstIndex { $0.id == next } }
            tabs.insert(tab, at: index ?? tabs.endIndex)
          }
        }
        following = id
      }
    }
    let ordered = arranged(tabs)
    if ordered != tabs { tabs = ordered }
    if closed != change.closed { closed = change.closed }
    if dismissedSideChats != change.dismissed { dismissedSideChats = change.dismissed }
    changed(locally: false)
  }
  private static func copyForWindow(_ tab: AppTab) -> AppTab {
    var copy = tab
    if case .browser = tab.content { copy.content = .browser(browserID: UUID()) }
    return copy
  }
}
extension SessionTabGroups {
  func retire(_ group: TabStore) {
    group.onChange = nil
    for tab in group.tabs { _ = group.retire(tab) }
  }
  func releaseGroup(_ group: TabStore) {
    guard let releaseOnReset else { return retire(group) }
    group.onChange = nil
    for tab in group.tabs { releaseOnReset(tab) }
  }
  func restoreUntouchedGroups() {
    for (id, group) in groups where group.changedAt == nil && Self.isDefault(group.snapshot) {
      guard let saved = loadSaved?(id) else { continue }
      var initial = Self.normalized(saved, for: id)
      if let pageInUse { initial = Self.reassigningPages(initial, inUse: pageInUse) }
      if initial != group.snapshot { group.restore(initial) }
    }
  }
  func observe(_ group: TabStore, sessionID: String) {
    var previous = group.snapshot
    group.onChange = { [weak self, weak group] in
      guard let self, let group else { return }
      let (before, current) = (previous, group.snapshot)
      previous = current
      if readingPlaces[sessionID] != nil, before.tabs != current.tabs {
        let open = Set(current.tabs.map(\.id))
        readingPlaces[sessionID] = readingPlaces[sessionID]?.filter { open.contains($0.key) }
      }
      if let shareTabs, !receivingSharedTabs,
        let change = SharedTabChange(from: before, to: current)
      {
        shareTabs(sessionID, change)
      }
      groupChanged(sessionID)
    }
  }
  nonisolated static func reassigningPages(_ snapshot: TabWindowSnapshot, inUse: (UUID) -> Bool)
    -> TabWindowSnapshot
  {
    var snapshot = snapshot
    for index in snapshot.tabs.indices {
      if case .browser(let pageID) = snapshot.tabs[index].content, inUse(pageID) {
        snapshot.tabs[index].content = .browser(browserID: UUID())
      }
    }
    return snapshot
  }
  nonisolated static func isDefault(_ snapshot: TabWindowSnapshot) -> Bool {
    snapshot.tabs.count == 1 && snapshot.tabs[0].content.isPrimaryChat && !snapshot.tabs[0].isPinned
      && snapshot.closed.isEmpty && snapshot.split == nil && snapshot.dismissedSideChats.isEmpty
  }
}
extension TabPersistence {
  func connectTabs(
    _ tabs: SessionTabGroups, window: UUID, server: String, viewerID: String? = nil,
    release: @escaping @MainActor (AppTab) -> Void
  ) {
    let key = Self.key(server, viewerID: viewerID)
    tabs.releaseOnReset = release
    sharedReceivers[key, default: [:]][window] = { [weak tabs] sessionID, change in
      guard let tabs, let group = tabs.groups[sessionID] else { return }
      tabs.receivingSharedTabs = true
      defer { tabs.receivingSharedTabs = false }
      group.receive(change, release: release)
    }
    tabs.shareTabs = { [weak self] sessionID, change in
      guard let receivers = self?.sharedReceivers[key], receivers[window] != nil else { return }
      for (peer, receive) in receivers where peer != window { receive(sessionID, change) }
    }
    tabs.onChange = { [weak self] _ in self?.scheduleSave(server: server, viewerID: viewerID) }
  }
}
