import AppKit
import Foundation
import OSLog
import OmnigentAppBrowser
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import Testing
import UserNotifications

@testable import OmnigentAppUI

// Shared by OmnigentMacTests (Developer ID host, OMNIGENT_CHROMIUM) and
// OmnigentMacAppStoreTests (App Store host). Each runs inside its own edition's app.
#if OMNIGENT_CHROMIUM
  import OmnigentDesktopUpdate
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

@MainActor
struct AppConnectionTests {
  @Test func coreReportsVersion() {
    #expect(!coreVersion().isEmpty)
  }

  @Test func storeDiscoversThroughRustCore() async throws {
    let store = ConnectionStore(
      transport: FakeHttpTransport(routes: [
        "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth)
      ])
    )

    await store.discover(serverURL: "http://127.0.0.1:6767")

    let discovery = try #require(store.discovery, "state: \(store.state)")
    #expect(store.isConnected)
    #expect(discovery.serverName == "Local Omnigent")
    #expect(discovery.authMode == .unauthenticated)
  }
}

@MainActor
struct EditionTests {
  @Test func editionMatchesBuild() {
    #if OMNIGENT_CHROMIUM
      #expect(AppEdition.current == .developerID)
    #else
      #expect(AppEdition.current == .appStore)
    #endif
  }

  @Test func offersOnlyTheEditionsEngines() throws {
    let provider = AppEdition.makeBrowserProvider()
    #if OMNIGENT_CHROMIUM
      #expect(provider.offeredEngines == [.chromium, .system])
      #expect(provider.availability(of: .chromium) == .available)
    #else
      #expect(provider.offeredEngines == [.system])
      #expect(!provider.availability(of: .chromium).isAvailable)
    #endif
    let defaults = try isolatedDefaults()
    defaults.set("chromium", forKey: BrowserPreferences.engineDefaultsKey)
    let preferences = BrowserPreferences(defaults: defaults, provider: provider)
    #if OMNIGENT_CHROMIUM
      #expect(preferences.defaultEngine == .chromium)
      #expect(preferences.engine == .chromium)
    #else
      #expect(preferences.defaultEngine == .system)
      #expect(preferences.engine == .system)
    #endif
  }

  @Test func sandboxMatchesEdition() {
    let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    #if OMNIGENT_CHROMIUM
      #expect(!sandboxed)
    #else
      #expect(sandboxed)
    #endif
  }

  @Test func managedPreferenceDomains() throws {
    let bundleID = try #require(Bundle.main.bundleIdentifier)
    let domains = ManagedPreferences.domains(for: .main)
    #if OMNIGENT_CHROMIUM
      #expect(domains.first == bundleID)
      #expect(domains.contains("ai.omnigent.mac"))
      #expect(domains.contains("ai.omnigent.desktop"))
    #else
      #expect(bundleID.hasPrefix("ai.omnigent.mac.appstore"))
      #expect(domains == [bundleID])
    #endif
  }

  @Test func browserTabsKeepPagesUntilClosed() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let host = scratch.services.browserTabs
    let serverURL = try #require(URL(string: "http://127.0.0.1:6767/workspace"))
    let page = host.makePage(url: serverURL)
    #expect(page.state != nil)
    #expect(host.status(of: page.id) != nil)
    let closed = try #require(try host.close(page.id))
    let state = try JSONDecoder().decode(BrowserTabRestoreState.self, from: closed)
    #expect(state.id == page.id)
    #expect(host.status(of: page.id) == nil)
    #expect(try host.close(page.id) == nil)
  }
}

@MainActor
struct RecentServersTests {
  @Test func recordsMostRecentFirstWithoutDuplicates() throws {
    let defaults = try isolatedDefaults()
    let recents = RecentServers(defaults: defaults)
    let first = try #require(URL(string: "http://127.0.0.1:6767"))
    let second = try #require(URL(string: "https://omnigent.example.com"))
    recents.record(first)
    recents.record(second)
    recents.record(first)
    #expect(recents.urls == [first, second])
    #expect(RecentServers(defaults: defaults).urls == [first, second])
  }

  @Test func keepsAtMostTheLimit() throws {
    let recents = RecentServers(defaults: try isolatedDefaults())
    for port in 0..<(RecentServers.limit + 3) {
      recents.record(try #require(URL(string: "http://127.0.0.1:\(7000 + port)")))
    }
    #expect(recents.urls.count == RecentServers.limit)
    #expect(recents.urls.first?.port == 7000 + RecentServers.limit + 2)
  }

  @Test func knownServersIncludeRecentsAndDefault() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let recent = try #require(URL(string: "http://127.0.0.1:6767"))
    let preferred = try #require(URL(string: "https://omnigent.example.com"))
    scratch.services.recentServers.record(recent)
    scratch.desktop.preferences.defaultServerURL = preferred
    #expect(scratch.services.knownServers() == [preferred, recent])
  }
}

/// What a launch decides on its own: the server a new window opens on, and recovery from prior
/// workspaces.
@MainActor
struct LaunchDecisionTests {
  private let demo = URL(string: "http://127.0.0.1:6767")
  private let linked = URL(string: "https://linked.example.com")
  private let preferred = URL(string: "https://preferred.example.com")

  private func previousWorkspace(
    _ scratch: TestScratch, server: URL, count: Int = 1
  ) throws -> ServerWindowID {
    let tabs = try #require(scratch.services.tabPersistence)
    scratch.services.recentServers.record(server)
    let id = ServerWindowID.newWindow(serverURL: server)
    for index in 0..<count {
      tabs.register(
        window: index == 0 ? id.instance : UUID(), server: server.absoluteString, viewerID: "owner"
      ) { TabWindowState(page: .inbox) }
    }
    tabs.flush()
    #expect(tabs.issue == nil)
    return id
  }

  @Test func ordinaryLaunchCanRecoverTheOnlyWindowForASignedInAccount() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let server = try #require(preferred)
    let saved = try previousWorkspace(scratch, server: server)
    let services = scratch.isolation.makeServices(desktop: scratch.desktop)
    let defaults = scratch.defaults
    func initial(coldLaunch: Bool = true) -> ServerWindowID {
      OmnigentMacApp.initialWorkspace(demo: nil, services: services, coldLaunch: coldLaunch)
    }
    #expect(initial().serverURL == nil)
    defaults.set([server.absoluteString: "other"], forKey: RememberedAccounts.defaultsKey)
    #expect(initial().serverURL == nil)
    defaults.set([server.absoluteString: "owner"], forKey: RememberedAccounts.defaultsKey)
    #expect(initial() == saved)
    #expect(initial(coldLaunch: false).serverURL == nil)
    #expect(OmnigentMacApp.newWindowServerURL(demo: nil, desktop: scratch.desktop) == nil)
    #expect(
      OmnigentMacApp.initialWorkspace(demo: demo, services: services, coldLaunch: true).serverURL
        == demo)
    scratch.desktop.preferences.defaultServerURL = linked
    #expect(initial().serverURL == linked)
    #expect(
      services.tabPersistence?.claim(
        window: saved.instance, server: server.absoluteString, viewerID: "owner") == .inbox)
  }

  @Test func twoPreviousWindowsLeaveTheServerChooserOpen() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let server = try #require(preferred)
    _ = try previousWorkspace(scratch, server: server, count: 2)
    scratch.defaults.set([server.absoluteString: "owner"], forKey: RememberedAccounts.defaultsKey)
    let services = scratch.isolation.makeServices(desktop: scratch.desktop)
    #expect(
      OmnigentMacApp.initialWorkspace(demo: nil, services: services, coldLaunch: true).serverURL
        == nil)
  }

  @Test func theUsersLastWindowWasTheChooser() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let server = try #require(preferred)
    let saved = try previousWorkspace(scratch, server: server)
    scratch.defaults.set([server.absoluteString: "owner"], forKey: RememberedAccounts.defaultsKey)
    let registry = scratch.desktop.registry
    registry.update(saved, isReady: true, viewedSessionID: nil, unreadCount: 0)
    let chooser = ServerWindowID.newWindow(serverURL: nil)
    registry.update(chooser, isReady: false, viewedSessionID: nil, unreadCount: 0)
    registry.setKey(chooser.instance, isKey: true)
    scratch.services.willTerminate()
    let services = scratch.isolation.makeServices(desktop: scratch.desktop)
    #expect(
      OmnigentMacApp.initialWorkspace(demo: nil, services: services, coldLaunch: true).serverURL
        == nil)
  }

  @Test func onlyAnOrdinaryAppLaunchOpensAnInitialWorkspace() {
    let key = NSApplication.launchIsDefaultUserInfoKey
    let name = NSApplication.didFinishLaunchingNotification
    let ordinary = Notification(name: name, userInfo: [key: true])
    let restoringOrOpeningURL = Notification(name: name, userInfo: [key: false])
    let opens = OmnigentMacAppDelegate.opensWorkspaceOnLaunch
    #expect(opens(ordinary, false))
    #expect(!opens(ordinary, true))
    #expect(!opens(restoringOrOpeningURL, false))
    #expect(!opens(Notification(name: name), false))
  }

  @Test func reopeningRequiresALiveWorkspaceWindow() {
    let registry = ServerWindowRegistry()
    let id = ServerWindowID.newWindow(serverURL: nil)
    let window = NSWindow(
      contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    registry.attach(window, to: id.instance)
    #expect(registry.workspaceToReopen(in: []) === window)
    window.close()
    registry.update(id, isReady: false, viewedSessionID: nil, unreadCount: 0)
    let utility = NSWindow(
      contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    #expect(registry.workspaceToReopen(in: [utility]) == nil)
  }

  @Test func aNewWindowPrefersTheDemoThenALinkThenTheDefault() {
    let choose = OmnigentMacApp.newWindowServerURL(demo:linked:preferred:)
    #expect(choose(demo, linked, preferred) == demo)
    #expect(choose(nil, linked, preferred) == linked)
    #expect(choose(nil, nil, preferred) == preferred)
    #expect(choose(nil, nil, nil) == nil)
  }

  struct ResumeCase: Sendable {
    let url: String?
    var isDemo = false
    let isRunning: Bool
    var isServed = false
    let resumes: Bool
  }

  @Test(arguments: [
    ResumeCase(url: nil, isRunning: false, resumes: true),
    ResumeCase(url: nil, isRunning: true, resumes: true),
    ResumeCase(url: "http://127.0.0.1:6767", isRunning: false, resumes: true),
    ResumeCase(url: "http://localhost:6767", isRunning: false, resumes: true),
    ResumeCase(url: "http://127.0.0.1:6767", isRunning: true, resumes: false),
    ResumeCase(url: "https://omnigent.example.com", isRunning: false, resumes: false),
    ResumeCase(url: "https://omnigent.example.com", isRunning: true, resumes: false),
    ResumeCase(url: "http://127.0.0.1:6767", isRunning: false, isServed: true, resumes: false),
    ResumeCase(url: "http://127.0.0.1:6767", isDemo: true, isRunning: false, resumes: false),
    ResumeCase(url: nil, isDemo: true, isRunning: false, resumes: false),
  ])
  func aWindowOnThisMacsStoppedServerGoesBackToIt(_ item: ResumeCase) {
    var asked: [String] = []
    let resumes = ServerWindowRoot.resumesLocalServer(
      boundTo: item.url.flatMap(URL.init(string:)), isDemo: item.isDemo,
      localServerIsRunning: item.isRunning,
      isServed: { url in
        asked.append(url.absoluteString)
        return item.isServed
      })
    #expect(resumes == item.resumes)
    let checksPort = !item.isDemo && !item.isRunning && item.url?.hasSuffix(":6767") == true
    #expect(asked == (checksPort ? [item.url ?? ""] : []))
  }
}

/// The delegate's launch, guard installation, and quit paths over its private test-host store.
@MainActor
struct AppDelegateLaunchTests {
  private struct UpdatesRefused: Error {}

  /// One for the suite: making a delegate resets the host's preferences, which other suites use.
  private static let delegate = OmnigentMacAppDelegate()

  private let launched = Notification(name: NSApplication.didFinishLaunchingNotification)

  @Test func everyGuardInstallsOnThisAppKit() {
    let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "app")
    let missing = OmnigentMacAppDelegate.install(
      OmnigentMacAppDelegate.appKitGuards, logger: logger)
    #expect(missing.isEmpty, "\(missing)")
    #expect(!NSWindow.allowsAutomaticWindowTabbing)
  }

  @Test func aRealLaunchFinishesWithAnUpdaterThatCantStart() {
    let delegate = Self.delegate
    var starts = 0
    delegate.finishLaunching(
      launched, isTestHost: false,
      startUpdates: {
        starts += 1
        throw UpdatesRefused()
      })
    #expect(starts == 1)
    #expect(!delegate.desktop.localServer.capability.isAvailable)
    #expect(delegate.desktop.localServer.server.endpoint == nil)
  }

  @Test func aTestHostStartsNoUpdates() {
    Self.delegate.finishLaunching(
      launched, isTestHost: true,
      startUpdates: { Issue.record("a test host started the updater") })
  }

  @Test func aNewWindowReadsTheDefaultServerWhenItOpens() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let defaultServerURL = OmnigentMacApp.newWindowServerURL(desktop: scratch.desktop)
    #expect(defaultServerURL() == nil)
    let server = try #require(URL(string: "https://omnigent.example.com"))
    scratch.desktop.preferences.defaultServerURL = server
    #expect(defaultServerURL() == server)
  }

  @Test func quittingAsksAboutUnsavedEditsOnlyWithAQuestion() {
    let delegate = Self.delegate
    var proceeds = 0
    let proceed: () -> NSApplication.TerminateReply = {
      proceeds += 1
      return .terminateNow
    }
    let hosted = delegate.askAboutUnsavedEdits(NSApp, quit: nil, paths: ["/a"], then: proceed)
    #expect(hosted == .terminateNow)
    #expect(proceeds == 1)

    var asked: [[String]] = []
    let canceled = delegate.askAboutUnsavedEdits(
      NSApp,
      quit: UnsavedEditsQuit(ask: { paths in
        asked.append(paths)
        return .cancel
      }),
      paths: ["/a"], then: proceed)
    #expect(canceled == .terminateCancel)
    #expect(asked == [["/a"]])
    #expect(proceeds == 1, "canceling went on quitting")
  }

  #if OMNIGENT_CHROMIUM
    private struct Refused: LocalizedError {
      let errorDescription: String? = "the feed refused"
    }

    @Test func theUpdatersIssuesReachSettings() {
      Self.delegate.updaterIssueReporter(.startFailed(Refused()))
      #expect(Self.delegate.services.updaterIssue?.contains("the feed refused") == true)
    }
  #endif
}

/// Test-host isolation: hosted runs never touch the user's preferences, notifications, or frames.
@MainActor
struct TestHostIsolationTests {
  @Test func testHostDetectionDistinguishesHostedAndRealLaunches() {
    for key in ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"] {
      #expect(TestHost.isHosting(environment: [key: "/tmp/x"], hasXCTest: true))
    }
    #expect(!TestHost.isHosting(environment: [:], hasXCTest: false))
    #expect(!TestHost.isHosting(environment: ["HOME": "/Users/me"], hasXCTest: true))
    #expect(!TestHost.isHosting(environment: ["XCTestBundlePath": "/tmp/x"], hasXCTest: false))
    #expect(OmnigentMacAppDelegate.isTestHost)
  }

  @Test func launchWorkRunsOnlyWhatTheLaunchModeAllows() {
    var names: [String] = []
    let work = TestHost.LaunchWork(
      startLocalServer: { names.append("server") },
      startChaos: { names.append("chaos") },
      startUpdater: { names.append("updater") })
    work.run(isTestHost: false, isDemo: false)
    #expect(names == ["server", "chaos", "updater"])
    names.removeAll()
    work.run(isTestHost: false, isDemo: true)
    #expect(names == ["chaos", "updater"])
    names.removeAll()
    work.run(isTestHost: true, isDemo: false)
    #expect(names.isEmpty)
  }

  @Test func refusesTheAppsOwnPreferencesAndKeepsServicesIsolated() throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "omnigent-isolation-\(UUID().uuidString)", directoryHint: .isDirectory)
    #expect(throws: TestHost.IsolationError.defaultsUnavailable(suite: "ai.omnigent.mac")) {
      try TestHost.Isolation(
        suite: "ai.omnigent.mac", root: root, bundleIdentifier: "ai.omnigent.mac")
    }
    #expect(!FileManager.default.fileExists(atPath: root.path))

    let scratch = try TestScratch()
    defer { scratch.remove() }
    let serverURL = try #require(URL(string: "https://omnigent.example.com"))
    scratch.services.recentServers.record(serverURL)
    #expect(
      UserDefaults.standard.stringArray(forKey: RecentServers.defaultsKey)?.contains(
        serverURL.absoluteString) != true)
    #expect(
      scratch.defaults.stringArray(forKey: RecentServers.defaultsKey) == [serverURL.absoluteString])
    #expect(scratch.services.browser.directory == scratch.isolation.browserDirectory)
    #expect(
      scratch.defaults.string(forKey: AppServices.tabsDirectoryKey)?.hasPrefix(
        scratch.isolation.root.path) == true)
  }

  @Test func standardDefaultsAndWindowFramesStayOutOfUserPreferences() throws {
    let bundleID = try #require(Bundle.main.bundleIdentifier)
    let key = "OmnigentHostedProbe.\(UUID().uuidString)"
    UserDefaults.standard.set("written", forKey: key)
    defer { UserDefaults.standard.removeObject(forKey: key) }
    #expect(UserDefaults.standard.string(forKey: key) == "written")
    #expect(CFPreferencesCopyAppValue(key as CFString, bundleID as CFString) == nil)

    let frameKey = "NSWindow Frame \(key)" as CFString
    let window = NSWindow(
      contentRect: CGRect(x: -20_000, y: -20_000, width: 300, height: 200), styleMask: [.titled],
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    #expect(window.setFrameAutosaveName(key))
    window.saveFrame(usingName: key)
    defer {
      NSWindow.removeFrame(usingName: key)
      CFPreferencesSetAppValue(frameKey, nil, bundleID as CFString)
      CFPreferencesAppSynchronize(bundleID as CFString)
    }
    #expect(CFPreferencesCopyAppValue(frameKey, bundleID as CFString) == nil)
  }

  @Test func nothingReachesTheUsersNotifications() async throws {
    let center = UNUserNotificationCenter.current()
    let before = TestHostNotifications.suppressedCount
    let content = UNMutableNotificationContent()
    content.title = "A test run must not show this"
    try await center.add(
      UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    #expect(TestHostNotifications.suppressedCount == before + 1)
    #expect(try await center.requestAuthorization(options: [.alert]) == false)
    #expect(center.delegate == nil)
  }

  @Test func aHostedDelegateFinishesLaunchingWithoutTouchingAnything() {
    let delegate = OmnigentMacAppDelegate()
    let isolation = delegate.testHostIsolation
    #expect(isolation != nil)
    #expect(!delegate.desktop.localServer.capability.isAvailable)
    #expect(delegate.services.browser.directory == isolation?.browserDirectory)

    let before = delegate.desktop.localServer.server
    delegate.applicationDidFinishLaunching(
      Notification(name: NSApplication.didFinishLaunchingNotification))
    #expect(delegate.desktop.localServer.server == before)
    #expect(delegate.desktop.localServer.cli == .notChecked)
  }
}

/// Quitting and closing windows with unsaved edits: nothing is lost without the person's answer.
@MainActor
struct UnsavedEditsLifecycleTests {
  private final class Log {
    var discards = 0
    var saves = 0
    var failures: [[String]] = []
    var replies: [Bool] = []
    var proceeds = 0
  }

  private final class WorkspaceDelegate: NSObject, NSWindowDelegate {
    var resizes = 0
    var allowClose = true

    func windowDidResize(_ notification: Notification) { resizes += 1 }
    func windowShouldClose(_ sender: NSWindow) -> Bool { allowClose }
  }

  private func quit(
    _ log: Log, answer: UnsavedEditsAlert.Choice, savesLeaving left: [String] = []
  ) -> UnsavedEditsQuit {
    UnsavedEditsQuit(
      ask: { _ in answer },
      saveAll: {
        await Task.yield()
        log.saves += 1
        return left
      },
      discardAll: { log.discards += 1 },
      showFailure: { log.failures.append($0) })
  }

  private func run(
    _ quit: UnsavedEditsQuit, _ log: Log, proceed: NSApplication.TerminateReply = .terminateNow,
    paths: [String] = ["/a"]
  ) -> NSApplication.TerminateReply {
    quit.run(
      paths: paths, reply: { log.replies.append($0) },
      proceed: {
        log.proceeds += 1
        return proceed
      })
  }

  private func waitForReply(_ log: Log) async throws {
    for _ in 0..<200 where log.replies.isEmpty && log.saves == 0 {
      try await Task.sleep(for: .milliseconds(5))
    }
    try await Task.sleep(for: .milliseconds(20))
  }

  private func makeWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
      styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    return window
  }

  @Test func noEditsCancelAndDiscardQuitPaths() {
    let emptyLog = Log()
    let emptyReply = run(
      UnsavedEditsQuit(ask: { _ in
        Issue.record("asked with no edits")
        return .cancel
      }), emptyLog, paths: [])
    #expect(emptyReply == .terminateNow && emptyLog.proceeds == 1)

    let cancelLog = Log()
    #expect(run(quit(cancelLog, answer: .cancel), cancelLog) == .terminateCancel)
    #expect(cancelLog.discards == 0 && cancelLog.proceeds == 0)

    let discardLog = Log()
    #expect(run(quit(discardLog, answer: .discard), discardLog) == .terminateNow)
    #expect(discardLog.discards == 1 && discardLog.proceeds == 1)
  }

  @Test func saveAndFailedSaveQuitPaths() async throws {
    let savedLog = Log()
    #expect(run(quit(savedLog, answer: .save), savedLog) == .terminateLater)
    try await waitForReply(savedLog)
    #expect(savedLog.saves == 1 && savedLog.replies == [true] && savedLog.discards == 0)

    let failedLog = Log()
    #expect(
      run(quit(failedLog, answer: .save, savesLeaving: ["/a"]), failedLog) == .terminateLater)
    try await waitForReply(failedLog)
    #expect(
      failedLog.replies == [false] && failedLog.failures == [["/a"]] && failedLog.proceeds == 0)
  }

  @Test func hostedDelegateQuitsWithoutAskingAndReportsEditionUpdater() {
    let delegate = OmnigentMacAppDelegate()
    #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
    #expect(delegate.services.isTerminating)
    #if OMNIGENT_CHROMIUM
      struct Failure: Error {}
      delegate.reportUpdater(.updateAborted(Failure()))
      #expect(delegate.services.updaterIssue == nil)
      delegate.reportUpdater(.startFailed(Failure()))
      #expect(delegate.services.updaterIssue?.hasPrefix("Automatic updates could not") == true)
      #expect(delegate.checkForUpdates != nil)
    #else
      #expect(delegate.checkForUpdates == nil)
    #endif
  }

  @Test func windowGuardForwardsResizeHonorsVetoAndUninstallsCleanly() {
    let window = makeWindow()
    var original: WorkspaceDelegate? = WorkspaceDelegate()
    weak let tracked = original
    window.delegate = original
    var earlier: UnsavedEditsWindowGuard? = UnsavedEditsWindowGuard(
      unsaved: { [] }, save: { [] }, discard: {})
    earlier?.install(on: window)
    let current = UnsavedEditsWindowGuard(unsaved: { [] }, save: { [] }, discard: {})
    current.install(on: window)
    earlier = nil
    original = nil

    window.setFrame(CGRect(x: 0, y: 0, width: 520, height: 340), display: false)
    #expect(window.delegate === current)
    #expect(tracked?.resizes == 1, "the original delegate missed the resize")

    let vetoWindow = makeWindow()
    let veto = WorkspaceDelegate()
    veto.allowClose = false
    vetoWindow.delegate = veto
    var asked = 0
    let vetoGuard = UnsavedEditsWindowGuard(
      unsaved: {
        asked += 1
        return ["/a"]
      }, save: { [] }, discard: {})
    vetoGuard.install(on: vetoWindow)
    #expect(!vetoGuard.windowShouldClose(vetoWindow))
    #expect(asked == 0 && vetoWindow.attachedSheet == nil)
    vetoGuard.uninstall()
    #expect(vetoWindow.delegate === veto)
  }
}

private func isolatedDefaults() throws -> UserDefaults {
  let suite = "OmnigentMacTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defaults.removePersistentDomain(forName: suite)
  return defaults
}
