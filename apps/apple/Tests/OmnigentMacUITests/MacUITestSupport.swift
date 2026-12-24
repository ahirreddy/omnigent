import AppKit
import XCTest

/// Shared steps of the Mac UI tests on the offline demo server (`-OmnigentDemo`) or a live local
/// server (`TEST_RUNNER_OMNIGENT_E2E_SERVER_URL`, default http://127.0.0.1:6767) and its seeded
/// sessions (`TEST_RUNNER_OMNIGENT_UITEST_SESSION`, `TEST_RUNNER_OMNIGENT_LONG_SESSION`).
@MainActor
struct MacLiveUITestSupport {
  let test: XCTestCase
  let server: String

  init(_ test: XCTestCase) {
    self.init(test, server: Self.environment["OMNIGENT_E2E_SERVER_URL"] ?? "http://127.0.0.1:6767")
  }

  init(_ test: XCTestCase, server: String) {
    self.test = test
    self.server = server
  }

  nonisolated static var environment: [String: String] { ProcessInfo.processInfo.environment }

  func fixtureSession() throws -> String {
    try seeded("OMNIGENT_UITEST_SESSION", "Seed with Tools/seed-ui-test-fixtures.py")
  }

  func fixtureWorkspace() throws -> URL {
    URL(
      filePath: try seeded("OMNIGENT_UITEST_WORKSPACE", "Seed with Tools/seed-ui-test-fixtures.py"),
      directoryHint: .isDirectory)
  }

  func longSession() throws -> String {
    try seeded("OMNIGENT_LONG_SESSION", "Seed with Tools/seed-large-fixtures.py")
  }

  nonisolated static let windowFrameArguments = [
    "-NSWindow Frame OmnigentServerWindow", "0 0 1440 900 0 0 1440 900 ",
  ]

  nonisolated static var hostHasTmux: Bool {
    ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"].contains {
      FileManager.default.isExecutableFile(atPath: $0)
    }
  }

  func requireTerminals() throws {
    try XCTSkipUnless(
      Self.hostHasTmux,
      "Terminals need tmux 3.3 or newer on the session's host; install it (brew install tmux).")
  }

  private func seeded(_ key: String, _ how: String) throws -> String {
    guard let value = Self.environment[key], !value.isEmpty else {
      throw XCTSkip("\(how); pass TEST_RUNNER_\(key).")
    }
    return value
  }

  func launch(arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments =
      ["-desktop.defaultServerURL", server, "-OmnigentTabsDirectory", Self.scratchDirectory().path]
      + Self.freshStateArguments + arguments
    app.launch()
    XCTAssertTrue(app.windows.firstMatch.appears(within: 30), "no window")
    declineSystemPrompts()
    parkPointer(in: app)
    return app
  }

  func launchDemo(tabs: URL = Self.scratchDirectory(), arguments: [String] = [])
    -> XCUIApplication
  {
    let app = XCUIApplication()
    app.launchArguments =
      [
        "-OmnigentDemo", "YES", "-desktop.defaultServerURL", "http://127.0.0.1:6767",
        "-OmnigentTabsDirectory", tabs.path,
      ] + Self.freshStateArguments + arguments
    app.launch()
    XCTAssertTrue(app.windows.firstMatch.appears(within: 30), "no window")
    declineSystemPrompts()
    parkPointer(in: app)
    return app
  }

  private func declineSystemPrompts() {
    MacNotificationPrompts.decline(waiting: 3)
    MacNotificationPrompts.declineLocalNetwork(waiting: 0)
  }

  private func parkPointer(in app: XCUIApplication) {
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6)).hover()
  }

  nonisolated static func scratchDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(
      path: "omnigent-mac-uitest-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  nonisolated static let freshStateArguments =
    [
      "-ApplePersistenceIgnoreState", "YES", "-OmnigentNoNotificationPrompt", "YES",
      "-omnigent:default-workspace-panel", "collapsed", "-omnigent:sidebar-view", "<7b7d>",
    ] + noLocalServerArguments + windowFrameArguments

  nonisolated static let noLocalServerArguments = [
    "-desktop.localServer.cliPath", "/var/empty/no-omnigent-cli-in-ui-tests",
    "-desktop.localServer.dataDirectory", "/var/empty/no-omnigent-data-in-ui-tests",
  ]

  func openDemo(_ sessionID: String, in app: XCUIApplication) {
    let row = element("session-row-\(sessionID)", in: app)
    let transcript = element("transcript-\(sessionID)", in: app)
    for _ in 0..<3 where !transcript.exists {
      clickTitle(of: row, "the \(sessionID) row", timeout: 30)
      _ = transcript.appears(within: 10)
    }
    XCTAssertTrue(transcript.exists, "\(sessionID) did not open\n\(app.debugDescription)")
    assertRunning(app, "after opening \(sessionID)")
  }

  func open(_ sessionID: String, in app: XCUIApplication) {
    let transcript = element("transcript-\(sessionID)", in: app)
    let link = Self.sessionLink(server: server, sessionID: sessionID)
    for _ in 0..<3 where !transcript.exists {
      if let link { deliver(link) }
      _ = transcript.appears(within: 20)
    }
    XCTAssertTrue(transcript.exists, "session \(sessionID) did not open\n\(app.debugDescription)")
    MacNotificationPrompts.decline(waiting: 0)
    assertRunning(app, "after opening \(sessionID)")
  }

  private func deliver(_ link: URL) {
    guard let bundle = Self.runningAppUnderTest()?.bundleURL else {
      XCTFail("the app under test is not running, so nothing can take \(link)")
      return
    }
    let delivered = test.expectation(description: "the link reached the app")
    NSWorkspace.shared.open(
      [link], withApplicationAt: bundle, configuration: NSWorkspace.OpenConfiguration()
    ) { _, error in
      if let error { XCTFail("the system could not open \(link): \(error)") }
      delivered.fulfill()
    }
    test.wait(for: [delivered], timeout: 30)
  }

  private static func runningAppUnderTest() -> NSRunningApplication? {
    let products = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
    return NSWorkspace.shared.runningApplications.first { candidate in
      candidate != .current
        && candidate.bundleURL?.deletingLastPathComponent().resolvingSymlinksInPath() == products
    }
  }

  nonisolated static func sessionLink(server: String, sessionID: String) -> URL? {
    guard let url = URL(string: server), let host = url.host() else { return nil }
    return URL(string: "omnigent://\(host)\(url.port.map { ":\($0)" } ?? "")/c/\(sessionID)")
  }

  func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  func elements(prefix: String, in app: XCUIApplication) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", prefix))
  }

  func tabs(_ kind: String, in app: XCUIApplication) -> XCUIElementQuery {
    elements(prefix: "tab-\(kind)-", in: app)
  }

  func text(containing text: String, in app: XCUIApplication) -> XCUIElement {
    let textTypes: [XCUIElement.ElementType] = [.staticText, .textView, .textField, .searchField]
    return app.descendants(matching: .any).matching(
      NSPredicate(
        format: "label CONTAINS %@ OR (elementType IN %@ AND value CONTAINS %@)",
        argumentArray: [text, textTypes.map(\.rawValue), text])
    ).firstMatch
  }

  func click(_ element: XCUIElement, _ name: String, timeout: TimeInterval = 10) {
    XCTAssertTrue(element.appears(within: timeout), "\(name) is missing")
    element.click()
  }

  func clickTitle(of row: XCUIElement, _ name: String, timeout: TimeInterval = 10) {
    XCTAssertTrue(row.appears(within: timeout), "\(name) is missing")
    scrollIntoView(row)
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).click()
  }

  func scrollIntoView(_ row: XCUIElement) {
    let window = XCUIApplication().windows.firstMatch
    let edges = window.frame
    let clear = CGRect(
      x: edges.minX, y: edges.minY + 130, width: edges.width, height: max(0, edges.height - 190))
    var stuck = 0
    for _ in 0..<30 where stuck < 2 && row.exists {
      let frame = row.frame
      if frame.isEmpty || (clear.minY < frame.minY && frame.maxY < clear.maxY) { return }
      window.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: frame.midX - edges.minX, dy: edges.height / 2))
        .scroll(byDeltaX: 0, deltaY: frame.midY > clear.midY ? -40 : 40)
      let moved = waitUntil(timeout: 1) { !row.exists || row.frame.minY != frame.minY }
      stuck = moved ? 0 : stuck + 1
    }
  }

  func assertRunning(
    _ app: XCUIApplication, _ step: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      app.state, .runningForeground, "the app is not running \(step)", file: file, line: line)
  }

  func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    return condition()
  }

  func shot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    test.add(attachment)
  }
}

/// Shared journey helpers for Mac UI flows: menus, dialogs, sessions, tabs, and inspector.
extension MacLiveUITestSupport {
  func row(_ sessionID: String, in app: XCUIApplication) -> XCUIElement {
    element("session-row-\(sessionID)", in: app)
  }

  func composer(in app: XCUIApplication) -> XCUIElement {
    element("composer-input", in: app)
  }

  func focusComposer(in app: XCUIApplication) {
    let composer = composer(in: app)
    _ = waitUntil(timeout: 5) { composer.exists && composer.isEnabled }
    click(composer, "the composer")
  }

  func composerText(in app: XCUIApplication) -> String {
    composer(in: app).value as? String ?? ""
  }

  func anyTranscript(in app: XCUIApplication) -> XCUIElement {
    elements(prefix: "transcript-", in: app).firstMatch
  }

  func hittable(_ query: XCUIElementQuery, timeout: TimeInterval = 5) -> XCUIElement? {
    var found: XCUIElement?
    _ = waitUntil(timeout: timeout) {
      found = query.allElementsBoundByIndex.last { $0.isHittable }
      return found != nil
    }
    return found
  }

  func clickMenuItem(
    _ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) {
    let items = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", title))
    guard let item = hittable(items) else {
      XCTFail("no menu item \(title)\n\(app.debugDescription)", file: file, line: line)
      return
    }
    item.click()
  }

  func contextMenu(
    _ target: XCUIElement, choose title: String, in app: XCUIApplication,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(target.appears(within: 30), "\(target) is missing", file: file, line: line)
    target.rightClick()
    clickMenuItem(title, in: app, file: file, line: line)
  }

  func clickDialogButton(
    _ title: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) {
    let buttons = app.buttons.matching(
      NSPredicate(format: "title == %@ OR label == %@", title, title))
    guard let button = hittable(buttons, timeout: 10) else {
      XCTFail("no button \(title)\n\(app.debugDescription)", file: file, line: line)
      return
    }
    XCTAssertTrue(
      waitUntil(timeout: 15) { button.isEnabled }, "\(title) stayed disabled", file: file,
      line: line)
    button.click()
  }

  func waitForDemoSessions(in app: XCUIApplication) {
    XCTAssertTrue(
      row("demo-question", in: app).appears(within: 30), "the demo sessions did not load")
  }

  func openNewSession(in app: XCUIApplication) {
    waitForDemoSessions(in: app)
    let page = element("new-session-page", in: app)
    for _ in 0..<3 where !page.exists {
      app.typeKey("n", modifierFlags: .command)
      _ = page.appears(within: 10)
    }
    XCTAssertTrue(page.exists, "Command-N did not open the New Session page")
    XCTAssertTrue(composer(in: app).appears(within: 10), "the page has no composer")
  }

  func startDemoSession(_ message: String, in app: XCUIApplication) {
    openNewSession(in: app)
    send(message, in: app)
    XCTAssertTrue(anyTranscript(in: app).appears(within: 15), "the session did not start")
  }

  func startIdleDemoSession(in app: XCUIApplication) {
    startDemoSession("Start \(UUID().uuidString.prefix(6)) in detail", in: app)
    let stop = element("composer-stop", in: app)
    XCTAssertTrue(stop.appears(within: 15), "no reply started")
    click(stop, "Stop")
    XCTAssertTrue(stop.disappears(within: 15), "the reply did not stop")
  }

  func send(_ message: String, in app: XCUIApplication) {
    focusComposer(in: app)
    app.typeText(message)
    app.typeKey(.return, modifierFlags: .command)
  }

  func assertShows(
    _ text: String, in app: XCUIApplication, timeout: TimeInterval = 15,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(
      waitUntil(timeout: timeout) { !composerText(in: app).contains(text) },
      "the composer kept \(text)", file: file, line: line)
    XCTAssertTrue(
      self.text(containing: text, in: app).appears(within: timeout),
      "\(text) never showed", file: file, line: line)
  }

  func assertRow(
    _ sessionID: String, in app: XCUIApplication, contains text: String, _ expected: Bool = true,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let row = row(sessionID, in: app)
    XCTAssertTrue(
      waitUntil(timeout: 15) { row.exists && row.label.contains(text) == expected },
      "\(sessionID)'s row: expected \(expected ? "" : "no ")\(text) in \(row.label)",
      file: file, line: line)
  }

  func inspectorTabs(in app: XCUIApplication) -> XCUIElement {
    elements(prefix: "inspector-tab-", in: app).firstMatch
  }

  func showInspector(in app: XCUIApplication) {
    let tabs = inspectorTabs(in: app)
    if !tabs.exists { app.typeKey("i", modifierFlags: [.command, .option]) }
    XCTAssertTrue(tabs.appears(within: 10), "the right panel did not open")
  }

  func clear(_ search: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
    let isEmpty = { (search.value as? String ?? "").isEmpty }
    for _ in 0..<3 where !isEmpty() {
      search.click()
      search.typeKey("a", modifierFlags: .command)
      search.typeKey(.delete, modifierFlags: [])
      _ = waitUntil(timeout: 3, isEmpty)
    }
    XCTAssertTrue(isEmpty(), "the search field kept \(search.value ?? "")", file: file, line: line)
  }

  @discardableResult
  func openShellTab(
    in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
  ) -> XCUIElement {
    let command = app.menuBars.menuItems["New Shell"]
    _ = waitUntil(timeout: 5) { command.exists && command.isEnabled }
    app.typeKey("t", modifierFlags: [.command, .option])
    XCTAssertTrue(
      tabs("terminal", in: app).firstMatch.appears(within: 30), "no terminal tab",
      file: file, line: line)
    let surface = element("terminal-tab", in: app)
    XCTAssertTrue(surface.appears(within: 30), "no terminal is shown", file: file, line: line)
    XCTAssertTrue(
      waitUntil(timeout: 30) {
        !text(containing: "Attaching", in: app).exists
          && !text(containing: "Connecting", in: app).exists
      }, "the terminal never attached", file: file, line: line)
    return surface
  }

  func quit(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
    app.typeKey("q", modifierFlags: .command)
    XCTAssertTrue(
      app.wait(for: .notRunning, timeout: 30), "Command-Q did not quit the app", file: file,
      line: line)
  }

  func writePage(title: String) throws -> (url: URL, title: String) {
    let folder = Self.scratchDirectory()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: "index.html")
    let html = "<!doctype html><title>\(title)</title><h1>\(title)</h1>"
    try html.write(to: url, atomically: true, encoding: .utf8)
    return (url, title)
  }

  func openBrowserTab(
    loading page: (url: URL, title: String), in app: XCUIApplication,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    app.typeKey("b", modifierFlags: [.command, .option])
    XCTAssertTrue(
      tabs("browser", in: app).firstMatch.appears(within: 20), "no browser tab", file: file,
      line: line)
    let omnibox = element("browser.omnibox", in: app)
    click(omnibox, "the address field", timeout: 20)
    let address = page.url.absoluteString
    for _ in 0..<3 {
      app.typeKey("a", modifierFlags: .command)
      app.typeText(address)
      if waitUntil(timeout: 2, { omnibox.value as? String == address }) { break }
    }
    app.typeText("\r")
    XCTAssertTrue(
      text(containing: page.title, in: app).appears(within: 30),
      "the page's title never showed\n\(app.debugDescription)", file: file, line: line)
  }
}

/// Dismisses system permission banners so they never cover top-right window controls.
@MainActor
enum MacNotificationPrompts {
  private static var quietLaunches = 0

  static func decline(waiting seconds: TimeInterval) {
    let center = XCUIApplication(bundleIdentifier: "com.apple.notificationcenterui")
    let prompts = center.groups.matching(
      NSPredicate(format: "label CONTAINS %@", "Notifications may include"))
    let wait = quietLaunches >= 2 ? 0 : seconds
    var declined = 0
    while declined < 6, prompts.firstMatch.appears(within: declined == 0 ? wait : 2) {
      guard decline(prompts.firstMatch, in: center) else { return }
      declined += 1
    }
    if seconds > 0 { quietLaunches = declined == 0 ? quietLaunches + 1 : 0 }
  }

  static func declineLocalNetwork(waiting seconds: TimeInterval) {
    let system = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter")
    let prompt = system.staticTexts.matching(
      NSPredicate(format: "value CONTAINS %@", "local networks")
    ).firstMatch
    guard prompt.appears(within: seconds) else { return }
    let decline = system.dialogs.buttons.matching(
      NSPredicate(format: "title BEGINSWITH %@", "Don")
    ).firstMatch
    XCTAssertTrue(decline.exists, "the prompt has no Don't Allow\n\(system.debugDescription)")
    decline.click()
    XCTAssertTrue(prompt.disappears(within: 10), "the local network prompt stayed")
  }

  private static func decline(_ prompt: XCUIElement, in center: XCUIApplication) -> Bool {
    let label = prompt.label
    middle(of: prompt).hover()
    let options = center.descendants(matching: .any).matching(
      NSPredicate(format: "title == %@ OR label == %@", "Options", "Options")
    ).firstMatch
    guard options.appears(within: 5) else {
      XCTFail("no Options on the banner \(label)\n\(center.debugDescription)")
      return false
    }
    middle(of: options).click()
    let dontAllow = center.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Don"))
      .firstMatch
    guard dontAllow.appears(within: 5) else {
      XCTFail("no Don't Allow for the banner \(label)\n\(center.debugDescription)")
      return false
    }
    middle(of: dontAllow).click()
    let gone = center.groups.matching(NSPredicate(format: "label == %@", label)).firstMatch
    XCTAssertTrue(gone.disappears(within: 5), "the banner \(label) stayed")
    return !gone.exists
  }

  private static func middle(of element: XCUIElement) -> XCUICoordinate {
    element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
  }
}

extension XCUIElement {
  private static let pollInterval: TimeInterval = 0.1

  @MainActor
  func appears(within timeout: TimeInterval) -> Bool {
    poll(until: timeout) { exists }
  }

  @MainActor
  func disappears(within timeout: TimeInterval) -> Bool {
    poll(until: timeout) { !exists }
  }

  @MainActor
  private func poll(until timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while true {
      if condition() { return true }
      guard Date() < deadline else { return false }
      RunLoop.current.run(until: Date().addingTimeInterval(Self.pollInterval))
    }
  }
}
