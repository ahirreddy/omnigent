import AppKit
import Foundation
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentDesktop
import OmnigentPlatform
import OmnigentStores
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents

#if OMNIGENT_CHROMIUM
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

/// The services every window shares: connections, persistence, browser pages, and tab commands.
@MainActor
struct AppServicesTests {
  private final class Permission: NotificationAuthorizing {
    var authorization: DesktopNotificationCenter.Authorization
    var requests = 0

    init(_ authorization: DesktopNotificationCenter.Authorization) {
      self.authorization = authorization
    }

    func refreshAuthorization() async throws(DesktopNotificationError) {
      await Task.yield()
    }

    func requestAuthorization() async throws(DesktopNotificationError) -> Bool {
      await Task.yield()
      requests += 1
      return true
    }
  }

  private final class MenuDestination {
    weak var window: NSWindow?
  }

  private let serverURL = URL(string: "https://omnigent.example.com")

  @Test func theFirstConnectionRecordsTheServerAndAsksForNotificationsOnce() async throws {
    let permission = Permission(.notDetermined)
    let scratch = try TestScratch(notificationPermission: permission)
    defer { scratch.remove() }
    let url = try #require(serverURL)
    await scratch.services.didConnect(to: url)
    await scratch.services.didConnect(to: url)
    #expect(scratch.services.recentServers.urls == [url])
    #expect(permission.requests == 1)
  }

  @Test func quittingFlushesDraftsAndKeepsClosingWindowsTabs() throws {
    var flushes = 0
    let scratch = try TestScratch(flushDrafts: { flushes += 1 })
    defer { scratch.remove() }
    let services = scratch.services
    let window = UUID()
    let tabs = SessionTabGroups()
    let page = services.browserTabs.makePage(url: serverURL)
    tabs.show(.session("session"))
    tabs.open(.browser(browserID: page.id))
    services.browserTabs.attach(window: window, tabs: tabs)

    #expect(!services.isTerminating)
    services.willTerminate()
    #expect(services.isTerminating)
    #expect(flushes == 1)

    services.windowClosed(window)
    #expect(services.browserTabs.status(of: page.id) != nil, "quitting closed a saved page")
  }

  @Test func closingAWindowClosesItsBrowserPages() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let services = scratch.services
    let window = UUID()
    let tabs = SessionTabGroups()
    let page = services.browserTabs.makePage(url: serverURL)
    tabs.show(.session("session"))
    tabs.open(.browser(browserID: page.id))
    services.browserTabs.attach(window: window, tabs: tabs)

    services.windowClosed(window)
    #expect(services.browserTabs.status(of: page.id) == nil)
  }

  @Test func bindingLetsDeepLinksTrustKnownServersAndRememberNewOnes() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let url = try #require(serverURL)
    scratch.services.bind()
    let router = scratch.desktop.router
    #expect(router.knownServers().isEmpty)
    router.rememberServer(url)
    #expect(scratch.services.recentServers.urls == [url])
    #expect(router.knownServers() == [url])
  }

  @Test func organizationServersComeFirstInTheDirectory() throws {
    let scratch = try TestScratch(managedByOwnSuite: true)
    defer { scratch.remove() }
    let recent = try #require(serverURL)
    scratch.services.recentServers.record(recent)
    scratch.defaults.set(["https://org.example.com"], forKey: ManagedPreferences.serverURLsKey)
    scratch.defaults.synchronize()

    let organization = scratch.services.organizationServers().map(\.host)
    #expect(organization == ["org.example.com"])
    #expect(scratch.services.knownServers().map(\.host) == [recent.host, "org.example.com"])
    let directory = scratch.services.serverDirectory()
    #expect(directory.managed.map(\.url).first?.contains("org.example.com") == true)
    #expect(!directory.serversAreForced)
    #expect(directory.recentServers == [recent.absoluteString])
  }

  @Test func demoAndRealLaunchesBuildTheirExpectedServerSessions() throws {
    let demoScratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { demoScratch.remove() }
    #expect(demoScratch.services.makeServerSession().isDemo)

    let liveScratch = try TestScratch()
    defer { liveScratch.remove() }
    let session = liveScratch.services.makeServerSession()
    #expect(!session.isDemo)
    #expect(!session.isSignedIn)
    #expect(session.connection.browserActions?.performer === liveScratch.services.agentBrowser)
  }

  @Test func aSettingsSessionLinkOpensOnItsServer() async throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let url = try #require(serverURL)
    var opened: [ServerWindowID] = []
    scratch.desktop.router.requestWindow = {}
    scratch.desktop.router.attachWindowOpener { opened.append($0) }
    scratch.services.openSession(on: url, session: "session-1")
    for _ in 0..<200 where opened.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    #expect(opened.map(\.serverURL) == [url])
  }

  @Test func forgettingARecentServerRemovesItForGood() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let url = try #require(serverURL)
    let recents = RecentServers(defaults: scratch.defaults)
    recents.record(url)
    recents.forget(url)
    #expect(recents.urls.isEmpty)
    #expect(RecentServers(defaults: scratch.defaults).urls.isEmpty)
  }

  @Test func titlebarCommandsUseOnlyTheKeyWindow() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let services = scratch.services
    let first = UUID()
    let second = UUID()
    var closed: [UUID] = []
    let settings = SettingsNavigator()
    for id in [first, second] {
      var actions = TabCommandActions()
      actions.closeTab = { closed.append(id) }
      services.tabContext(for: id, settings: settings).reportCommands?(actions)
    }
    let registry = services.desktop.registry
    registry.setKey(first, isKey: true)
    services.keyWindowTabCommands?.closeTab?()
    registry.setKey(second, isKey: true)
    registry.setKey(first, isKey: false)
    services.keyWindowTabCommands?.closeTab?()
    #expect(closed == [first, second])
    settings.open()
    #expect(services.keyWindowTabCommands == nil)
    settings.close()
    #expect(services.keyWindowTabCommands != nil)
    services.windowClosed(second)
    #expect(services.keyWindowTabCommands == nil)
  }

  @Test func tabShortcutsRespectProtectedTabsAndOtherModifierCombinations() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let services = scratch.services
    let window = UUID()
    let context = services.tabContext(for: window, settings: SettingsNavigator())
    services.desktop.registry.setKey(window, isKey: true)
    var opened = 0
    var closed = 0
    var actions = TabCommandActions(newTab: { opened += 1 }, count: 1)
    context.reportCommands?(actions)
    #expect(services.performTabShortcut("t", modifiers: .command))
    #expect(services.performTabShortcut("w", modifiers: .command))
    #expect(!services.performTabShortcut("w", modifiers: [.command, .shift]))
    #expect(!services.performTabShortcut("t", modifiers: [.command, .option]))
    actions.closeTab = { closed += 1 }
    context.reportCommands?(actions)
    #expect(services.performTabShortcut("w", modifiers: .command))
    context.reportCommands?(TabCommandActions())
    #expect(!services.performTabShortcut("w", modifiers: .command))
    context.reportCommands?(nil)
    #expect(!services.performTabShortcut("t", modifiers: .command))
    #expect(opened == 1 && closed == 1)
  }

  @Test("A cached AppKit menu selects a tab only in its current native window")
  func tabMenuWindow() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let services = scratch.services
    let registry = services.desktop.registry
    let destination = MenuDestination()
    func tabs(_ id: UUID, settings: SettingsNavigator) -> TabStore {
      let store = TabStore()
      _ = store.open(.newTab)
      _ = store.open(.newTab)
      store.select(position: 0)
      let actions = TabCommandActions(
        selectTab: { store.select(position: $0) }, count: store.tabs.count)
      services.tabContext(for: id, settings: settings).reportCommands?(actions)
      return store
    }
    let first = UUID()
    let second = UUID()
    let settings = SettingsNavigator()
    let original = tabs(first, settings: SettingsNavigator())
    let current = tabs(second, settings: settings)
    let screen = OffscreenWindow(NSView())
    defer { screen.close() }
    let other = OffscreenWindow(NSView())
    defer { other.close() }
    registry.attach(screen.window, to: first)
    registry.attach(other.window, to: second)
    destination.window = screen.window
    let source = OmnigentCommands(context: {
      var context = NativeViewContext()
      context.tabCommands = services.menuTabCommands(in: destination.window)
      return context
    })
    let menu = source.menu("Tabs", groups: [.tabs])
    let initial = try #require(original.selectedID)
    let target = try #require(current.tabs.dropFirst().first?.id)
    destination.window = other.window
    registry.setKey(first, isKey: true)
    try screen.choose("Select Tab 2", in: menu)
    #expect(original.selectedID == initial)
    #expect(current.selectedID == target)
    settings.open()
    try screen.choose("Select Tab 1", in: menu)
    #expect(current.selectedID == target)
    destination.window = nil
    try screen.choose("Select Tab 2", in: menu)
    #expect(original.selectedID == initial)
  }
}

/// The installed AppKit menu hierarchy and keyboard equivalents.
@MainActor
struct AppMenuTests {
  private struct Entry {
    let path: String
    let item: NSMenuItem

    var shortcut: String {
      let key = item.keyEquivalent
      guard !key.isEmpty else { return "" }
      let flags = item.keyEquivalentModifierMask
      var text = ""
      if flags.contains(.control) { text += "ctrl+" }
      if flags.contains(.option) { text += "opt+" }
      if flags.contains(.shift) { text += "shift+" }
      if flags.contains(.command) { text += "cmd+" }
      return text + key
    }
  }

  private func entries(in menu: NSMenu, prefix: String = "") -> [Entry] {
    menu.items.flatMap { item -> [Entry] in
      let path = prefix + item.title
      guard let submenu = item.submenu else { return [Entry(path: path, item: item)] }
      return entries(in: submenu, prefix: path + " > ")
    }
  }

  private func allEntries() throws -> [Entry] {
    let main = try #require(NSApp.mainMenu)
    return main.items.enumerated().flatMap { index, top -> [Entry] in
      guard let submenu = top.submenu else { return [] }
      return entries(in: submenu, prefix: (index == 0 ? "App" : top.title) + " > ")
    }
  }

  @Test func theMenusAreInTheirOrder() throws {
    let main = try #require(NSApp.mainMenu)
    let titles = main.items.dropFirst().map(\.title)
    var expected = ["File", "Edit", "View", "Server", "Browser", "Tab", "Navigate", "Conversation"]
    if DebugCommands.isEnabled { expected.append("Debug") }
    #expect(titles == expected + ["Window", "Help"])
  }

  @Test(arguments: [
    ("App > Settings…", "cmd+,"), ("App > Quit", "cmd+q"), ("File > New Session", "cmd+n"),
    ("File > New Window", "shift+cmd+n"), ("File > New Tab", "cmd+t"),
    ("File > Close Tab", "cmd+w"), ("Edit > Undo", "cmd+z"), ("Edit > Find > Find…", "cmd+f"),
    ("View > Show Browser", "opt+cmd+b"), ("Browser > Developer Tools", "opt+cmd+i"),
    ("Tab > Reopen Closed Tab", "shift+cmd+t"), ("Tab > Show All Tabs", "shift+cmd+\\"),
    ("Tab > Select Tab 1", "cmd+1"), ("Tab > Select Last Tab", "cmd+9"),
    ("Tab > Show Terminal", "ctrl+`"), ("Navigate > Command Palette…", "cmd+k"),
    ("Navigate > Find Session by Name…", "opt+cmd+s"),
    ("Navigate > Keyboard Shortcuts…", "cmd+/"), ("Conversation > Stop Agent", "cmd+."),
    ("Conversation > Rename Session…", "opt+cmd+r"),
    ("Conversation > Focus Composer", "ctrl+shift+l"),
    ("Conversation > Previous Session", "cmd+["), ("Conversation > Next Session", "cmd+]"),
  ])
  func aCommandKeepsItsShortcut(path: String, expected: String) throws {
    let entry = try #require(try allEntries().first { $0.path.hasPrefix(path) }, "no \(path)")
    #expect(entry.shortcut == expected)
  }

  @Test func noOtherCommandsShareAShortcut() throws {
    let all = try allEntries().filter { !$0.shortcut.isEmpty && !$0.item.isHidden }
    let grouped = Dictionary(grouping: all, by: \.shortcut)
    let shared = grouped.filter { $0.value.count > 1 }.mapValues { $0.map(\.path) }
    #expect(
      shared == ["opt+cmd+i": ["Browser > Developer Tools", "Conversation > Toggle Right Panel"]])
  }

  @Test func editionAndBuildSpecificMenuItemsMatchConfiguration() throws {
    let paths = try allEntries().map(\.path)
    #if OMNIGENT_CHROMIUM
      #expect(paths.contains("App > Check for Updates…"))
    #else
      #expect(!paths.contains("App > Check for Updates…"))
    #endif
    #expect(paths.contains("Debug > Show Core Inspector") == DebugCommands.isEnabled)
    #expect(paths.contains("Help > Omnigent Help"))
    #expect(OmnigentMacApp.helpURL?.scheme == "https")
  }
}

/// An `omnigent://` link from the system to the window it opens, through the app's delegate.
@MainActor
@Suite(.enabled(if: HostedOffscreen.isAllowed), .serialized)
struct AppDeepLinkTests {
  private final class Opened {
    var windows: [ServerWindowID] = []
    var issues: [DesktopIssue] = []
  }

  private func boundDelegate(_ opened: Opened) -> OmnigentMacAppDelegate {
    SystemSideEffects.install()
    SystemSideEffects.reset()
    let delegate = OmnigentMacAppDelegate()
    delegate.services.bind()
    delegate.desktop.onIssue = { opened.issues.append($0) }
    delegate.desktop.router.attachWindowOpener { opened.windows.append($0) }
    return delegate
  }

  private func settle(until condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() {
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test func aLinkToAKnownServerOpensItsConversation() async throws {
    let opened = Opened()
    let delegate = boundDelegate(opened)
    let server = try #require(URL(string: "https://known.example.com"))
    delegate.services.recentServers.record(server)
    defer { delegate.services.recentServers.forget(server) }

    let link = try #require(URL(string: "omnigent://known.example.com/c/conv_abc"))
    delegate.application(.shared, open: [link])
    try await settle { !opened.windows.isEmpty }

    let window = try #require(opened.windows.first)
    #expect(window.serverURL == server)
    let route = delegate.desktop.registry.pendingRoute(for: window.instance)
    #expect(route == .conversation(sessionID: "conv_abc"))
    #expect(SystemSideEffects.record.alertMessages.isEmpty, "a known server asks nothing")
  }

  @Test func aLinkThatIsNotOursOpensNothing() async throws {
    let opened = Opened()
    let delegate = boundDelegate(opened)
    let link = try #require(URL(string: "https://example.com/c/conv_abc"))
    delegate.application(.shared, open: [link])
    try await Task.sleep(for: .milliseconds(30))
    #expect(opened.windows.isEmpty)
    #expect(opened.issues.count == 1)
  }

  @Test func aLinkToANewServerOpensNothingWhenDeclined() async throws {
    let opened = Opened()
    let delegate = boundDelegate(opened)
    SystemSideEffects.answer(alert: .alertFirstButtonReturn)
    let link = try #require(URL(string: "omnigent://new.example.com/c/conv_abc"))
    delegate.application(.shared, open: [link])
    try await settle { !opened.issues.isEmpty }

    #expect(SystemSideEffects.record.alertMessages == ["Open this Omnigent link?"])
    #expect(opened.windows.isEmpty)
    #expect(delegate.services.recentServers.urls.allSatisfy { $0.host != "new.example.com" })
  }

  @Test func aLinkToANewServerOpensAndIsRememberedWhenAccepted() async throws {
    let opened = Opened()
    let delegate = boundDelegate(opened)
    SystemSideEffects.answer(alert: .alertSecondButtonReturn)
    let server = try #require(URL(string: "https://accepted.example.com"))
    defer { delegate.services.recentServers.forget(server) }
    let link = try #require(URL(string: "omnigent://accepted.example.com/c/conv_abc"))
    delegate.application(.shared, open: [link])
    try await settle { !opened.windows.isEmpty }

    #expect(opened.windows.first?.serverURL?.host == "accepted.example.com")
    #expect(delegate.services.recentServers.urls.contains { $0.host == "accepted.example.com" })
  }
}

/// Agent browser actions, from what the server claims to what is posted back.
@MainActor
struct AgentBrowserPerformerTests {
  private final class FakeController: AgentBrowserActing {
    var requests: [AgentBrowserActionRequest] = []
    func perform(_ request: AgentBrowserActionRequest) async -> AgentBrowserActionResult {
      await Task.yield()
      requests.append(request)
      return AgentBrowserActionResult(ok: true, data: ["title": .string("Example")])
    }
    func close(conversationID: String) {}
  }

  @Test func anActionRunsAndItsResultIsJSON() async throws {
    let controller = FakeController()
    let performer = AgentBrowserPerformer(controller: controller)
    let request = BrowserActionRequest(
      sessionId: "conv", actionId: "baction_1", action: "navigate",
      argsJson: #"{"url":"https://example.com"}"#)
    let data = try await performer.perform(request)
    #expect(controller.requests.map(\.actionID) == ["baction_1"])
    #expect(controller.requests.first?.conversationID == "conv")
    let result = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(result["ok"] as? Bool == true)
  }

  @Test func onlyTheDeveloperIDEditionPerformsAgentActions() {
    let performer = AgentBrowserPerformer.forEdition(provider: AppEdition.makeBrowserProvider())
    #if OMNIGENT_CHROMIUM
      #expect(performer?.agentController != nil)
    #else
      #expect(performer == nil)
    #endif
  }
}
