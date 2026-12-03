public import SwiftUI

/// Settings > General > Composer: the send shortcut and Always steer, read by every composer
/// through ``ComposerPreferences``.
public struct ComposerSettingsSection: View {
  @State private var submitWithCommandReturn = ComposerPreferences.commandReturnSends
  @AppStorage(ComposerPreferences.alwaysSteerKey) private var alwaysSteer = true

  /// Creates the section.
  public init() {}

  /// The section.
  public var body: some View {
    Section {
      SettingsSwitchRow(
        title: "Send with Command-Return",
        detail: submitWithCommandReturn
          ? "Return inserts a new line; Command-Return sends."
          : "Return sends; Shift-Return or Option-Return inserts a new line.",
        identifier: "settings.submit-with-command-return", isOn: $submitWithCommandReturn)
      SettingsSwitchRow(
        title: "Always steer",
        detail:
          "Send follow-ups straight into the running turn instead of queuing them. The agent folds each one into its current work where the harness supports it.",
        identifier: "settings.always-steer", isOn: $alwaysSteer)
    } header: {
      Text("Composer")
    }
    .commandReturnPreference($submitWithCommandReturn)
  }
}

/// Settings > General > Sessions: automatic session titles. The connection applies it to the
/// requests that start a session's turns (`SessionPreferences` in OmnigentStores, same key).
public struct SessionSettingsSection: View {
  /// The web's key; on unless turned off.
  public static let backgroundTitlesKey = "omnigent:background-session-titles"

  @AppStorage(Self.backgroundTitlesKey) private var backgroundTitles = true

  /// Creates the section.
  public init() {}

  /// The section.
  public var body: some View {
    Section {
      SettingsSwitchRow(
        title: "Automatically name new sessions",
        detail:
          "Generate a concise title in the background after the first message. Turn this off to keep the default session name.",
        identifier: "settings.background-session-titles", isOn: $backgroundTitles)
    } header: {
      Text("Sessions")
    }
  }
}

/// Settings > General > Projects: whether a project opens its board of sessions (the web's
/// Kanban board views), where the server offers boards.
public struct ProjectBoardSettingsSection: View {
  @AppStorage(InterfacePreferences.projectBoardKey) private var opensBoard = true

  /// Creates the section.
  public init() {}

  /// The section.
  public var body: some View {
    Section {
      SettingsSwitchRow(
        title: "Kanban board views",
        detail: "Monitor a project's agents in one view and respond the moment one needs you.",
        identifier: "settings.project-kanban-board", isOn: $opensBoard)
    } header: {
      Text("Projects")
    }
  }
}
