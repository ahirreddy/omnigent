#if os(macOS)
  import AppKit
  import Darwin
  import Foundation
  import ObjectiveC
  import OmnigentPlatform
  import OmnigentViewTesting
  import Testing
  import os

  @testable import OmnigentDesktop

  @MainActor
  struct DesktopFixture {
    let local: LocalServerHarness
    let desktop: DesktopController
    var issues: IssueRecorder

    init(
      capability: LocalServerCapability = .available,
      executables: Set<String> = [LocalServerHarness.cliPath], managedDomains: [String] = []
    ) throws {
      local = try LocalServerHarness(capability: capability, executables: executables)
      let suite = "ai.omnigent.desktop.view-tests.\(UUID().uuidString)"
      guard let defaults = UserDefaults(suiteName: suite) else {
        throw FixtureError(description: "no defaults suite")
      }
      desktop = DesktopController(
        defaults: defaults, managedDomains: managedDomains,
        localServerCapability: capability, localServerDependencies: local.dependencies)
      desktop.localServerPreferences.dataDirectory = local.dataDirectory.path
      issues = IssueRecorder()
      let recorder = issues
      desktop.onIssue = { recorder.issues.append($0) }
    }

    var manager: LocalServerManager { desktop.localServer }

    func startServer() async throws -> URL {
      let url = try loopback(6767)
      local.runner.script(announces(6767))
      local.probe.answer(
        url, .ready(LocalServerManifest(manifestVersion: 1, serverVersion: "0.9.0")))
      await manager.startServer()
      return url
    }

    func cleanUp() { local.cleanUp() }
  }

  @MainActor
  final class IssueRecorder {
    var issues: [DesktopIssue] = []
  }

  // These replace Objective-C methods, so their signatures use its reference types.
  // swiftlint:disable legacy_objc_type
  enum DesktopSideEffects {
    struct State {
      var playedSounds: [String] = []
      var soundsPlay = true
      var terminationReplies: [Bool] = []
      var attentionRequests = 0
    }

    private static let lock = OSAllocatedUnfairLock(initialState: State())

    static var state: State {
      get { lock.withLock { $0 } }
      set { lock.withLock { $0 = newValue } }
    }

    private static let installation: Void = {
      SystemSideEffects.install()
      let play: @convention(c) (NSSound, Selector) -> Bool = { sound, _ in
        let name = MainActor.assumeIsolated { sound.name ?? "" }
        return lock.withLock { current in
          current.playedSounds.append(name)
          return current.soundsPlay
        }
      }
      replace(NSSound.self, "play", with: play)
      let reply: @convention(c) (NSApplication, Selector, Bool) -> Void = { _, _, answer in
        lock.withLock { $0.terminationReplies.append(answer) }
      }
      replace(NSApplication.self, "replyToApplicationShouldTerminate:", with: reply)
      let attention: @convention(c) (NSApplication, Selector, UInt) -> Int = { _, _, _ in
        lock.withLock { $0.attentionRequests += 1 }
        return 0
      }
      replace(NSApplication.self, "requestUserAttention:", with: attention)
    }()

    static func reset() {
      _ = installation
      SystemSideEffects.reset()
      state = State()
    }

    private static func replace<Function>(
      _ owner: AnyClass, _ name: String, with function: Function
    ) {
      guard let method = unsafe class_getInstanceMethod(owner, NSSelectorFromString(name)) else {
        preconditionFailure("DesktopSideEffects: \(owner) has no \(name)")
      }
      unsafe method_setImplementation(method, unsafeBitCast(function, to: IMP.self))
    }
  }
  // swiftlint:enable legacy_objc_type

  @MainActor
  @Suite("Desktop controller", .serialized)
  struct DesktopControllerTests {
    init() { DesktopSideEffects.reset() }

    @Test("offers a window only on user-triggered start when no window is open on that server")
    func serverReadyWindowOffer() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      var asked: [URL] = []
      var opened: [ServerWindowID] = []
      fixture.desktop.confirmOpenLocalServer = { endpoint in
        asked.append(endpoint.url)
        return true
      }
      fixture.desktop.router.confirmUnknownServer = { _ in true }
      fixture.desktop.router.attachWindowOpener { opened.append($0) }
      let server = try loopback(6767)
      fixture.local.runner.script(announces(6767))
      fixture.local.probe.answer(server, .ready(nil))
      await fixture.manager.startServer(trigger: .user)
      await waitUntil(within: .seconds(2)) { !opened.isEmpty }
      #expect(asked == [server] && opened.map(\.serverURL) == [server])
      await fixture.manager.stopOwnedProcesses()

      asked.removeAll()
      fixture.local.runner.script(announces(6767))
      await fixture.manager.startServer(trigger: .launch)
      await Task.yield()
      #expect(asked.isEmpty)
      await fixture.manager.stopOwnedProcesses()

      let endpoint = try #require(LocalServerEndpoint(port: 6767, pid: nil, manifest: nil))
      fixture.desktop.registry.update(
        ServerWindowID.newWindow(serverURL: endpoint.url), isReady: true, viewedSessionID: nil,
        unreadCount: 0)
      await fixture.desktop.offerWindow(on: endpoint)
      #expect(asked.isEmpty)

      var badEndpoint = endpoint
      badEndpoint.url = try url("file:///tmp/server")
      await fixture.desktop.offerWindow(on: badEndpoint)
      guard case .invalidServerURL = fixture.issues.issues.first else {
        Issue.record("expected invalidServerURL, got \(fixture.issues.issues)")
        return
      }
    }

    @Test("wires Dock badge, notification taps, notification preferences, alerts, and capability")
    func controllerWiring() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let window = ServerWindowID.newWindow(serverURL: try url("https://a.test"))
      fixture.desktop.registry.update(window, isReady: true, viewedSessionID: nil, unreadCount: 4)
      #expect(NSApplication.shared.dockTile.badgeLabel == "4")
      fixture.desktop.registry.remove(window.instance)
      #expect(NSApplication.shared.dockTile.badgeLabel == nil)

      var opened: [ServerWindowID] = []
      fixture.desktop.router.confirmUnknownServer = { _ in true }
      fixture.desktop.router.attachWindowOpener { opened.append($0) }
      let server = try url("https://a.test")
      fixture.desktop.notifications.onActivate(
        NotificationActivation(serverURL: server, route: .conversation(sessionID: "s1")))
      await fixture.desktop.router.drainTask?.value
      #expect(opened.map(\.serverURL) == [server])

      fixture.desktop.preferences.notifyTurnEnded = false
      fixture.desktop.preferences.soundName = "Tink"
      #expect(!fixture.desktop.notifications.preferencesProvider().turnEnded)
      #expect(fixture.desktop.notifications.soundNameProvider() == "Tink")

      let endpoint = try #require(LocalServerEndpoint(port: 6767, pid: nil, manifest: nil))
      #expect(await LocalServerReadyAlert.confirm(endpoint))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      #expect(await !LocalServerReadyAlert.confirm(endpoint))
      #expect(await HostModeConfirmation.confirm(serverURL: try url("https://team.test")))

      #expect(LocalServerCapability.detect(environment: [:]) == .available)
      let sandboxed = LocalServerCapability.detect(environment: ["APP_SANDBOX_CONTAINER_ID": "x"])
      #expect(sandboxed == .unavailable(.appSandbox) && !sandboxed.isAvailable)
    }
  }

  @MainActor
  @Suite("App delegate", .serialized)
  struct AppDelegateTests {
    init() { DesktopSideEffects.reset() }

    private final class MinimizedWindow: NSWindow {
      private(set) var restoreRequests = 0
      override var isMiniaturized: Bool { restoreRequests == 0 }
      override func deminiaturize(_ sender: Any?) { restoreRequests += 1 }
    }

    @Test("handles launch, deep links, Dock reopen, and waits to stop owned servers on quit")
    func lifecycleAndQuit() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.localServerPreferences.startOnLaunch = true
      let server = try loopback(6767)
      fixture.local.runner.script(announces(6767))
      fixture.local.probe.answer(server, .ready(nil))
      let delegate = OmnigentDesktopAppDelegate(desktop: fixture.desktop)

      delegate.applicationWillFinishLaunching(Notification(name: .init("launch")))
      guard case .notificationFailed = fixture.issues.issues.first else {
        Issue.record("expected notificationFailed, got \(fixture.issues.issues)")
        return
      }

      delegate.applicationDidFinishLaunching(Notification(name: .init("launch")))
      await waitUntil(within: .seconds(2)) { fixture.manager.server.endpoint != nil }
      #expect(fixture.manager.server.endpoint?.url == server)

      var opened: [ServerWindowID] = []
      fixture.desktop.router.confirmUnknownServer = { _ in true }
      fixture.desktop.router.attachWindowOpener { opened.append($0) }
      delegate.application(
        NSApplication.shared, open: [try url("omnigent://open?server=https://a.test")])
      await fixture.desktop.router.drainTask?.value
      #expect(opened.count == 1)

      #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
      await waitUntil(within: .seconds(2)) { !DesktopSideEffects.state.terminationReplies.isEmpty }
      #expect(DesktopSideEffects.state.terminationReplies == [true])
      #expect(fixture.manager.server.endpoint == nil)
      #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)

      #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
      let older = MinimizedWindow()
      let recent = MinimizedWindow()
      older.isReleasedWhenClosed = false
      recent.isReleasedWhenClosed = false
      defer {
        older.close()
        recent.close()
      }
      for window in [older, recent] {
        let id = ServerWindowID.newWindow(serverURL: nil)
        fixture.desktop.registry.attach(window, to: id.instance)
        fixture.desktop.registry.setKey(id.instance, isKey: true)
      }
      #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
      #expect(recent.restoreRequests == 1 && older.restoreRequests == 0)
      #expect(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
    }
  }

  @MainActor
  final class FakeHotKeys {
    var registered: [HotKeyChord] = []
    var released: [HotKeyChord] = []
    var refuse: SystemHotKeyError?
    var occupied: Set<HotKeyChord> = []
    var actions: [@MainActor () -> Void] = []
    var presses = 0
    var issues: [String] = []

    final class Registration: HotKeyRegistration {
      let release: () -> Void
      init(release: @escaping () -> Void) { self.release = release }
      func unregister() { release() }
    }

    var registrar: HotKeyRegistrar {
      { chord, action throws(SystemHotKeyError) in
        if self.occupied.contains(chord) { throw .inUse(chord.displayText) }
        if let refuse = self.refuse { throw refuse }
        self.registered.append(chord)
        self.actions.append(action)
        return Registration { self.released.append(chord) }
      }
    }
  }

  @Suite("Floating panel hotkey")
  @MainActor
  struct FloatingPanelShortcutTests {
    private func defaults() throws -> UserDefaults {
      let name = "floating-panel-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: name))
      defaults.removePersistentDomain(forName: name)
      return defaults
    }

    @Test("parses chords, registers only while available, and persists custom chords or off")
    func chordsRegistrationAndPersistence() throws {
      #expect(HotKeyChord.newAgentPanelDefault.displayText == "⇧⌘Space")
      #expect(HotKeyChord(keyCode: 49, flags: [.control, .option], characters: " ")?.displayText == "⌃⌥Space")
      #expect(HotKeyChord(keyCode: 40, flags: [.shift], characters: "k") == nil)
      #expect(SystemHotKey.carbonModifiers([.command, .shift]) == 256 | 512)

      let store = try defaults()
      let keys = FakeHotKeys()
      let shortcut = FloatingPanelShortcut(
        defaults: store, reportIssue: { _ in }, register: keys.registrar)
      shortcut.onPress = { keys.presses += 1 }
      #expect(keys.registered.isEmpty)
      shortcut.isAvailable = true
      #expect(keys.registered == [.newAgentPanelDefault])
      keys.actions.first?()
      #expect(keys.presses == 1)

      shortcut.isRecording = true
      #expect(keys.released == [.newAgentPanelDefault])
      let custom = try #require(
        HotKeyChord(keyCode: 49, flags: [.control, .option], characters: " "))
      shortcut.setting = .chord(custom)
      shortcut.isRecording = false
      #expect(keys.registered.last == custom)
      #expect(FloatingPanelShortcut.load(store).setting == .chord(custom))

      shortcut.setting = .off
      #expect(keys.released.last == custom && FloatingPanelShortcut.load(store).setting == .off)
      shortcut.isAvailable = false
      #expect(shortcut.activeChord == nil)
    }

    @Test("probes replacement chords on conflict, reports refusals, and enforces panel hiding rules")
    func conflictsAndPanelBehavior() throws {
      let keys = FakeHotKeys()
      let fallback = HotKeyChord(
        keyCode: 49, modifiers: [.control, .option, .shift], keyName: "Space")
      keys.occupied = [.newAgentPanelDefault, fallback]
      let shortcut = FloatingPanelShortcut(
        defaults: try defaults(), reportIssue: { keys.issues.append("\($0)") },
        register: keys.registrar)
      shortcut.isAvailable = true
      #expect(shortcut.problem == "Another app already uses ⇧⌘Space." && keys.issues.count == 1)
      let next = try #require(shortcut.suggestion)
      #expect(next.keyName == "K" && keys.released == [next] && shortcut.activeChord == nil)
      shortcut.setting = .chord(next)
      #expect(shortcut.activeChord == next && shortcut.suggestion == nil && shortcut.problem == nil)

      let origin = FloatingPanelController.origin(
        size: CGSize(width: 680, height: 200), in: CGRect(x: 0, y: 0, width: 1440, height: 900))
      #expect(origin == CGPoint(x: 380, y: 520))
      let panel = NSPanel()
      #expect(!FloatingPanelController.hidesFor(panel, panel: panel))
      #expect(FloatingPanelController.hidesFor(NSWindow(), panel: panel))
      #expect(!FloatingPanelController.hidesFor(NSOpenPanel(), panel: panel))
      #expect(FloatingPanelController.isBareEscape(keyCode: 53, modifiers: []))
      #expect(!FloatingPanelController.isBareEscape(keyCode: 53, modifiers: .command))
    }
  }

  @MainActor
  @Suite("Desktop shell edges", .serialized)
  struct DesktopShellEdgeTests {
    init() { DesktopSideEffects.reset() }

    @Test("cancelling a queued window request opens nothing and reconnect monitor emits wake")
    func cancelledRequestAndReconnectMonitor() async throws {
      var issues: [DesktopIssue] = []
      let router = DesktopRouter(
        registry: ServerWindowRegistry(reportIssue: { _ in }),
        reportIssue: { issues.append($0) })
      router.windowRequestDelay = .seconds(600)
      var requests = 0
      router.requestWindow = { requests += 1 }
      router.open(.home, onServer: try url("https://a.test"))
      let request = try #require(router.windowRequest)
      request.cancel()
      await request.value
      #expect(requests == 0 && issues.count == 1)

      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let monitor = fixture.desktop.makeReconnectMonitor()
      var triggers = monitor.triggers.makeAsyncIterator()
      NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
      #expect(await triggers.next() != nil)
    }

    @Test("probes reject non-HTTP file URLs and Find seeds only single-line non-field selections")
    func nonHTTPProbeAndFindSeed() async throws {
      let folder = FileManager.default.temporaryDirectory
        .appending(path: "probe-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(
        at: folder.appending(path: "v1"), withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      try Data("{}".utf8).write(to: folder.appending(path: "health"))
      let probe = URLSessionLocalServerProbe()
      guard case .notReady(let reason) = await probe.probe(folder) else {
        Issue.record("expected not ready")
        return
      }
      #expect(reason.contains("did not return an HTTP response"))
      #expect(await probe.signInProbe(folder, bearer: nil) == .unreachable)

      let view = NSTextView()
      view.string = "  first needle  \nsecond line"
      #expect(!FindMenu.seedsFind(from: view))
      view.setSelectedRange(NSRange(location: 0, length: 16))
      #expect(FindMenu.seedsFind(from: view) && FindMenu.selection(from: view) == "first needle")
      view.setSelectedRange(NSRange(location: 0, length: 20))
      #expect(!FindMenu.seedsFind(from: view))
      view.string = "needle"
      view.selectAll(nil)
      view.isFieldEditor = true
      #expect(!FindMenu.seedsFind(from: view) && !FindMenu.seedsFind(from: nil))
    }
  }
#endif
