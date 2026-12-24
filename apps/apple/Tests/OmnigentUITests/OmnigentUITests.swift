import XCTest

/// Core iPhone and iPad E2E smoke flows against the offline demo server (no external server
/// required): connect form launch, session list, composer lifecycle, project board navigation,
/// per-session tabs, and the Safari-style tab overview.
final class OmnigentUITests: XCTestCase {
  @MainActor
  func testLaunchShowsConnectForm() {
    let app = XCUIApplication()
    app.launchArguments = ["-omnigent.lastServer", "", "-ApplePersistenceIgnoreState", "YES"]
    app.launch()

    XCTAssertTrue(app.buttons["auth.connect"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.textFields["auth.server-url"].exists)
  }

  @MainActor
  func testDemoOpensSessionsOnCleanLaunch() {
    let support = LiveServerUITestSupport(self)
    let app = support.launchDemo()
    let newSession = support.element("sidebar-new-session", in: app)
    support.showSidebar(app, until: newSession)
    XCTAssertTrue(newSession.exists, "the demo did not open to sessions")
    XCTAssertFalse(app.buttons["auth.connect"].exists, "the demo showed the Connect screen")
  }

  @MainActor
  func testComposerStatesOnTouch() {
    let support = LiveServerUITestSupport(self)
    let app = support.launchDemo(extra: ["-omnigent.lastServer", "http://127.0.0.1:6767"])
    let newSession = support.element("sidebar-new-session", in: app)
    support.showSidebar(app, until: newSession)
    support.tap(newSession, "New Session", timeout: 15)

    let input = app.textViews["composer-input"].firstMatch
    XCTAssertTrue(input.waitForExistence(timeout: 10))
    support.type("Summarize the open questions", into: input)
    app.buttons["composer-send"].tap()

    let stop = app.buttons["composer-stop"]
    if stop.waitForExistence(timeout: 10) {
      let running = app.textViews["composer-input"].firstMatch
      support.type("Also list the risks", into: running)
      if stop.exists { XCTAssertTrue(app.buttons["composer-send"].exists) }
      XCTAssertTrue(stop.waitForNonExistence(timeout: 60))
    }

    support.openDemo("demo-design", in: app)
    XCTAssertTrue(app.textViews["composer-input"].firstMatch.waitForExistence(timeout: 10))
    support.shot("composer-pending")
  }

  @MainActor
  func testOfflineProjectBoardOpensItsConversation() {
    let support = LiveServerUITestSupport(self)
    let app = support.launchDemo()
    let directory = support.element("phone-sidebar-projects", in: app)
    let project = support.element("sidebar-project-demo-mobile", in: app)
    if !directory.waitForExistence(timeout: 3), !project.exists {
      support.showSidebar(app, until: project)
    }
    if directory.exists { directory.tap() }
    XCTAssertTrue(project.waitForExistence(timeout: 10))
    project.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
    let lane = support.element("project-board-lane-tab-needsAttention", in: app)
    if lane.waitForExistence(timeout: 2) { lane.tap() }
    let card = support.element("project-board-card-demo-design", in: app)
    support.tap(card, "the project card")
    XCTAssertTrue(app.textViews["composer-input"].waitForExistence(timeout: 8))
  }

  @MainActor
  func testSwitchingSessionsSwapsTheirTabs() {
    let support = LiveServerUITestSupport(self)
    let app = support.launchDemo()
    support.openDemo("demo-design", in: app)
    openBrowserTab(support, in: app)
    let browser = support.element("browser.tab", in: app)
    XCTAssertTrue(browser.waitForExistence(timeout: 10), "the browser tab did not open")
    XCTAssertEqual(otherTabs(support, in: app), 1, "the first session has no browser tab")

    support.openDemo("demo-question", in: app)
    XCTAssertFalse(browser.waitForExistence(timeout: 2), "the browser stayed on screen")
    XCTAssertEqual(otherTabs(support, in: app), 0, "the other session shows the first one's tab")

    support.openDemo("demo-design", in: app)
    XCTAssertTrue(browser.waitForExistence(timeout: 10), "coming back lost the browser tab")
    XCTAssertEqual(otherTabs(support, in: app), 1, "the first session's tabs did not come back")
  }

  @MainActor
  func testOverviewShowsTheSessionsTabsAsCards() {
    let support = LiveServerUITestSupport(self)
    let app = support.launchDemo()
    support.openDemo("demo-design", in: app)
    openOverview(support, in: app)
    support.tap(app.buttons["tab-overview-new"], "New Tab in the overview")
    support.tap(support.element("newtab-browser", in: app), "Browser on the new-tab page")

    openOverview(support, in: app)
    let cards = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'tab-overview-row-'"))
    let closeButtons = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'tab-overview-close-'"))
    XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5), "the overview shows no cards")
    XCTAssertEqual(cards.count, 2, "one card each for the chat and the browser")
    XCTAssertEqual(closeButtons.count, 1, "the primary chat's card offers a close button")

    closeButtons.firstMatch.tap()
    XCTAssertTrue(
      support.waitUntil(timeout: 5) { cards.count == 1 },
      "closing a card left \(cards.count) cards")
    XCTAssertEqual(closeButtons.count, 0)

    cards.firstMatch.tap()
    XCTAssertTrue(
      support.element("tab-overview-sheet", in: app).waitForNonExistence(timeout: 5),
      "the overview stayed open")
  }

  @MainActor
  private func openBrowserTab(_ support: LiveServerUITestSupport, in app: XCUIApplication) {
    if support.isPhone {
      support.tap(app.buttons["phone-new-tab"], "New Tab")
      support.tap(support.element("newtab-browser", in: app), "Browser on the new-tab page")
    } else {
      support.tap(app.buttons["tab-new"], "New Tab in the strip")
      let browser = app.buttons.matching(
        NSPredicate(format: "identifier == 'tab-new-browser' OR label == 'Browser'")
      ).firstMatch
      support.tap(browser, "Browser in the + menu")
    }
  }

  @MainActor
  private func otherTabs(_ support: LiveServerUITestSupport, in app: XCUIApplication) -> Int {
    guard support.isPhone else {
      return app.descendants(matching: .any)
        .matching(NSPredicate(format: "identifier BEGINSWITH 'tab-browser-'")).count
    }
    app.openPhoneTabOverview()
    let rows = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH 'tab-overview-row-'"))
    XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5), "the tab overview is empty")
    let count = rows.count - 1
    support.tap(app.buttons["tab-overview-done"], "Done in the tab overview")
    return count
  }

  @MainActor
  private func openOverview(_ support: LiveServerUITestSupport, in app: XCUIApplication) {
    if support.isPhone {
      app.openPhoneTabOverview()
    } else {
      support.tap(app.buttons["tab-overview"], "the strip's overview menu")
      support.tap(app.buttons["Show All Tabs"], "Show All Tabs")
    }
    XCTAssertTrue(
      support.element("tab-overview-sheet", in: app).waitForExistence(timeout: 5),
      "the overview did not open")
  }
}
