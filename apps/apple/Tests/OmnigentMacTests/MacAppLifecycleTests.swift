import AppKit
import Darwin
import Foundation
import OSLog
import OmnigentAppBrowser
import OmnigentAppUI
import OmnigentAuthUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentDesktop
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import OmnigentViewTesting
import Testing
import UserNotifications

@testable import OmnigentUIComponents

#if OMNIGENT_CHROMIUM
  import OmnigentDesktopUpdate
  @testable import OmnigentMac
#else
  @testable import OmnigentMacAppStore
#endif

@MainActor final class TestScratch {
  let isolation: TestHost.Isolation
  let suite: String
  let desktop: DesktopController
  let services: AppServices
  var defaults: UserDefaults { isolation.defaults }
  init(
    managedByOwnSuite: Bool = false, launchArguments: [String] = [],
    notificationPermission: any NotificationAuthorizing = TestHost.DeniedNotifications(),
    flushDrafts: @escaping () -> Void = {},
    localServerCapability: LocalServerCapability = .unavailable(.disabled("A hosted unit test.")),
    makeDemoSession: @escaping @MainActor () throws -> ServerSession = ServerSession.demo
  ) throws {
    suite = "ai.omnigent.tests.\(UUID().uuidString)"
    let root = FileManager.default.temporaryDirectory.appending(
      path: suite, directoryHint: .isDirectory)
    isolation = try TestHost.Isolation(suite: suite, root: root)
    desktop = isolation.makeDesktop(
      managedDomains: managedByOwnSuite ? [suite] : [], localServerCapability: localServerCapability
    )
    services = isolation.makeServices(
      desktop: desktop, flushDrafts: flushDrafts, notificationPermission: notificationPermission,
      launchArguments: launchArguments, makeDemoSession: makeDemoSession)
  }
  func remove() {
    defaults.removePersistentDomain(forName: suite)
    do { try FileManager.default.removeItem(at: isolation.root) } catch CocoaError.fileNoSuchFile {
    } catch { Issue.record("Could not remove \(isolation.root.path): \(error)") }
  }
}

@MainActor enum AppLog {
  static func messages(containing text: String) throws -> [String] {
    let sub = Bundle.main.bundleIdentifier ?? "ai.omnigent.mac"
    return try OSLogStore(scope: .currentProcessIdentifier).getEntries()
      .compactMap { $0 as? OSLogEntryLog }
      .filter { $0.subsystem == sub && $0.composedMessage.contains(text) }.map(\.composedMessage)
  }
  static func waitFor(_ text: String, count: Int = 1) async throws -> Bool {
    try await waitUntil({ try messages(containing: text).count >= count }, seconds: 5, stepMs: 50)
  }
}

@MainActor enum FakeServerSession {
  static func make(http: FakeHttpTransport) throws -> ServerSession {
    ServerSession(
      connection: ConnectionStore(
        core: try ClientCore(
          http: http, streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(),
          clock: TestClock(), scheduler: TestScheduler(), secureStore: InMemorySecureStore(),
          entropy: FixedEntropySource(),
          config: HostConfig(urlPolicy: .development, oidcRedirect: .none))))
  }
}

enum HostedOffscreen {
  static var isAllowed: Bool {
    var (present, size): (Int32, Int) = (0, MemoryLayout<Int32>.size)
    return
      !(unsafe sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present == 1)
  }
}

func reqURL(_ text: String) throws -> URL { try #require(URL(string: text)) }

@MainActor func waitUntil(
  _ condition: () throws -> Bool, seconds: Double = 10, stepMs: Int = 20
) async throws -> Bool {
  let deadline = Date(timeIntervalSinceNow: seconds)
  while try !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(stepMs)) }
  return try condition()
}

@MainActor private func makeTestWindow(
  rect: CGRect = .zero, style: NSWindow.StyleMask = [.titled]
) -> NSWindow {
  let win = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: true)
  win.isReleasedWhenClosed = false
  return win
}

private func isolatedDefaults() throws -> UserDefaults {
  let suite = "OmnigentMacTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defaults.removePersistentDomain(forName: suite)
  return defaults
}

@MainActor struct MacAppCoreAndEditionTests {
  @Test func connectionEditionLaunchReopenAndLocalServerResume() async throws {
    let store = ConnectionStore(
      transport: FakeHttpTransport(routes: [
        "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth)
      ]))
    await store.discover(serverURL: "http://127.0.0.1:6767")
    let discovery = try #require(store.discovery, "state: \(store.state)")
    let (provider, defaults) = (AppEdition.makeBrowserProvider(), try isolatedDefaults())
    defaults.set("chromium", forKey: BrowserPreferences.engineDefaultsKey)
    let prefs = BrowserPreferences(defaults: defaults, provider: provider)
    let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    let (bundleID, domains) = (
      try #require(Bundle.main.bundleIdentifier), ManagedPreferences.domains(for: .main)
    )
    #if OMNIGENT_CHROMIUM
      let editionOK =
        AppEdition.current == .developerID && !sandboxed
        && provider.offeredEngines == [.chromium, .system]
        && provider.availability(of: .chromium) == .available && prefs.defaultEngine == .chromium
        && prefs.engine == .chromium && domains.first == bundleID
        && domains.contains("ai.omnigent.mac") && domains.contains("ai.omnigent.desktop")
    #else
      let editionOK =
        AppEdition.current == .appStore && sandboxed && provider.offeredEngines == [.system]
        && !provider.availability(of: .chromium).isAvailable && prefs.defaultEngine == .system
        && prefs.engine == .system && bundleID.hasPrefix("ai.omnigent.mac.appstore")
        && domains == [bundleID]
    #endif
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let host = scratch.services.browserTabs
    let page = host.makePage(url: try reqURL("http://127.0.0.1:6767/workspace"))
    let opened = page.state != nil && host.status(of: page.id) != nil
    let state = try JSONDecoder().decode(
      BrowserTabRestoreState.self, from: try #require(try host.close(page.id)))
    let secondClose = try host.close(page.id)
    let (key, name, opens) = (
      NSApplication.launchIsDefaultUserInfoKey, NSApplication.didFinishLaunchingNotification,
      OmnigentMacAppDelegate.opensWorkspaceOnLaunch
    )
    let (registry, winID, win) = (
      ServerWindowRegistry(), ServerWindowID.newWindow(serverURL: nil), makeTestWindow()
    )
    registry.attach(win, to: winID.instance)
    let reopenOpen = registry.workspaceToReopen(in: []) === win
    win.close()
    registry.update(winID, isReady: false, viewedSessionID: nil, unreadCount: 0)
    let (demo, linked, preferred) = (
      URL(string: "http://127.0.0.1:6767"), URL(string: "https://linked.example.com"),
      URL(string: "https://preferred.example.com")
    )
    let choose = OmnigentMacApp.newWindowServerURL(demo:linked:preferred:)
    let (local, remote) = ("http://127.0.0.1:6767", "https://omnigent.example.com")
    #expect(
      !coreVersion().isEmpty && store.isConnected && discovery.serverName == "Local Omnigent"
        && discovery.authMode == .unauthenticated && editionOK && opened && state.id == page.id
        && host.status(of: page.id) == nil && secondClose == nil
        && opens(Notification(name: name, userInfo: [key: true]), false)
        && !opens(Notification(name: name, userInfo: [key: true]), true)
        && !opens(Notification(name: name, userInfo: [key: false]), false)
        && !opens(Notification(name: name), false) && reopenOpen
        && registry.workspaceToReopen(in: [makeTestWindow()]) == nil
        && choose(demo, linked, preferred) == demo && choose(nil, linked, preferred) == linked
        && choose(nil, nil, preferred) == preferred && choose(nil, nil, nil) == nil
        && [
          (nil as String?, false, false, false, true), (nil, false, true, false, true),
          (local, false, false, false, true), ("http://localhost:6767", false, false, false, true),
          (local, false, true, false, false), (remote, false, false, false, false),
          (remote, false, true, false, false), (local, false, false, true, false),
          (local, true, false, false, false), (nil, true, false, false, false),
        ].allSatisfy { urlText, isDemo, isRunning, isServed, want in
          var asked: [String] = []
          let resumes = ServerWindowRoot.resumesLocalServer(
            boundTo: urlText.flatMap(URL.init(string:)), isDemo: isDemo,
            localServerIsRunning: isRunning,
            isServed: {
              asked.append($0.absoluteString)
              return isServed
            })
          let checksPort = !isDemo && !isRunning && urlText?.hasSuffix(":6767") == true
          return resumes == want && asked == (checksPort ? [urlText ?? ""] : [])
        })
  }

  @Test func recentServersAndInitialWorkspaceRestoration() throws {
    let defaults = try isolatedDefaults()
    let recents = RecentServers(defaults: defaults)
    let (first, second) = (
      try reqURL("http://127.0.0.1:6767"), try reqURL("https://omnigent.example.com")
    )
    for url in [first, second, first] { recents.record(url) }
    let keptTwo =
      recents.urls == [first, second] && RecentServers(defaults: defaults).urls == [first, second]
    recents.forget(first)
    let capped = RecentServers(defaults: try isolatedDefaults())
    for port in 0..<(RecentServers.limit + 3) {
      capped.record(try reqURL("http://127.0.0.1:\(7000 + port)"))
    }
    let (demo, linked, preferred) = (
      URL(string: "http://127.0.0.1:6767"), URL(string: "https://linked.example.com"),
      try reqURL("https://preferred.example.com")
    )
    func saveWorkspace(_ scratch: TestScratch, count: Int = 1) throws -> ServerWindowID {
      let tabs = try #require(scratch.services.tabPersistence)
      scratch.services.recentServers.record(preferred)
      let id = ServerWindowID.newWindow(serverURL: preferred)
      for idx in 0..<count {
        tabs.register(
          window: idx == 0 ? id.instance : UUID(), server: preferred.absoluteString,
          viewerID: "owner"
        ) { TabWindowState(page: .inbox) }
      }
      tabs.flush()
      #expect(tabs.issue == nil)
      return id
    }
    let oneScratch = try TestScratch()
    defer { oneScratch.remove() }
    oneScratch.services.recentServers.record(first)
    oneScratch.desktop.preferences.defaultServerURL = second
    let known = oneScratch.services.knownServers()
    oneScratch.desktop.preferences.defaultServerURL = nil
    let saved = try saveWorkspace(oneScratch)
    let services = oneScratch.isolation.makeServices(desktop: oneScratch.desktop)
    func initial(cold: Bool = true) -> ServerWindowID {
      OmnigentMacApp.initialWorkspace(demo: nil, services: services, coldLaunch: cold)
    }
    let unremembered = initial().serverURL
    oneScratch.defaults.set(
      [preferred.absoluteString: "other"], forKey: RememberedAccounts.defaultsKey)
    let wrongOwner = initial().serverURL
    oneScratch.defaults.set(
      [preferred.absoluteString: "owner"], forKey: RememberedAccounts.defaultsKey)
    let (matched, warm) = (initial(), initial(cold: false).serverURL)
    oneScratch.desktop.preferences.defaultServerURL = linked
    #expect(
      keptTwo && RecentServers(defaults: defaults).urls == [second]
        && capped.urls.count == RecentServers.limit
        && capped.urls.first?.port == 7000 + RecentServers.limit + 2 && known == [second, first]
        && unremembered == nil && wrongOwner == nil && matched == saved && warm == nil
        && OmnigentMacApp.newWindowServerURL(demo: nil, desktop: oneScratch.desktop) == nil
        && OmnigentMacApp.initialWorkspace(demo: demo, services: services, coldLaunch: true)
          .serverURL == demo
        && initial().serverURL == linked
        && services.tabPersistence?.claim(
          window: saved.instance, server: preferred.absoluteString, viewerID: "owner") == .inbox
    )
    for chooserKey in [false, true] {
      let scratch = try TestScratch()
      defer { scratch.remove() }
      let prev = try saveWorkspace(scratch, count: chooserKey ? 1 : 2)
      scratch.defaults.set(
        [preferred.absoluteString: "owner"], forKey: RememberedAccounts.defaultsKey)
      if chooserKey {
        let (reg, chooser) = (scratch.desktop.registry, ServerWindowID.newWindow(serverURL: nil))
        reg.update(prev, isReady: true, viewedSessionID: nil, unreadCount: 0)
        reg.update(chooser, isReady: false, viewedSessionID: nil, unreadCount: 0)
        reg.setKey(chooser.instance, isKey: true)
        scratch.services.willTerminate()
      }
      #expect(
        OmnigentMacApp.initialWorkspace(
          demo: nil, services: scratch.isolation.makeServices(desktop: scratch.desktop),
          coldLaunch: true
        ).serverURL == nil)
    }
  }
}

@MainActor struct MacAppDelegateAndIsolationTests {
  private struct UpdatesRefused: LocalizedError {
    let errorDescription: String? = "the feed refused"
  }
  private static let delegate = OmnigentMacAppDelegate()
  private final class WorkspaceDelegate: NSObject, NSWindowDelegate {
    var (resizes, allowClose) = (0, true)
    func windowDidResize(_ notification: Notification) { resizes += 1 }
    func windowShouldClose(_ sender: NSWindow) -> Bool { allowClose }
  }

  @Test func appDelegateGuardsLaunchAndHostIsolation() async throws {
    let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "app")
    let launched = Notification(name: NSApplication.didFinishLaunchingNotification)
    var (starts, proceeds) = (0, 0)
    Self.delegate.finishLaunching(launched, isTestHost: false) {
      starts += 1
      throw UpdatesRefused()
    }
    Self.delegate.finishLaunching(launched, isTestHost: true) {
      Issue.record("a test host started the updater")
    }
    let proceed: () -> NSApplication.TerminateReply = {
      proceeds += 1
      return .terminateNow
    }
    var (asked, workNames): ([[String]], [String]) = ([], [])
    let noQuit = Self.delegate.askAboutUnsavedEdits(NSApp, quit: nil, paths: ["/a"], then: proceed)
    let canceled = Self.delegate.askAboutUnsavedEdits(
      NSApp,
      quit: UnsavedEditsQuit(ask: {
        asked.append($0)
        return .cancel
      }), paths: ["/a"], then: proceed)
    for key in ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"] {
      #expect(TestHost.isHosting(environment: [key: "/tmp/x"], hasXCTest: true))
    }
    let work = TestHost.LaunchWork(
      startLocalServer: { workNames.append("server") }, startChaos: { workNames.append("chaos") },
      startUpdater: { workNames.append("updater") })
    for (host, demo, want) in [
      (false, false, ["server", "chaos", "updater"]), (false, true, ["chaos", "updater"]),
      (true, false, []),
    ] {
      workNames.removeAll()
      work.run(isTestHost: host, isDemo: demo)
      #expect(workNames == want)
    }
    let root = FileManager.default.temporaryDirectory.appending(
      path: "omnigent-iso-\(UUID().uuidString)", directoryHint: .isDirectory)
    #expect(throws: TestHost.IsolationError.defaultsUnavailable(suite: "ai.omnigent.mac")) {
      try TestHost.Isolation(
        suite: "ai.omnigent.mac", root: root, bundleIdentifier: "ai.omnigent.mac")
    }
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let (defaultURL, server) = (
      OmnigentMacApp.newWindowServerURL(desktop: scratch.desktop),
      try reqURL("https://omnigent.example.com")
    )
    let initiallyNil = defaultURL() == nil
    scratch.desktop.preferences.defaultServerURL = server
    scratch.services.recentServers.record(server)
    let bundleID = try #require(Bundle.main.bundleIdentifier)
    let probeKey = "OmnigentHostedProbe.\(UUID().uuidString)"
    UserDefaults.standard.set("written", forKey: probeKey)
    defer { UserDefaults.standard.removeObject(forKey: probeKey) }
    let frameKey = "NSWindow Frame \(probeKey)" as CFString
    let win = makeTestWindow(rect: CGRect(x: -20_000, y: -20_000, width: 300, height: 200))
    let savedName = win.setFrameAutosaveName(probeKey)
    win.saveFrame(usingName: probeKey)
    defer {
      NSWindow.removeFrame(usingName: probeKey)
      CFPreferencesSetAppValue(frameKey, nil, bundleID as CFString)
      CFPreferencesAppSynchronize(bundleID as CFString)
    }
    let (center, beforeNotes, content) = (
      UNUserNotificationCenter.current(), TestHostNotifications.suppressedCount,
      UNMutableNotificationContent()
    )
    content.title = "Suppressed"
    try await center.add(
      UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    let authGranted = try await center.requestAuthorization(options: [.alert])
    let hosted = OmnigentMacAppDelegate()
    let beforeServer = hosted.desktop.localServer.server
    hosted.applicationDidFinishLaunching(launched)
    #if OMNIGENT_CHROMIUM
      hosted.updaterIssueReporter(.startFailed(UpdatesRefused()))
      let reported = hosted.services.updaterIssue
      hosted.reportUpdater(.updateAborted(UpdatesRefused()))
      let cleared = hosted.services.updaterIssue
      hosted.reportUpdater(.startFailed(UpdatesRefused()))
      let updaterOK =
        reported?.contains("the feed refused") == true && cleared == nil
        && hosted.services.updaterIssue?.hasPrefix("Automatic updates could not") == true
        && hosted.checkForUpdates != nil
    #else
      let updaterOK = hosted.checkForUpdates == nil
    #endif
    #expect(
      OmnigentMacAppDelegate.install(OmnigentMacAppDelegate.appKitGuards, logger: logger).isEmpty
        && !NSWindow.allowsAutomaticWindowTabbing && starts == 1
        && !Self.delegate.desktop.localServer.capability.isAvailable
        && Self.delegate.desktop.localServer.server.endpoint == nil && noQuit == .terminateNow
        && canceled == .terminateCancel && asked == [["/a"]] && proceeds == 1
        && !TestHost.isHosting(environment: [:], hasXCTest: false)
        && !TestHost.isHosting(environment: ["HOME": "/Users/me"], hasXCTest: true)
        && !TestHost.isHosting(environment: ["XCTestBundlePath": "/tmp/x"], hasXCTest: false)
        && OmnigentMacAppDelegate.isTestHost && initiallyNil && defaultURL() == server
        && !FileManager.default.fileExists(atPath: root.path)
        && UserDefaults.standard.stringArray(forKey: RecentServers.defaultsKey)?.contains(
          server.absoluteString) != true
        && scratch.services.browser.directory == scratch.isolation.browserDirectory
        && scratch.defaults.string(forKey: AppServices.tabsDirectoryKey)?.hasPrefix(
          scratch.isolation.root.path) == true
        && UserDefaults.standard.string(forKey: probeKey) == "written"
        && CFPreferencesCopyAppValue(probeKey as CFString, bundleID as CFString) == nil
        && savedName && CFPreferencesCopyAppValue(frameKey, bundleID as CFString) == nil
        && TestHostNotifications.suppressedCount == beforeNotes + 1 && !authGranted
        && center.delegate == nil && hosted.testHostIsolation != nil
        && !hosted.desktop.localServer.capability.isAvailable
        && hosted.desktop.localServer.server == beforeServer
        && hosted.desktop.localServer.cli == .notChecked
        && hosted.applicationShouldTerminate(NSApplication.shared) == .terminateNow
        && hosted.services.isTerminating && updaterOK)
  }

  @Test func unsavedEditsQuitAndWindowGuard() async throws {
    typealias QuitCase = (
      UnsavedEditsAlert.Choice?, [String], [String], NSApplication.TerminateReply, Int, Int, Int,
      [Bool], [[String]]
    )
    for (answer, paths, left, wantReply, wantProc, wantDisc, wantSave, wantRep, wantFail) in [
      (nil, [], [], .terminateNow, 1, 0, 0, [], []),
      (.cancel, ["/a"], [], .terminateCancel, 0, 0, 0, [], []),
      (.discard, ["/a"], [], .terminateNow, 1, 1, 0, [], []),
      (.save, ["/a"], [], .terminateLater, 0, 0, 1, [true], []),
      (.save, ["/a"], ["/a"], .terminateLater, 0, 0, 1, [false], [["/a"]]),
    ] as [QuitCase] {
      var (discards, saves, proceeds) = (0, 0, 0)
      var (failures, replies): ([[String]], [Bool]) = ([], [])
      let quit = UnsavedEditsQuit(
        ask: { _ in
          guard let answer else {
            Issue.record("asked with no edits")
            return .cancel
          }
          return answer
        },
        saveAll: {
          await Task.yield()
          saves += 1
          return left
        }, discardAll: { discards += 1 }, showFailure: { failures.append($0) })
      let reply = quit.run(
        paths: paths, reply: { replies.append($0) },
        proceed: {
          proceeds += 1
          return .terminateNow
        })
      if reply == .terminateLater {
        _ = try await waitUntil({ !replies.isEmpty || saves > 0 }, seconds: 1, stepMs: 5)
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(
        reply == wantReply && proceeds == wantProc && discards == wantDisc && saves == wantSave
          && replies == wantRep && failures == wantFail)
    }
    let style: NSWindow.StyleMask = [.titled, .resizable, .closable]
    let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
    let window = makeTestWindow(rect: rect, style: style)
    var original: WorkspaceDelegate? = WorkspaceDelegate()
    weak let tracked = original
    window.delegate = original
    var earlier: UnsavedEditsWindowGuard? = .init(unsaved: { [] }, save: { [] }, discard: {})
    earlier?.install(on: window)
    let current = UnsavedEditsWindowGuard(unsaved: { [] }, save: { [] }, discard: {})
    current.install(on: window)
    (earlier, original) = (nil, nil)
    window.setFrame(CGRect(x: 0, y: 0, width: 520, height: 340), display: false)
    let (vetoWin, veto) = (makeTestWindow(rect: rect, style: style), WorkspaceDelegate())
    (veto.allowClose, vetoWin.delegate) = (false, veto)
    var askedVeto = 0
    let vetoGuard = UnsavedEditsWindowGuard(
      unsaved: {
        askedVeto += 1
        return ["/a"]
      }, save: { [] }, discard: {})
    vetoGuard.install(on: vetoWin)
    let blockedClose = !vetoGuard.windowShouldClose(vetoWin)
    vetoGuard.uninstall()
    #expect(
      window.delegate === current && tracked?.resizes == 1 && blockedClose && askedVeto == 0
        && vetoWin.attachedSheet == nil && vetoWin.delegate === veto)
  }
}

@MainActor struct MacAppServicesMenuAndDeepLinkTests {
  private final class Permission: NotificationAuthorizing {
    var authorization: DesktopNotificationCenter.Authorization
    var requests = 0
    init(_ authorization: DesktopNotificationCenter.Authorization) {
      self.authorization = authorization
    }
    func refreshAuthorization() async throws(DesktopNotificationError) { await Task.yield() }
    func requestAuthorization() async throws(DesktopNotificationError) -> Bool {
      await Task.yield()
      requests += 1
      return true
    }
  }
  private final class FakeBrowserController: AgentBrowserActing {
    var requests: [AgentBrowserActionRequest] = []
    func perform(_ request: AgentBrowserActionRequest) async -> AgentBrowserActionResult {
      await Task.yield()
      requests.append(request)
      return AgentBrowserActionResult(ok: true, data: ["title": .string("Example")])
    }
    func close(conversationID: String) {}
  }
  private final class MenuDestination { weak var window: NSWindow? }

  @Test func appServicesConnectionsDirectoryAndPerformer() async throws {
    let (url, extra, permission) = (
      try reqURL("https://omnigent.example.com"), try reqURL("https://extra.example.com"),
      Permission(.notDetermined)
    )
    var flushes = 0
    let scratch = try TestScratch(
      managedByOwnSuite: true, notificationPermission: permission, flushDrafts: { flushes += 1 })
    defer { scratch.remove() }
    let services = scratch.services
    for _ in 0..<2 { await services.didConnect(to: url) }
    services.bind()
    scratch.desktop.router.rememberServer(extra)
    let rememberedExtra = scratch.desktop.router.knownServers().contains(extra)
    services.recentServers.forget(extra)
    scratch.defaults.set(["https://org.example.com"], forKey: ManagedPreferences.serverURLsKey)
    scratch.defaults.synchronize()
    let dir = services.serverDirectory()
    let demoScratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { demoScratch.remove() }
    let demoIsDemo = demoScratch.services.makeServerSession().isDemo
    let liveSession = services.makeServerSession()
    var openedWindows: [ServerWindowID] = []
    scratch.desktop.router.requestWindow = {}
    scratch.desktop.router.attachWindowOpener { openedWindows.append($0) }
    services.openSession(on: url, session: "session-1")
    _ = try await waitUntil({ !openedWindows.isEmpty }, seconds: 1, stepMs: 5)
    func attachPage(session: String) -> (UUID, UUID) {
      let (win, tabs, page) = (UUID(), SessionTabGroups(), services.browserTabs.makePage(url: url))
      tabs.show(.session(session))
      tabs.open(.browser(browserID: page.id))
      services.browserTabs.attach(window: win, tabs: tabs)
      return (win, page.id)
    }
    let (closedWin, closedPage) = attachPage(session: "s1")
    services.windowClosed(closedWin)
    let (termWin, savedPage) = attachPage(session: "s2")
    services.willTerminate()
    services.windowClosed(termWin)
    let controller = FakeBrowserController()
    let data = try await AgentBrowserPerformer(controller: controller).perform(
      BrowserActionRequest(
        sessionId: "conv", actionId: "baction_1", action: "navigate",
        argsJson: #"{"url":"https://example.com"}"#))
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let editionPerformer = AgentBrowserPerformer.forEdition(
      provider: AppEdition.makeBrowserProvider())
    #if OMNIGENT_CHROMIUM
      let editionOK = editionPerformer?.agentController != nil
    #else
      let editionOK = editionPerformer == nil
    #endif
    #expect(
      services.recentServers.urls == [url] && permission.requests == 1 && rememberedExtra
        && services.organizationServers().map(\.host) == ["org.example.com"]
        && dir.managed.map(\.url).first?.contains("org.example.com") == true
        && !dir.serversAreForced && demoIsDemo && !liveSession.isDemo && !liveSession.isSignedIn
        && liveSession.connection.browserActions?.performer === services.agentBrowser
        && openedWindows.map(\.serverURL) == [url]
        && services.browserTabs.status(of: closedPage) == nil && services.isTerminating
        && flushes == 1 && services.browserTabs.status(of: savedPage) != nil
        && controller.requests.map(\.actionID) == ["baction_1"] && json["ok"] as? Bool == true
        && editionOK)
  }

  @Test func appServicesTabCommandsShortcutsAndMenus() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let (services, reg) = (scratch.services, scratch.desktop.registry)
    let (first, second, settings) = (UUID(), UUID(), SettingsNavigator())
    var closedCmd: [UUID] = []
    for id in [first, second] {
      var actions = TabCommandActions()
      actions.closeTab = { closedCmd.append(id) }
      services.tabContext(for: id, settings: settings).reportCommands?(actions)
    }
    reg.setKey(first, isKey: true)
    services.keyWindowTabCommands?.closeTab?()
    reg.setKey(second, isKey: true)
    reg.setKey(first, isKey: false)
    services.keyWindowTabCommands?.closeTab?()
    settings.open()
    let whileSettings = services.keyWindowTabCommands == nil
    settings.close()
    let afterSettings = services.keyWindowTabCommands != nil
    services.windowClosed(second)
    let afterClose = services.keyWindowTabCommands == nil
    let keyWin = UUID()
    let keyCtx = services.tabContext(for: keyWin, settings: SettingsNavigator())
    reg.setKey(keyWin, isKey: true)
    var (opened, closed) = (0, 0)
    var tabActions = TabCommandActions(newTab: { opened += 1 }, count: 1)
    keyCtx.reportCommands?(tabActions)
    let shortcuts1 =
      services.performTabShortcut("t", modifiers: .command)
      && services.performTabShortcut("w", modifiers: .command)
      && !services.performTabShortcut("w", modifiers: [.command, .shift])
      && !services.performTabShortcut("t", modifiers: [.command, .option])
    tabActions.closeTab = { closed += 1 }
    keyCtx.reportCommands?(tabActions)
    let shortcuts2 = services.performTabShortcut("w", modifiers: .command)
    keyCtx.reportCommands?(TabCommandActions())
    let shortcuts3 = !services.performTabShortcut("w", modifiers: .command)
    keyCtx.reportCommands?(nil)
    let shortcuts4 = !services.performTabShortcut("t", modifiers: .command)
    let (winA, winB, menuSettings) = (UUID(), UUID(), SettingsNavigator())
    func makeTabStore(_ id: UUID, settings: SettingsNavigator) -> TabStore {
      let store = TabStore()
      for _ in 0..<2 { _ = store.open(.newTab) }
      store.select(position: 0)
      services.tabContext(for: id, settings: settings).reportCommands?(
        TabCommandActions(selectTab: { store.select(position: $0) }, count: store.tabs.count))
      return store
    }
    let storeA = makeTabStore(winA, settings: SettingsNavigator())
    let storeB = makeTabStore(winB, settings: menuSettings)
    let (screenA, screenB) = (OffscreenWindow(NSView()), OffscreenWindow(NSView()))
    defer { for screen in [screenA, screenB] { screen.close() } }
    reg.attach(screenA.window, to: winA)
    reg.attach(screenB.window, to: winB)
    let dest = MenuDestination()
    let menu = OmnigentCommands(context: {
      NativeViewContext().setting(\.tabCommands, services.menuTabCommands(in: dest.window))
    }).menu("Tabs", groups: [.tabs])
    let initA = try #require(storeA.selectedID)
    let targetB = try #require(storeB.tabs.dropFirst().first?.id)
    dest.window = screenB.window
    reg.setKey(winA, isKey: true)
    try screenA.choose("Select Tab 2", in: menu)
    let routedB = storeA.selectedID == initA && storeB.selectedID == targetB
    menuSettings.open()
    try screenA.choose("Select Tab 1", in: menu)
    let blockedSettings = storeB.selectedID == targetB
    dest.window = nil
    try screenA.choose("Select Tab 2", in: menu)
    #expect(
      closedCmd == [first, second] && whileSettings && afterSettings && afterClose && shortcuts1
        && shortcuts2 && shortcuts3 && shortcuts4 && opened == 1 && closed == 1 && routedB
        && blockedSettings && storeA.selectedID == initA)
  }

  @Test func appMenuHierarchyShortcutsAndEditionItems() throws {
    let main = try #require(NSApp.mainMenu)
    let expectedMenus =
      ["File", "Edit", "View", "Server", "Browser", "Tab", "Navigate", "Conversation"]
      + (DebugCommands.isEnabled ? ["Debug"] : []) + ["Window", "Help"]
    func collect(_ menu: NSMenu, prefix: String) -> [(
      path: String, item: NSMenuItem, shortcut: String
    )] {
      menu.items.flatMap { item -> [(String, NSMenuItem, String)] in
        let path = prefix + item.title
        if let sub = item.submenu { return collect(sub, prefix: path + " > ") }
        let (key, flags) = (item.keyEquivalent, item.keyEquivalentModifierMask)
        let mod =
          [
            (NSEvent.ModifierFlags.control, "ctrl+"), (.option, "opt+"), (.shift, "shift+"),
            (.command, "cmd+"),
          ].filter { flags.contains($0.0) }.map(\.1).joined()
        return [(path, item, key.isEmpty ? "" : mod + key)]
      }
    }
    let all = main.items.enumerated().flatMap { idx, top in
      top.submenu.map { collect($0, prefix: (idx == 0 ? "App" : top.title) + " > ") } ?? []
    }
    let shortcutsOK = [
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
    ].allSatisfy { path, shortcut in all.first { $0.path.hasPrefix(path) }?.shortcut == shortcut }
    let shared = Dictionary(
      grouping: all.filter { !$0.shortcut.isEmpty && !$0.item.isHidden }, by: \.shortcut
    ).filter { $0.value.count > 1 }.mapValues { $0.map(\.path) }
    let paths = all.map(\.path)
    #if OMNIGENT_CHROMIUM
      let hasUpdates = paths.contains("App > Check for Updates…")
    #else
      let hasUpdates = !paths.contains("App > Check for Updates…")
    #endif
    #expect(
      shortcutsOK && main.items.dropFirst().map(\.title) == expectedMenus
        && shared == [
          "opt+cmd+i": ["Browser > Developer Tools", "Conversation > Toggle Right Panel"]
        ] && hasUpdates && paths.contains("Debug > Show Core Inspector") == DebugCommands.isEnabled
        && paths.contains("Help > Omnigent Help") && OmnigentMacApp.helpURL?.scheme == "https")
  }
}

@MainActor @Suite(.enabled(if: HostedOffscreen.isAllowed), .serialized)
struct AppDeepLinkTests {
  @Test func deepLinksHandleKnownForeignDeclinedAndAcceptedServers() async throws {
    func run(
      _ urlText: String, preKnown: String? = nil, alert: NSApplication.ModalResponse? = nil,
      waitsForIssue: Bool = false
    ) async throws -> (OmnigentMacAppDelegate, [ServerWindowID], [DesktopIssue]) {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      if let alert { SystemSideEffects.answer(alert: alert) }
      let delegate = OmnigentMacAppDelegate()
      delegate.services.bind()
      var (openedWins, seenIssues): ([ServerWindowID], [DesktopIssue]) = ([], [])
      delegate.desktop.onIssue = { seenIssues.append($0) }
      delegate.desktop.router.attachWindowOpener { openedWins.append($0) }
      if let preKnown, let url = URL(string: preKnown) {
        delegate.services.recentServers.record(url)
      }
      delegate.application(.shared, open: [try reqURL(urlText)])
      if waitsForIssue {
        _ = try await waitUntil({ !seenIssues.isEmpty }, seconds: 2, stepMs: 10)
      } else if alert == nil && preKnown == nil {
        try await Task.sleep(for: .milliseconds(30))
      } else {
        _ = try await waitUntil({ !openedWins.isEmpty }, seconds: 2, stepMs: 10)
      }
      return (delegate, openedWins, seenIssues)
    }
    let known = try reqURL("https://known.example.com")
    let (knownDel, knownWins, _) = try await run(
      "omnigent://known.example.com/c/conv_abc", preKnown: known.absoluteString)
    defer { knownDel.services.recentServers.forget(known) }
    let firstWin = try #require(knownWins.first)
    let knownAlerts = SystemSideEffects.record.alertMessages
    let (_, foreignWins, foreignIssues) = try await run("https://example.com/c/conv_abc")
    let (declinedDel, declinedWins, _) = try await run(
      "omnigent://new.example.com/c/conv_abc", alert: .alertFirstButtonReturn, waitsForIssue: true)
    let declinedAlerts = SystemSideEffects.record.alertMessages
    let accepted = try reqURL("https://accepted.example.com")
    let (acceptedDel, acceptedWins, _) = try await run(
      "omnigent://accepted.example.com/c/conv_abc", alert: .alertSecondButtonReturn)
    defer { acceptedDel.services.recentServers.forget(accepted) }
    #expect(
      firstWin.serverURL == known && knownAlerts.isEmpty
        && knownDel.desktop.registry.pendingRoute(for: firstWin.instance)
          == .conversation(sessionID: "conv_abc")
        && foreignWins.isEmpty && foreignIssues.count == 1
        && declinedAlerts == ["Open this Omnigent link?"] && declinedWins.isEmpty
        && declinedDel.services.recentServers.urls.allSatisfy { $0.host != "new.example.com" }
        && acceptedWins.first?.serverURL?.host == "accepted.example.com"
        && acceptedDel.services.recentServers.urls.contains { $0.host == "accepted.example.com" })
  }
}
