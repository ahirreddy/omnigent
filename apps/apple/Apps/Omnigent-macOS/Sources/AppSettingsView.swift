import AppKit
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentDesktop
import OmnigentPlatform
import OmnigentTerminalUI
import OmnigentUIComponents

#if OMNIGENT_CHROMIUM
  import OmnigentDesktopUpdate
#endif

@MainActor struct AppSettingsView {
  let services: AppServices
  #if OMNIGENT_CHROMIUM
    var updater: SparkleUpdater?
  #endif
  let navigator: SettingsNavigator

  func makeView(in context: NativeViewContext = .init()) -> NSView { page.makeView(in: context) }
  func update(_ view: NSView, in context: NativeViewContext) { page.update(view, in: context) }

  private var page: SettingsPage {
    let selection = NativeValue.constant(navigator).tab
    let appearance = AppearanceSettingsView(preferences: services.theme, includesData: true)
    let servers = ServerSettingsContainer(navigator: navigator, openSession: services.openSession)
    let tabs = OmnigentSettingsView(
      desktop: services.desktop, recentServers: services.recentServers.urls,
      extraTabs: [
        SettingsTabItem(
          SettingsNavigator.appearanceTab, systemImage: "paintpalette",
          content: { appearance.makeView(in: appearanceContext($0)) },
          update: { appearance.update($0, in: appearanceContext($1)) }),
        SettingsTabItem(
          SettingsNavigator.terminalTab, systemImage: "apple.terminal",
          content: {
            let pane = TerminalSettingsView()
            pane.update(in: $0)
            return pane
          }, update: { ($0 as? TerminalSettingsView)?.update(in: $1) }),
        SettingsTabItem(
          "Phone", systemImage: "iphone",
          content: {
            MacPhoneSharingSettings(
              servers: services.pairingServers(), relay: services.phoneRelay, in: $0)
          },
          update: {
            ($0 as? MacPhoneSharingSettings)?.update(servers: services.pairingServers(), in: $1)
          }),
        SettingsTabItem(
          SettingsNavigator.serversTab, systemImage: "network", isWide: true,
          content: servers.makeView, update: servers.update),
      ], selection: selection, browserSettings: generalSections
    ).tabs
    return SettingsPage(
      categories: tabs.map(Self.category), selection: selection, search: search(tabs),
      back: { navigator.close() })
  }
  private func appearanceContext(_ base: NativeViewContext) -> NativeViewContext {
    var context = base
    context.pickerVisibilitySource = PickerVisibilityAdapter.source()
    return context
  }
  private func generalSections() -> [DesktopSettingsSection] {
    let (browser, preferences) = (services.browser, services.browserPreferences)
    var sections = [
      DesktopSettingsSection(content: MacGeneralPreferenceSections().content),
      DesktopSettingsSection(
        "Browser", footer: "\(BrowserSettingsSections.engineFooter(preferences: preferences))",
        rows: [
          BrowserSettingsSections.engine(
            preferences: preferences, provider: services.browserProvider)
        ]),
      DesktopSettingsSection(content: BrowserSettingsSections.browsing(environment: browser)),
    ]
    if services.desktop.localServer.capability.isAvailable {
      sections.append(TrustedSSHHostsView(hosts: .shared, browser: browser).section)
    }
    if browser.extensions != nil {
      sections.append(
        DesktopSettingsSection(
          "Extensions", rows: [BrowserSettingsSections.extensions(environment: browser)]))
    }
    sections.append(
      DesktopSettingsSection(
        "Downloads",
        rows: [
          BrowserSettingsSections.downloads(
            settings: BrowserPromptPresenter.shared.downloadSettings)
        ]))
    #if OMNIGENT_CHROMIUM
      if let updater {
        sections.append(
          DesktopSettingsSection(
            content: NativeSettingsContent(
              makeView: { UpdateSettingsSection(updater: updater, issue: services.updaterIssue) },
              update: { $0.isEnabled = $1.isEnabled }, height: { $0.height(at: $1) })))
      }
    #endif
    return sections
  }
  private func search(_ tabs: [SettingsTabItem]) -> SettingsSearchConfiguration {
    SettingsSearchConfiguration(
      entries: SettingsSearchIndex.entries(
        SettingsSearchScope(
          categories: tabs.map(\.title),
          serverPanes: ServerSettingsContainer.searchablePanes(navigator: navigator),
          serversCategory: SettingsNavigator.serversTab, isMac: true)),
      focusRequest: NativeValue.constant(navigator).focusesSearch,
      loadServerPanes: { await ServerSettingsContainer.loadSearchPanes(navigator: navigator) },
      openServerPane: { pane in
        if let server = ServerSettingsContainer.searchServerURL(navigator: navigator) {
          navigator.show(.server(url: server, pane: pane))
        }
      })
  }
  static func category(_ tab: SettingsTabItem) -> SettingsPageCategory {
    SettingsPageCategory(
      tab.title, systemImage: tab.systemImage, isWide: tab.isWide, make: tab.makeView,
      update: tab.update)
  }
}
