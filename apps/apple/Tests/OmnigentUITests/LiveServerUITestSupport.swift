import UIKit
import XCTest

/// Shared steps for iPhone and iPad UI tests against the offline demo (`-OmnigentDemo`) or the
/// local server (`TEST_RUNNER_OMNIGENT_SERVER`, default http://127.0.0.1:6767) and its seeded
/// fixture session (`TEST_RUNNER_OMNIGENT_UITEST_SESSION`).
@MainActor
struct LiveServerUITestSupport {
  let server: String
  let test: XCTestCase

  init(_ test: XCTestCase) {
    self.test = test
    server = ProcessInfo.processInfo.environment["OMNIGENT_SERVER"] ?? "http://127.0.0.1:6767"
  }

  var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

  func fixtureSession() throws -> String {
    guard let id = ProcessInfo.processInfo.environment["OMNIGENT_UITEST_SESSION"] else {
      throw XCTSkip(
        "Seed with Tools/seed-ui-test-fixtures.py; pass TEST_RUNNER_OMNIGENT_UITEST_SESSION.")
    }
    return id
  }

  func launch(opening sessionID: String? = nil, extra: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments += ["-omnigent.lastServer", server] + Self.freshStateArguments
    if let sessionID, let link = Self.sessionLink(server: server, sessionID: sessionID) {
      app.launchArguments += ["-OmnigentOpenURL", link]
    }
    app.launchArguments += extra
    app.launch()
    XCUIDevice.shared.orientation = isPhone ? .portrait : .landscapeLeft
    return app
  }

  func launchDemo(extra: [String] = []) -> XCUIApplication {
    let tabs = FileManager.default.temporaryDirectory
      .appendingPathComponent("ios-demo-tabs-\(UUID().uuidString)")
    let app = XCUIApplication()
    app.launchArguments +=
      ["-OmnigentDemo", "-OmnigentTabsDirectory", tabs.path] + Self.freshStateArguments + extra
    app.launch()
    XCUIDevice.shared.orientation = isPhone ? .portrait : .landscapeLeft
    return app
  }

  nonisolated static let freshStateArguments = [
    "-ApplePersistenceIgnoreState", "YES", "-OmnigentNoNotificationPrompt", "YES",
    "-omnigent:default-workspace-panel", "collapsed",
  ]

  nonisolated static func sessionLink(server: String, sessionID: String) -> String? {
    guard let url = URL(string: server), let host = url.host() else { return nil }
    return "omnigent://\(host)\(url.port.map { ":\($0)" } ?? "")/c/\(sessionID)"
  }

  func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)[identifier].firstMatch
  }

  func element(prefix: String, in app: XCUIApplication) -> XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
  }

  func tap(_ element: XCUIElement, _ name: String, timeout: TimeInterval = 10) {
    XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(name) is missing")
    element.tap()
  }

  func type(_ text: String, into field: XCUIElement) {
    let focused = { (field.value(forKey: "hasKeyboardFocus") as? Bool) == true }
    for _ in 0..<3 where !focused() {
      field.tap()
      _ = waitUntil(timeout: 5, focused)
    }
    field.typeText(text)
  }

  func showSessionList(_ app: XCUIApplication) {
    let list = element("server-switcher", in: app)
    for _ in 0..<3 where !list.waitForExistence(timeout: 10) {
      let back = app.navigationBars.buttons.firstMatch
      if back.exists { back.tap() }
    }
    XCTAssertTrue(list.exists, "the session list did not show")
  }

  func showSidebar(_ app: XCUIApplication, until target: XCUIElement) {
    for _ in 0..<3 where !target.waitForExistence(timeout: 8) {
      let toggle = app.buttons["phone-sidebar-toggle"].firstMatch
      if toggle.exists, toggle.label == "Open sidebar" {
        toggle.tap()
        return
      }
      let back = [
        app.navigationBars.buttons["BackButton"],
        app.buttons["browser.sessions"],
        app.navigationBars.buttons.firstMatch,
      ].first(where: \.exists)
      guard let back else { return }
      back.tap()
    }
  }

  func openDemo(_ sessionID: String, in app: XCUIApplication) {
    let row = element("session-row-\(sessionID)", in: app)
    showSidebar(app, until: row)
    XCTAssertTrue(row.exists, "no row for \(sessionID)")
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.15)).tap()
  }

  func openURL(_ link: String) throws {
    XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: link), "bad link \(link)"))
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let open = springboard.buttons["Open"]
    if open.waitForExistence(timeout: 5) { open.tap() }
  }

  func waitForTranscript(_ sessionID: String, in app: XCUIApplication) {
    XCTAssertTrue(
      element("transcript-\(sessionID)", in: app).waitForExistence(timeout: 30),
      "the session did not open")
  }

  func dismissMenu(_ app: XCUIApplication) {
    app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
  }

  func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    return condition()
  }

  func shot(_ state: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "\(isPhone ? "iphone" : "ipad")-\(state)"
    attachment.lifetime = .keepAlways
    test.add(attachment)
  }
}

extension XCUIApplication {
  /// Browser pages keep the switcher beside their address field; session pages put it under More.
  @MainActor func openPhoneTabOverview() {
    let direct = buttons["tab-switcher"].firstMatch
    if direct.isHittable {
      direct.tap()
    } else {
      buttons["header-session-menu"].tap()
      buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show All Tabs'")).firstMatch.tap()
    }
  }
}
