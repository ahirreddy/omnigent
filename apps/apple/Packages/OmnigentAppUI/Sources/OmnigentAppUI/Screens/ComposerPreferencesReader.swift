import Foundation
import OmnigentPlatform
import OmnigentUIComponents

/// The composer's stored preferences, as the screen that builds a composer holds them.
nonisolated struct StoredComposerPreferences: Equatable {
  /// Return inserts a newline and Command-Return sends.
  var submitWithCommandReturn: Bool
  /// A message sent mid-turn goes into the running turn.
  var alwaysSteer: Bool

  /// The stored values, for a screen's first render.
  @MainActor
  static func stored(in defaults: UserDefaults = .standard) -> Self {
    Self(
      submitWithCommandReturn: defaults.bool(
        forKey: ComposerPreferences.submitWithCommandReturnKey),
      alwaysSteer: defaults.object(forKey: ComposerPreferences.alwaysSteerKey) as? Bool ?? true)
  }
}

/// Only the two relevant settings can invalidate a mounted composer.
@MainActor
final class ComposerPreferencesReader {
  private let monitor = SettingsDefaultsMonitor()

  init(preferences: NativeValue<StoredComposerPreferences>, defaults: UserDefaults = .standard) {
    func refresh() {
      let stored = StoredComposerPreferences.stored(in: defaults)
      if preferences.value != stored { preferences.value = stored }
    }
    monitor.watch(defaults, action: refresh)
    refresh()
  }
}
