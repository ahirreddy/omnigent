import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentServices

@Suite(.serialized) struct UserDefaultsSettingsStorageTests {
  private func withDefaults(_ body: (UserDefaults, UserDefaultsSettingsStorage) throws -> Void)
    throws
  {
    let suite = "ai.omnigent.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try body(defaults, UserDefaultsSettingsStorage(defaults: defaults))
  }

  @Test func roundTripsStringsObjectsNumbersBooleansAndRemovals() throws {
    try withDefaults { defaults, storage in
      try storage.set(key: "omnigent.serverURL", value: "\"https://example.com\"")
      #expect(defaults.string(forKey: "omnigent.serverURL") == "https://example.com")
      #expect(try storage.get(key: "omnigent.serverURL") == "\"https://example.com\"")

      try storage.set(key: "flags", value: "{\"a\":[1,true,\"x\"]}")
      #expect(try storage.get(key: "flags") == "{\"a\":[1,true,\"x\"]}")
      try storage.set(key: "count", value: "42")
      #expect(try storage.get(key: "count") == "42")

      try storage.set(key: "k", value: "\"v\"")
      try storage.set(key: "k", value: nil)
      #expect(try storage.get(key: "k") == nil)
      try storage.set(key: "k", value: "\"again\"")
      try storage.set(key: "k", value: "null")
      #expect(try storage.get(key: "k") == nil)
    }
  }

  @Test func rejectsInvalidJSONNullInContainersAndNonJSONValues() throws {
    try withDefaults { defaults, storage in
      #expect(throws: SettingsStorageError.self) { try storage.set(key: "k", value: "{not json") }
      #expect(throws: SettingsStorageError.self) { try storage.set(key: "k", value: "[1, null]") }
      defaults.set(Double.infinity, forKey: "omnigent.number")
      defaults.set(Date(timeIntervalSince1970: 0), forKey: "date")
      #expect(throws: SettingsStorageError.self) { try storage.get(key: "omnigent.number") }
      #expect(throws: SettingsStorageError.self) { try storage.get(key: "date") }
    }
  }
}

@Suite struct ManagedPreferencesSourceTests {
  private let domain = "ai.omnigent.mac"

  private func source(
    _ values: [String: any Sendable], forced: Set<String> = []
  ) -> ManagedPreferencesSource {
    let read: @Sendable (String, String) -> Any? = { key, domain in
      guard domain == "ai.omnigent.mac" else { return nil }
      return values[key]
    }
    let isForced: @Sendable (String, String) -> Bool = { key, domain in
      domain == "ai.omnigent.mac" && forced.contains(key)
    }
    return ManagedPreferencesSource(reader: read, forced: isForced)
  }

  @Test func convertsPlistValuesKeepingBooleansDistinctAndReportsForcedKeys() throws {
    let managed = source(
      [
        "serverUrls": ["https://a.example", "https://b.example"],
        "enabled": true, "zero": false, "count": 1,
        "when": Date(timeIntervalSince1970: 0), "blob": Data([1, 2, 3]),
        "url": URL(string: "https://example.com")!,
      ], forced: ["serverUrls"])

    #expect(
      managed.value(key: "serverUrls", domain: domain)
        == "[\"https://a.example\",\"https://b.example\"]")
    #expect(managed.value(key: "enabled", domain: domain) == "true")
    #expect(managed.value(key: "zero", domain: domain) == "false")
    #expect(managed.value(key: "count", domain: domain) == "1")
    #expect(managed.value(key: "when", domain: domain) == "\"1970-01-01T00:00:00Z\"")
    #expect(managed.value(key: "blob", domain: domain) == "\"AQID\"")
    #expect(managed.value(key: "url", domain: domain) == nil)
    #expect(managed.value(key: "enabled", domain: "ai.omnigent.other") == nil)
    #expect(managed.isForced(key: "serverUrls", domain: domain))
    #expect(!managed.isForced(key: "count", domain: domain))
    #expect(throws: ManagedPreferenceError.nonFiniteNumber) {
      _ = try ManagedPreferencesSource.jsonText(for: Double.nan)
    }
  }
}
