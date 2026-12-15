import Foundation
import OmnigentPlatform

struct SettingsSwitchGroup {
  let title: LocalizedStringResource
  let rows: [SettingsSwitchRow]

  enum Kind: CaseIterable {
    case composer, projects, sessions, links

    func group(_ store: UserDefaults) -> SettingsSwitchGroup {
      switch self {
      case .composer:
        return composer(store)
      case .projects:
        let opensBoard = store.setting(InterfacePreferences.projectBoardKey, default: true)
        return SettingsSwitchGroup(
          title: "Projects",
          rows: [
            SettingsSwitchRow(
              title: "Kanban board views",
              detail:
                "Monitor a project's agents in one view and respond the moment one needs you.",
              identifier: "settings.project-kanban-board", isOn: opensBoard)
          ])
      case .sessions:
        let backgroundTitles = store.setting(
          SessionSettingsSection.backgroundTitlesKey, default: true)
        return SettingsSwitchGroup(
          title: "Sessions",
          rows: [
            SettingsSwitchRow(
              title: "Automatically name new sessions",
              detail:
                "Generate a concise title in the background after the first message. Turn this off to keep the default session name.",
              identifier: "settings.background-session-titles", isOn: backgroundTitles)
          ])
      case .links:
        let openLinksInApp = store.setting(InterfacePreferences.openLinksInAppKey, default: false)
        let openSubagentsInPanel = store.setting(
          InterfacePreferences.openSubagentsInPanelKey, default: false)
        return SettingsSwitchGroup(
          title: "Links and Sub-agents",
          rows: [
            SettingsSwitchRow(
              title: "Open links in the in-app browser",
              detail: "Open web links from chat and terminals inside Omnigent.",
              identifier: "settings.open-links-in-app", isOn: openLinksInApp),
            SettingsSwitchRow(
              title: "Open sub-agents in a new window",
              detail:
                "On: a sub-agent opens in a window of its own, beside this one. Off: it opens in a tab beside its session's chat. On iPhone, sub-agents always open in a tab.",
              identifier: "settings.open-subagents-in-panel", isOn: openSubagentsInPanel),
          ])
      }
    }

    private func composer(_ store: UserDefaults) -> SettingsSwitchGroup {
      let submitWithCommandReturn = store.setting(
        ComposerPreferences.submitWithCommandReturnKey, default: false)
      let alwaysSteer = store.setting(ComposerPreferences.alwaysSteerKey, default: true)
      return SettingsSwitchGroup(
        title: "Composer",
        rows: [
          SettingsSwitchRow(
            title: "Send with Command-Return",
            detail: submitWithCommandReturn.value
              ? "Return inserts a new line; Command-Return sends."
              : "Return sends; Shift-Return or Option-Return inserts a new line.",
            identifier: "settings.submit-with-command-return", isOn: submitWithCommandReturn),
          SettingsSwitchRow(
            title: "Always steer",
            detail:
              "Send follow-ups straight into the running turn instead of queuing them. The agent folds each one into its current work where the harness supports it.",
            identifier: "settings.always-steer", isOn: alwaysSteer),
        ])

    }
  }
}
