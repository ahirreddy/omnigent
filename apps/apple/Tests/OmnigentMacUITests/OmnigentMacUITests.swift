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
      FileManager.default.isExecutableFile(atPath:))
  }
  nonisolated static func scratchDir() -> URL {
    FileManager.default.temporaryDirectory.appending(
      path: "omnigent-mac-uitest-\(UUID().uuidString)", directoryHint: .isDirectory)
  }
  nonisolated static func defaultServer() -> String {
    env["OMNIGENT_E2E_SERVER_URL"] ?? "http://127.0.0.1:6767"
  }
  nonisolated static func seeded(_ key: String, _ how: String = "seed-ui-test-fixtures.py") throws
    -> String
  {
    guard let value = env[key], !value.isEmpty else {
      throw XCTSkip("Seed with Tools/\(how); pass TEST_RUNNER_\(key).")
    }
    return value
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
  func row(_ sessionID: String) -> XCUIElement { elem("session-row-\(sessionID)") }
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
  private func openTranscript(_ sessionID: String, timeout: TimeInterval, trigger: () -> Void) {
    let transcript = elem("transcript-\(sessionID)")
    for _ in 0..<3 where !transcript.exists {
      trigger()
      _ = transcript.appears(timeout)
    }
    XCTAssertTrue(transcript.exists, "\(sessionID) did not open\n\(app.debugDescription)")
    assertRunning("after opening \(sessionID)")
  }
  func openDemo(_ sessionID: String) {
    openTranscript(sessionID, timeout: 10) {
      clickTitle(of: row(sessionID), sessionID, timeout: 30)
    }
  }
  func open(_ sessionID: String) {
    let link = Self.sessionLink(server: server, sessionID: sessionID)
    openTranscript(sessionID, timeout: 20) { if let link { deliver(link) } }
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
    focusComposer()
    app.typeText(message)
    key(.return, .command)
  }
  func assertShows(_ message: String, timeout: TimeInterval = 15) {
    XCTAssertTrue(
      waitUntil(timeout: timeout) { !composerText.contains(message) }
        && text(message).appears(timeout), "\(message) missing")
  }
  func assertRow(_ sessionID: String, contains value: String, _ expected: Bool = true) {
    let target = row(sessionID)
    XCTAssertTrue(
      waitUntil(timeout: 15) { target.exists && target.label.contains(value) == expected },
      "\(sessionID): \(target.label)")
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
      let opts = center.descendants(matching: .any).matching(
        NSPredicate(format: "title == 'Options' OR label == 'Options'")
      ).firstMatch
      let deny = center.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Don'")).firstMatch
      XCTAssertTrue(opts.appears(5), "no Options on \(label)")
      opts.coordinate(withNormalizedOffset: mid).click()
      XCTAssertTrue(deny.appears(5), "no Don't Allow for \(label)")
      deny.coordinate(withNormalizedOffset: mid).click()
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
    mac.openDemo("demo-notes")
    let palette = mac.elem("command-palette")
    mac.key("k", .command)
    XCTAssertTrue(palette.appears())
    mac.app.typeText("design")
    mac.key(.escape)
    XCTAssertTrue(palette.disappears())
    mac.key("k", .command)
    XCTAssertTrue(palette.appears())
    mac.app.typeText("Choose the first release")
    XCTAssertTrue(mac.elems(prefix: "palette-result-").firstMatch.appears())
    mac.key(.return)
    let openedQ =
      palette.disappears() && mac.elem("transcript-demo-question").appears(15)
    let draft = "draft \(UUID().uuidString.prefix(6))"
    mac.focusComposer()
    mac.app.typeText(draft)
    mac.openDemo("demo-notes")
    let clearedOnNotes = !mac.composerText.contains(draft)
    mac.openDemo("demo-question")
    XCTAssertTrue(openedQ && clearedOnNotes && mac.waitUntil { mac.composerText.contains(draft) })
    mac.openDemo("demo-notes")
    let (newTabs, before) = (mac.tabs("newTab"), mac.tabs("newTab").count)
    for (key, count) in [("t", before + 1), ("w", before)] {
      mac.key(key, .command)
      XCTAssertTrue(mac.waitUntil { newTabs.count == count })
    }
    mac.key("t", [.command, .shift])
    mac.key("t", .command)
    XCTAssertTrue(mac.waitUntil { newTabs.count >= 1 })
    for char in ["]", "]", "[", "["] { mac.key(char, [.command, .shift]) }
    mac.key("1", .command)
    let backNotes = mac.elem("transcript-demo-notes").appears()
    mac.key("\\", [.command, .shift])
    let done = mac.elem("tab-overview-done")
    XCTAssertTrue(
      backNotes && done.appears() && mac.elems(prefix: "tab-overview-row-").count >= 2)
    mac.click(done, "Done")
    mac.key("\\", .command)
    let divider = mac.elem("tab-split-divider")
    XCTAssertTrue(done.disappears() && divider.appears())
    for arrow: XCUIKeyboardKey in [.leftArrow, .rightArrow] { mac.key(arrow, [.command, .option]) }
    mac.key("\\", .command)
    let unsplit = divider.disappears()
    mac.openDemo("demo-question")
    let hidNewTabs = mac.waitUntil { !newTabs.firstMatch.exists }
    mac.clickTitle(of: mac.row("demo-notes"), "demo-notes")
    XCTAssertTrue(unsplit && hidNewTabs && mac.waitUntil { newTabs.count >= 1 })
    let (sidebar, inspector) = (mac.elem("sidebar"), mac.elems(prefix: "inspector-tab-").firstMatch)
    for want in [false, true] {
      mac.key("s", [.command, .control])
      XCTAssertTrue(want ? sidebar.appears() : sidebar.disappears())
    }
    let shown = inspector.exists
    for expected in [!shown, shown] {
      mac.key("i", [.command, .option])
      XCTAssertTrue(mac.waitUntil { inspector.exists == expected })
    }
    let windows = mac.app.windows.count
    for (key, delta) in [("n", 1), ("w", 0)] {
      mac.key(key, [.command, .shift])
      XCTAssertTrue(mac.waitUntil(timeout: 20) { mac.app.windows.count == windows + delta })
    }
    mac.contextMenu(mac.row("demo-question"), choose: "Open in New Window")
    XCTAssertTrue(
      mac.waitUntil(timeout: 20) { mac.app.windows.count == windows + 1 }
        && mac.elem("transcript-demo-question").appears(20))
    mac.assertRunning("after shell workflows")
  }

  @MainActor func testSidebarLifecycleSearchFiltersApprovalsAndInbox() {
    let mac = MacAppSession.launchDemo(self)
    defer { mac.app.terminate() }
    mac.openDemo("demo-notes")
    let (questionRow, notes) = (mac.row("demo-question"), mac.row("demo-notes"))
    mac.clickTitle(of: questionRow, "demo-question")
    XCTAssertTrue(
      mac.elem("transcript-demo-question").appears()
        && !mac.elem("session-row-rename-field").exists
        && !mac.elem("transcript-demo-notes").exists)
    let renamed = "Renamed \(UUID().uuidString.prefix(6))"
    mac.contextMenu(questionRow, choose: "Rename\u{2026}")
    XCTAssertTrue(mac.app.sheets.firstMatch.appears())
    mac.key("a", .command)
    mac.app.typeText(renamed)
    mac.clickDialogButton("Rename")
    mac.assertRow("demo-question", contains: renamed)
    mac.assertRow("demo-question", contains: "Pinned", false)
    for (item, pinned) in [("Pin", true), ("Unpin", false)] {
      mac.contextMenu(questionRow, choose: item)
      mac.assertRow("demo-question", contains: "Pinned", pinned)
    }
    let search = mac.app.windows.firstMatch.searchFields.firstMatch
    mac.click(search, "sidebar search")
    search.typeText(renamed)
    XCTAssertTrue(notes.disappears() && questionRow.exists)
    mac.clear(search)
    XCTAssertTrue(notes.appears())
    mac.click(id: "quick-filter-needsResponse")
    XCTAssertTrue(
      notes.disappears() && mac.row("demo-design").exists && questionRow.exists)
    mac.click(id: "quick-filter-needsResponse")
    XCTAssertTrue(notes.appears())
    mac.openDemo("demo-design")
    mac.assertRow("demo-design", contains: "Needs you")
    let approve = mac.elems(prefix: "approval-approve-").firstMatch
    mac.click(approve, "Approve")
    XCTAssertTrue(approve.disappears(15))
    mac.assertRow("demo-design", contains: "Needs you", false)
    mac.click(id: "sidebar-inbox")
    XCTAssertTrue(mac.elem("inbox").appears(15))
    let (inboxOption, toggles) = (
      mac.elems(prefix: "inbox-decision-option-").firstMatch, mac.elems(prefix: "inbox-toggle-")
    )
    for idx in 0..<toggles.count where !inboxOption.exists {
      toggles.element(boundBy: idx).coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: 160, dy: 12)).click()
      _ = inboxOption.appears(3)
    }
    mac.click(inboxOption, "inbox option")
    mac.assertRow("demo-question", contains: "Needs you", false)
    mac.contextMenu(questionRow, choose: "Archive")
    if mac.text("Archive running session?").appears(3) { mac.clickDialogButton("Archive") }
    XCTAssertTrue(questionRow.disappears())
    mac.click(id: "undo-action")
    XCTAssertTrue(questionRow.appears() && mac.elem("undo-banner").disappears())
    for (button, removed) in [("Cancel", false), ("Delete", true)] {
      mac.contextMenu(questionRow, choose: "Delete\u{2026}")
      mac.clickDialogButton(button)
      XCTAssertTrue(
        removed
          ? questionRow.disappears(15)
          : mac.app.sheets.firstMatch.disappears() && questionRow.exists)
    }
  }

  @MainActor func testNewSessionComposerStreamingQueueModelAndDecisions() {
    let mac = MacAppSession.launchDemo(self)
    defer { mac.app.terminate() }
    mac.openDemo("demo-question")
    let option = mac.elems(prefix: "decision-option-").firstMatch
    mac.click(option, "first option")
    XCTAssertTrue(option.disappears(15))
    mac.assertRow("demo-question", contains: "Needs you", false)
    mac.click(id: "sidebar-new-session")
    XCTAssertTrue(mac.elem("new-session-page").appears())
    let (folder, choose) = (mac.elem("new-session-folder"), mac.elem("folder-browser-choose"))
    mac.click(folder, "folder chip")
    mac.clickMenuItem("Browse Folders\u{2026}")
    XCTAssertTrue(choose.appears())
    mac.click(id: "folder-browser-row-demo")
    XCTAssertTrue(mac.waitUntil { choose.isEnabled })
    choose.click()
    XCTAssertTrue(choose.disappears() && mac.waitUntil { folder.label.contains("demo") })
    let chip = mac.elem("composer-configuration")
    mac.click(chip, "agent picker")
    mac.clickMenuItem("Sample Claude")
    XCTAssertTrue(mac.waitUntil { chip.label.contains("Sample Claude") })
    let firstMsg = "First message \(UUID().uuidString.prefix(6))"
    mac.send(firstMsg)
    XCTAssertTrue(
      mac.elems(prefix: "transcript-").firstMatch.appears(15)
        && mac.waitUntil { chip.label.contains("Claude Code") })
    mac.assertShows(firstMsg, timeout: 5)
    XCTAssertTrue(
      mac.text("sample reply").appears(60)
        && mac.elem("composer-stop").disappears(60))
    mac.click(chip, "model chip")
    mac.clickMenuItem("Sample Fast")
    XCTAssertTrue(mac.waitUntil(timeout: 15) { chip.label.contains("Sample Fast") })
    let replies = mac.app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH 'message-' AND identifier CONTAINS '-reply-'"))
    let (before, working) = (replies.count, mac.elem("transcript-working"))
    XCTAssertTrue(working.disappears(15))
    let followUp = "Follow up \(UUID().uuidString.prefix(6))"
    mac.send(followUp)
    XCTAssertTrue(working.appears(3))
    mac.assertShows(followUp)
    XCTAssertTrue(mac.waitUntil(timeout: 60) { replies.count > before })
    mac.startDemoSession("Summarize the open questions in detail")
    let stop = mac.elem("composer-stop")
    XCTAssertTrue(stop.appears(15))
    let queuedMsg = "Queued \(UUID().uuidString.prefix(6))"
    mac.focusComposer()
    mac.app.typeText(queuedMsg)
    let sendBtn = mac.elem("composer-send")
    if sendBtn.label == "Queue after this turn" {
      sendBtn.click()
    } else {
      mac.key(.return, [.command, .option])
    }
    let queued = mac.elems(prefix: "queued-").firstMatch
    XCTAssertTrue(
      queued.appears() && !mac.composerText.contains(queuedMsg)
        && queued.disappears(240) && mac.text(queuedMsg).appears(15))
    mac.startDemoSession("UI check \(UUID().uuidString.prefix(6)) in detail")
    XCTAssertTrue(stop.appears(15))
    mac.key(".", .command)
    XCTAssertTrue(stop.disappears(15))
    mac.assertRunning("after composer flows")
  }

  @MainActor func testSettingsCategoriesPreservationAndRelaunchPersistence() {
    let tabs = MacAppSession.scratchDir()
    var mac = MacAppSession.launchDemo(self, tabs: tabs)
    defer { mac.app.terminate() }
    mac.openDemo("demo-question")
    let draft = "draft \(UUID().uuidString.prefix(6))"
    mac.focusComposer()
    mac.app.typeText(draft)
    let (transcript, row, window) = (
      mac.elem("transcript-demo-question"), mac.row("demo-question"), mac.app.windows.firstMatch
    )
    let (windows, chatTabs, title) = (mac.app.windows.count, mac.tabs("chat").count, window.title)
    mac.click(id: "sidebar-settings")
    let back = mac.elem("settings-back")
    XCTAssertTrue(
      back.appears() && mac.app.windows.count == windows
        && mac.waitUntil { window.title == "Settings" } && !transcript.exists && !row.exists)
    for (cat, content): (String, XCUIElement) in [
      ("General", mac.elem("settings.submit-with-command-return")),
      ("Notifications", mac.elem("settings.notifications.play-sound")),
      ("Appearance", mac.elem("settings.appearance")),
      ("Terminal", mac.elem("settings.terminal-font-family")), ("Phone", mac.text("iPhone")),
      ("Servers", mac.elem("server-settings")),
      ("Local Server", mac.text("Start the server when Omnigent opens")),
      ("Advanced", mac.text("Reset Window Position")),
    ] {
      mac.click(id: "settings-category-\(cat)")
      XCTAssertTrue(content.appears(), "\(cat) wrong pane")
    }
    mac.shot("settings-advanced")
    mac.click(id: "settings-category-Notifications")
    let toggle = mac.elem("settings.notifications.play-sound")
    let beforeSound = String(describing: toggle.value ?? "")
    toggle.click()
    let toggled = mac.waitUntil { String(describing: toggle.value ?? "") != beforeSound }
    mac.app.typeText("zz")
    mac.click(back, "Back")
    let returned =
      transcript.appears() && row.exists && mac.composerText == draft
      && mac.tabs("chat").count == chatTabs && mac.waitUntil { window.title == title }
    mac.key(",", .command)
    let reopened = toggle.appears()
    mac.key(.escape)
    let escaped = transcript.appears()
    mac.key("q", .command)
    XCTAssertTrue(
      toggled && returned && reopened && escaped && mac.app.wait(for: .notRunning, timeout: 30))
    mac = MacAppSession.launchDemo(self, tabs: tabs)
    XCTAssertTrue(mac.elem("transcript-demo-question").appears(30))
    mac.key(",", .command)
    XCTAssertTrue(mac.elem("settings-back").appears())
    mac.click(id: "settings-category-Notifications")
    let relaunchedToggle = mac.elem("settings.notifications.play-sound")
    XCTAssertTrue(
      relaunchedToggle.appears()
        && beforeSound != String(describing: relaunchedToggle.value ?? ""))
    relaunchedToggle.click()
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
      mac.open(session)
      mac.key("b", [.command, .option])
      let omnibox = mac.elem("browser.omnibox")
      XCTAssertTrue(mac.tabs("browser").firstMatch.appears(20))
      mac.click(omnibox, "address field", timeout: 20)
      let address = url.absoluteString
      for _ in 0..<3 {
        mac.key("a", .command)
        mac.app.typeText(address)
        if mac.waitUntil(timeout: 2, { omnibox.value as? String == address }) { break }
      }
      mac.app.typeText("\r")
      XCTAssertTrue(mac.text(title).appears(30))
      mac.assertRunning("after loading page")
      mac.shot("browser-page")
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
      ).appending(path: "terminal-check-\(UUID().uuidString).txt")
      defer { try? FileManager.default.removeItem(at: marker) }
      let cmd = mac.app.menuBars.menuItems["New Shell"]
      _ = mac.waitUntil(timeout: 5) { cmd.exists && cmd.isEnabled }
      mac.key("t", [.command, .option])
      let (surface, ownTerminal) = (mac.elem("terminal-tab"), mac.elem("session-terminal"))
      XCTAssertTrue(
        mac.tabs("terminal").firstMatch.appears(30) && surface.appears(30)
          && mac.waitUntil(timeout: 30) {
            !mac.text("Attaching").exists && !mac.text("Connecting").exists
          })
      surface.click()
      mac.app.typeText("echo terminal-ok > '\(marker.path)'\r")
      XCTAssertTrue(
        mac.waitUntil(timeout: 30) { FileManager.default.fileExists(atPath: marker.path) })
      XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "terminal-ok\n")
      mac.key("`", .control)
      XCTAssertTrue(mac.elem("transcript-\(session)").appears())
      mac.key("`", .control)
      XCTAssertTrue(
        mac.waitUntil(timeout: 30) { ownTerminal.exists || (surface.exists && surface.isHittable) })
      mac.key("`", .control)
      XCTAssertTrue(
        mac.waitUntil(timeout: 10) {
          !ownTerminal.exists && !(surface.exists && surface.isHittable)
            && mac.elem("transcript-\(session)").exists
        })
    }
    #if OMNIGENT_CHROMIUM
      mac.key("b", [.command, .option])
      XCTAssertTrue(mac.tabs("browser").firstMatch.appears(20))
    #endif
    let tabCount = { mac.tabs("terminal").count + mac.tabs("browser").count }
    let ownTabs = tabCount()
    try XCTSkipIf(ownTabs == 0, "Neither browser nor terminal available.")
    for (target, want) in [(other, 0), (session, ownTabs)] {
      mac.open(target)
      XCTAssertTrue(mac.waitUntil { tabCount() == want })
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
    ] {
      mac.click(id: "inspector-tab-\(section)")
      XCTAssertTrue(content.appears(20), "\(section) empty")
    }
    for section in ["pullRequests", "agents"] {
      let tab = mac.elem("inspector-tab-\(section)")
      if tab.exists { tab.click() }
      mac.assertRunning(section)
    }
    mac.click(id: "inspector-tab-files")
    let (notes, filter) = (
      mac.elem("workspace.tree.row.notes.md"), mac.elem("workspace.tree.filter")
    )
    XCTAssertTrue(notes.appears(30))
    mac.click(filter, "filter")
    filter.typeText("README")
    XCTAssertTrue(notes.disappears(15))
    mac.click(id: "workspace.tree.row.README.md")
    XCTAssertTrue(mac.elem("workspace.viewer").appears(20))
    func clearDraft() {
      let remove = mac.app.buttons["Remove src/model/"]
      if remove.exists { remove.click() }
      mac.focusComposer()
      mac.key("a", .command)
      mac.key(.delete)
    }
    clearDraft()
    mac.app.typeText("@")
    XCTAssertTrue(mac.elem("composer-completions").appears(20))
    for id in ["composer-completion-@src/", "composer-completion-attach-@src/model/"] {
      mac.click(id: id, timeout: 20)
    }
    XCTAssertTrue(mac.elem("composer-mention-src/model/").appears())
    clearDraft()
    XCTAssertTrue(
      mac.elem("composer-mention-src/model/").disappears() && mac.composerText.isEmpty)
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
    mac.open(session)
    let back = mac.elem("connection.reconnected")
    XCTAssertFalse(back.appears(3))
    proxy.stop()
    XCTAssertTrue(mac.elem("connection.reconnecting").appears(20))
    mac.shot("reconnect-disconnected")
    try proxy.start()
    XCTAssertTrue(back.appears(20))
    mac.shot("reconnect-reconnected")
    XCTAssertTrue(back.disappears() && mac.elem("transcript-\(session)").exists)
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
