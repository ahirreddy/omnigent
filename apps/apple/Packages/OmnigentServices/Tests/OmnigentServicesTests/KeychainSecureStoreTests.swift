import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentServices

@Suite(.serialized) struct KeychainSecureStoreTests {
  @Test func keychainAndCredentialFilesEnforceIsolationPermissionsAndErrors() throws {
    typealias Store = KeychainSecureStore
    let mgr = FileManager.default
    func perms(_ url: URL) throws -> Int {
      let attrs = try mgr.attributesOfItem(atPath: url.path)
      let mode = attrs[.posixPermissions] as? Int
      return try #require(mode)
    }
    let svc = "ai.omnigent.tests.\(UUID().uuidString)"
    let store = Store(mode: .fileBased(build: "aaaa"), serviceName: { _ in svc })
    let other = Store(mode: .fileBased(build: "bbbb"), serviceName: { _ in svc })
    let key = SecureStoreKey(namespace: "oidc", account: "a")
    defer {
      try? store.delete(key: key)
      try? other.delete(key: key)
    }
    let initial = try store.get(key: key)
    try store.set(key: key, value: Data("one".utf8))
    let isolated = try [store.get(key: key), other.get(key: key)]
    try store.set(key: key, value: Data("two".utf8))
    let updated = try store.get(key: key)
    try store.delete(key: key)
    try store.delete(key: key)
    let afterDel = try store.get(key: key)
    #expect(store.service(for: "oidc") == "\(svc).build-aaaa" && initial == nil)
    #expect(isolated == [Data("one".utf8), nil] && updated == Data("two".utf8) && afterDel == nil)
    let dup = Store(
      mode: .fileBased(build: nil), serviceName: { _ in svc }, addItem: { _ in errSecDuplicateItem }
    )
    #expect(throws: SecureStoreError.self) { try dup.set(key: key, value: Data("x".utf8)) }
    let raw = Data("val".utf8)
    let decoded = try Store.itemData(raw as CFData, of: "item")
    #expect(decoded == raw)
    #expect(throws: SecureStoreError.self) { _ = try Store.itemData("txt" as CFString, of: "item") }
    guard
      case .Unavailable = Store.failure(errSecInteractionNotAllowed, operation: "r"),
      case .Other = Store.failure(errSecParam, operation: "r")
    else {
      Issue.record("unexpected Keychain classification")
      return
    }
    for (nsName, exp) in [
      ("databricks", "ai.omnigent.ios.databricks-oauth"), ("oidc", "ai.omnigent.ios.oidc"),
      ("accounts", "ai.omnigent.accounts"), ("other", "ai.omnigent.other"),
    ] { #expect(Store.defaultService(for: nsName) == exp) }
    let dir = mgr.temporaryDirectory.appending(path: "creds-\(UUID().uuidString)")
    defer { try? mgr.removeItem(at: dir) }
    let fileStore = CredentialFileStore(directory: dir)
    let acct = "https://workspace.example.com?o=42"
    let grant = SecureStoreKey(namespace: "databricks", account: acct)
    let oidc = SecureStoreKey(namespace: "oidc", account: acct)
    try fileStore.set(key: grant, value: Data("first".utf8))
    try fileStore.set(key: oidc, value: Data("other".utf8))
    try fileStore.set(key: grant, value: Data("second".utf8))
    let gotFiles = try [fileStore.get(key: grant), fileStore.get(key: oidc)]
    let dirMode = try perms(dir)
    let files = try mgr.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
    #expect(gotFiles == [Data("second".utf8), Data("other".utf8)] && dirMode == 0o700)
    #expect(files.count == 2)
    for file in files {
      let mode = try perms(file)
      #expect(mode == 0o600 && !file.lastPathComponent.contains("example.com"))
    }
    try fileStore.delete(key: grant)
    try fileStore.delete(key: grant)
    let gone = try fileStore.get(key: grant)
    let left = try #require(mgr.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
    try mgr.setAttributes([.posixPermissions: 0o000], ofItemAtPath: left.path)
    defer { try? mgr.setAttributes([.posixPermissions: 0o600], ofItemAtPath: left.path) }
    #expect(gone == nil)
    #expect(throws: SecureStoreError.self) { try fileStore.get(key: oidc) }
    let blk = mgr.temporaryDirectory.appending(path: "blk-\(UUID().uuidString)")
    defer { try? mgr.removeItem(at: blk) }
    try Data().write(to: blk)
    #expect(throws: SecureStoreError.self) {
      try CredentialFileStore(directory: blk).set(key: oidc, value: Data("x".utf8))
    }
  }
}
