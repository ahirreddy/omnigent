public import SwiftUI

/// Settings > General > Composer: the send shortcut and Always steer, read by every composer
/// through ``ComposerPreferences``.
public struct ComposerSettingsSection: View {
  private var preferences = ComposerPreferenceRows()

  /// Creates the section.
  public init() {}

  /// The section.
  public var body: some View {
    preferences.group.section.commandReturnPreference(preferences.$submitWithCommandReturn)
  }
}

/// Settings > General > Sessions: automatic session titles. The connection applies it to the
/// requests that start a session's turns (`SessionPreferences` in OmnigentStores, same key).
public struct SessionSettingsSection: View {
  /// The web's key; on unless turned off.
  public static let backgroundTitlesKey = "omnigent:background-session-titles"
  private var preferences = SessionPreferenceRows()

  /// Creates the section.
  public init() {}

  /// The section.
  public var body: some View { preferences.group.section }
}

/// Settings > General > Projects: whether a project opens its board of sessions (the web's
/// Kanban board views), where the server offers boards.
public struct ProjectBoardSettingsSection: View {
  private var preferences = ProjectPreferenceRows()

  /// Creates the section.
  public init() {}

  /// The section.
  public var body: some View { preferences.group.section }
}
