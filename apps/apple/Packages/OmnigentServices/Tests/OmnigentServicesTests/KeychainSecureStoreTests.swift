import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentServices

@Suite(.serialized) struct KeychainSecureStoreTests {
  @Test func fileBasedKeychainRoundTripsAndIsolatesAccountsAndBuilds() throws {
    let service = "ai.omnigent.tests.\(UUID().uuidString)"
    let store = KeychainSecureStore(mode: .fileBased(build: "aaaa"), serviceName: { _ in service })
    let otherBuild = KeychainSecureStore(
      mode: .fileBased(build: "bbbb"), serviceName: { _ in service })
    let first = SecureStoreKey(namespace: "oidc", account: "a")
    let second = SecureStoreKey(namespace: "oidc", account: "b")
    defer {
      try? store.delete(key: first)
      try? store.delete(key: second)
      try? otherBuild.delete(key: first)
    }

    #expect(store.service(for: "oidc") == "\(service).build-aaaa")
    #expect(try store.get(key: first) == nil)
    try store.set(key: first, value: Data("one".utf8))
    try store.set(key: second, value: Data("two".utf8))
    #expect(try store.get(key: first) == Data("one".utf8))
    #expect(try otherBuild.get(key: first) == nil)

    try store.set(key: first, value: Data("updated".utf8))
    #expect(try store.get(key: first) == Data("updated".utf8))
    try store.delete(key: first)
    #expect(try store.get(key: first) == nil)
    try store.delete(key: first)
  }

  @Test func keychainErrorHandlingAndServiceNames() throws {
    let service = "ai.omnigent.tests.\(UUID().uuidString)"
    let failingAdd = KeychainSecureStore(
      mode: .fileBased(build: nil), serviceName: { _ in service },
      addItem: { _ in errSecDuplicateItem })
    let item = SecureStoreKey(namespace: "oidc", account: "add-fails")
    #expect(throws: SecureStoreError.self) {
      try failingAdd.set(key: item, value: Data("x".utf8))
    }

    let bytes = Data("value".utf8)
    #expect(try KeychainSecureStore.itemData(bytes as CFData, of: "item") == bytes)
    #expect(throws: SecureStoreError.self) {
      _ = try KeychainSecureStore.itemData("text" as CFString, of: "item")
    }

    guard
      case .Unavailable = KeychainSecureStore.failure(
        errSecInteractionNotAllowed, operation: "read"),
      case .Other = KeychainSecureStore.failure(errSecParam, operation: "read")
    else {
      Issue.record("unexpected Keychain error classification")
      return
    }

    #expect(
      KeychainSecureStore.defaultService(for: "databricks") == "ai.omnigent.ios.databricks-oauth")
    #expect(KeychainSecureStore.defaultService(for: "oidc") == "ai.omnigent.ios.oidc")
    #expect(KeychainSecureStore.defaultService(for: "accounts") == "ai.omnigent.accounts")
    #expect(KeychainSecureStore.defaultService(for: "other") == "ai.omnigent.other")
  }
}

@Suite("Credential files") struct CredentialFileStoreTests {
  private func directory() -> URL {
    FileManager.default.temporaryDirectory.appending(
      path: "omnigent-credentials-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func permissions(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require(attributes[.posixPermissions] as? Int)
  }

  @Test("Values round-trip with 0700/0600 permissions, hashed filenames, and delete cleanly")
  func roundTripAndDelete() throws {
    let folder = directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = CredentialFileStore(directory: folder)
    let account = "https://workspace.example.com?o=42"
    let grant = SecureStoreKey(namespace: "databricks", account: account)
    let other = SecureStoreKey(namespace: "oidc", account: account)

    try store.set(key: grant, value: Data("first".utf8))
    try store.set(key: other, value: Data("other".utf8))
    try store.set(key: grant, value: Data("second".utf8))
    #expect(try store.get(key: grant) == Data("second".utf8))
    #expect(try store.get(key: other) == Data("other".utf8))
    #expect(try permissions(folder) == 0o700)

    let files = try FileManager.default.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: nil)
    #expect(files.count == 2)
    for file in files {
      #expect(try permissions(file) == 0o600)
      #expect(!file.lastPathComponent.contains("example.com"))
    }

    try store.delete(key: grant)
    #expect(try store.get(key: grant) == nil)
    try store.delete(key: grant)
  }

  @Test("Unreadable files and unwritable directories surface errors")
  func errorPaths() throws {
    let folder = directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = CredentialFileStore(directory: folder)
    let key = SecureStoreKey(namespace: "accounts", account: "ada")
    try store.set(key: key, value: Data("token".utf8))
    let file = try #require(
      FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    #expect(throws: SecureStoreError.self) { try store.get(key: key) }

    let blocker = directory()
    defer { try? FileManager.default.removeItem(at: blocker) }
    try Data().write(to: blocker)
    #expect(throws: SecureStoreError.self) {
      try CredentialFileStore(directory: blocker).set(key: key, value: Data("x".utf8))
    }
  }
}
