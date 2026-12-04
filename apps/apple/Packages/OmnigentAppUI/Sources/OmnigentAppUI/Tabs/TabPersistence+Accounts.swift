import CryptoKit
public import Foundation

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
