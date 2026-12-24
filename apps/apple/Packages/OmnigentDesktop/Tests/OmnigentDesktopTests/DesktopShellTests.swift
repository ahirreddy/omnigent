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
  final class DesktopFixture {
    let local: LocalServerHarness
    let desktop: DesktopController
    var issues: [DesktopIssue] = []
    init(capability: LocalServerCapability = .available) throws {
      local = try LocalServerHarness(capability: capability)
      desktop = DesktopController(
        defaults: try freshDefaults("ai.omnigent.desktop.view-tests"), managedDomains: [],
        localServerCapability: capability, localServerDependencies: local.dependencies)
      desktop.localServerPreferences.dataDirectory = local.dataDirectory.path
      desktop.onIssue = { [weak self] in self?.issues.append($0) }
    }
    var manager: LocalServerManager { desktop.localServer }
  }

  enum DesktopSideEffects {
    struct State {
      var playedSounds: [String] = []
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
        lock.withLock { $0.playedSounds.append(name) }
        return true
      }
      let reply: @convention(c) (NSApplication, Selector, Bool) -> Void = { _, _, ans in
        lock.withLock { $0.terminationReplies.append(ans) }
      }
      let attn: @convention(c) (NSApplication, Selector, UInt) -> Int = { _, _, _ in
        lock.withLock { $0.attentionRequests += 1 }
        return 0
      }
      replace(NSSound.self, "play", with: play)
      replace(NSApplication.self, "replyToApplicationShouldTerminate:", with: reply)
      replace(NSApplication.self, "requestUserAttention:", with: attn)
    }()
    static func reset() {
      _ = installation
      SystemSideEffects.reset()
      state = State()
    }
    private static func replace<Impl>(_ owner: AnyClass, _ name: String, with impl: Impl) {
      guard let method = unsafe class_getInstanceMethod(owner, NSSelectorFromString(name)) else {
        preconditionFailure("DesktopSideEffects: \(owner) has no \(name)")
      }
      unsafe method_setImplementation(method, unsafeBitCast(impl, to: IMP.self))
    }
  }

  @MainActor
  private final class FakeHotKeys {
    var released: [HotKeyChord] = []
    var occupied: Set<HotKeyChord> = []
    var actions: [@MainActor () -> Void] = []
    final class Reg: HotKeyRegistration {
      let release: () -> Void
      init(_ release: @escaping () -> Void) { self.release = release }
      func unregister() { release() }
    }
    var registrar: HotKeyRegistrar {
      { chord, action throws(SystemHotKeyError) in
        if self.occupied.contains(chord) { throw .inUse(chord.displayText) }
        self.actions.append(action)
        return Reg { self.released.append(chord) }
      }
    }
  }

  @MainActor @Suite(.serialized) struct DesktopShellTests {
    init() { DesktopSideEffects.reset() }
    private final class MinimizedWindow: NSWindow {
      var restoreRequests = 0
      override var isMiniaturized: Bool { restoreRequests == 0 }
      override func deminiaturize(_ sender: Any?) { restoreRequests += 1 }
    }

    @Test func controllerAndWiring() async throws {
      let fix = try DesktopFixture()
      let app = NSApplication.shared
      var asked: [URL] = []
      var opened: [ServerWindowID] = []
      fix.desktop.confirmOpenLocalServer = {
        asked.append($0.url)
        return true
      }
      fix.desktop.router.confirmUnknownServer = { _ in true }
      fix.desktop.router.attachWindowOpener { opened.append($0) }
      let srv = try await fix.local.startReady(port: 6767, trigger: .user)
      await waitUntil(within: .seconds(2)) { !opened.isEmpty }
      let offeredUser = asked == [srv] && opened.map(\.serverURL) == [srv]
      await fix.manager.stopOwnedProcesses()
      asked.removeAll()
      fix.local.runner.script(announces(6767))
      await fix.manager.startServer(trigger: .launch)
      await Task.yield()
      await fix.manager.stopOwnedProcesses()
      var bad = try #require(LocalServerEndpoint(port: 6767, pid: nil, manifest: nil))
      bad.url = try url("file:///tmp/server")
      await fix.desktop.offerWindow(on: bad)
      let badURL = if case .invalidServerURL = fix.issues.first { true } else { false }
      #expect(offeredUser && asked.isEmpty && badURL)
      let tgt = try url("https://a.test")
      let win = ServerWindowID.newWindow(serverURL: tgt)
      fix.desktop.registry.update(win, isReady: true, viewedSessionID: nil, unreadCount: 4)
      let badge = app.dockTile.badgeLabel
      fix.desktop.registry.remove(win.instance)
      opened.removeAll()
      fix.desktop.notifications.onActivate(
        .init(serverURL: tgt, route: .conversation(sessionID: "s1")))
      await fix.desktop.router.drainTask?.value
      (fix.desktop.preferences.notifyTurnEnded, fix.desktop.preferences.soundName) = (false, "Tink")
      #expect(badge == "4" && app.dockTile.badgeLabel == nil && opened.map(\.serverURL) == [tgt])
      #expect(!fix.desktop.notifications.preferencesProvider().turnEnded)
      #expect(fix.desktop.notifications.soundNameProvider() == "Tink")
      let end = try #require(LocalServerEndpoint(port: 6767, pid: nil, manifest: nil))
      let newOrig = try ServerOrigin(url: try url("https://new.test"))
      let firstBtn =
        await LocalServerReadyAlert.confirm(end) && !DeepLinkConsentAlert.confirm(newOrig)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      let secondBtn =
        await !LocalServerReadyAlert.confirm(end) && DeepLinkConsentAlert.confirm(newOrig)
      let hostOK = await HostModeConfirmation.confirm(serverURL: try url("https://team.test"))
      let sbox = LocalServerCapability.detect(environment: ["APP_SANDBOX_CONTAINER_ID": "x"])
      #expect(firstBtn && secondBtn && hostOK && sbox == .unavailable(.appSandbox))
      #expect(LocalServerCapability.detect(environment: [:]) == .available && !sbox.isAvailable)
    }

    @Test func appDelegateLifecycle() async throws {
      let fix = try DesktopFixture()
      let app = NSApplication.shared
      fix.desktop.localServerPreferences.startOnLaunch = true
      fix.local.runner.script(announces(6767))
      fix.local.probe.answer(try loopback(6767), .ready(nil))
      let del = OmnigentDesktopAppDelegate(desktop: fix.desktop)
      let note = Notification(name: .init("launch"))
      del.applicationWillFinishLaunching(note)
      let noteErr = if case .notificationFailed = fix.issues.first { true } else { false }
      del.applicationDidFinishLaunching(note)
      await waitUntil(within: .seconds(2)) { fix.manager.server.endpoint != nil }
      var opened: [ServerWindowID] = []
      fix.desktop.router.confirmUnknownServer = { _ in true }
      fix.desktop.router.attachWindowOpener { opened.append($0) }
      del.application(app, open: [try url("omnigent://open?server=https://a.test")])
      await fix.desktop.router.drainTask?.value
      let term1 = del.applicationShouldTerminate(app)
      await waitUntil(within: .seconds(2)) { !DesktopSideEffects.state.terminationReplies.isEmpty }
      #expect(noteErr && opened.count == 1 && term1 == .terminateLater)
      #expect(DesktopSideEffects.state.terminationReplies == [true])
      #expect(fix.manager.server.endpoint == nil)
      #expect(del.applicationShouldTerminate(app) == .terminateNow)
      let win = MinimizedWindow()
      win.isReleasedWhenClosed = false
      defer { win.close() }
      let id = ServerWindowID.newWindow(serverURL: nil)
      fix.desktop.registry.attach(win, to: id.instance)
      fix.desktop.registry.setKey(id.instance, isKey: true)
      #expect(!del.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
      #expect(
        win.restoreRequests == 1
          && del.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
    }

    @Test func hotKeysPanelAndFind() throws {
      let custom = try #require(
        HotKeyChord(keyCode: 49, flags: [.control, .option], characters: " "))
      #expect(HotKeyChord.newAgentPanelDefault.displayText == "⇧⌘Space")
      #expect(custom.displayText == "⌃⌥Space")
      #expect(HotKeyChord(keyCode: 40, flags: [.shift], characters: "k") == nil)
      let store = try freshDefaults("floating-panel")
      let keys = FakeHotKeys()
      var presses = 0
      let cut = FloatingPanelShortcut(
        defaults: store, reportIssue: { _ in }, register: keys.registrar)
      (cut.onPress, cut.isAvailable) = ({ presses += 1 }, true)
      keys.actions.first?()
      cut.setting = .chord(custom)
      let savedCustom = FloatingPanelShortcut.load(store).setting
      (cut.setting, cut.isAvailable) = (.off, false)
      #expect(presses == 1 && keys.released == [.newAgentPanelDefault, custom])
      #expect(savedCustom == .chord(custom) && FloatingPanelShortcut.load(store).setting == .off)
      #expect(cut.activeChord == nil)
      let cKeys = FakeHotKeys()
      cKeys.occupied = [
        .newAgentPanelDefault,
        HotKeyChord(keyCode: 49, modifiers: [.control, .option, .shift], keyName: "Space"),
      ]
      var cIssues = 0
      let conflict = FloatingPanelShortcut(
        defaults: try freshDefaults("floating-panel"), reportIssue: { _ in cIssues += 1 },
        register: cKeys.registrar)
      conflict.isAvailable = true
      let next = try #require(conflict.suggestion)
      let prob = conflict.problem
      conflict.setting = .chord(next)
      #expect(prob == "Another app already uses ⇧⌘Space." && cIssues == 1 && next.keyName == "K")
      #expect(conflict.activeChord == next && conflict.problem == nil)
      typealias Panel = FloatingPanelController
      let pnl = NSPanel()
      let orig = Panel.origin(
        size: CGSize(width: 680, height: 200), in: CGRect(x: 0, y: 0, width: 1440, height: 900))
      #expect(orig == CGPoint(x: 380, y: 520) && !Panel.hidesFor(pnl, panel: pnl))
      #expect(Panel.hidesFor(NSWindow(), panel: pnl) && !Panel.hidesFor(NSOpenPanel(), panel: pnl))
      #expect(Panel.isBareEscape(keyCode: 53, modifiers: []))
      #expect(!Panel.isBareEscape(keyCode: 53, modifiers: .command))
      let view = NSTextView()
      view.string = "  first needle  \nsecond line"
      let emptySeed = FindMenu.seedsFind(from: view)
      view.setSelectedRange(NSRange(location: 0, length: 16))
      let okSeed =
        FindMenu.seedsFind(from: view) && FindMenu.selection(from: view) == "first needle"
      view.setSelectedRange(NSRange(location: 0, length: 20))
      let multiSeed = FindMenu.seedsFind(from: view)
      view.isFieldEditor = true
      view.setSelectedRange(NSRange(location: 0, length: 5))
      #expect(!emptySeed && okSeed && !multiSeed && !FindMenu.seedsFind(from: view))
      #expect(!FindMenu.seedsFind(from: nil))
    }
  }
#endif
