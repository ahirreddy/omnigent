import UIKit
import XCTest

/// iPhone conversation geometry and composer behavior against the offline demo server, in chat
/// and CLI styles: the demo opens to sessions on a clean launch, a short transcript starts under
/// the navigation bar, a read-only session shows no field, the first tap on the composer focuses
/// it, and the new-session composer sits on the keyboard.
///
/// Set `TEST_RUNNER_PHONE_SHOTS_DIR` to also write each state as `<prefix>-<style>-<state>.png`
/// there (prefix from `TEST_RUNNER_PHONE_SHOTS_PREFIX`).
final class PhoneConversationUITests: XCTestCase {
  /// The most a short transcript's first message may sit below the navigation bar.
  private let maximumTopGap: CGFloat = 48
  /// The navigation bar's height with an inline title and subtitle.
  private let maximumBarHeight: CGFloat = 80
  /// The most the new-session composer may float above the keyboard's frame, which starts below
  /// the 44 pt predictive bar: the bar plus at most 16 pt of clearance.
  private let maximumKeyboardGap: CGFloat = 60

  @MainActor
  func testDemoOpensSessionsOnCleanLaunch() throws {
    let app = launch(style: "chat")
    let newSession = app.descendants(matching: .any)["sidebar-new-session"].firstMatch
    try showSidebar(app, until: newSession)
    XCTAssertTrue(newSession.exists, "the demo did not open to sessions")
    XCTAssertFalse(app.buttons["auth.connect"].exists, "the demo showed the Connect screen")
  }

  @MainActor
  func testOfflineProjectBoardOpensItsConversation() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-OmnigentDemo"] + LiveServerUITestSupport.freshStateArguments
    app.launch()
    let elements = app.descendants(matching: .any)
    let directory = elements["phone-sidebar-projects"].firstMatch
    let project = elements["sidebar-project-demo-mobile"].firstMatch
    if !directory.waitForExistence(timeout: 3), !project.exists {
      try showSidebar(app, until: project)
    }
    if directory.exists { directory.tap() }
    XCTAssertTrue(project.waitForExistence(timeout: 10))
    project.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
    let lane = elements["project-board-lane-tab-needsAttention"].firstMatch
    if lane.waitForExistence(timeout: 2) { lane.tap() }
    let card = elements["project-board-card-demo-design"].firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 10))
    card.tap()
    XCTAssertTrue(app.textViews["composer-input"].waitForExistence(timeout: 8))
  }

  @MainActor
  func testShortTranscriptStartsUnderTheBarAndReadOnlyHasNoField() throws {
    try skipUnlessPhone()
    for style in ["chat", "cli"] {
      let app = launch(style: style)
      try open("demo-notes", in: app)
      let message = app.descendants(matching: .any)["message-notes-request"]
      guard message.waitForExistence(timeout: 10) else {
        try shot(app, style, "read-only-not-opened")
        XCTFail("\(style): the read-only session did not open")
        continue
      }
      // Let the first layout and the initial scroll settle.
      sleep(1)
      let bar = app.navigationBars.firstMatch
      // An inline title: no large-title band between the bar's buttons and the transcript.
      XCTAssertLessThanOrEqual(bar.frame.height, maximumBarHeight, "\(style): a band under the bar")
      let gap = message.frame.minY - bar.frame.maxY
      XCTAssertLessThanOrEqual(gap, maximumTopGap, "\(style): \(gap) pt between bar and message")
      XCTAssertFalse(
        app.textViews["composer-input"].exists, "\(style): a read-only session shows a field")
      XCTAssertTrue(app.descendants(matching: .any)["composer-read-only"].exists)
      try shot(app, style, "read-only-short")
    }
  }

  @MainActor
  func testFirstComposerTapFocuses() throws {
    try skipUnlessPhone()
    for style in ["chat", "cli"] {
      let app = launch(style: style)
      try open("demo-question", in: app)
      let input = app.textViews["composer-input"]
      XCTAssertTrue(input.waitForExistence(timeout: 10))
      input.tap()
      XCTAssertTrue(
        app.keyboards.firstMatch.waitForExistence(timeout: 3), "\(style): the first tap was refused"
      )
      try shot(app, style, "first-tap")
    }
  }

  @MainActor
  func testNewSessionComposerSitsOnTheKeyboard() throws {
    try skipUnlessPhone()
    for style in ["chat", "cli"] {
      let app = launch(style: style)
      let newSession = app.descendants(matching: .any)["sidebar-new-session"].firstMatch
      try showSidebar(app, until: newSession)
      newSession.tap()
      let input = app.textViews["composer-input"]
      XCTAssertTrue(input.waitForExistence(timeout: 10))
      try shot(app, style, "new-session")
      input.tap()
      let keyboard = app.keyboards.firstMatch
      XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
      input.typeText("Summarize the open questions")
      sleep(1)
      let composer = app.descendants(matching: .any)["composer"].firstMatch
      let gap = keyboard.frame.minY - composer.frame.maxY
      XCTAssertLessThanOrEqual(gap, maximumKeyboardGap, "\(style): \(gap) pt above the keyboard")
      try shot(app, style, "new-session-typing")
    }
  }

  @MainActor
  func testFirstExchangeStartsUnderTheBar() throws {
    try skipUnlessPhone()
    for style in ["chat", "cli"] {
      let app = launch(style: style)
      let newSession = app.descendants(matching: .any)["sidebar-new-session"].firstMatch
      try showSidebar(app, until: newSession)
      newSession.tap()
      let input = app.textViews["composer-input"]
      XCTAssertTrue(input.waitForExistence(timeout: 10))
      input.tap()
      input.typeText("Summarize the open questions")
      app.buttons["composer-send"].tap()
      let first = app.descendants(matching: .any)
        .matching(NSPredicate(format: "identifier BEGINSWITH 'message-'")).firstMatch
      XCTAssertTrue(first.waitForExistence(timeout: 15))
      _ = app.buttons["composer-stop"].waitForNonExistence(timeout: 60)
      // Hide the keyboard so the whole transcript shows.
      app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH 'transcript-'"))
        .firstMatch.swipeDown()
      sleep(1)
      let gap = first.frame.minY - app.navigationBars.firstMatch.frame.maxY
      XCTAssertLessThanOrEqual(gap, maximumTopGap, "\(style): \(gap) pt between bar and message")
      try shot(app, style, "first-exchange")
    }
  }

  // MARK: Helpers

  /// A clean demo launch: no saved server, no restored state.
  @MainActor
  private func launch(style: String) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += [
      "-OmnigentDemo", "-ApplePersistenceIgnoreState", "YES",
      "-omnigent:transcript-style", style,
    ]
    // `TEST_RUNNER_PHONE_THEME` (light or dark) sets the app's appearance.
    if let theme = ProcessInfo.processInfo.environment["PHONE_THEME"] {
      app.launchArguments += ["-web-theme", theme]
    }
    app.launch()
    XCUIDevice.shared.orientation = .portrait
    return app
  }

  /// Opens a demo session from the sidebar.
  @MainActor
  private func open(_ sessionID: String, in app: XCUIApplication) throws {
    let row = app.descendants(matching: .any)["session-row-\(sessionID)"]
    try showSidebar(app, until: row)
    XCTAssertTrue(row.exists, "no row for \(sessionID)")
    // Tap near the row's top: on a small phone the floating search field covers its lower half.
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.15)).tap()
  }

  /// Goes back until `element` shows: the app reopens the tab it showed last.
  @MainActor
  private func showSidebar(_ app: XCUIApplication, until element: XCUIElement) throws {
    for _ in 0..<3 where !element.waitForExistence(timeout: 8) {
      let toggle = app.buttons["phone-sidebar-toggle"].firstMatch
      if toggle.exists, toggle.label == "Open sidebar" {
        toggle.tap()
        return
      }
      let back = app.navigationBars.buttons["BackButton"]
      guard back.exists else {
        try shot(app, "navigation", "no-back-button")
        return
      }
      back.tap()
    }
  }

  @MainActor
  private func skipUnlessPhone() throws {
    guard UIDevice.current.userInterfaceIdiom == .phone else {
      throw XCTSkip("iPhone layout only")
    }
  }

  @MainActor
  private func shot(_ app: XCUIApplication, _ style: String, _ state: String) throws {
    let screenshot = XCUIScreen.main.screenshot()
    let attachment = XCTAttachment(screenshot: screenshot)
    attachment.name = "\(style)-\(state)"
    attachment.lifetime = .keepAlways
    add(attachment)
    let environment = ProcessInfo.processInfo.environment
    guard let directory = environment["PHONE_SHOTS_DIR"] else { return }
    let prefix = environment["PHONE_SHOTS_PREFIX"] ?? "phone"
    try screenshot.pngRepresentation.write(
      to: URL(fileURLWithPath: directory).appendingPathComponent("\(prefix)-\(style)-\(state).png"))
  }
}

extension PhoneConversationUITests {
  @MainActor
  func testDuoSessionControlsFollowOrientationWhileTyping() throws {
    let app = try openDuoDesignSession()
    let elements = app.descendants(matching: .any)
    let input = app.textViews["composer-input"]
    XCTAssertTrue(input.waitForExistence(timeout: 8))
    let controls = ["model", "effort", "approvals"].map {
      elements["session-toolbar-\($0)"].firstMatch
    }
    let bounds = app.windows.firstMatch.frame
    let portrait = bounds.height > bounds.width
    if !portrait {
      for control in controls { XCTAssertTrue(control.waitForExistence(timeout: 5)) }
      let inspector = app.buttons["toggle-inspector"].firstMatch
      XCTAssertTrue(inspector.isHittable)
      XCTAssertLessThan(inspector.frame.midY, controls[0].frame.midY)
    }
    checkControlPlacement(in: app, toolbar: controls)
    checkOpenChatGeometry(in: app)
    try shot(app, "duo", "session-controls")
    let draft = "Check the conversation controls"
    input.tap()
    input.typeText(draft)
    checkControlPlacement(in: app, toolbar: controls)
    input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: draft.count))
    if portrait {
      app.buttons["composer-configuration"].firstMatch.tap()
      XCTAssertTrue(app.buttons["Sample Balanced"].firstMatch.waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["High"].firstMatch.exists)
    }
  }

  @MainActor
  private func checkControlPlacement(in app: XCUIApplication, toolbar: [XCUIElement]) {
    let bounds = app.windows.firstMatch.frame
    if bounds.height > bounds.width {
      for control in toolbar { XCTAssertFalse(control.exists) }
      let model = app.buttons["composer-configuration"].firstMatch
      XCTAssertTrue(model.isHittable)
      XCTAssertGreaterThan(model.frame.midY, app.textViews["composer-input"].frame.midY)
      XCTAssertLessThan(model.frame.midX, bounds.midX)
      XCTAssertEqual(
        app.descendants(matching: .any)["composer"].firstMatch.frame.maxX, bounds.maxX, accuracy: 20
      )
      return
    }
    let frames = toolbar.map(\.frame).sorted { $0.midY < $1.midY }
    for control in toolbar {
      XCTAssertTrue(control.isHittable, control.identifier)
      XCTAssertGreaterThan(control.frame.midX, bounds.maxX - bounds.width / 4, control.identifier)
    }
    for (upper, lower) in zip(frames, frames.dropFirst()) {
      XCTAssertLessThan(abs(upper.midX - lower.midX), 20)
      XCTAssertGreaterThan(lower.midY - upper.midY, 28)
    }
  }

  @MainActor
  private func checkOpenChatGeometry(in app: XCUIApplication) {
    let elements = app.descendants(matching: .any)
    let top = app.buttons["transcript-jump-top"].firstMatch
    if top.isHittable { top.tap() }
    let answer = elements["message-text-design-proposal"].firstMatch
    XCTAssertTrue(answer.waitForExistence(timeout: 5))
    let composer = elements["composer"].firstMatch
    XCTAssertEqual(answer.frame.minX, composer.frame.minX, accuracy: 16)
    XCTAssertEqual(answer.frame.maxX, composer.frame.maxX, accuracy: 16)

    let window = app.windows.firstMatch.frame
    if window.width > window.height {
      let prompt = elements["message-design-request"].firstMatch
      XCTAssertTrue(prompt.waitForExistence(timeout: 5))
      XCTAssertGreaterThanOrEqual(prompt.frame.minY, window.minY - 1)
      XCTAssertLessThanOrEqual(prompt.frame.minY, window.minY + 24)
      XCTAssertEqual(app.collectionViews["sidebar"].frame.width, 320, accuracy: 1)
    }
  }

  @MainActor
  func testDuoOpensAndClosesInspectorAndAddsTabs() throws {
    let app = try openDuoDesignSession()
    let elements = app.descendants(matching: .any)
    let panel = elements["inspector-tabs"].firstMatch
    let bounds = app.windows.firstMatch.frame
    func toggleInspector() {
      let inspector: XCUIElement
      if bounds.height > bounds.width {
        app.buttons["header-session-menu"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Approval mode"].firstMatch.waitForExistence(timeout: 5))
        inspector =
          app.buttons.matching(
            NSPredicate(format: "label IN %@", ["Open right sidebar", "Close right sidebar"])
          ).firstMatch
      } else {
        inspector = app.buttons["toggle-inspector"].firstMatch
      }
      XCTAssertTrue(inspector.waitForExistence(timeout: 5))
      inspector.tap()
    }
    toggleInspector()
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    XCTAssertTrue(elements["agents.main"].firstMatch.waitForExistence(timeout: 5))
    let dismiss = app.buttons["close-inspector-sheet"].firstMatch
    if dismiss.exists { dismiss.tap() } else { toggleInspector() }
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))

    let add = app.buttons["phone-new-tab"].firstMatch
    for count in 2...3 {
      XCTAssertTrue(add.isHittable)
      add.tap()
      XCTAssertTrue(elements["newtab-browser"].firstMatch.waitForExistence(timeout: 5))
      let menu = bounds.height > bounds.width ? "header-session-menu" : "Tabs (\(count))"
      XCTAssertTrue(app.buttons[menu].waitForExistence(timeout: 5))
    }
  }

  @MainActor
  func testDuoPortraitTabStripAndOverviewShareSelection() throws {
    let app = try openDuoDesignSession()
    let window = app.windows.firstMatch.frame
    try XCTSkipUnless(window.height > window.width, "Requires portrait")
    let elements = app.descendants(matching: .any)
    let strip = elements["tab-strip"].firstMatch
    XCTAssertTrue(strip.waitForExistence(timeout: 5))
    let add = app.buttons["phone-new-tab"].firstMatch
    let sidebar = app.buttons["phone-sidebar-toggle"].firstMatch
    XCTAssertEqual(strip.frame.midY, sidebar.frame.midY, accuracy: 6)
    XCTAssertEqual(strip.frame.midY, add.frame.midY, accuracy: 6)
    let more = app.buttons["header-session-menu"]
    XCTAssertEqual(strip.frame.midY, more.frame.midY, accuracy: 6)
    XCTAssertGreaterThan(strip.frame.width, window.width * 0.38)
    XCTAssertFalse(app.buttons["tab-switcher"].exists)
    XCTAssertFalse(app.buttons["tab-toggle-split"].exists)
    let chat = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-chat-'"))
      .firstMatch
    XCTAssertTrue(chat.isSelected)
    add.tap()
    let newTab = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-newTab-'"))
      .firstMatch
    XCTAssertTrue(newTab.waitForExistence(timeout: 5))
    XCTAssertTrue(newTab.isSelected)
    let id = String(newTab.identifier.dropFirst("tab-newTab-".count))
    chat.tap()
    XCTAssertTrue(elements["composer-input"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(chat.isSelected)
    try shot(app, "duo", "portrait-tabs")

    more.tap()
    let switcher = app.buttons["Show All Tabs (2)"]
    switcher.tap()
    let overview = elements["tab-overview-sheet"].firstMatch
    XCTAssertTrue(overview.waitForExistence(timeout: 5))
    let cards = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'tab-overview-row-'"))
    XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(cards.count, 2)
    try shot(app, "duo", "portrait-tab-overview")
    app.buttons["tab-overview-row-\(id)"].tap()
    XCTAssertTrue(overview.waitForNonExistence(timeout: 5))
    XCTAssertTrue(newTab.isSelected)
    more.tap()
    switcher.tap()
    app.buttons["tab-overview-close-\(id)"].tap()
    app.buttons["tab-overview-done"].tap()
    XCTAssertTrue(overview.waitForNonExistence(timeout: 5))
    XCTAssertTrue(chat.isSelected)
    more.tap()
    XCTAssertTrue(app.buttons["Show All Tabs (1)"].waitForExistence(timeout: 5))
  }

  @MainActor
  private func openDuoDesignSession() throws -> XCUIApplication {
    let tabs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let app = XCUIApplication()
    app.launchArguments =
      [
        "-OmnigentDemo", "-OmnigentTabsDirectory", tabs.path, "-omnigent:default-workspace-tab",
        "agents", "-OmnigentOpenURL", "omnigent://127.0.0.1:6767/c/demo-design",
      ] + LiveServerUITestSupport.freshStateArguments
    app.launch()
    let elements = app.descendants(matching: .any)
    try XCTSkipUnless(
      elements["phone-sidebar-toggle"].firstMatch.waitForExistence(timeout: 8),
      "Requires a foldable phone")
    XCTAssertTrue(elements["message-design-request"].firstMatch.waitForExistence(timeout: 10))
    return app
  }
}
