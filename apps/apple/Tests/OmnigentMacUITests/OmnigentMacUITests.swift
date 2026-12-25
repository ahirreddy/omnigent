import AppKit
import Foundation
import Network
import XCTest

@MainActor struct MacAppSession {
  let (app, test, server): (XCUIApplication, XCTestCase, String)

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
    ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
      .contains(FileManager.default.isExecutableFile(atPath:))
  }
  nonisolated static func scratchDir() -> URL {
    FileManager.default.temporaryDirectory.appending(
      path: "omnigent-mac-uitest-\(UUID())", directoryHint: .isDirectory)
  }
  nonisolated static func defaultServer() -> String {
    env["OMNIGENT_E2E_SERVER_URL"] ?? "http://127.0.0.1:6767"
  }
  nonisolated static func seeded(_ key: String, _ how: String = "seed-ui-test-fixtures.py") throws
    -> String
  {
    guard let val = env[key], !val.isEmpty else {
      throw XCTSkip("Seed with Tools/\(how); pass TEST_RUNNER_\(key).")
    }
    return val
  }
  nonisolated static func sessionLink(server: String, sessionID: String) -> URL? {
    guard let url = URL(string: server), let host = url.host() else { return nil }
    return URL(string: "omnigent://\(host)\(url.port.map { ":\($0)" } ?? "")/c/\(sessionID)")
  }
  static func launch(
    _ test: XCTestCase, server: String? = nil, demo: Bool = false, tabs: URL = scratchDir(),
    args: [String] = []
  ) -> MacAppSession {
    let (target, app) = (
      demo ? "http://127.0.0.1:6767" : (server ?? defaultServer()), XCUIApplication()
    )
    app.launchArguments =
      (demo ? ["-OmnigentDemo", "YES"] : [])
      + ["-desktop.defaultServerURL", target, "-OmnigentTabsDirectory", tabs.path] + freshArgs
      + args
    app.launch()
    XCTAssertTrue(app.windows.firstMatch.appears(30), "no window")
    MacNotificationPrompts.decline(waiting: 3)
    MacNotificationPrompts.declineLocalNetwork(waiting: 0)
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6)).hover()
    return MacAppSession(app: app, test: test, server: target)
  }
  static func launchDemo(_ test: XCTestCase, tabs: URL = scratchDir(), args: [String] = [])
    -> MacAppSession
  { launch(test, demo: true, tabs: tabs, args: args) }

  func elem(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
  func elems(prefix: String) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", prefix))
  }
  func tabs(_ kind: String) -> XCUIElementQuery { elems(prefix: "tab-\(kind)-") }
  func row(_ sid: String) -> XCUIElement { elem("session-row-\(sid)") }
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
    XCTAssertTrue(element.appears(timeout), "\(name) missing")
    element.click()
  }
  func click(id: String, timeout: TimeInterval = 10) { click(elem(id), id, timeout: timeout) }
  func pick(
    _ target: XCUIElement, _ item: String, waitLabel: String? = nil, timeout: TimeInterval = 10
  ) {
    click(target, item)
    clickMenuItem(item)
    if let waitLabel {
      XCTAssertTrue(waitUntil(timeout: timeout) { target.label.contains(waitLabel) })
    }
  }
  func clickTitle(of row: XCUIElement, _ name: String, timeout: TimeInterval = 10) {
    XCTAssertTrue(row.appears(timeout), "\(name) missing")
    let (win, edges) = (app.windows.firstMatch, app.windows.firstMatch.frame)
    let clear = CGRect(
      x: edges.minX, y: edges.minY + 130, width: edges.width, height: max(0, edges.height - 190))
    var stuck = 0
    for _ in 0..<30 where stuck < 2 && row.exists {
      let rect = row.frame
      if rect.isEmpty || (clear.minY < rect.minY && rect.maxY < clear.maxY) { break }
      win.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: rect.midX - edges.minX, dy: edges.height / 2))
        .scroll(byDeltaX: 0, deltaY: rect.midY > clear.midY ? -40 : 40)
      stuck = waitUntil(timeout: 1) { !row.exists || row.frame.minY != rect.minY } ? 0 : stuck + 1
    }
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).click()
  }
  private func openTranscript(_ sid: String, timeout: TimeInterval, trigger: () -> Void) {
    let view = elem("transcript-\(sid)")
    for _ in 0..<3 where !view.exists {
      trigger()
      _ = view.appears(timeout)
    }
    XCTAssertTrue(view.exists, "\(sid) did not open\n\(app.debugDescription)")
    assertRunning("after opening \(sid)")
  }
  func openDemo(_ sid: String) {
    openTranscript(sid, timeout: 10) { clickTitle(of: row(sid), sid, timeout: 30) }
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
  func draft(_ text: String) {
    focusComposer()
    app.typeText(text)
  }
  private func clickHittable(
    _ query: XCUIElementQuery, _ title: String, timeout: TimeInterval = 5, waitEnabled: Bool = false
  ) {
    var found: XCUIElement?
    _ = waitUntil(timeout: timeout) {
      found = query.allElementsBoundByIndex.last { $0.isHittable }
      return found != nil
    }
    guard let target = found else {
      XCTFail("no \(title)")
      return
    }
    if waitEnabled { XCTAssertTrue(waitUntil(timeout: 15) { target.isEnabled }, "\(title) off") }
    target.click()
  }
  func clickMenuItem(_ title: String) {
    clickHittable(app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", title)), title)
  }
  func contextMenu(_ target: XCUIElement, choose title: String) {
    XCTAssertTrue(target.appears(30), "\(target) missing")
    target.rightClick()
    clickMenuItem(title)
  }
  func clickDialogButton(_ title: String) {
    clickHittable(
      app.buttons.matching(NSPredicate(format: "title == %@ OR label == %@", title, title)), title,
      timeout: 10, waitEnabled: true)
  }
  func startDemoSession(_ message: String) {
    XCTAssertTrue(row("demo-question").appears(30), "demo sessions did not load")
    let page = elem("new-session-page")
    for _ in 0..<3 where !page.exists {
      key("n", .command)
      _ = page.appears()
    }
    XCTAssertTrue(page.exists && composer.appears(), "New Session failed")
    send(message)
    XCTAssertTrue(elems(prefix: "transcript-").firstMatch.appears(15))
  }
  func send(_ message: String) {
    draft(message)
    key(.return, .command)
  }
  func assertShows(_ message: String, timeout: TimeInterval = 15) {
    XCTAssertTrue(
      waitUntil(timeout: timeout) { !composerText.contains(message) }
        && text(message).appears(timeout), "\(message) missing")
  }
  func assertRow(_ sid: String, contains value: String, _ expected: Bool = true) {
    let target = row(sid)
    XCTAssertTrue(
      waitUntil(timeout: 15) { target.exists && target.label.contains(value) == expected },
      "\(sid): \(target.label)")
  }
  func clear(_ search: XCUIElement) {
    let isEmpty = { (search.value as? String ?? "").isEmpty }
    for _ in 0..<3 where !isEmpty() {
      search.click()
      search.typeKey("a", modifierFlags: .command)
      search.typeKey(.delete, modifierFlags: [])
      _ = waitUntil(timeout: 3, isEmpty)
    }
    XCTAssertTrue(isEmpty(), "search kept \(search.value ?? "")")
  }
  func run(_ steps: MacStep...) { for step in steps { step.apply(self) } }
}

@MainActor struct MacStep {
  let apply: @MainActor (MacAppSession) -> Void
  static func demo(_ sid: String) -> Self { Self { $0.openDemo(sid) } }
  static func open(_ sid: String) -> Self { Self { $0.open(sid) } }
  static func key(_ ch: String, _ mods: XCUIElement.KeyModifierFlags = []) -> Self {
    Self { $0.key(ch, mods) }
  }
  static func kbd(_ ch: XCUIKeyboardKey, _ mods: XCUIElement.KeyModifierFlags = []) -> Self {
    Self { $0.key(ch, mods) }
  }
  static func type(_ text: String) -> Self { Self { $0.app.typeText(text) } }
  static func draft(_ text: String) -> Self { Self { $0.draft(text) } }
  static func send(_ text: String) -> Self { Self { $0.send(text) } }
  static func tap(_ id: String, _ wait: TimeInterval = 10) -> Self {
    Self { $0.click(id: id, timeout: wait) }
  }
  static func clk(_ el: XCUIElement, _ name: String = "", _ wait: TimeInterval = 10) -> Self {
    Self { $0.click(el, name, timeout: wait) }
  }
  static func dlg(_ title: String) -> Self { Self { $0.clickDialogButton(title) } }
  static func ctx(_ el: XCUIElement, _ item: String) -> Self {
    Self { $0.contextMenu(el, choose: item) }
  }
  static func pick(
    _ el: XCUIElement, _ item: String, _ wait: String? = nil, _ sec: TimeInterval = 10
  )
    -> Self
  { Self { $0.pick(el, item, waitLabel: wait, timeout: sec) } }
  static func row(_ sid: String, _ text: String, _ has: Bool = true) -> Self {
    Self { $0.assertRow(sid, contains: text, has) }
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
  {
    Self { _ in XCTAssertTrue(cond(), msg) }
  }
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
    let (prompts, mid) = (
      center.groups.matching(NSPredicate(format: "label CONTAINS 'Notifications may include'")),
      CGVector(dx: 0.5, dy: 0.5)
    )
    var declined = 0
    while declined < 6,
      prompts.firstMatch.appears(declined == 0 ? (quietLaunches >= 2 ? 0 : seconds) : 2)
    {
      let label = prompts.firstMatch.label
      prompts.firstMatch.coordinate(withNormalizedOffset: mid).hover()
      for (target, desc) in [
        (
          center.descendants(matching: .any).matching(
            NSPredicate(format: "title == 'Options' OR label == 'Options'")
          ).firstMatch, "Options"
        ),
        (
          center.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Don'")).firstMatch,
          "Don't Allow"
        ),
      ] {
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
    XCTAssertTrue(deny.exists, "no Don't Allow")
    deny.click()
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

  @MainActor func testPaletteTabsSplitSidebarInspectorWindowsAndDrafts() {
    let mac = MacAppSession.launchDemo(self)
    defer { mac.app.terminate() }
    let (draft, newTabs, sidebar, inspector) = (
      "draft \(UUID().uuidString.prefix(6))", mac.tabs("newTab"), mac.elem("sidebar"),
      mac.elems(prefix: "inspector-tab-").firstMatch
    )
    let (beforeTabs, shownInsp, windows) = (newTabs.count, inspector.exists, mac.app.windows.count)
    mac.run(
      .demo("demo-notes"), .key("k", .command), .see("command-palette"), .type("design"),
      .kbd(.escape), .off("command-palette"), .key("k", .command), .see("command-palette"),
      .type("Choose the first release"),
      .exp(mac.elems(prefix: "palette-result-").firstMatch.appears()), .kbd(.return),
      .off("command-palette"), .see("transcript-demo-question", 15), .draft(draft),
      .demo("demo-notes"), .exp(!mac.composerText.contains(draft)), .demo("demo-question"),
      .exp(mac.waitUntil { mac.composerText.contains(draft) }), .demo("demo-notes"),
      .key("t", .command), .exp(mac.waitUntil { newTabs.count == beforeTabs + 1 }),
      .key("w", .command), .exp(mac.waitUntil { newTabs.count == beforeTabs }),
      .key("t", [.command, .shift]), .key("t", .command),
      .exp(mac.waitUntil { newTabs.count >= 1 }),
      .key("]", [.command, .shift]), .key("]", [.command, .shift]),
      .key("[", [.command, .shift]), .key("[", [.command, .shift]), .key("1", .command),
      .see("transcript-demo-notes"), .key("\\", [.command, .shift]), .see("tab-overview-done"),
      .exp(mac.elems(prefix: "tab-overview-row-").count >= 2), .tap("tab-overview-done"),
      .key("\\", .command), .off("tab-overview-done"), .see("tab-split-divider"),
      .kbd(.leftArrow, [.command, .option]), .kbd(.rightArrow, [.command, .option]),
      .key("\\", .command), .off("tab-split-divider"), .demo("demo-question"),
      .exp(mac.waitUntil { !newTabs.firstMatch.exists }),
      .act { $0.clickTitle(of: $0.row("demo-notes"), "demo-notes") },
      .exp(mac.waitUntil { newTabs.count >= 1 }), .key("s", [.command, .control]),
      .exp(sidebar.disappears()), .key("s", [.command, .control]), .exp(sidebar.appears()),
      .key("i", [.command, .option]), .exp(mac.waitUntil { inspector.exists == !shownInsp }),
      .key("i", [.command, .option]), .exp(mac.waitUntil { inspector.exists == shownInsp }),
      .key("n", [.command, .shift]),
      .exp(mac.waitUntil(timeout: 20) { mac.app.windows.count == windows + 1 }),
      .key("w", [.command, .shift]),
      .exp(mac.waitUntil(timeout: 20) { mac.app.windows.count == windows }),
      .ctx(mac.row("demo-question"), "Open in New Window"),
      .exp(mac.waitUntil(timeout: 20) { mac.app.windows.count == windows + 1 }),
      .see("transcript-demo-question", 20), .act { $0.assertRunning("after shell workflows") })
  }

  @MainActor func testSidebarLifecycleSearchFiltersApprovalsAndInbox() {
    let mac = MacAppSession.launchDemo(self)
    defer { mac.app.terminate() }
    let (qRow, notes, renamed, search, approve, opt) = (
      mac.row("demo-question"), mac.row("demo-notes"), "Renamed \(UUID().uuidString.prefix(6))",
      mac.app.windows.firstMatch.searchFields.firstMatch,
      mac.elems(prefix: "approval-approve-").firstMatch,
      mac.elems(prefix: "inbox-decision-option-").firstMatch
    )
    mac.run(
      .demo("demo-notes"), .act { $0.clickTitle(of: qRow, "demo-question") },
      .see("transcript-demo-question"),
      .exp(
        !mac.elem("session-row-rename-field").exists && !mac.elem("transcript-demo-notes").exists),
      .ctx(qRow, "Rename\u{2026}"), .exp(mac.app.sheets.firstMatch.appears()), .key("a", .command),
      .type(renamed), .dlg("Rename"), .row("demo-question", renamed),
      .row("demo-question", "Pinned", false), .ctx(qRow, "Pin"), .row("demo-question", "Pinned"),
      .ctx(qRow, "Unpin"), .row("demo-question", "Pinned", false), .clk(search, "sidebar search"),
      .act { _ in search.typeText(renamed) }, .exp(notes.disappears() && qRow.exists),
      .act { $0.clear(search) }, .exp(notes.appears()), .tap("quick-filter-needsResponse"),
      .exp(notes.disappears() && mac.row("demo-design").exists && qRow.exists),
      .tap("quick-filter-needsResponse"), .exp(notes.appears()), .demo("demo-design"),
      .row("demo-design", "Needs you"), .clk(approve, "Approve"), .exp(approve.disappears(15)),
      .row("demo-design", "Needs you", false), .tap("sidebar-inbox"), .see("inbox", 15),
      .act { sess in
        let toggles = sess.elems(prefix: "inbox-toggle-")
        for idx in 0..<toggles.count where !opt.exists {
          toggles.element(boundBy: idx).coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 160, dy: 12)).click()
          _ = opt.appears(3)
        }
      }, .clk(opt, "inbox option"), .row("demo-question", "Needs you", false),
      .ctx(qRow, "Archive"),
      .act {
        if $0.text("Archive running session?").appears(3) { $0.clickDialogButton("Archive") }
      },
      .exp(qRow.disappears()), .tap("undo-action"),
      .exp(qRow.appears() && mac.elem("undo-banner").disappears()),
      .ctx(qRow, "Delete\u{2026}"), .dlg("Cancel"),
      .exp(mac.app.sheets.firstMatch.disappears() && qRow.exists),
      .ctx(qRow, "Delete\u{2026}"), .dlg("Delete"), .exp(qRow.disappears(15)))
  }

  @MainActor func testNewSessionComposerStreamingQueueModelAndDecisions() {
    let mac = MacAppSession.launchDemo(self)
    defer { mac.app.terminate() }
    let (option, folder, choose, chip, working, stop) = (
      mac.elems(prefix: "decision-option-").firstMatch, mac.elem("new-session-folder"),
      mac.elem("folder-browser-choose"), mac.elem("composer-configuration"),
      mac.elem("transcript-working"), mac.elem("composer-stop")
    )
    let replies = mac.app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH 'message-' AND identifier CONTAINS '-reply-'"))
    let (firstMsg, followUp, queuedMsg) = (
      "First message \(UUID().uuidString.prefix(6))", "Follow up \(UUID().uuidString.prefix(6))",
      "Queued \(UUID().uuidString.prefix(6))"
    )
    var beforeReplies = 0
    mac.run(
      .demo("demo-question"), .clk(option, "first option"), .exp(option.disappears(15)),
      .row("demo-question", "Needs you", false), .tap("sidebar-new-session"),
      .see("new-session-page"), .pick(folder, "Browse Folders\u{2026}"), .exp(choose.appears()),
      .tap("folder-browser-row-demo"), .exp(mac.waitUntil { choose.isEnabled }),
      .act { _ in choose.click() },
      .exp(choose.disappears() && mac.waitUntil { folder.label.contains("demo") }),
      .pick(chip, "Sample Claude", "Sample Claude"), .send(firstMsg),
      .exp(
        mac.elems(prefix: "transcript-").firstMatch.appears(15)
          && mac.waitUntil { chip.label.contains("Claude Code") }),
      .act { $0.assertShows(firstMsg, timeout: 5) }, .txt("sample reply", 60),
      .off("composer-stop", 60), .pick(chip, "Sample Fast", "Sample Fast", 15),
      .act { _ in beforeReplies = replies.count }, .exp(working.disappears(15)), .send(followUp),
      .exp(working.appears(3)), .act { $0.assertShows(followUp) },
      .exp(mac.waitUntil(timeout: 60) { replies.count > beforeReplies }),
      .act { $0.startDemoSession("Summarize the open questions in detail") },
      .exp(stop.appears(15)), .draft(queuedMsg),
      .act { sess in
        let btn = sess.elem("composer-send")
        if btn.label == "Queue after this turn" {
          btn.click()
        } else {
          sess.key(.return, [.command, .option])
        }
      },
      .exp(
        mac.elems(prefix: "queued-").firstMatch.appears() && !mac.composerText.contains(queuedMsg)
          && mac.elems(prefix: "queued-").firstMatch.disappears(240)), .txt(queuedMsg, 15),
      .act { $0.startDemoSession("UI check \(UUID().uuidString.prefix(6)) in detail") },
      .exp(stop.appears(15)), .key(".", .command), .exp(stop.disappears(15)),
      .act { $0.assertRunning("after composer flows") })
  }

  @MainActor func testSettingsCategoriesPreservationAndRelaunchPersistence() {
    let tabs = MacAppSession.scratchDir()
    var mac = MacAppSession.launchDemo(self, tabs: tabs)
    defer { mac.app.terminate() }
    let (draft, transcript, row, window, toggle) = (
      "draft \(UUID().uuidString.prefix(6))", mac.elem("transcript-demo-question"),
      mac.row("demo-question"), mac.app.windows.firstMatch,
      mac.elem("settings.notifications.play-sound")
    )
    mac.run(.demo("demo-question"), .draft(draft))
    let (windows, chatTabs, title) = (mac.app.windows.count, mac.tabs("chat").count, window.title)
    mac.run(
      .tap("sidebar-settings"), .see("settings-back"),
      .exp(
        mac.app.windows.count == windows && mac.waitUntil { window.title == "Settings" }
          && !transcript.exists && !row.exists))
    for (cat, content): (String, XCUIElement) in [
      ("General", mac.elem("settings.submit-with-command-return")),
      ("Notifications", toggle), ("Appearance", mac.elem("settings.appearance")),
      ("Terminal", mac.elem("settings.terminal-font-family")), ("Phone", mac.text("iPhone")),
      ("Servers", mac.elem("server-settings")),
      ("Local Server", mac.text("Start the server when Omnigent opens")),
      ("Advanced", mac.text("Reset Window Position")),
    ] { mac.run(.tap("settings-category-\(cat)"), .exp(content.appears(), "\(cat) wrong pane")) }
    mac.run(.shot("settings-advanced"), .tap("settings-category-Notifications"))
    let beforeSound = String(describing: toggle.value ?? "")
    mac.run(
      .act { _ in toggle.click() },
      .exp(mac.waitUntil { String(describing: toggle.value ?? "") != beforeSound }), .type("zz"),
      .tap("settings-back"),
      .exp(
        transcript.appears() && row.exists && mac.composerText == draft
          && mac.tabs("chat").count == chatTabs && mac.waitUntil { window.title == title }),
      .key(",", .command), .exp(toggle.appears()), .kbd(.escape), .exp(transcript.appears()),
      .key("q", .command), .exp(mac.app.wait(for: .notRunning, timeout: 30)))
    mac = MacAppSession.launchDemo(self, tabs: tabs)
    let relaunched = mac.elem("settings.notifications.play-sound")
    mac.run(
      .see("transcript-demo-question", 30), .key(",", .command), .see("settings-back"),
      .tap("settings-category-Notifications"),
      .exp(relaunched.appears() && beforeSound != String(describing: relaunched.value ?? "")),
      .act { _ in relaunched.click() })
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
      let (session, title, folder) = (
        try MacAppSession.seeded("OMNIGENT_UITEST_SESSION"),
        "Omnigent UI check \(UUID().uuidString.prefix(8))", MacAppSession.scratchDir()
      )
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
            sess.key("a", .command)
            sess.app.typeText(address)
            if sess.waitUntil(timeout: 2, { omnibox.value as? String == address }) { break }
          }
        }, .type("\r"), .txt(title, 30), .act { $0.assertRunning("after loading page") },
        .shot("browser-page"))
    }
  #endif

  @MainActor func testTerminalTabAndPerSessionTabs() throws {
    let session = try MacAppSession.seeded("OMNIGENT_UITEST_SESSION")
    let other = try MacAppSession.seeded("OMNIGENT_LONG_SESSION", "seed-large-fixtures.py")
    let mac = MacAppSession.launch(self)
    defer { mac.app.terminate() }
    mac.open(session)
    if MacAppSession.hostHasTmux {
      let marker = URL(
        filePath: try MacAppSession.seeded("OMNIGENT_UITEST_WORKSPACE"), directoryHint: .isDirectory
      ).appending(path: "terminal-check-\(UUID()).txt")
      defer { try? FileManager.default.removeItem(at: marker) }
      let (cmd, surface, ownTerminal) = (
        mac.app.menuBars.menuItems["New Shell"], mac.elem("terminal-tab"),
        mac.elem("session-terminal")
      )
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
          }
        ), .key("`", .control),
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

  @MainActor func testInspectorSectionsFileViewerAndAtMentions() throws {
    let mac = MacAppSession.launch(self)
    defer { mac.app.terminate() }
    mac.open(try MacAppSession.seeded("OMNIGENT_UITEST_SESSION"))
    let tabs = mac.elems(prefix: "inspector-tab-").firstMatch
    if !tabs.exists { mac.key("i", [.command, .option]) }
    XCTAssertTrue(tabs.appears())
    for (section, content) in [
      ("files", mac.elem("workspace.tree")), ("changes", mac.elem("workspace.changes")),
      ("info", mac.text("Session ID")),
    ] { mac.run(.tap("inspector-tab-\(section)"), .exp(content.appears(20), "\(section) empty")) }
    for section in ["pullRequests", "agents"] {
      let tab = mac.elem("inspector-tab-\(section)")
      if tab.exists { tab.click() }
      mac.assertRunning(section)
    }
    let (notes, filter) = (
      mac.elem("workspace.tree.row.notes.md"), mac.elem("workspace.tree.filter")
    )
    let clearDraft: MacStep = .act { sess in
      let remove = sess.app.buttons["Remove src/model/"]
      if remove.exists { remove.click() }
      sess.focusComposer()
      sess.key("a", .command)
      sess.key(.delete)
    }
    mac.run(
      .tap("inspector-tab-files"), .exp(notes.appears(30)), .clk(filter, "filter"),
      .act { _ in filter.typeText("README") }, .exp(notes.disappears(15)),
      .tap("workspace.tree.row.README.md"), .see("workspace.viewer", 20), clearDraft, .type("@"),
      .see("composer-completions", 20), .tap("composer-completion-@src/", 20),
      .tap("composer-completion-attach-@src/model/", 20), .see("composer-mention-src/model/"),
      clearDraft, .off("composer-mention-src/model/"), .exp(mac.composerText.isEmpty))
  }

  @MainActor func testReconnectWarningsClearAndReconnectedShows() throws {
    let (session, proxy) = (
      try MacAppSession.seeded("OMNIGENT_UITEST_SESSION"),
      try MacFlowProxy(to: MacAppSession.defaultServer())
    )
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
    (params.allowLocalEndpointReuse, params.requiredInterfaceType, params.requiredLocalEndpoint) = (
      true, .loopback, .hostPort(host: "127.0.0.1", port: queue.sync { port })
    )
    let listener = try NWListener(using: params)
    let done = DispatchSemaphore(value: 0)
    var (failure, finished): (String?, Bool) = (nil, false)
    listener.stateUpdateHandler = { state in
      guard !finished else { return }
      switch state {
      case .ready: (finished, _) = (true, done.signal())
      case .failed(let err): (finished, failure, _) = (true, "\(err)", done.signal())
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] inbound in
      guard let self else { return }
      let outbound = NWConnection(to: target, using: .tcp)
      relays.append((inbound, outbound))
      for conn in [inbound, outbound] { conn.start(queue: queue) }
      Self.pipe(from: inbound, to: outbound)
      Self.pipe(from: outbound, to: inbound)
    }
    listener.start(queue: queue)
    if done.wait(timeout: .now() + 10) != .success { failure = "timeout" }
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
      for (inbound, outbound) in relays {
        inbound.cancel()
        outbound.cancel()
      }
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
