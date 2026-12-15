import CryptoKit

#if os(macOS)
  public import Foundation
#else
  import Foundation
#endif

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
