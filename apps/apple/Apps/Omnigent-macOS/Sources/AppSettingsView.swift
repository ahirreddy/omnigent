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

/// A window's Settings page: the desktop tabs, plus Appearance (theme, under the web's keys),
/// Terminal, Phone and Servers, as the categories of a sidebar, with the composer's send
/// shortcut and this edition's browser engines on General.
@MainActor struct AppSettingsView {
  let services: AppServices
  #if OMNIGENT_CHROMIUM
    /// Backs General › Updates; a window without one leaves the section out.
    var updater: SparkleUpdater?
  #endif
  /// The window's navigator: its links and menus open Settings at a tab or server pane, and
  /// Back leaves, through it.
  let navigator: SettingsNavigator

  func makeView(in context: NativeViewContext = .init()) -> NSView {
    page.makeView(in: context)
  }

  func update(_ view: NSView, in context: NativeViewContext) {
    page.update(view, in: context)
  }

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
          content: { context in
            let pane = TerminalSettingsView()
            pane.update(in: context)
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
    let browser = services.browser
    let preferences = services.browserPreferences
    let footer = BrowserSettingsSections.engineFooter(preferences: preferences)
    var sections = [
      DesktopSettingsSection(content: MacGeneralPreferenceSections().content),
      DesktopSettingsSection(
        "Browser", footer: "\(footer)",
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
          "Extensions",
          rows: [
            BrowserSettingsSections.extensions(environment: browser)
          ]))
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
        let updates = NativeSettingsContent(
          makeView: { UpdateSettingsSection(updater: updater, issue: services.updaterIssue) },
          update: { view, context in view.isEnabled = context.isEnabled },
          height: { view, width in view.height(at: width) })
        sections.append(DesktopSettingsSection(content: updates))
      }
    #endif
    return sections
  }

  /// Settings search over the tabs shown and the server panes offered.
  private func search(_ tabs: [SettingsTabItem]) -> SettingsSearchConfiguration {
    let categories = tabs.map(\.title)
    return SettingsSearchConfiguration(
      entries: SettingsSearchIndex.entries(
        SettingsSearchScope(
          categories: categories,
          serverPanes: ServerSettingsContainer.searchablePanes(navigator: self.navigator),
          serversCategory: SettingsNavigator.serversTab, isMac: true)),
      focusRequest: NativeValue.constant(navigator).focusesSearch,
      loadServerPanes: { await ServerSettingsContainer.loadSearchPanes(navigator: navigator) },
      openServerPane: { pane in
        guard let server = ServerSettingsContainer.searchServerURL(navigator: navigator) else {
          return
        }
        navigator.show(.server(url: server, pane: pane))
      })
  }

  /// A tab as a category of the page.
  static func category(_ tab: SettingsTabItem) -> SettingsPageCategory {
    SettingsPageCategory(
      tab.title, systemImage: tab.systemImage, isWide: tab.isWide,
      make: tab.makeView, update: tab.update)
  }
}
