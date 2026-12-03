import SwiftUI

struct SettingsSwitchGroup {
  let title: LocalizedStringResource
  let rows: [SettingsSwitchRow]

  var section: some View {
    Section {
      ForEach(rows, id: \.identifier) { $0 }
    } header: {
      Text(title)
    }
  }
}

struct ComposerPreferenceRows: DynamicProperty {
  @State var submitWithCommandReturn = ComposerPreferences.commandReturnSends
  @AppStorage(ComposerPreferences.alwaysSteerKey) private var alwaysSteer = true

  var group: SettingsSwitchGroup {
    SettingsSwitchGroup(
      title: "Composer",
      rows: [
        SettingsSwitchRow(
          title: "Send with Command-Return",
          detail: submitWithCommandReturn
            ? "Return inserts a new line; Command-Return sends."
            : "Return sends; Shift-Return or Option-Return inserts a new line.",
          identifier: "settings.submit-with-command-return", isOn: $submitWithCommandReturn),
        SettingsSwitchRow(
          title: "Always steer",
          detail:
            "Send follow-ups straight into the running turn instead of queuing them. The agent folds each one into its current work where the harness supports it.",
          identifier: "settings.always-steer", isOn: $alwaysSteer),
      ])
  }
}

struct SessionPreferenceRows: DynamicProperty {
  @AppStorage(SessionSettingsSection.backgroundTitlesKey) private var backgroundTitles = true

  var group: SettingsSwitchGroup {
    SettingsSwitchGroup(
      title: "Sessions",
      rows: [
        SettingsSwitchRow(
          title: "Automatically name new sessions",
          detail:
            "Generate a concise title in the background after the first message. Turn this off to keep the default session name.",
          identifier: "settings.background-session-titles", isOn: $backgroundTitles)
      ])
  }
}

struct ProjectPreferenceRows: DynamicProperty {
  @AppStorage(InterfacePreferences.projectBoardKey) private var opensBoard = true

  var group: SettingsSwitchGroup {
    SettingsSwitchGroup(
      title: "Projects",
      rows: [
        SettingsSwitchRow(
          title: "Kanban board views",
          detail: "Monitor a project's agents in one view and respond the moment one needs you.",
          identifier: "settings.project-kanban-board", isOn: $opensBoard)
      ])
  }
}

struct LinkPreferenceRows: DynamicProperty {
  @AppStorage(InterfacePreferences.openLinksInAppKey) private var openLinksInApp = false
  @AppStorage(InterfacePreferences.openSubagentsInPanelKey) private var openSubagentsInPanel =
    false

  var group: SettingsSwitchGroup {
    SettingsSwitchGroup(
      title: "Links and Sub-agents",
      rows: [
        SettingsSwitchRow(
          title: "Open links in the in-app browser",
          detail: "Open web links from chat and terminals inside Omnigent.",
          identifier: "settings.open-links-in-app", isOn: $openLinksInApp),
        SettingsSwitchRow(
          title: "Open sub-agents in a new window",
          detail:
            "On: a sub-agent opens in a window of its own, beside this one. Off: it opens in a tab beside its session's chat. On iPhone, sub-agents always open in a tab.",
          identifier: "settings.open-subagents-in-panel", isOn: $openSubagentsInPanel),
      ])
  }
}
