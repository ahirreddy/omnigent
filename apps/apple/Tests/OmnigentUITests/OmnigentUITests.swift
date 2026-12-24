import UIKit
import XCTest

@MainActor struct TouchAppSession {
  let app: XCUIApplication
  let server: String
  let test: XCTestCase

  var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
  nonisolated static var env: [String: String] { ProcessInfo.processInfo.environment }
  nonisolated static let freshStateArguments = [
    "-ApplePersistenceIgnoreState", "YES", "-OmnigentNoNotificationPrompt", "YES",
    "-omnigent:default-workspace-panel", "collapsed",
  ]
  nonisolated static func sessionLink(server: String, sessionID: String) -> URL? {
    guard let url = URL(string: server), let host = url.host() else { return nil }
    return URL(string: "omnigent://\(host)\(url.port.map { ":\($0)" } ?? "")/c/\(sessionID)")
  }
  nonisolated static func fixtureSession() throws -> String {
    guard let id = env["OMNIGENT_UITEST_SESSION"] else {
      throw XCTSkip("Pass TEST_RUNNER_OMNIGENT_UITEST_SESSION.")
    }
    return id
  }
  static func launch(
    _ test: XCTestCase, server customServer: String? = nil, opening sessionID: String? = nil,
    demo: Bool = false, extra: [String] = []
  ) -> TouchAppSession {
    let target =
      demo
      ? "http://127.0.0.1:6767"
      : (customServer ?? env["OMNIGENT_SERVER"] ?? "http://127.0.0.1:6767")
    var args =
      demo
      ? [
        "-OmnigentDemo", "-OmnigentTabsDirectory",
        FileManager.default.temporaryDirectory.appendingPathComponent("ios-demo-tabs-\(UUID())")
          .path,
      ] : ["-omnigent.lastServer", target]
    if let sessionID, let link = sessionLink(server: target, sessionID: sessionID) {
      args += ["-OmnigentOpenURL", link.absoluteString]
    }
    let app = XCUIApplication()
    app.launchArguments += args + freshStateArguments + extra
    app.launch()
    XCUIDevice.shared.orientation =
      UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
    return TouchAppSession(app: app, server: target, test: test)
  }
  static func launchDemo(_ test: XCTestCase, extra: [String] = []) -> TouchAppSession {
    launch(test, demo: true, extra: extra)
  }

  func matching(_ format: String, _ args: Any...) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(NSPredicate(format: format, argumentArray: args))
  }
  func elem(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
  func tap(_ element: XCUIElement, _ name: String = "", timeout: TimeInterval = 10) {
    XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(name) missing")
    element.tap()
  }
  func tap(id: String, timeout: TimeInterval = 10) { tap(elem(id), id, timeout: timeout) }
  func type(_ text: String, into field: XCUIElement) {
    let focused = { (field.value(forKey: "hasKeyboardFocus") as? Bool) == true }
    for _ in 0..<3 where !focused() {
      field.tap()
      _ = waitUntil(timeout: 5, focused)
    }
    field.typeText(text)
  }
  func showSessionList() {
    let list = elem("server-switcher")
    for _ in 0..<3 where !list.waitForExistence(timeout: 10) {
      let back = app.navigationBars.buttons.firstMatch
      if back.exists { back.tap() }
    }
    XCTAssertTrue(list.exists, "session list missing")
  }
  func showSidebar(until target: XCUIElement) {
    for _ in 0..<3 where !target.waitForExistence(timeout: 8) {
      let toggle = app.buttons["phone-sidebar-toggle"].firstMatch
      if toggle.exists, toggle.label == "Open sidebar" {
        toggle.tap()
        return
      }
      guard
        let back = [
          app.navigationBars.buttons["BackButton"], app.buttons["browser.sessions"],
          app.navigationBars.buttons.firstMatch,
        ].first(where: \.exists)
      else { return }
      back.tap()
    }
  }
  func openDemo(_ sessionID: String) {
    let row = elem("session-row-\(sessionID)")
    showSidebar(until: row)
    XCTAssertTrue(row.exists, "no row for \(sessionID)")
    row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.15)).tap()
  }
  func openBrowserTab() {
    if isPhone {
      tap(app.buttons["phone-new-tab"], "New Tab")
      tap(id: "newtab-browser")
    } else {
      tap(app.buttons["tab-new"], "New Tab")
      tap(
        app.buttons.matching(
          NSPredicate(format: "identifier == 'tab-new-browser' OR label == 'Browser'")
        ).firstMatch, "Browser")
    }
  }
  func openPhoneTabOverview() {
    let direct = app.buttons["tab-switcher"].firstMatch
    if direct.isHittable {
      direct.tap()
    } else {
      app.buttons["header-session-menu"].tap()
      app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show All Tabs'")).firstMatch.tap()
    }
  }
  func openURL(_ link: String) throws {
    XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: link), "bad link \(link)"))
    let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
    if open.waitForExistence(timeout: 5) { open.tap() }
  }
  @MainActor func waitForTranscript(_ sessionID: String) {
    XCTAssertTrue(elem("transcript-\(sessionID)").shown(30))
  }
  func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    return condition()
  }
  func shot(_ state: String) {
    let att = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    (att.name, att.lifetime) = ("\(isPhone ? "iphone" : "ipad")-\(state)", .keepAlways)
    test.add(att)
  }
}

extension XCUIElement {
  @MainActor func shown(_ timeout: TimeInterval = 10) -> Bool { waitForExistence(timeout: timeout) }
  @MainActor func gone(_ timeout: TimeInterval = 10) -> Bool {
    waitForNonExistence(timeout: timeout)
  }
}

final class OmnigentUITests: XCTestCase {
  @MainActor func testLaunchShowsConnectForm() {
    let app = XCUIApplication()
    app.launchArguments = ["-omnigent.lastServer", "", "-ApplePersistenceIgnoreState", "YES"]
    app.launch()
    XCTAssertTrue(app.buttons["auth.connect"].shown() && app.textFields["auth.server-url"].exists)
  }

  @MainActor func testOfflineDemoSessionsComposerProjectBoardAndTabs() {
    let ios = TouchAppSession.launchDemo(
      self, extra: ["-omnigent.lastServer", "http://127.0.0.1:6767"])
    let newSession = ios.elem("sidebar-new-session")
    ios.showSidebar(until: newSession)
    XCTAssertTrue(newSession.exists && !ios.app.buttons["auth.connect"].exists)
    ios.tap(newSession, "New Session", timeout: 15)
    let input = ios.app.textViews["composer-input"].firstMatch
    XCTAssertTrue(input.shown())
    ios.type("Summarize the open questions", into: input)
    ios.app.buttons["composer-send"].tap()
    let stop = ios.app.buttons["composer-stop"]
    if stop.shown() {
      ios.type("Also list the risks", into: input)
      if stop.exists { XCTAssertTrue(ios.app.buttons["composer-send"].exists) }
      XCTAssertTrue(stop.gone(60))
    }
    let (directory, project) = (
      ios.elem("phone-sidebar-projects"), ios.elem("sidebar-project-demo-mobile")
    )
    if !directory.shown(3), !project.exists { ios.showSidebar(until: project) }
    if directory.exists { directory.tap() }
    XCTAssertTrue(project.shown())
    project.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
    let lane = ios.elem("project-board-lane-tab-needsAttention")
    if lane.shown(2) { lane.tap() }
    ios.tap(id: "project-board-card-demo-design")
    XCTAssertTrue(input.shown(8))
    ios.shot("composer-pending")
    ios.openBrowserTab()
    let browser = ios.elem("browser.tab")
    func otherTabs() -> Int {
      guard ios.isPhone else { return ios.matching("identifier BEGINSWITH 'tab-browser-'").count }
      ios.openPhoneTabOverview()
      let rows = ios.matching("identifier BEGINSWITH 'tab-overview-row-'")
      XCTAssertTrue(rows.firstMatch.shown(5))
      let count = rows.count - 1
      ios.tap(ios.app.buttons["tab-overview-done"], "Done")
      return count
    }
    func openOverview() {
      if ios.isPhone {
        ios.openPhoneTabOverview()
      } else {
        ios.tap(ios.app.buttons["tab-overview"], "overview menu")
        ios.tap(ios.app.buttons["Show All Tabs"], "Show All Tabs")
      }
      XCTAssertTrue(ios.elem("tab-overview-sheet").shown(5))
    }
    XCTAssertTrue(browser.shown() && otherTabs() == 1)
    ios.openDemo("demo-question")
    XCTAssertTrue(!browser.shown(2) && otherTabs() == 0)
    ios.openDemo("demo-design")
    XCTAssertTrue(browser.shown() && otherTabs() == 1)
    openOverview()
    let (cards, closes) = (
      ios.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-overview-row-'")),
      ios.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tab-overview-close-'"))
    )
    XCTAssertTrue(cards.firstMatch.shown(5) && cards.count == 2 && closes.count == 1)
    closes.firstMatch.tap()
    XCTAssertTrue(ios.waitUntil(timeout: 5) { cards.count == 1 } && !closes.firstMatch.exists)
    ios.tap(ios.app.buttons["tab-overview-new"], "New Tab")
    ios.tap(id: "newtab-browser")
    openOverview()
    cards.firstMatch.tap()
    XCTAssertTrue(ios.elem("tab-overview-sheet").gone(5))
  }
}

final class TouchLiveServerUITests: XCTestCase {
  private static let settingsRows =
    ["general", "appearance", "notifications", "terminal"].map { "settings-page-\($0)" }
    + [
      "account", "harnesses", "customAgents", "mcp", "integrations", "git", "importSessions",
      "members", "policies", "sharing", "archived",
    ].map { "server-settings-pane-\($0)" }

  @MainActor func testPadServerSwitcherNewSessionAndDeepLinks() throws {
    let sessionID = try TouchAppSession.env["OMNIGENT_SESSION"] ?? TouchAppSession.fixtureSession()
    let ios = TouchAppSession.launch(self)
    XCTAssertTrue(
      ios.matching("identifier == 'server-switcher' OR identifier BEGINSWITH 'transcript-'")
        .firstMatch.shown(30))
    if !ios.isPhone {
      let switcher = ios.elem("server-switcher")
      ios.tap(switcher, "server switcher", timeout: 30)
      ios.tap(ios.app.buttons["Connect to New Server\u{2026}"], "Connect", timeout: 5)
      XCTAssertTrue(ios.app.buttons["auth.connect"].shown())
      ios.tap(ios.matching("label CONTAINS '127.0.0.1'").firstMatch, "recent", timeout: 5)
      XCTAssertTrue(switcher.shown(30))
      ios.showSessionList()
      ios.tap(id: "sidebar-new-session")
      XCTAssertTrue(ios.elem("new-session-page").shown(15))
      let (approval, readOnly) = (ios.elem("composer-approval-mode"), ios.app.buttons["Read only"])
      ios.tap(approval, "approval chip", timeout: 15)
      XCTAssertTrue(readOnly.shown(5))
      let before = approval.label
      (before.hasSuffix("Read only") ? ios.app.buttons["Auto-edit"] : readOnly).tap()
      XCTAssertTrue(ios.waitUntil { approval.label != before })
      let (agentMenu, harness) = (
        ios.elem("composer-configuration"), ios.app.buttons["codex-native-ui"]
      )
      ios.tap(agentMenu, "agent picker")
      ios.tap(harness, "harness", timeout: 5)
      XCTAssertTrue(harness.gone(5))
      ios.tap(agentMenu, "agent picker again")
      XCTAssertTrue(harness.shown(5))
      ios.app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
      XCTAssertTrue(harness.gone(5))
      let (folder, browse) = (
        ios.elem("new-session-folder"), ios.app.buttons["Browse Folders\u{2026}"]
      )
      for _ in 0..<3 where !browse.exists {
        ios.tap(folder, "folder chip")
        _ = browse.shown(5)
      }
      ios.tap(browse, "Browse Folders")
      let choose = ios.app.buttons["folder-browser-choose"]
      XCTAssertTrue(choose.shown() && ios.waitUntil { choose.isEnabled })
      choose.tap()
      XCTAssertTrue(choose.gone(5) && !folder.label.hasSuffix("none"))
      let input = ios.app.textViews["composer-input"]
      ios.tap(input, "composer")
      ios.type("UI test: start a session from the iPad page", into: input)
      ios.tap(ios.app.buttons["composer-send"], "Start")
      XCTAssertTrue(ios.matching("identifier BEGINSWITH %@", "transcript-").firstMatch.shown(30))
      ios.shot("new-session-started")
    }
    let link = try XCTUnwrap(TouchAppSession.sessionLink(server: ios.server, sessionID: sessionID))
    try ios.openURL(link.absoluteString)
    XCTAssertTrue(ios.elem("transcript-\(sessionID)").shown(20))
    let encoded = try XCTUnwrap(
      ios.server.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
    try ios.openURL("omnigent:pair?v=1&server=\(encoded)")
    XCTAssertTrue(ios.elem("pairing.host").shown())
    ios.shot("deep-link-pairing")
  }

  @MainActor func testSettingsPagesAndPaletteSearchShowMore() throws {
    guard let server = TouchAppSession.env["OMNIGENT_E2E_SERVER_URL"] else {
      throw XCTSkip("Set TEST_RUNNER_OMNIGENT_E2E_SERVER_URL to run.")
    }
    let ios = TouchAppSession.launch(self, server: server)
    XCUIDevice.shared.orientation = .portrait
    ios.showSessionList()
    ios.tap(ios.app.buttons["server-switcher"], "server menu", timeout: 15)
    ios.tap(ios.app.buttons["sidebar-settings-screen"], "Settings", timeout: 5)
    let settings = ios.elem("settings-screen")
    XCTAssertTrue(settings.shown())
    var opened: [String] = []
    let settingsList = settings.collectionViews.firstMatch
    for row in Self.settingsRows {
      let cell = ios.app.descendants(matching: .any)[row]
      for _ in 0..<3 where !(cell.exists && cell.isHittable) { settingsList.swipeUp() }
      guard cell.exists && cell.isHittable else { continue }
      cell.tap()
      let back = ios.app.navigationBars.buttons.element(boundBy: 0)
      XCTAssertTrue(back.shown(), "\(row) did not push")
      back.tap()
      opened.append(row.components(separatedBy: "-").last ?? row)
    }
    XCTAssertTrue(opened.contains("general") && opened.contains("harnesses"))
    ios.app.buttons["settings-done"].tap()
    XCTAssertTrue(settings.gone())
    ios.tap(ios.app.buttons["sidebar-search"], "palette")
    ios.app.typeText("Settings")
    ios.tap(
      ios.app.buttons.matching(NSPredicate(format: "label CONTAINS 'Settings'")).firstMatch,
      "Go to Settings", timeout: 5)
    XCTAssertTrue(settings.shown())
    ios.shot("settings-palette")
    ios.app.buttons["settings-done"].tap()
    XCTAssertTrue(settings.gone())
    if TouchAppSession.env["OMNIGENT_UITEST_SESSION"] != nil {
      ios.tap(id: "sidebar-search")
      XCTAssertTrue(ios.elem("palette-search").shown(15))
      ios.app.typeText("Fix")
      let (showMore, searching, list) = (
        ios.elem("palette-show-more"), ios.elem("palette-searching"),
        ios.elem("command-palette").collectionViews.firstMatch
      )
      let scrollDown = {
        list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).press(
          forDuration: 0.05,
          thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)))
      }
      let resultIDs = {
        Set(
          ios.matching("identifier BEGINSWITH 'palette-result-'").allElementsBoundByIndex.map(
            \.identifier))
      }
      XCTAssertTrue(
        ios.waitUntil(timeout: 120) {
          if !showMore.exists, !searching.exists { scrollDown() }
          return showMore.exists && !searching.exists
        })
      let before = resultIDs()
      showMore.tap()
      XCTAssertTrue(
        ios.waitUntil(timeout: 120) {
          if !searching.exists { scrollDown() }
          return !searching.exists && !resultIDs().isSubset(of: before)
        } && !ios.elem("palette-search-retry").exists)
    }
  }

  @MainActor func testBrowserTabsAndTranscriptLinks() throws {
    guard let server = TouchAppSession.env["OMNIGENT_E2E_SERVER_URL"],
      let sessionID = TouchAppSession.env["OMNIGENT_LINK_SESSION_ID"]
    else {
      throw XCTSkip(
        "Set TEST_RUNNER_OMNIGENT_E2E_SERVER_URL and TEST_RUNNER_OMNIGENT_LINK_SESSION_ID.")
    }
    let ios = TouchAppSession.launch(
      self, server: server, opening: sessionID, extra: ["-omnigent:open-links-in-app", "YES"])
    let examplePage = ios.app.webViews.staticTexts.matching(
      NSPredicate(format: "label CONTAINS[c] 'example'")
    ).firstMatch
    ios.waitForTranscript(sessionID)
    ios.tap(ios.app.links["Example Domain"].firstMatch, "transcript link", timeout: 20)
    let omnibox = ios.app.textFields["browser.omnibox"]
    XCTAssertTrue(
      omnibox.shown() && examplePage.shown(20)
        && (omnibox.value as? String ?? "").contains("example.com"))
    ios.openBrowserTab()
    XCTAssertTrue(omnibox.shown() && ios.app.buttons["browser.reload"].shown(30))
    ios.type("example.com\n", into: omnibox)
    XCTAssertTrue(examplePage.shown(20) && ios.app.buttons["browser.back"].isEnabled)
    ios.tap(ios.app.buttons["browser.share"], "Share")
    XCTAssertTrue(
      ios.app.otherElements["ActivityListView"].shown()
        || ios.app.navigationBars["UIActivityContentView"].shown(5))
    ios.shot("browser-example")
  }

  @MainActor func testWorkspaceMentionsFileEditAndPhoneTitleMenu() throws {
    let sessionID = try TouchAppSession.fixtureSession()
    let ios = TouchAppSession.launch(self, opening: sessionID)
    ios.waitForTranscript(sessionID)
    let input = ios.app.textViews["composer-input"]
    ios.tap(input, "composer")
    ios.type("@", into: input)
    let header = ios.elem("composer-completion-folder")
    XCTAssertTrue(header.shown())
    ios.tap(id: "composer-completion-@src/")
    XCTAssertTrue(ios.waitUntil { header.label == "/src" })
    ios.tap(id: "composer-completion-attach-@src/model/")
    XCTAssertTrue(ios.elem("composer-mention-src/model/").shown(5) && !header.exists)
    if ios.isPhone {
      let title = ios.app.navigationBars.firstMatch.descendants(matching: .any).matching(
        NSPredicate(format: "label == 'UI test fixture'")
      ).firstMatch
      let filesItem = ios.app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Files'"))
        .firstMatch
      ios.tap(title, "title", timeout: 20)
      XCTAssertTrue(filesItem.shown(5))
      if ios.app.buttons["Terminal"].exists {
        ios.app.buttons["Terminal"].tap()
        XCTAssertTrue(
          ios.matching(
            "identifier IN {'session-terminal', 'terminal-offline', 'terminal-starting'}"
          ).firstMatch.shown())
        ios.tap(title, "title", timeout: 20)
        ios.tap(ios.app.buttons["Chat"], "Chat")
        ios.waitForTranscript(sessionID)
        ios.tap(title, "title", timeout: 20)
      }
      ios.tap(filesItem, "Files")
      XCTAssertTrue(ios.elem("README.md").shown(15))
      ios.shot("title-menu-files")
    } else {
      ios.tap(ios.app.buttons["toggle-inspector"], "right-panel toggle")
    }
    ios.tap(id: "src", timeout: 15)
    ios.tap(id: "main.swift")
    ios.tap(ios.elem("workspace.viewer.mode").buttons["Edit"], "Edit")
    let editor = ios.elem("workspace.editor")
    ios.tap(editor, "editor")
    ios.type("// edited by the UI test\n", into: editor)
    let save = ios.app.buttons["workspace.editor.save"]
    XCTAssertTrue(ios.waitUntil { save.isEnabled })
    save.tap()
    XCTAssertTrue(ios.app.staticTexts["Saved"].shown() || !save.isEnabled)
    if let workspace = TouchAppSession.env["OMNIGENT_UITEST_WORKSPACE"] {
      XCTAssertTrue(
        try String(contentsOfFile: "\(workspace)/src/main.swift", encoding: .utf8).contains(
          "edited by the UI test"))
    }
    ios.shot("file-edit-saved")
  }
}
