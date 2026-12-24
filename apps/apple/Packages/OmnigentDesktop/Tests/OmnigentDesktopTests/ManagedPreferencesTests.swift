import Foundation
import Testing

@testable import OmnigentDesktop

// Cases ported from web/electron/test/managed_preferences.test.js. Electron "fails closed" by
// returning an empty list; the native reader throws so the app can show why the list was ignored.

@MainActor
private func reader(
  _ values: [String: [String: Any]], forced: Set<String> = [],
  domains: [String] = ManagedPreferences.defaultDomains
) -> (ManagedPreferences, () -> [String]) {
  var calls: [String] = []
  let preferences = ManagedPreferences(
    domains: domains,
    readValue: { key, domain in
      calls.append("\(domain):\(key)")
      return values[domain]?[key]
    },
    readForced: { key, domain in forced.contains("\(domain):\(key)") })
  return (preferences, { calls })
}

@Suite("Managed preferences")
@MainActor
struct ManagedPreferencesTests {
  @Test("internal features need an explicit boolean true")
  func internalFeatures() throws {
    let key = ManagedPreferences.databricksInternalFeaturesKey
    #expect(try reader(["ai.omnigent.desktop": [key: true]]).0.internalFeaturesEnabled())
    #expect(try !reader(["ai.omnigent.mac": [key: false]]).0.internalFeaturesEnabled())
    #expect(try !reader([:]).0.internalFeaturesEnabled())
    for value: Any in [1, "true", [true]] {
      #expect(throws: ManagedPreferencesError.notABoolean(domain: "ai.omnigent.mac", key: key)) {
        try reader(["ai.omnigent.mac": [key: value]]).0.internalFeaturesEnabled()
      }
    }
  }
}
