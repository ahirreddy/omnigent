import Foundation
import OmnigentPlatform
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

@MainActor
struct ComposerPreferencesReaderTests {
  @Test("Mount reads the selected suite and only changed composer settings publish")
  func storedPreferences() async throws {
    let defaults = try scratchDefaults()
    var value = StoredComposerPreferences(submitWithCommandReturn: true, alwaysSteer: false)
    var changes: [StoredComposerPreferences] = []
    let reader = ComposerPreferencesReader(
      preferences: NativeValue(
        get: { value },
        set: {
          value = $0
          changes.append($0)
        }), defaults: defaults)
    defer { withExtendedLifetime(reader) {} }
    #expect(changes == [.init(submitWithCommandReturn: false, alwaysSteer: true)])

    defaults.set("other", forKey: "unrelated")
    defaults.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
    try await eventually("the submit key preference") { value.submitWithCommandReturn }
    defaults.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
    defaults.set(false, forKey: ComposerPreferences.alwaysSteerKey)
    try await eventually("the steer preference") { !value.alwaysSteer }
    #expect(changes.count == 3)
    #expect(value == StoredComposerPreferences(submitWithCommandReturn: true, alwaysSteer: false))
  }
}
