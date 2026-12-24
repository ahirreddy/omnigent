import XCTest

// Shared by OmnigentMacUITests (Developer ID, OMNIGENT_CHROMIUM) and
// OmnigentMacAppStoreUITests (App Store). Needs no external server.

final class OmnigentMacUITests: XCTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }

  /// Launches with no default server or restored windows and verifies the connect form renders.
  @MainActor
  func testLaunchShowsConnectForm() {
    let app = XCUIApplication()
    app.launchArguments =
      ["-desktop.defaultServerURL", "", "-ApplePersistenceIgnoreState", "YES"]
      + MacLiveUITestSupport.noLocalServerArguments
    app.launch()
    defer { app.terminate() }

    XCTAssertTrue(app.windows.firstMatch.appears(within: 10))
    XCTAssertTrue(app.buttons["auth.connect"].appears(within: 10))
    XCTAssertTrue(app.textFields["auth.server-url"].exists)
  }
}

/// Core Mac workflows on the offline demo server: palette, streaming + stop, tabs, split view,
/// sidebar/inspector toggles, multi-window, relaunch restoration, drafts, approvals, and inbox.
final class MacDemoWorkflowUITests: XCTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }

  @MainActor
  func testPaletteSearchesClosesAndOpensASession() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-notes", in: app)

    let palette = live.element("command-palette", in: app)
    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(palette.appears(within: 10), "no palette")
    app.typeText("design")
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(palette.disappears(within: 10), "Escape left the palette open")

    app.typeKey("k", modifierFlags: .command)
    XCTAssertTrue(palette.appears(within: 10), "no palette")
    app.typeText("Choose the first release")
    XCTAssertTrue(
      live.elements(prefix: "palette-result-", in: app).firstMatch.appears(within: 10),
      "no result")
    app.typeKey(.return, modifierFlags: [])
    XCTAssertTrue(palette.disappears(within: 10), "the palette stayed")
    XCTAssertTrue(
      live.element("transcript-demo-question", in: app).appears(within: 15),
      "the palette did not open the session")
    live.assertRunning(app, "after palette navigation")
  }

  @MainActor
  func testSendingStreamsAReplyThatStopStops() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }

    let message = "UI check \(UUID().uuidString.prefix(6)) in detail"
    live.startDemoSession(message, in: app)
    let stop = live.element("composer-stop", in: app)
    XCTAssertTrue(stop.appears(within: 15), "the demo agent never started replying")
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(stop.disappears(within: 15), "Command-Period did not stop the reply")
    live.assertRunning(app, "after stopping the reply")
  }

  @MainActor
  func testTabsOpenCloseReopenCycleAndStayPerSession() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-notes", in: app)
    let newTabs = live.tabs("newTab", in: app)
    let before = newTabs.count

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(live.waitUntil { newTabs.count == before + 1 }, "Command-T opened no tab")
    app.typeKey("w", modifierFlags: .command)
    XCTAssertTrue(live.waitUntil { newTabs.count == before }, "Command-W left the tab open")
    app.typeKey("t", modifierFlags: [.command, .shift])
    live.assertRunning(app, "after reopening a tab")

    app.typeKey("t", modifierFlags: .command)
    XCTAssertTrue(live.waitUntil { newTabs.count >= 1 }, "Command-T opened no tab")
    for _ in 0..<2 { app.typeKey("]", modifierFlags: [.command, .shift]) }
    for _ in 0..<2 { app.typeKey("[", modifierFlags: [.command, .shift]) }
    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(
      live.element("transcript-demo-notes", in: app).appears(within: 10),
      "Command-1 did not select the chat tab")

    // Another session does not inherit the tab; switching back restores it.
    live.openDemo("demo-question", in: app)
    XCTAssertTrue(
      live.waitUntil { !newTabs.firstMatch.exists }, "the other session shows the first's tab")
    live.clickTitle(of: live.row("demo-notes", in: app), "the first session")
    XCTAssertTrue(live.waitUntil { newTabs.count >= 1 }, "coming back lost the tab")
    live.assertRunning(app, "after cycling tabs")
  }

  @MainActor
  func testTabOverviewOpensAndCloses() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-notes", in: app)
    app.typeKey("t", modifierFlags: .command)

    app.typeKey("\\", modifierFlags: [.command, .shift])
    let sheet = live.element("tab-overview-done", in: app)
    XCTAssertTrue(sheet.appears(within: 10), "no tab overview")
    XCTAssertGreaterThanOrEqual(live.elements(prefix: "tab-overview-row-", in: app).count, 2)
    live.click(sheet, "Done")
    XCTAssertTrue(sheet.disappears(within: 10), "Done left the overview open")
    live.assertRunning(app, "after the tab overview")
  }

  @MainActor
  func testSplitViewOpensAndCloses() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-notes", in: app)
    app.typeKey("t", modifierFlags: .command)

    let divider = live.element("tab-split-divider", in: app)
    app.typeKey("\\", modifierFlags: .command)
    XCTAssertTrue(divider.appears(within: 10), "Command-Backslash did not split")
    app.typeKey(.leftArrow, modifierFlags: [.command, .option])
    app.typeKey(.rightArrow, modifierFlags: [.command, .option])
    app.typeKey("\\", modifierFlags: .command)
    XCTAssertTrue(divider.disappears(within: 10), "the split did not close")
    live.assertRunning(app, "after the split")
  }

  @MainActor
  func testSidebarAndInspectorToggle() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-notes", in: app)

    let sidebar = live.element("sidebar", in: app)
    XCTAssertTrue(sidebar.appears(within: 10))
    app.typeKey("s", modifierFlags: [.command, .control])
    XCTAssertTrue(sidebar.disappears(within: 10), "the sidebar did not hide")
    app.typeKey("s", modifierFlags: [.command, .control])
    XCTAssertTrue(sidebar.appears(within: 10), "the sidebar did not come back")

    let inspector = live.inspectorTabs(in: app)
    let shown = inspector.exists
    app.typeKey("i", modifierFlags: [.command, .option])
    XCTAssertTrue(
      live.waitUntil { inspector.exists != shown }, "Option-Command-I did not toggle the inspector")
    app.typeKey("i", modifierFlags: [.command, .option])
    XCTAssertTrue(live.waitUntil { inspector.exists == shown }, "the inspector did not toggle back")
    live.assertRunning(app, "after the sidebar and inspector")
  }

  @MainActor
  func testNewWindowAndOpenInNewWindow() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-notes", in: app)
    let windows = app.windows.count

    app.typeKey("n", modifierFlags: [.command, .shift])
    XCTAssertTrue(live.waitUntil(timeout: 20) { app.windows.count == windows + 1 }, "no new window")
    app.typeKey("w", modifierFlags: [.command, .shift])
    XCTAssertTrue(live.waitUntil { app.windows.count == windows }, "the new window did not close")

    live.contextMenu(live.row("demo-question", in: app), choose: "Open in New Window", in: app)
    XCTAssertTrue(
      live.waitUntil(timeout: 20) { app.windows.count == windows + 1 },
      "Open in New Window opened no window")
    XCTAssertTrue(
      live.element("transcript-demo-question", in: app).appears(within: 20),
      "the window does not show the session")
    live.assertRunning(app, "after opening windows")
  }

  @MainActor
  func testRelaunchRestoresTheOpenSession() {
    let live = MacLiveUITestSupport(self)
    let tabs = MacLiveUITestSupport.scratchDirectory()
    var app = live.launchDemo(tabs: tabs)
    defer { app.terminate() }
    live.openDemo("demo-question", in: app)
    live.quit(app)

    app = live.launchDemo(tabs: tabs)
    XCTAssertTrue(
      live.element("transcript-demo-question", in: app).appears(within: 30),
      "the relaunch did not restore the session")
  }

  @MainActor
  func testDraftsStayWithTheirSession() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-question", in: app)

    let draft = "draft \(UUID().uuidString.prefix(6))"
    let input = live.element("composer-input", in: app)
    live.click(input, "the composer")
    app.typeText(draft)
    live.openDemo("demo-design", in: app)
    XCTAssertFalse(
      (input.value as? String ?? "").contains(draft), "the draft followed into another session")
    live.openDemo("demo-question", in: app)
    XCTAssertTrue(
      live.waitUntil { (input.value as? String ?? "").contains(draft) },
      "the draft was lost: \(input.value ?? "nil")")
    live.assertRunning(app, "after switching sessions")
  }

  @MainActor
  func testApprovingAndAnsweringRequestsInTheTranscript() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }

    live.openDemo("demo-design", in: app)
    live.assertRow("demo-design", in: app, contains: "Needs you")
    let approve = live.elements(prefix: "approval-approve-", in: app).firstMatch
    live.click(approve, "Approve")
    XCTAssertTrue(approve.disappears(within: 15), "the request stayed")
    live.assertRow("demo-design", in: app, contains: "Needs you", false)

    live.openDemo("demo-question", in: app)
    let option = live.elements(prefix: "decision-option-", in: app).firstMatch
    live.click(option, "the first option")
    XCTAssertTrue(option.disappears(within: 15), "the question stayed")
    live.assertRow("demo-question", in: app, contains: "Needs you", false)
  }

  @MainActor
  func testInboxOpensAndResolvesAQuestion() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.waitForDemoSessions(in: app)
    live.click(live.element("sidebar-inbox", in: app), "Inbox")
    XCTAssertTrue(live.element("inbox", in: app).appears(within: 15), "no Inbox")

    let option = live.elements(prefix: "inbox-decision-option-", in: app).firstMatch
    let toggles = live.elements(prefix: "inbox-toggle-", in: app)
    for index in 0..<toggles.count where !option.exists {
      toggles.element(boundBy: index).coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: 160, dy: 12)).click()
      _ = option.appears(within: 3)
    }
    XCTAssertTrue(option.appears(within: 10), "no inbox question option")
    option.click()
    live.assertRow("demo-question", in: app, contains: "Needs you", false)
  }
}
