import XCTest

/// Core iPhone and iPad shell journeys against a local server: server switcher, deep links and
/// pairing codes, New Session form controls, Settings navigation, and command palette search.
final class PadShellUITests: XCTestCase {
  @MainActor
  func testServerMenuLeavesAndReturnsToANoAuthServer() throws {
    let support = LiveServerUITestSupport(self)
    try XCTSkipIf(support.isPhone, "iPad layout only")
    let app = support.launch()
    let switcher = support.element("server-switcher", in: app)
    support.tap(switcher, "the server switcher", timeout: 30)
    support.tap(app.buttons["Connect to New Server\u{2026}"], "Connect to New Server", timeout: 5)

    XCTAssertTrue(
      app.buttons["auth.connect"].waitForExistence(timeout: 10), "the server list did not show")
    let recent = app.descendants(matching: .any)
      .matching(NSPredicate(format: "label CONTAINS '127.0.0.1'")).firstMatch
    support.tap(recent, "the recent server", timeout: 5)
    XCTAssertTrue(switcher.waitForExistence(timeout: 30), "did not reconnect from the recents")
  }

  @MainActor
  func testDeepLinkOpensTheSessionAndPairingCodesStillConfirm() throws {
    let support = LiveServerUITestSupport(self)
    let sessionID =
      try ProcessInfo.processInfo.environment["OMNIGENT_SESSION"]
      ?? support.fixtureSession()
    let app = support.launch()
    let connected = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier == 'server-switcher' OR identifier BEGINSWITH 'transcript-'")
    ).firstMatch
    XCTAssertTrue(connected.waitForExistence(timeout: 30), "the server did not connect")

    let link = try XCTUnwrap(
      LiveServerUITestSupport.sessionLink(server: support.server, sessionID: sessionID))
    try support.openURL(link)
    XCTAssertTrue(
      support.element("transcript-\(sessionID)", in: app).waitForExistence(timeout: 20),
      "the link did not open the session")

    let encoded = try XCTUnwrap(
      support.server.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
      "unencodable server")
    try support.openURL("omnigent:pair?v=1&server=\(encoded)")
    XCTAssertTrue(
      support.element("pairing.host", in: app).waitForExistence(timeout: 10),
      "the pairing code was not confirmed")
    support.shot("deep-link-pairing")
  }
}

/// iPad New Session page controls and session creation against the local server.
final class PadNewSessionUITests: XCTestCase {
  @MainActor
  func testEveryNewSessionControlAnswersTaps() throws {
    let support = LiveServerUITestSupport(self)
    try XCTSkipIf(support.isPhone, "iPad layout only")
    let app = support.launch()
    support.showSessionList(app)
    support.tap(support.element("sidebar-new-session", in: app), "New Session")
    XCTAssertTrue(support.element("new-session-page", in: app).waitForExistence(timeout: 15))

    checkApprovalChip(support, app)
    checkAgentMenu(support, app)
    checkFolderChip(support, app)

    let input = app.textViews["composer-input"]
    support.tap(input, "the composer")
    support.type("UI test: start a session from the iPad page", into: input)
    support.tap(app.buttons["composer-send"], "Start")
    XCTAssertTrue(
      support.element(prefix: "transcript-", in: app).waitForExistence(timeout: 30),
      "Start did not open the new session")
    support.shot("new-session-started")
  }

  @MainActor
  private func checkApprovalChip(_ support: LiveServerUITestSupport, _ app: XCUIApplication) {
    let chip = support.element("composer-approval-mode", in: app)
    support.tap(chip, "the approval chip", timeout: 15)
    let readOnly = app.buttons["Read only"]
    XCTAssertTrue(readOnly.waitForExistence(timeout: 5), "the approval menu did not open")
    let before = chip.label
    let choice = before.hasSuffix("Read only") ? app.buttons["Auto-edit"] : readOnly
    choice.tap()
    XCTAssertTrue(support.waitUntil { chip.label != before }, "picking a mode left \(before)")
  }

  @MainActor
  private func checkAgentMenu(_ support: LiveServerUITestSupport, _ app: XCUIApplication) {
    let menu = support.element("composer-configuration", in: app)
    support.tap(menu, "the agent picker")
    let harness = app.buttons["codex-native-ui"]
    XCTAssertTrue(harness.waitForExistence(timeout: 5), "the agent picker did not open")
    harness.tap()
    XCTAssertTrue(harness.waitForNonExistence(timeout: 5), "picking a harness left the menu")
    support.tap(menu, "the agent picker, again")
    XCTAssertTrue(harness.waitForExistence(timeout: 5), "the agent picker did not reopen")
    support.dismissMenu(app)
    XCTAssertTrue(harness.waitForNonExistence(timeout: 5), "the agent picker did not close")
  }

  @MainActor
  private func checkFolderChip(_ support: LiveServerUITestSupport, _ app: XCUIApplication) {
    let folder = support.element("new-session-folder", in: app)
    let browse = app.buttons["Browse Folders\u{2026}"]
    for _ in 0..<3 where !browse.exists {
      support.tap(folder, "the folder chip")
      _ = browse.waitForExistence(timeout: 5)
    }
    support.tap(browse, "Browse Folders")
    let choose = app.buttons["folder-browser-choose"]
    XCTAssertTrue(choose.waitForExistence(timeout: 10), "the folder browser did not open")
    XCTAssertTrue(support.waitUntil { choose.isEnabled }, "the folder browser loaded no folder")
    choose.tap()
    XCTAssertTrue(choose.waitForNonExistence(timeout: 5), "Choose did not close the browser")
    XCTAssertFalse(folder.label.hasSuffix("none"), "Choose set no folder: \(folder.label)")
  }
}

/// Settings navigation and command palette search on iPhone and iPad against a live server.
final class PhoneSettingsUITests: XCTestCase {
  private static let rows =
    ["general", "appearance", "notifications", "terminal"].map { "settings-page-\($0)" }
    + [
      "account", "harnesses", "customAgents", "mcp", "integrations", "git", "importSessions",
      "members", "policies", "sharing", "archived",
    ].map { "server-settings-pane-\($0)" }

  @MainActor
  func testEveryPageOpens() throws {
    guard let server = ProcessInfo.processInfo.environment["OMNIGENT_E2E_SERVER_URL"] else {
      throw XCTSkip("Set TEST_RUNNER_OMNIGENT_E2E_SERVER_URL to run.")
    }
    let support = LiveServerUITestSupport(self)
    let app = XCUIApplication()
    app.launchArguments += ["-omnigent.lastServer", server] + LiveServerUITestSupport.freshStateArguments
    app.launch()
    XCUIDevice.shared.orientation = .portrait

    support.showSessionList(app)
    support.tap(app.buttons["server-switcher"], "the server menu", timeout: 15)
    support.tap(app.buttons["sidebar-settings-screen"], "Settings", timeout: 5)
    let settings = support.element("settings-screen", in: app)
    XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings did not open")

    var opened: [String] = []
    for row in Self.rows {
      guard let cell = find(row, in: settings, app: app) else { continue }
      cell.tap()
      let back = app.navigationBars.buttons.element(boundBy: 0)
      XCTAssertTrue(back.waitForExistence(timeout: 10), "\(row) did not push")
      back.tap()
      opened.append(row.components(separatedBy: "-").last ?? row)
    }
    XCTAssertTrue(opened.contains("general") && opened.contains("harnesses"), "\(opened)")

    app.buttons["settings-done"].tap()
    XCTAssertTrue(settings.waitForNonExistence(timeout: 10))
    support.tap(app.buttons["sidebar-search"], "the palette button")
    app.typeText("Settings")
    support.tap(
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'Settings'")).firstMatch,
      "Go to Settings", timeout: 5)
    XCTAssertTrue(settings.waitForExistence(timeout: 10), "Go to Settings did not open")
    support.shot("settings-palette")
  }

  @MainActor
  func testPaletteSearchShowsMore() throws {
    let support = LiveServerUITestSupport(self)
    _ = try support.fixtureSession()
    let app = support.launch()
    support.showSessionList(app)
    support.tap(support.element("sidebar-search", in: app), "the palette button")
    XCTAssertTrue(
      support.element("palette-search", in: app).waitForExistence(timeout: 15),
      "the palette did not open")
    app.typeText("Fix")
    let showMore = support.element("palette-show-more", in: app)
    let searching = support.element("palette-searching", in: app)
    let list = support.element("command-palette", in: app).collectionViews.firstMatch
    XCTAssertTrue(
      support.waitUntil(timeout: 120) {
        if !showMore.exists, !searching.exists { scrollDown(list) }
        return showMore.exists && !searching.exists
      }, "the search never offered Show more")
    let before = resultIdentifiers(app)
    showMore.tap()
    XCTAssertTrue(
      support.waitUntil(timeout: 120) {
        if !searching.exists { scrollDown(list) }
        return !searching.exists && !resultIdentifiers(app).isSubset(of: before)
      }, "Show more listed nothing new")
    XCTAssertFalse(support.element("palette-search-retry", in: app).exists, "the search failed")
  }

  @MainActor
  private func find(_ identifier: String, in settings: XCUIElement, app: XCUIApplication)
    -> XCUIElement?
  {
    let cell = app.descendants(matching: .any)[identifier]
    let list = settings.collectionViews.firstMatch
    for _ in 0..<3 {
      if cell.exists, cell.isHittable { return cell }
      list.swipeUp()
    }
    return cell.exists && cell.isHittable ? cell : nil
  }

  @MainActor
  private func resultIdentifiers(_ app: XCUIApplication) -> Set<String> {
    let results = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH 'palette-result-'"))
    return Set(results.allElementsBoundByIndex.map(\.identifier))
  }

  @MainActor
  private func scrollDown(_ list: XCUIElement) {
    let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
    start.press(
      forDuration: 0.05,
      thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
  }
}
