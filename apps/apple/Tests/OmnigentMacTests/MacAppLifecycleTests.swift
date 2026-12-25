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

func chk(_ flags: Bool..., sourceLocation: SourceLocation = #_sourceLocation) {
  for flag in flags { #expect(flag, sourceLocation: sourceLocation) }
}
func req<Val>(_ val: Val?, sourceLocation: SourceLocation = #_sourceLocation) throws -> Val {
  try #require(val, sourceLocation: sourceLocation)
}
func reqURL(_ text: String) throws -> URL { try req(URL(string: text)) }
@MainActor func waitUntil(_ condition: () throws -> Bool, seconds: Double = 10, stepMs: Int = 20)
  async throws -> Bool
{
  let deadline = Date(timeIntervalSinceNow: seconds)
  while try !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(stepMs)) }
  return try condition()
}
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
    localServerCapability: LocalServerCapability = .unavailable(.disabled("Hosted test.")),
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
    return try OSLogStore(scope: .currentProcessIdentifier).getEntries().compactMap {
      $0 as? OSLogEntryLog
    }.filter { $0.subsystem == sub && $0.composedMessage.contains(text) }.map(\.composedMessage)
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
          entropy: FixedEntropySource(), config: .init(urlPolicy: .development, oidcRedirect: .none)
        )))
  }
}
enum HostedOffscreen {
  static var isAllowed: Bool {
    var (present, size): (Int32, Int) = (0, MemoryLayout<Int32>.size)
    return
      !(unsafe sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present == 1)
  }
}
@MainActor private func makeTestWindow(rect: CGRect = .zero, style: NSWindow.StyleMask = [.titled])
  -> NSWindow
{
  let win = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: true)
  win.isReleasedWhenClosed = false
  return win
}
private func isolatedDefaults() throws -> UserDefaults {
  let suite = "OmnigentMacTests.\(UUID().uuidString)"
  let defs = try req(UserDefaults(suiteName: suite))
  defs.removePersistentDomain(forName: suite)
  return defs
}

@MainActor struct MacAppCoreAndEditionTests {
  @Test func connectionEditionLaunchReopenAndLocalServerResume() async throws {
    let (local, remote) = ("http://127.0.0.1:6767", "https://omnigent.example.com")
    let store = ConnectionStore(
      transport: FakeHttpTransport(routes: [
        "/.well-known/omnigent.json": .json(ManifestFixtures.localNoAuth)
      ]))
    await store.discover(serverURL: local)
    let disc = try #require(store.discovery, "state: \(store.state)")
    let (provider, defs) = (AppEdition.makeBrowserProvider(), try isolatedDefaults())
    defs.set("chromium", forKey: BrowserPreferences.engineDefaultsKey)
    let prefs = BrowserPreferences(defaults: defs, provider: provider)
    let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    let bundleID = try req(Bundle.main.bundleIdentifier)
    let domains = ManagedPreferences.domains(for: .main)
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
    let page = host.makePage(url: try reqURL("\(local)/workspace"))
    let opened = page.state != nil && host.status(of: page.id) != nil
    let state = try JSONDecoder().decode(
      BrowserTabRestoreState.self, from: try req(try host.close(page.id)))
    let (secondClose, key) = try (host.close(page.id), NSApplication.launchIsDefaultUserInfoKey)
    let name = NSApplication.didFinishLaunchingNotification
    let opens = OmnigentMacAppDelegate.opensWorkspaceOnLaunch
    let (reg, winID) = (ServerWindowRegistry(), ServerWindowID.newWindow(serverURL: nil))
    let win = makeTestWindow()
    reg.attach(win, to: winID.instance)
    let reopenOpen = reg.workspaceToReopen(in: []) === win
    _ = (win.close(), reg.update(winID, isReady: false, viewedSessionID: nil, unreadCount: 0))
    let (demo, linked) = (URL(string: local), URL(string: "https://linked.example.com"))
    let pref = URL(string: "https://preferred.example.com")
    let choose = OmnigentMacApp.newWindowServerURL(demo:linked:preferred:)
    let resumeCases = [
      (nil as String?, false, false, false, true), (nil, false, true, false, true),
      (local, false, false, false, true), ("http://localhost:6767", false, false, false, true),
      (local, false, true, false, false), (remote, false, false, false, false),
      (remote, false, true, false, false), (local, false, false, true, false),
      (local, true, false, false, false), (nil, true, false, false, false),
    ]
    chk(
      !coreVersion().isEmpty, store.isConnected, disc.serverName == "Local Omnigent",
      disc.authMode == .unauthenticated, editionOK, opened, state.id == page.id,
      host.status(of: page.id) == nil, secondClose == nil,
      [(true, false, true), (true, true, false), (false, false, false)].allSatisfy {
        opens(Notification(name: name, userInfo: [key: $0]), $1) == $2
      }, !opens(Notification(name: name), false), reopenOpen,
      reg.workspaceToReopen(in: [makeTestWindow()]) == nil,
      [
        (demo, linked, pref, demo), (nil, linked, pref, linked), (nil, nil, pref, pref),
        (nil, nil, nil, nil),
      ].allSatisfy { choose($0, $1, $2) == $3 },
      resumeCases.allSatisfy { raw, isDemo, running, served, want in
        var asked: [String] = []
        let ok = ServerWindowRoot.resumesLocalServer(
          boundTo: raw.flatMap(URL.init(string:)), isDemo: isDemo, localServerIsRunning: running,
          isServed: {
            asked.append($0.absoluteString)
            return served
          })
        return ok == want
          && asked == (!isDemo && !running && raw?.hasSuffix(":6767") == true ? [raw ?? ""] : [])
      })
  }
  @Test func recentServersAndInitialWorkspaceRestoration() throws {
    let defs = try isolatedDefaults()
    let (recents, first) = try (RecentServers(defaults: defs), reqURL("http://127.0.0.1:6767"))
    let second = try reqURL("https://omnigent.example.com")
    let linked = URL(string: "https://linked.example.com")
    let pref = try reqURL("https://preferred.example.com")
    for url in [first, second, first] { recents.record(url) }
    let keptTwo =
      recents.urls == [first, second] && RecentServers(defaults: defs).urls == [first, second]
    recents.forget(first)
    let capped = RecentServers(defaults: try isolatedDefaults())
    for port in 0..<(RecentServers.limit + 3) {
      capped.record(try reqURL("http://127.0.0.1:\(7000 + port)"))
    }
    func saveWorkspace(_ scratch: TestScratch, count: Int = 1) throws -> ServerWindowID {
      let tabs = try req(scratch.services.tabPersistence)
      scratch.services.recentServers.record(pref)
      let id = ServerWindowID.newWindow(serverURL: pref)
      for idx in 0..<count {
        tabs.register(
          window: idx == 0 ? id.instance : UUID(), server: pref.absoluteString, viewerID: "owner"
        ) { TabWindowState(page: .inbox) }
      }
      tabs.flush()
      #expect(tabs.issue == nil)
      return id
    }
    let one = try TestScratch()
    defer { one.remove() }
    one.services.recentServers.record(first)
    one.desktop.preferences.defaultServerURL = second
    let known = one.services.knownServers()
    one.desktop.preferences.defaultServerURL = nil
    let saved = try saveWorkspace(one)
    let svcs = one.isolation.makeServices(desktop: one.desktop)
    func initial(cold: Bool = true) -> ServerWindowID {
      OmnigentMacApp.initialWorkspace(demo: nil, services: svcs, coldLaunch: cold)
    }
    let unrem = initial().serverURL
    one.defaults.set([pref.absoluteString: "other"], forKey: RememberedAccounts.defaultsKey)
    let wrong = initial().serverURL
    one.defaults.set([pref.absoluteString: "owner"], forKey: RememberedAccounts.defaultsKey)
    let (matched, warm) = (initial(), initial(cold: false).serverURL)
    one.desktop.preferences.defaultServerURL = linked
    chk(
      keptTwo, RecentServers(defaults: defs).urls == [second],
      capped.urls.count == RecentServers.limit,
      capped.urls.first?.port == 7000 + RecentServers.limit + 2, known == [second, first],
      unrem == nil, wrong == nil, matched == saved, warm == nil,
      OmnigentMacApp.newWindowServerURL(demo: nil, desktop: one.desktop) == nil,
      OmnigentMacApp.initialWorkspace(demo: first, services: svcs, coldLaunch: true).serverURL
        == first, initial().serverURL == linked,
      svcs.tabPersistence?.claim(
        window: saved.instance, server: pref.absoluteString, viewerID: "owner") == .inbox)
    for chooserKey in [false, true] {
      let scratch = try TestScratch()
      defer { scratch.remove() }
      let prev = try saveWorkspace(scratch, count: chooserKey ? 1 : 2)
      scratch.defaults.set([pref.absoluteString: "owner"], forKey: RememberedAccounts.defaultsKey)
      if chooserKey {
        let (reg, chooser) = (scratch.desktop.registry, ServerWindowID.newWindow(serverURL: nil))
        reg.update(prev, isReady: true, viewedSessionID: nil, unreadCount: 0)
        reg.update(chooser, isReady: false, viewedSessionID: nil, unreadCount: 0)
        _ = (reg.setKey(chooser.instance, isKey: true), scratch.services.willTerminate())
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
  private struct QuitCase {
    let ans: UnsavedEditsAlert.Choice?
    let paths: [String]
    let left: [String]
    let reply: NSApplication.TerminateReply
    let proc: Int
    let disc: Int
    let save: Int
    let replies: [Bool]
    let fails: [[String]]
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
      Issue.record("test host started updater")
    }
    let proceed: () -> NSApplication.TerminateReply = {
      proceeds += 1
      return .terminateNow
    }
    var (asked, workNames) = ([] as [[String]], [] as [String])
    let noQuit = Self.delegate.askAboutUnsavedEdits(NSApp, quit: nil, paths: ["/a"], then: proceed)
    let canceled = Self.delegate.askAboutUnsavedEdits(
      NSApp,
      quit: UnsavedEditsQuit(ask: {
        asked.append($0)
        return .cancel
      }), paths: ["/a"], then: proceed)
    let work = TestHost.LaunchWork(
      startLocalServer: { workNames.append("server") }, startChaos: { workNames.append("chaos") },
      startUpdater: { workNames.append("updater") })
    let launchOK = [
      (false, false, ["server", "chaos", "updater"]), (false, true, ["chaos", "updater"]),
      (true, false, []),
    ].allSatisfy { host, demo, want in
      _ = (workNames.removeAll(), work.run(isTestHost: host, isDemo: demo))
      return workNames == want
    }
    let root = FileManager.default.temporaryDirectory.appending(
      path: "omnigent-iso-\(UUID())", directoryHint: .isDirectory)
    #expect(throws: TestHost.IsolationError.defaultsUnavailable(suite: "ai.omnigent.mac")) {
      try TestHost.Isolation(
        suite: "ai.omnigent.mac", root: root, bundleIdentifier: "ai.omnigent.mac")
    }
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let defaultURL = OmnigentMacApp.newWindowServerURL(desktop: scratch.desktop)
    let (server, initNil) = try (reqURL("https://omnigent.example.com"), defaultURL() == nil)
    scratch.desktop.preferences.defaultServerURL = server
    scratch.services.recentServers.record(server)
    let (bundleID, probe) = (try req(Bundle.main.bundleIdentifier), "OmnigentHostedProbe.\(UUID())")
    UserDefaults.standard.set("written", forKey: probe)
    defer { UserDefaults.standard.removeObject(forKey: probe) }
    let frameKey = "NSWindow Frame \(probe)" as CFString
    let win = makeTestWindow(rect: CGRect(x: -20_000, y: -20_000, width: 300, height: 200))
    let savedName = win.setFrameAutosaveName(probe)
    win.saveFrame(usingName: probe)
    defer {
      NSWindow.removeFrame(usingName: probe)
      CFPreferencesSetAppValue(frameKey, nil, bundleID as CFString)
      CFPreferencesAppSynchronize(bundleID as CFString)
    }
    let center = UNUserNotificationCenter.current()
    let beforeNotes = TestHostNotifications.suppressedCount
    let content = UNMutableNotificationContent()
    content.title = "Suppressed"
    try await center.add(
      UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    let authGranted = try await center.requestAuthorization(options: [.alert])
    let hosted = OmnigentMacAppDelegate()
    let beforeSrv = hosted.desktop.localServer.server
    hosted.applicationDidFinishLaunching(launched)
    #if OMNIGENT_CHROMIUM
      hosted.updaterIssueReporter(.startFailed(UpdatesRefused()))
      let rep = hosted.services.updaterIssue
      hosted.reportUpdater(.updateAborted(UpdatesRefused()))
      let clr = hosted.services.updaterIssue
      hosted.reportUpdater(.startFailed(UpdatesRefused()))
      let updOK =
        rep?.contains("the feed refused") == true && clr == nil
        && hosted.services.updaterIssue?.hasPrefix("Automatic updates could not") == true
        && hosted.checkForUpdates != nil
    #else
      let updOK = hosted.checkForUpdates == nil
    #endif
    chk(
      OmnigentMacAppDelegate.install(OmnigentMacAppDelegate.appKitGuards, logger: logger).isEmpty,
      !NSWindow.allowsAutomaticWindowTabbing, starts == 1,
      !Self.delegate.desktop.localServer.capability.isAvailable,
      Self.delegate.desktop.localServer.server.endpoint == nil, noQuit == .terminateNow,
      canceled == .terminateCancel, asked == [["/a"]], proceeds == 1, launchOK,
      ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"].allSatisfy {
        TestHost.isHosting(environment: [$0: "/tmp/x"], hasXCTest: true)
      }, !TestHost.isHosting(environment: [:], hasXCTest: false),
      !TestHost.isHosting(environment: ["HOME": "/Users/me"], hasXCTest: true),
      !TestHost.isHosting(environment: ["XCTestBundlePath": "/tmp/x"], hasXCTest: false),
      OmnigentMacAppDelegate.isTestHost, initNil, defaultURL() == server,
      !FileManager.default.fileExists(atPath: root.path),
      UserDefaults.standard.stringArray(forKey: RecentServers.defaultsKey)?.contains(
        server.absoluteString) != true,
      scratch.services.browser.directory == scratch.isolation.browserDirectory,
      scratch.defaults.string(forKey: AppServices.tabsDirectoryKey)?.hasPrefix(
        scratch.isolation.root.path) == true,
      UserDefaults.standard.string(forKey: probe) == "written",
      CFPreferencesCopyAppValue(probe as CFString, bundleID as CFString) == nil, savedName,
      CFPreferencesCopyAppValue(frameKey, bundleID as CFString) == nil,
      TestHostNotifications.suppressedCount == beforeNotes + 1, !authGranted,
      center.delegate == nil, hosted.testHostIsolation != nil,
      !hosted.desktop.localServer.capability.isAvailable,
      hosted.desktop.localServer.server == beforeSrv, hosted.desktop.localServer.cli == .notChecked,
      hosted.applicationShouldTerminate(NSApplication.shared) == .terminateNow,
      hosted.services.isTerminating, updOK)
  }
  @Test func unsavedEditsQuitAndWindowGuard() async throws {
    let cases = [
      QuitCase(
        ans: nil, paths: [], left: [], reply: .terminateNow, proc: 1, disc: 0, save: 0, replies: [],
        fails: []),
      QuitCase(
        ans: .cancel, paths: ["/a"], left: [], reply: .terminateCancel, proc: 0, disc: 0, save: 0,
        replies: [], fails: []),
      QuitCase(
        ans: .discard, paths: ["/a"], left: [], reply: .terminateNow, proc: 1, disc: 1, save: 0,
        replies: [], fails: []),
      QuitCase(
        ans: .save, paths: ["/a"], left: [], reply: .terminateLater, proc: 0, disc: 0, save: 1,
        replies: [true], fails: []),
      QuitCase(
        ans: .save, paths: ["/a"], left: ["/a"], reply: .terminateLater, proc: 0, disc: 0, save: 1,
        replies: [false], fails: [["/a"]]),
    ]
    for item in cases {
      var (discards, saves, proceeds) = (0, 0, 0)
      var (failures, replies) = ([] as [[String]], [] as [Bool])
      let quit = UnsavedEditsQuit(
        ask: { _ in
          guard let ans = item.ans else {
            Issue.record("asked with no edits")
            return .cancel
          }
          return ans
        },
        saveAll: {
          await Task.yield()
          saves += 1
          return item.left
        }, discardAll: { discards += 1 }, showFailure: { failures.append($0) })
      let reply = quit.run(
        paths: item.paths, reply: { replies.append($0) },
        proceed: {
          proceeds += 1
          return .terminateNow
        })
      if reply == .terminateLater {
        _ = try await waitUntil({ !replies.isEmpty || saves > 0 }, seconds: 1, stepMs: 5)
        try await Task.sleep(for: .milliseconds(20))
      }
      chk(
        reply == item.reply, proceeds == item.proc, discards == item.disc, saves == item.save,
        replies == item.replies, failures == item.fails)
    }
    let style: NSWindow.StyleMask = [.titled, .resizable, .closable]
    let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
    let win = makeTestWindow(rect: rect, style: style)
    var orig: WorkspaceDelegate? = WorkspaceDelegate()
    weak let tracked = orig
    win.delegate = orig
    var earlier: UnsavedEditsWindowGuard? = .init(unsaved: { [] }, save: { [] }, discard: {})
    earlier?.install(on: win)
    let current = UnsavedEditsWindowGuard(unsaved: { [] }, save: { [] }, discard: {})
    current.install(on: win)
    (earlier, orig) = (nil, nil)
    win.setFrame(CGRect(x: 0, y: 0, width: 520, height: 340), display: false)
    let (vetoWin, veto) = (makeTestWindow(rect: rect, style: style), WorkspaceDelegate())
    (veto.allowClose, vetoWin.delegate) = (false, veto)
    var askedVeto = 0
    let vetoGuard = UnsavedEditsWindowGuard(
      unsaved: {
        askedVeto += 1
        return ["/a"]
      }, save: { [] }, discard: {})
    vetoGuard.install(on: vetoWin)
    let blocked = !vetoGuard.windowShouldClose(vetoWin)
    vetoGuard.uninstall()
    chk(
      win.delegate === current, tracked?.resizes == 1, blocked, askedVeto == 0,
      vetoWin.attachedSheet == nil, vetoWin.delegate === veto)
  }
}

@MainActor struct MacAppServicesMenuAndDeepLinkTests {
  private final class Permission: NotificationAuthorizing {
    var (authorization, requests): (DesktopNotificationCenter.Authorization, Int)
    init(_ auth: DesktopNotificationCenter.Authorization) { (authorization, requests) = (auth, 0) }
    func refreshAuthorization() async throws(DesktopNotificationError) { await Task.yield() }
    func requestAuthorization() async throws(DesktopNotificationError) -> Bool {
      await Task.yield()
      requests += 1
      return true
    }
  }
  private final class FakeBrowserController: AgentBrowserActing {
    var requests: [AgentBrowserActionRequest] = []
    func perform(_ req: AgentBrowserActionRequest) async -> AgentBrowserActionResult {
      _ = await (Task.yield(), requests.append(req))
      return .init(ok: true, data: ["title": .string("Example")])
    }
    func close(conversationID: String) {}
  }
  private final class MenuDestination { weak var window: NSWindow? }
  private struct MenuEntry {
    let path: String
    let item: NSMenuItem
    let shortcut: String
  }
  @Test func appServicesConnectionsDirectoryAndPerformer() async throws {
    let url = try reqURL("https://omnigent.example.com")
    let (extra, perm) = (try reqURL("https://extra.example.com"), Permission(.notDetermined))
    var flushes = 0
    let scratch = try TestScratch(
      managedByOwnSuite: true, notificationPermission: perm, flushDrafts: { flushes += 1 })
    defer { scratch.remove() }
    let svcs = scratch.services
    for _ in 0..<2 { await svcs.didConnect(to: url) }
    _ = (svcs.bind(), scratch.desktop.router.rememberServer(extra))
    let remExtra = scratch.desktop.router.knownServers().contains(extra)
    svcs.recentServers.forget(extra)
    scratch.defaults.set(["https://org.example.com"], forKey: ManagedPreferences.serverURLsKey)
    scratch.defaults.synchronize()
    let dir = svcs.serverDirectory()
    let demoScratch = try TestScratch(launchArguments: ["-OmnigentDemo"])
    defer { demoScratch.remove() }
    let demoIsDemo = demoScratch.services.makeServerSession().isDemo
    let liveSession = svcs.makeServerSession()
    var openedWins: [ServerWindowID] = []
    scratch.desktop.router.requestWindow = {}
    scratch.desktop.router.attachWindowOpener { openedWins.append($0) }
    svcs.openSession(on: url, session: "session-1")
    _ = try await waitUntil({ !openedWins.isEmpty }, seconds: 1, stepMs: 5)
    func attachPage(_ sess: String) -> (UUID, UUID) {
      let (win, tabs, page) = (UUID(), SessionTabGroups(), svcs.browserTabs.makePage(url: url))
      _ = (tabs.show(.session(sess)), tabs.open(.browser(browserID: page.id)))
      svcs.browserTabs.attach(window: win, tabs: tabs)
      return (win, page.id)
    }
    let (closedWin, closedPage) = attachPage("s1")
    svcs.windowClosed(closedWin)
    let (termWin, savedPage) = attachPage("s2")
    _ = (svcs.willTerminate(), svcs.windowClosed(termWin))
    let ctrl = FakeBrowserController()
    let data = try await AgentBrowserPerformer(controller: ctrl).perform(
      BrowserActionRequest(
        sessionId: "conv", actionId: "baction_1", action: "navigate",
        argsJson: #"{"url":"https://example.com"}"#))
    let json = try req(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let edPerf = AgentBrowserPerformer.forEdition(provider: AppEdition.makeBrowserProvider())
    #if OMNIGENT_CHROMIUM
      let edOK = edPerf?.agentController != nil
    #else
      let edOK = edPerf == nil
    #endif
    chk(
      svcs.recentServers.urls == [url], perm.requests == 1, remExtra,
      svcs.organizationServers().map(\.host) == ["org.example.com"],
      dir.managed.map(\.url).first?.contains("org.example.com") == true, !dir.serversAreForced,
      demoIsDemo, !liveSession.isDemo, !liveSession.isSignedIn,
      liveSession.connection.browserActions?.performer === svcs.agentBrowser,
      openedWins.map(\.serverURL) == [url], svcs.browserTabs.status(of: closedPage) == nil,
      svcs.isTerminating, flushes == 1, svcs.browserTabs.status(of: savedPage) != nil,
      ctrl.requests.map(\.actionID) == ["baction_1"], json["ok"] as? Bool == true, edOK)
  }
  @Test func appServicesTabCommandsShortcutsAndMenus() throws {
    let scratch = try TestScratch()
    defer { scratch.remove() }
    let (svcs, reg) = (scratch.services, scratch.desktop.registry)
    let (first, second, settings) = (UUID(), UUID(), SettingsNavigator())
    var closedCmd: [UUID] = []
    for id in [first, second] {
      var acts = TabCommandActions()
      acts.closeTab = { closedCmd.append(id) }
      svcs.tabContext(for: id, settings: settings).reportCommands?(acts)
    }
    _ = (reg.setKey(first, isKey: true), svcs.keyWindowTabCommands?.closeTab?())
    _ = (reg.setKey(second, isKey: true), reg.setKey(first, isKey: false))
    _ = (svcs.keyWindowTabCommands?.closeTab?(), settings.open())
    let nilInSettings = svcs.keyWindowTabCommands == nil
    settings.close()
    let backAfterSettings = svcs.keyWindowTabCommands != nil
    svcs.windowClosed(second)
    let (nilAfterClose, keyWin) = (svcs.keyWindowTabCommands == nil, UUID())
    let keyCtx = svcs.tabContext(for: keyWin, settings: SettingsNavigator())
    reg.setKey(keyWin, isKey: true)
    var (opened, closed) = (0, 0)
    var tabActs = TabCommandActions(newTab: { opened += 1 }, count: 1)
    keyCtx.reportCommands?(tabActs)
    let sc1 =
      svcs.performTabShortcut("t", modifiers: .command)
      && svcs.performTabShortcut("w", modifiers: .command)
      && !svcs.performTabShortcut("w", modifiers: [.command, .shift])
      && !svcs.performTabShortcut("t", modifiers: [.command, .option])
    tabActs.closeTab = { closed += 1 }
    keyCtx.reportCommands?(tabActs)
    let sc2 = svcs.performTabShortcut("w", modifiers: .command)
    keyCtx.reportCommands?(TabCommandActions())
    let sc3 = !svcs.performTabShortcut("w", modifiers: .command)
    keyCtx.reportCommands?(nil)
    let sc4 = !svcs.performTabShortcut("t", modifiers: .command)
    let (winA, winB, menuSet) = (UUID(), UUID(), SettingsNavigator())
    func makeTabStore(_ id: UUID, settings: SettingsNavigator) -> TabStore {
      let store = TabStore()
      for _ in 0..<2 { _ = store.open(.newTab) }
      store.select(position: 0)
      svcs.tabContext(for: id, settings: settings).reportCommands?(
        TabCommandActions(selectTab: { store.select(position: $0) }, count: store.tabs.count))
      return store
    }
    let storeA = makeTabStore(winA, settings: SettingsNavigator())
    let storeB = makeTabStore(winB, settings: menuSet)
    let (scrA, scrB) = (OffscreenWindow(NSView()), OffscreenWindow(NSView()))
    defer { for scr in [scrA, scrB] { scr.close() } }
    _ = (reg.attach(scrA.window, to: winA), reg.attach(scrB.window, to: winB))
    let dest = MenuDestination()
    let menu = OmnigentCommands(context: {
      NativeViewContext().setting(\.tabCommands, svcs.menuTabCommands(in: dest.window))
    }).menu("Tabs", groups: [.tabs])
    let (initA, targetB) = try (req(storeA.selectedID), req(storeB.tabs.dropFirst().first?.id))
    dest.window = scrB.window
    _ = try (reg.setKey(winA, isKey: true), scrA.choose("Select Tab 2", in: menu))
    let pickedB = storeA.selectedID == initA && storeB.selectedID == targetB
    _ = try (menuSet.open(), scrA.choose("Select Tab 1", in: menu))
    let keptB = storeB.selectedID == targetB
    dest.window = nil
    try scrA.choose("Select Tab 2", in: menu)
    chk(
      nilInSettings, backAfterSettings, nilAfterClose, sc1, sc2, sc3, sc4, pickedB, keptB,
      closedCmd == [first, second], opened == 1, closed == 1, storeA.selectedID == initA)
  }
  @Test func appMenuHierarchyShortcutsAndEditionItems() throws {
    let main = try req(NSApp.mainMenu)
    let expectedMenus =
      ["File", "Edit", "View", "Server", "Browser", "Tab", "Navigate", "Conversation"]
      + (DebugCommands.isEnabled ? ["Debug"] : []) + ["Window", "Help"]
    func collect(_ menu: NSMenu, prefix: String) -> [MenuEntry] {
      menu.items.flatMap { item -> [MenuEntry] in
        let path = prefix + item.title
        if let sub = item.submenu { return collect(sub, prefix: path + " > ") }
        let (key, flags) = (item.keyEquivalent, item.keyEquivalentModifierMask)
        let mod = [
          (NSEvent.ModifierFlags.control, "ctrl+"), (.option, "opt+"), (.shift, "shift+"),
          (.command, "cmd+"),
        ].filter { flags.contains($0.0) }.map(\.1).joined()
        return [MenuEntry(path: path, item: item, shortcut: key.isEmpty ? "" : mod + key)]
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
    ].allSatisfy { path, key in all.first { $0.path.hasPrefix(path) }?.shortcut == key }
    let shared = Dictionary(
      grouping: all.filter { !$0.shortcut.isEmpty && !$0.item.isHidden }, by: \.shortcut
    ).filter { $0.value.count > 1 }.mapValues { $0.map(\.path) }
    let paths = all.map(\.path)
    #if OMNIGENT_CHROMIUM
      let hasUpdates = paths.contains("App > Check for Updates…")
    #else
      let hasUpdates = !paths.contains("App > Check for Updates…")
    #endif
    chk(
      shortcutsOK, main.items.dropFirst().map(\.title) == expectedMenus,
      shared == ["opt+cmd+i": ["Browser > Developer Tools", "Conversation > Toggle Right Panel"]],
      hasUpdates, paths.contains("Debug > Show Core Inspector") == DebugCommands.isEnabled,
      paths.contains("Help > Omnigent Help"), OmnigentMacApp.helpURL?.scheme == "https")
  }
}

@MainActor @Suite(.enabled(if: HostedOffscreen.isAllowed), .serialized) struct AppDeepLinkTests {
  private struct LinkRun {
    let del: OmnigentMacAppDelegate
    let wins: [ServerWindowID]
    let issues: [DesktopIssue]
  }
  @Test func deepLinksHandleKnownForeignDeclinedAndAcceptedServers() async throws {
    func run(
      _ urlText: String, preKnown: String? = nil, alert: NSApplication.ModalResponse? = nil,
      waitsForIssue: Bool = false
    ) async throws -> LinkRun {
      _ = (SystemSideEffects.install(), SystemSideEffects.reset())
      if let alert { SystemSideEffects.answer(alert: alert) }
      let del = OmnigentMacAppDelegate()
      del.services.bind()
      var (wins, issues) = ([] as [ServerWindowID], [] as [DesktopIssue])
      del.desktop.onIssue = { issues.append($0) }
      del.desktop.router.attachWindowOpener { wins.append($0) }
      if let preKnown, let url = URL(string: preKnown) { del.services.recentServers.record(url) }
      del.application(.shared, open: [try reqURL(urlText)])
      if waitsForIssue {
        _ = try await waitUntil({ !issues.isEmpty }, seconds: 2, stepMs: 10)
      } else if alert == nil && preKnown == nil {
        try await Task.sleep(for: .milliseconds(30))
      } else {
        _ = try await waitUntil({ !wins.isEmpty }, seconds: 2, stepMs: 10)
      }
      return LinkRun(del: del, wins: wins, issues: issues)
    }
    let known = try reqURL("https://known.example.com")
    let knownRun = try await run(
      "omnigent://known.example.com/c/conv_abc", preKnown: known.absoluteString)
    defer { knownRun.del.services.recentServers.forget(known) }
    let firstWin = try req(knownRun.wins.first)
    let knownAlerts = SystemSideEffects.record.alertMessages
    let foreignRun = try await run("https://example.com/c/conv_abc")
    let decRun = try await run(
      "omnigent://new.example.com/c/conv_abc", alert: .alertFirstButtonReturn, waitsForIssue: true)
    let decAlerts = SystemSideEffects.record.alertMessages
    let accepted = try reqURL("https://accepted.example.com")
    let accRun = try await run(
      "omnigent://accepted.example.com/c/conv_abc", alert: .alertSecondButtonReturn)
    defer { accRun.del.services.recentServers.forget(accepted) }
    chk(
      firstWin.serverURL == known, knownAlerts.isEmpty,
      knownRun.del.desktop.registry.pendingRoute(for: firstWin.instance)
        == .conversation(sessionID: "conv_abc"), foreignRun.wins.isEmpty,
      foreignRun.issues.count == 1, decAlerts == ["Open this Omnigent link?"], decRun.wins.isEmpty,
      decRun.del.services.recentServers.urls.allSatisfy { $0.host != "new.example.com" },
      accRun.wins.first?.serverURL?.host == "accepted.example.com",
      accRun.del.services.recentServers.urls.contains { $0.host == "accepted.example.com" })
  }
}
