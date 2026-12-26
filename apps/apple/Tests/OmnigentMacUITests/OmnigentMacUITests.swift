import AppKit
import Foundation
import Network
import XCTest

@MainActor struct MacAppSession {
  let app: XCUIApplication
  let test: XCTestCase
  let server: String
  nonisolated static var env: [String: String] { ProcessInfo.processInfo.environment }
  nonisolated static let noLocalServerArguments = [
    "-desktop.localServer.cliPath", "/var/empty/no-omnigent-cli-in-ui-tests",
    "-desktop.localServer.dataDirectory", "/var/empty/no-omnigent-data-in-ui-tests",
  ]
  nonisolated static let freshArgs =
    [
      "-ApplePersistenceIgnoreState", "YES", "-OmnigentNoNotificationPrompt", "YES",
      "-omnigent:default-workspace-panel", "collapsed", "-omnigent:sidebar-view", "<7b7d>",
      "-NSWindow Frame OmnigentServerWindow", "0 0 1440 900 0 0 1440 900 ",
    ] + noLocalServerArguments
  nonisolated static var hostHasTmux: Bool {
    ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].contains(
      where: FileManager.default.isExecutableFile(atPath:))
  }
  nonisolated static func scratchDir() -> URL {
    FileManager.default.temporaryDirectory.appending(
      path: "omnigent-mac-uitest-\(UUID())", directoryHint: .isDirectory)
  }
  nonisolated static func defaultServer() -> String {
    env["OMNIGENT_E2E_SERVER_URL"] ?? "http://127.0.0.1:6767"
  }
  nonisolated static func seeded(_ key: String) throws -> String {
    guard let val = env[key], !val.isEmpty else {
      throw XCTSkip("Pass TEST_RUNNER_\(key).")
    }
    return val
  }
  nonisolated static func sessionLink(server: String, sessionID: String) -> URL? {
    guard let url = URL(string: server), let host = url.host() else { return nil }
    return URL(string: "omnigent://\(host)\(url.port.map { ":\($0)" } ?? "")/c/\(sessionID)")
  }
  static func launch(
    _ test: XCTestCase, server: String? = nil, tabs: URL = scratchDir(), args: [String] = []
  ) -> MacAppSession {
    let target = server ?? defaultServer()
    let app = XCUIApplication()
    app.launchArguments =
      ["-desktop.defaultServerURL", target, "-OmnigentTabsDirectory", tabs.path] + freshArgs + args
    _ = (app.launch(), XCTAssertTrue(app.windows.firstMatch.appears(30), "no window"))
    MacNotificationPrompts.decline(waiting: 3)
    MacNotificationPrompts.declineLocalNetwork(waiting: 0)
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6)).hover()
    return MacAppSession(app: app, test: test, server: target)
  }
  func elem(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
  func elems(prefix: String) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", prefix))
  }
  func tabs(_ kind: String) -> XCUIElementQuery { elems(prefix: "tab-\(kind)-") }
  var composer: XCUIElement { elem("composer-input") }
  var composerText: String { composer.value as? String ?? "" }
  func text(_ needle: String) -> XCUIElement {
    let types: [XCUIElement.ElementType] = [.staticText, .textView, .textField, .searchField]
    return app.descendants(matching: .any).matching(
      NSPredicate(
        format: "label CONTAINS %@ OR (elementType IN %@ AND value CONTAINS %@)",
        argumentArray: [needle, types.map(\.rawValue), needle])
    ).firstMatch
  }
  func waitUntil(timeout: TimeInterval = 10, _ cond: () -> Bool) -> Bool {
    pollUI(until: timeout, step: 0.2, cond)
  }
  func key(_ key: String, _ flags: XCUIElement.KeyModifierFlags = []) {
    app.typeKey(key, modifierFlags: flags)
  }
  func key(_ key: XCUIKeyboardKey, _ flags: XCUIElement.KeyModifierFlags = []) {
    app.typeKey(key, modifierFlags: flags)
  }
  func click(_ element: XCUIElement, _ name: String = "", timeout: TimeInterval = 10) {
    _ = (XCTAssertTrue(element.appears(timeout), "\(name) missing"), element.click())
  }
  func click(id: String, timeout: TimeInterval = 10) { click(elem(id), id, timeout: timeout) }
  private func openTranscript(_ sid: String, timeout: TimeInterval, trigger: () -> Void) {
    let view = elem("transcript-\(sid)")
    for _ in 0..<3 where !view.exists {
      trigger()
      _ = view.appears(timeout)
    }
    XCTAssertTrue(view.exists, "\(sid) did not open\n\(app.debugDescription)")
    assertRunning("after opening \(sid)")
  }
  func open(_ sid: String) {
    let link = Self.sessionLink(server: server, sessionID: sid)
    openTranscript(sid, timeout: 20) { if let link { deliver(link) } }
    MacNotificationPrompts.decline(waiting: 0)
  }
  private func deliver(_ link: URL) {
    let dir = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
    guard
      let bundle = NSWorkspace.shared.runningApplications.first(where: {
        $0 != .current && $0.bundleURL?.deletingLastPathComponent().resolvingSymlinksInPath() == dir
      })?.bundleURL
    else {
      XCTFail("app under test not running")
      return
    }
    let done = test.expectation(description: "link")
    NSWorkspace.shared.open([link], withApplicationAt: bundle, configuration: .init()) { _, err in
      if let err { XCTFail("open \(link): \(err)") }
      done.fulfill()
    }
    test.wait(for: [done], timeout: 30)
  }
  func assertRunning(_ step: String) {
    XCTAssertEqual(app.state, .runningForeground, "not running \(step)")
  }
  func shot(_ name: String) {
    let att = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
    (att.name, att.lifetime) = (name, .keepAlways)
    test.add(att)
  }
  func focusComposer() {
    _ = waitUntil(timeout: 5) { composer.exists && composer.isEnabled }
    click(composer, "composer")
  }
  func run(_ steps: MacStep...) { for step in steps { step.apply(self) } }
}

@MainActor struct MacStep {
  let apply: @MainActor (MacAppSession) -> Void
  static func open(_ sid: String) -> Self { Self { $0.open(sid) } }
  static func key(_ chr: String, _ mods: XCUIElement.KeyModifierFlags = []) -> Self {
    Self { $0.key(chr, mods) }
  }
  static func type(_ text: String) -> Self { Self { $0.app.typeText(text) } }
  static func tap(_ id: String, _ wait: TimeInterval = 10) -> Self {
    Self { $0.click(id: id, timeout: wait) }
  }
  static func clk(_ elem: XCUIElement, _ name: String = "", _ wait: TimeInterval = 10) -> Self {
    Self { $0.click(elem, name, timeout: wait) }
  }
  static func see(_ id: String, _ sec: TimeInterval = 10) -> Self {
    Self { XCTAssertTrue($0.elem(id).appears(sec), id) }
  }
  static func off(_ id: String, _ sec: TimeInterval = 10) -> Self {
    Self { XCTAssertTrue($0.elem(id).disappears(sec), id) }
  }
  static func txt(_ needle: String, _ sec: TimeInterval = 10) -> Self {
    Self { XCTAssertTrue($0.text(needle).appears(sec), needle) }
  }
  static func shot(_ name: String) -> Self { Self { $0.shot(name) } }
  static func exp(_ cond: @autoclosure @escaping @MainActor () -> Bool, _ msg: String = "") -> Self
  { Self { _ in XCTAssertTrue(cond(), msg) } }
  static func act(_ body: @escaping @MainActor (MacAppSession) -> Void) -> Self {
    Self(apply: body)
  }
}

@MainActor private func pollUI(
  until timeout: TimeInterval, step: TimeInterval = 0.1, _ condition: () -> Bool
) -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while !condition() && Date() < deadline {
    RunLoop.current.run(until: Date().addingTimeInterval(step))
  }
  return condition()
}

@MainActor enum MacNotificationPrompts {
  private static var quietLaunches = 0
  static func decline(waiting seconds: TimeInterval) {
    let center = XCUIApplication(bundleIdentifier: "com.apple.notificationcenterui")
    let prompts = center.groups.matching(
      NSPredicate(format: "label CONTAINS 'Notifications may include'"))
    let mid = CGVector(dx: 0.5, dy: 0.5)
    var declined = 0
    while declined < 6,
      prompts.firstMatch.appears(declined == 0 ? (quietLaunches >= 2 ? 0 : seconds) : 2)
    {
      let label = prompts.firstMatch.label
      prompts.firstMatch.coordinate(withNormalizedOffset: mid).hover()
      let opts = center.descendants(matching: .any).matching(
        NSPredicate(format: "title == 'Options' OR label == 'Options'")
      ).firstMatch
      let deny = center.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Don'")).firstMatch
      for (target, desc) in [(opts, "Options"), (deny, "Don't Allow")] {
        XCTAssertTrue(target.appears(5), "no \(desc) on \(label)")
        target.coordinate(withNormalizedOffset: mid).click()
      }
      let gone = center.groups.matching(NSPredicate(format: "label == %@", label)).firstMatch
      XCTAssertTrue(gone.disappears(5), "banner \(label) stayed")
      if gone.exists { return }
      declined += 1
    }
    if seconds > 0 { quietLaunches = declined == 0 ? quietLaunches + 1 : 0 }
  }
  static func declineLocalNetwork(waiting seconds: TimeInterval) {
    let sys = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter")
    let prompt = sys.staticTexts.matching(NSPredicate(format: "value CONTAINS 'local networks'"))
      .firstMatch
    guard prompt.appears(seconds) else { return }
    let deny = sys.dialogs.buttons.matching(NSPredicate(format: "title BEGINSWITH 'Don'"))
      .firstMatch
    _ = (XCTAssertTrue(deny.exists, "no Don't Allow"), deny.click())
    XCTAssertTrue(prompt.disappears(), "local network prompt stayed")
  }
}

extension XCUIElement {
  @MainActor func appears(_ timeout: TimeInterval = 10) -> Bool {
    pollUI(until: timeout) { exists }
  }
  @MainActor func disappears(_ timeout: TimeInterval = 10) -> Bool {
    pollUI(until: timeout) { !exists }
  }
}

final class OmnigentMacUITests: XCTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }
  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }
  @MainActor func testLaunchShowsConnectForm() {
    let app = XCUIApplication()
    app.launchArguments =
      ["-desktop.defaultServerURL", "", "-ApplePersistenceIgnoreState", "YES"]
      + MacAppSession.noLocalServerArguments
    app.launch()
    defer { app.terminate() }
    XCTAssertTrue(
      app.windows.firstMatch.appears() && app.buttons["auth.connect"].appears()
        && app.textFields["auth.server-url"].exists)
  }
}

final class MacLiveServerUITests: XCTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }
  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }
  #if OMNIGENT_CHROMIUM
    @MainActor func testBrowserTabLoadsAPage() throws {
      let session = try MacAppSession.seeded("OMNIGENT_UITEST_SESSION")
      let title = "Omnigent UI check \(UUID().uuidString.prefix(8))"
      let folder = MacAppSession.scratchDir()
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let url = folder.appending(path: "index.html")
      try "<!doctype html><title>\(title)</title><h1>\(title)</h1>".write(
        to: url, atomically: true, encoding: .utf8)
      let mac = MacAppSession.launch(self)
      defer { mac.app.terminate() }
      let (omnibox, address) = (mac.elem("browser.omnibox"), url.absoluteString)
      mac.run(
        .open(session), .key("b", [.command, .option]),
        .exp(mac.tabs("browser").firstMatch.appears(20)), .clk(omnibox, "address field", 20),
        .act { sess in
          for _ in 0..<3 {
            _ = (sess.key("a", .command), sess.app.typeText(address))
            if sess.waitUntil(timeout: 2, { omnibox.value as? String == address }) { break }
          }
        }, .type("\r"), .txt(title, 30), .act { $0.assertRunning("after loading page") },
        .shot("browser-page"))
    }
  #endif
  @MainActor func testTerminalTabAndPerSessionTabs() throws {
    let session = try MacAppSession.seeded("OMNIGENT_UITEST_SESSION")
    let other = try MacAppSession.seeded("OMNIGENT_LONG_SESSION")
    let mac = MacAppSession.launch(self)
    defer { mac.app.terminate() }
    mac.open(session)
    if MacAppSession.hostHasTmux {
      let marker = URL(
        filePath: try MacAppSession.seeded("OMNIGENT_UITEST_WORKSPACE"), directoryHint: .isDirectory
      ).appending(path: "terminal-check-\(UUID()).txt")
      defer { try? FileManager.default.removeItem(at: marker) }
      let cmd = mac.app.menuBars.menuItems["New Shell"]
      let (surface, ownTerminal) = (mac.elem("terminal-tab"), mac.elem("session-terminal"))
      mac.run(
        .act { _ = $0.waitUntil(timeout: 5) { cmd.exists && cmd.isEnabled } },
        .key("t", [.command, .option]),
        .exp(
          mac.tabs("terminal").firstMatch.appears(30) && surface.appears(30)
            && mac.waitUntil(timeout: 30) {
              !mac.text("Attaching").exists && !mac.text("Connecting").exists
            }), .act { _ in surface.click() }, .type("echo terminal-ok > '\(marker.path)'\r"),
        .exp(mac.waitUntil(timeout: 30) { FileManager.default.fileExists(atPath: marker.path) }))
      XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "terminal-ok\n")
      mac.run(
        .key("`", .control), .see("transcript-\(session)"), .key("`", .control),
        .exp(
          mac.waitUntil(timeout: 30) {
            ownTerminal.exists || (surface.exists && surface.isHittable)
          }), .key("`", .control),
        .exp(
          mac.waitUntil(timeout: 10) {
            !ownTerminal.exists && !(surface.exists && surface.isHittable)
              && mac.elem("transcript-\(session)").exists
          }))
    }
    #if OMNIGENT_CHROMIUM
      mac.run(.key("b", [.command, .option]), .exp(mac.tabs("browser").firstMatch.appears(20)))
    #endif
    let tabCount = { mac.tabs("terminal").count + mac.tabs("browser").count }
    let ownTabs = tabCount()
    try XCTSkipIf(ownTabs == 0, "Neither browser nor terminal available.")
    for (target, want) in [(other, 0), (session, ownTabs)] {
      mac.run(.open(target), .exp(mac.waitUntil { tabCount() == want }))
    }
  }
  @MainActor func testAtMentions() throws {
    let mac = MacAppSession.launch(self)
    defer { mac.app.terminate() }
    mac.open(try MacAppSession.seeded("OMNIGENT_UITEST_SESSION"))
    let clearDraft: MacStep = .act { sess in
      let remove = sess.app.buttons["Remove src/model/"]
      if remove.exists { remove.click() }
      _ = (sess.focusComposer(), sess.key("a", .command), sess.key(.delete))
    }
    mac.run(
      clearDraft, .type("@"),
      .see("composer-completions", 20), .tap("composer-completion-@src/", 20),
      .tap("composer-completion-attach-@src/model/", 20), .see("composer-mention-src/model/"),
      clearDraft, .off("composer-mention-src/model/"), .exp(mac.composerText.isEmpty))
  }
  @MainActor func testReconnectWarningsClearAndReconnectedShows() throws {
    let session = try MacAppSession.seeded("OMNIGENT_UITEST_SESSION")
    let proxy = try MacFlowProxy(to: MacAppSession.defaultServer())
    try proxy.start()
    addTeardownBlock { proxy.stop() }
    let mac = MacAppSession.launch(self, server: proxy.server)
    defer { mac.app.terminate() }
    mac.run(
      .open(session), .exp(!mac.elem("connection.reconnected").appears(3)),
      .act { _ in proxy.stop() }, .see("connection.reconnecting", 20),
      .shot("reconnect-disconnected"))
    try proxy.start()
    mac.run(
      .see("connection.reconnected", 20), .shot("reconnect-reconnected"),
      .off("connection.reconnected"), .exp(mac.elem("transcript-\(session)").exists))
    for warning in [
      "connection.reconnecting", "connection.unreachable", "connection.issue",
      "composer-connection", "session-list-error", "sidebar-offline",
    ] { XCTAssertTrue(mac.elem(warning).disappears(), warning) }
  }
}

final class MacFlowProxy: @unchecked Sendable {
  struct ProxyError: Error { let message: String }
  private let queue = DispatchQueue(label: "ai.omnigent.uitest.proxy")
  private let target: NWEndpoint
  private var listener: NWListener?
  private var relays: [(NWConnection, NWConnection)] = []
  private var port: NWEndpoint.Port = .any
  init(to server: String) throws {
    guard let url = URL(string: server), let host = url.host(), let raw = url.port,
      let targetPort = NWEndpoint.Port(rawValue: UInt16(raw))
    else { throw ProxyError(message: "bad server \(server)") }
    target = .hostPort(host: NWEndpoint.Host(host), port: targetPort)
  }
  var server: String { "http://127.0.0.1:\(queue.sync { port.rawValue })" }
  func start() throws {
    let params = NWParameters.tcp
    (params.allowLocalEndpointReuse, params.requiredInterfaceType) = (true, .loopback)
    params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: queue.sync { port })
    let (listener, done) = try (NWListener(using: params), DispatchSemaphore(value: 0))
    final class StartState: @unchecked Sendable {
      var failure: String?
      var finished = false
    }
    let stateBox = StartState()
    listener.stateUpdateHandler = { state in
      guard !stateBox.finished else { return }
      switch state {
      case .ready: (stateBox.finished, _) = (true, done.signal())
      case .failed(let err): (stateBox.finished, stateBox.failure, _) = (true, "\(err)", done.signal())
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] inbound in
      guard let self else { return }
      let outbound = NWConnection(to: target, using: .tcp)
      relays.append((inbound, outbound))
      for conn in [inbound, outbound] { conn.start(queue: queue) }
      _ = (Self.pipe(from: inbound, to: outbound), Self.pipe(from: outbound, to: inbound))
    }
    listener.start(queue: queue)
    let timedOut = done.wait(timeout: .now() + 10) != .success
    let failure = queue.sync { stateBox.failure ?? (timedOut ? "timeout" : nil) }
    if let failure {
      listener.cancel()
      throw ProxyError(message: failure)
    }
    queue.sync {
      self.listener = listener
      if let bound = listener.port { port = bound }
    }
  }
  func stop() {
    queue.sync {
      listener?.cancel()
      listener = nil
      for (inbound, outbound) in relays { _ = (inbound.cancel(), outbound.cancel()) }
      relays.removeAll()
    }
  }
  private static func pipe(from src: NWConnection, to sink: NWConnection) {
    src.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, ended, err in
      guard let data, !data.isEmpty else {
        if ended || err != nil { for conn in [src, sink] { conn.cancel() } }
        return
      }
      sink.send(
        content: data,
        completion: .contentProcessed { sendErr in
          if sendErr != nil || ended || err != nil {
            for conn in [src, sink] { conn.cancel() }
          } else {
            pipe(from: src, to: sink)
          }
        })
    }
  }
}
