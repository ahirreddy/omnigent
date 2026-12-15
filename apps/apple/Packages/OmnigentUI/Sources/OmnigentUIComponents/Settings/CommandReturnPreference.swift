import Foundation

extension ComposerPreferences {
  /// Whether Command-Return sends, for a view's first render.
  @MainActor static var commandReturnSends: Bool {
    UserDefaults.standard.bool(forKey: submitWithCommandReturnKey)
  }
}
