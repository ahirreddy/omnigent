public import Foundation
public import OmnigentPlatform

/// Desktop categories shared by the standalone settings window and the workspace sidebar.
public struct OmnigentSettingsView {
  private let desktop: DesktopController
  private let recentServers: [URL]
  private let browserSettings: @MainActor () -> [DesktopSettingsSection]
  private let extraTabs: [SettingsTabItem]
  private let selection: NativeValue<String>?

  /// Places edition-specific General groups after the built-in server and shortcut controls.
  public init(
    desktop: DesktopController, recentServers: [URL] = [],
    extraTabs: [SettingsTabItem] = [], selection: NativeValue<String>? = nil,
    browserSettings: @escaping @MainActor () -> [DesktopSettingsSection] = { [] }
  ) {
    self.desktop = desktop
    self.recentServers = recentServers
    self.extraTabs = extraTabs
    self.selection = selection
    self.browserSettings = browserSettings
  }

  /// Builds standalone Settings. The main app uses tabs directly in its own sidebar.
  public func makeView(in context: NativeViewContext = .init()) -> SettingsTabWindow {
    SettingsTabWindow(tabs: tabs, selection: selection, in: context)
  }

  /// Every tab, in order: General and Notifications, the app's, then Local Server and Advanced.
  public var tabs: [SettingsTabItem] {
    let leading = [
      SettingsTabItem(SettingsTabID.general, systemImage: "gearshape") { context in
        GeneralSettingsTab(
          preferences: desktop.preferences, managed: desktop.managedPreferences,
          recentServers: recentServers, browserSettings: browserSettings,
          floatingPanel: desktop.floatingPanelShortcut
        ).makeView(in: context)
      },
      SettingsTabItem(SettingsTabID.notifications, systemImage: "bell.badge") { context in
        NotificationSettingsTab(
          preferences: desktop.preferences, notifications: desktop.notifications
        ).makeView(in: context)
      },
    ]
    let trailing = [
      SettingsTabItem(SettingsTabID.localServer, systemImage: "server.rack") { context in
        LocalServerSettingsTab(
          manager: desktop.localServer, preferences: desktop.localServerPreferences,
          showLogs: desktop.showServerLogs
        ).makeView(in: context)
      },
      SettingsTabItem(SettingsTabID.advanced, systemImage: "gearshape.2") { context in
        AdvancedSettingsTab(managed: desktop.managedPreferences).makeView(in: context)
      },
    ]
    return leading + extraTabs + trailing
  }
}

struct GeneralSettingsTab {
  let preferences: DesktopPreferences
  let managed: ManagedPreferences
  let recentServers: [URL]
  var browserSettings: @MainActor () -> [DesktopSettingsSection] = { [] }
  var floatingPanel: FloatingPanelShortcut?

  func makeView(in context: NativeViewContext = .init()) -> MacGeneralSettingsForm {
    let servers = Result { () throws(ManagedPreferencesError) in try managed.servers().servers }
    let selection = NativeValue(
      get: { preferences.defaultServerURL },
      set: { preferences.defaultServerURL = $0 })
    let row: DefaultServerSetting
    switch servers {
    case .success(let values):
      row = DefaultServerSetting(
        selection: selection, managed: values, recents: recentServers, error: nil)
    case .failure(let error):
      row = DefaultServerSetting(
        selection: selection, managed: [], recents: recentServers, error: error)
    }
    return MacGeneralSettingsForm(in: context, retainsControls: true) { _ in
      var sections = [DesktopSettingsSection("Servers", rows: [row.formContent])]
      if let floatingPanel, floatingPanel.isAvailable {
        sections.append(FloatingPanelShortcutSection(shortcut: floatingPanel).section)
      }
      return sections + browserSettings()
    }
  }
}

extension ManagedPreferencesError {
  /// A one-line description for Settings.
  public var localizedSummary: String {
    switch self {
    case .notAnArray(let domain): "\(domain) serverUrls is not a list"
    case .tooManyServers(let domain, let count):
      "\(domain) serverUrls has \(count) entries (at most \(ManagedPreferences.maximumServerCount))"
    case .invalidServer(let domain, let index, let reason):
      "\(domain) serverUrls entry \(index + 1) \(reason)"
    case .notABoolean(let domain, let key): "\(domain) \(key) is not a boolean"
    }
  }
}
