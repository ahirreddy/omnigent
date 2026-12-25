import UIKit
import XCTest

@MainActor struct TouchAppSession {
  let (app, server, test): (XCUIApplication, String, XCTestCase)
  var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }
  nonisolated static var env: [String: String] { ProcessInfo.processInfo.environment }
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
    _ test: XCTestCase, server custom: String? = nil, opening sid: String? = nil,
    demo: Bool = false, extra: [String] = []
  ) -> TouchAppSession {
    let target =
      demo ? "http://127.0.0.1:6767" : (custom ?? env["OMNIGENT_SERVER"] ?? "http://127.0.0.1:6767")
    var args =
      demo
      ? [
        "-OmnigentDemo", "-OmnigentTabsDirectory",
        FileManager.default.temporaryDirectory.appendingPathComponent("ios-demo-tabs-\(UUID())")
          .path,
      ] : ["-omnigent.lastServer", target]
    if let sid, let link = sessionLink(server: target, sessionID: sid) {
      args += ["-OmnigentOpenURL", link.absoluteString]
    }
    let app = XCUIApplication()
    app.launchArguments +=
      args + [
        "-ApplePersistenceIgnoreState", "YES", "-OmnigentNoNotificationPrompt", "YES",
        "-omnigent:default-workspace-panel", "collapsed",
      ] + extra
    app.launch()
    XCUIDevice.shared.orientation =
      UIDevice.current.userInterfaceIdiom == .phone ? .portrait : .landscapeLeft
    return TouchAppSession(app: app, server: target, test: test)
  }

  func match(_ fmt: String, _ args: Any...) -> XCUIElementQuery {
    app.descendants(matching: .any).matching(NSPredicate(format: fmt, argumentArray: args))
  }
  func btnMatch(_ fmt: String) -> XCUIElementQuery {
    app.buttons.matching(NSPredicate(format: fmt))
  }
  func elem(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
  func tap(_ el: XCUIElement, _ name: String = "", _ timeout: TimeInterval = 10) {
    XCTAssertTrue(el.shown(timeout), "\(name) missing")
    el.tap()
  }
  func type(_ text: String, into field: XCUIElement) {
    let focused = { (field.value(forKey: "hasKeyboardFocus") as? Bool) == true }
    for _ in 0..<3 where !focused() {
      field.tap()
      _ = waitUntil(5, focused)
    }
    field.typeText(text)
  }
  func showSidebar(until target: XCUIElement) {
    for _ in 0..<3 where !target.shown(8) {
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
  func openPhoneTabOverview() {
    let direct = app.buttons["tab-switcher"].firstMatch
    if direct.isHittable {
      direct.tap()
    } else {
      app.buttons["header-session-menu"].tap()
      btnMatch("label BEGINSWITH 'Show All Tabs'").firstMatch.tap()
    }
  }
  func waitUntil(_ timeout: TimeInterval = 10, _ cond: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !cond() && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }
    return cond()
  }
  func run(_ steps: TouchStep...) throws { for step in steps { try step.apply(self) } }
}

@MainActor struct TouchStep {
  let apply: @MainActor (TouchAppSession) throws -> Void
  static func tap(_ id: String, _ sec: TimeInterval = 10) -> Self {
    Self { $0.tap($0.elem(id), id, sec) }
  }
  static func btn(_ name: String, _ sec: TimeInterval = 10) -> Self {
    Self { $0.tap($0.app.buttons[name], name, sec) }
  }
  static func clk(_ el: XCUIElement, _ name: String = "", _ sec: TimeInterval = 10) -> Self {
    Self { $0.tap(el, name, sec) }
  }
  static func see(_ id: String, _ sec: TimeInterval = 10) -> Self {
    Self { XCTAssertTrue($0.elem(id).shown(sec), id) }
  }
  static func off(_ id: String, _ sec: TimeInterval = 10) -> Self {
    Self { XCTAssertTrue($0.elem(id).gone(sec), id) }
  }
  static func type(_ text: String) -> Self { Self { $0.app.typeText(text) } }
  static func fill(_ el: XCUIElement, _ text: String, _ name: String = "") -> Self {
    Self {
      $0.tap(el, name)
      $0.type(text, into: el)
    }
  }
  static func url(_ link: String) -> Self {
    Self { _ in
      XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: link), "bad link \(link)"))
      let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
      if open.shown(5) { open.tap() }
    }
  }
  static func shot(_ name: String) -> Self {
    Self { app in
      let att = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      (att.name, att.lifetime) = ("\(app.isPhone ? "iphone" : "ipad")-\(name)", .keepAlways)
      app.test.add(att)
    }
  }
  static func exp(_ cond: @autoclosure @escaping @MainActor () throws -> Bool) -> Self {
    Self { _ in XCTAssertTrue(try cond()) }
  }
  static func act(_ body: @escaping @MainActor (TouchAppSession) throws -> Void) -> Self {
    Self(apply: body)
  }
  static let list = Self { app in
    let list = app.elem("server-switcher")
    for _ in 0..<3 where !list.shown() {
      let back = app.app.navigationBars.buttons.firstMatch
      if back.exists { back.tap() }
    }
    XCTAssertTrue(list.exists, "session list missing")
  }
  static let browser = Self { app in
    if app.isPhone {
      app.tap(app.app.buttons["phone-new-tab"], "New Tab")
      app.tap(app.elem("newtab-browser"), "newtab-browser")
    } else {
      app.tap(app.app.buttons["tab-new"], "New Tab")
      app.tap(
        app.match("identifier == 'tab-new-browser' OR label == 'Browser'").firstMatch, "Browser")
    }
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

  @MainActor func testOfflineDemoSessionsComposerProjectBoardAndTabs() throws {
    let ios = TouchAppSession.launch(
      self, demo: true, extra: ["-omnigent.lastServer", "http://127.0.0.1:6767"])
    let (newSession, input, stop, browser) = (
      ios.elem("sidebar-new-session"), ios.app.textViews["composer-input"].firstMatch,
      ios.app.buttons["composer-stop"], ios.elem("browser.tab")
    )
    let (cards, closes) = (
      ios.btnMatch("identifier BEGINSWITH 'tab-overview-row-'"),
      ios.btnMatch("identifier BEGINSWITH 'tab-overview-close-'")
    )
    func otherTabs() -> Int {
      guard ios.isPhone else { return ios.match("identifier BEGINSWITH 'tab-browser-'").count }
      ios.openPhoneTabOverview()
      let rows = ios.match("identifier BEGINSWITH 'tab-overview-row-'")
      XCTAssertTrue(rows.firstMatch.shown(5))
      ios.tap(ios.app.buttons["tab-overview-done"], "Done")
      return rows.count - 1
    }
    let openOverview: TouchStep = .act { app in
      if app.isPhone {
        app.openPhoneTabOverview()
      } else {
        app.tap(app.app.buttons["tab-overview"], "overview menu")
        app.tap(app.app.buttons["Show All Tabs"], "Show All Tabs")
      }
      XCTAssertTrue(app.elem("tab-overview-sheet").shown(5))
    }
    try ios.run(
      .act { $0.showSidebar(until: newSession) },
      .exp(newSession.exists && !ios.app.buttons["auth.connect"].exists),
      .clk(newSession, "New Session", 15), .exp(input.shown()),
      .act { $0.type("Summarize the open questions", into: input) }, .btn("composer-send"),
      .act { app in
        if stop.shown() {
          app.type("Also list the risks", into: input)
          if stop.exists { XCTAssertTrue(app.app.buttons["composer-send"].exists) }
          XCTAssertTrue(stop.gone(60))
        }
        let (dir, proj) = (
          app.elem("phone-sidebar-projects"), app.elem("sidebar-project-demo-mobile")
        )
        if !dir.shown(3), !proj.exists { app.showSidebar(until: proj) }
        if dir.exists { dir.tap() }
        XCTAssertTrue(proj.shown())
        proj.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.5)).tap()
        let lane = app.elem("project-board-lane-tab-needsAttention")
        if lane.shown(2) { lane.tap() }
      }, .tap("project-board-card-demo-design"), .exp(input.shown(8)), .shot("composer-pending"),
      .browser, .exp(browser.shown() && otherTabs() == 1))
    for (sid, expectBrowser, wantTabs) in [("demo-question", false, 0), ("demo-design", true, 1)] {
      let row = ios.elem("session-row-\(sid)")
      ios.showSidebar(until: row)
      XCTAssertTrue(row.exists, "no row for \(sid)")
      row.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.15)).tap()
      XCTAssertTrue(
        (expectBrowser ? browser.shown() : !browser.shown(2)) && otherTabs() == wantTabs)
    }
    try ios.run(
      openOverview, .exp(cards.firstMatch.shown(5) && cards.count == 2 && closes.count == 1),
      .act { _ in closes.firstMatch.tap() },
      .exp(ios.waitUntil(5) { cards.count == 1 } && !closes.firstMatch.exists),
      .btn("tab-overview-new"), .tap("newtab-browser"), openOverview,
      .act { _ in cards.firstMatch.tap() }, .off("tab-overview-sheet", 5))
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
    let sid = try TouchAppSession.env["OMNIGENT_SESSION"] ?? TouchAppSession.fixtureSession()
    let ios = TouchAppSession.launch(self)
    XCTAssertTrue(
      ios.match("identifier == 'server-switcher' OR identifier BEGINSWITH 'transcript-'").firstMatch
        .shown(30))
    if !ios.isPhone {
      let (switcher, approval, readOnly, agentMenu, harness, folder, browse, choose) = (
        ios.elem("server-switcher"), ios.elem("composer-approval-mode"),
        ios.app.buttons["Read only"], ios.elem("composer-configuration"),
        ios.app.buttons["codex-native-ui"], ios.elem("new-session-folder"),
        ios.app.buttons["Browse Folders\u{2026}"], ios.app.buttons["folder-browser-choose"]
      )
      var before = ""
      try ios.run(
        .clk(switcher, "server switcher", 30), .btn("Connect to New Server\u{2026}", 5),
        .exp(ios.app.buttons["auth.connect"].shown()),
        .clk(ios.match("label CONTAINS '127.0.0.1'").firstMatch, "recent", 5),
        .exp(switcher.shown(30)), .list, .tap("sidebar-new-session"), .see("new-session-page", 15),
        .clk(approval, "approval chip", 15), .exp(readOnly.shown(5)),
        .act { app in
          before = approval.label
          (before.hasSuffix("Read only") ? app.app.buttons["Auto-edit"] : readOnly).tap()
        }, .exp(ios.waitUntil { approval.label != before }), .clk(agentMenu, "agent picker"),
        .clk(harness, "harness", 5), .exp(harness.gone(5)), .clk(agentMenu, "agent picker again"),
        .exp(harness.shown(5)),
        .act {
          $0.app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5))
            .tap()
        }, .exp(harness.gone(5)),
        .act { app in
          for _ in 0..<3 where !browse.exists {
            app.tap(folder, "folder chip")
            _ = browse.shown(5)
          }
        }, .clk(browse, "Browse Folders"),
        .exp(choose.shown() && ios.waitUntil { choose.isEnabled }),
        .act { _ in choose.tap() }, .exp(choose.gone(5) && !folder.label.hasSuffix("none")),
        .fill(
          ios.app.textViews["composer-input"], "UI test: start a session from the iPad page",
          "composer"), .btn("composer-send"),
        .exp(ios.match("identifier BEGINSWITH %@", "transcript-").firstMatch.shown(30)),
        .shot("new-session-started"))
    }
    let link = try XCTUnwrap(TouchAppSession.sessionLink(server: ios.server, sessionID: sid))
    let encoded = try XCTUnwrap(
      ios.server.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
    try ios.run(
      .url(link.absoluteString), .see("transcript-\(sid)", 20),
      .url("omnigent:pair?v=1&server=\(encoded)"), .see("pairing.host"), .shot("deep-link-pairing")
    )
  }

  @MainActor func testSettingsPagesAndPaletteSearchShowMore() throws {
    guard let server = TouchAppSession.env["OMNIGENT_E2E_SERVER_URL"] else {
      throw XCTSkip("Set TEST_RUNNER_OMNIGENT_E2E_SERVER_URL to run.")
    }
    let ios = TouchAppSession.launch(self, server: server)
    XCUIDevice.shared.orientation = .portrait
    let settings = ios.elem("settings-screen")
    try ios.run(
      .list, .btn("server-switcher", 15), .btn("sidebar-settings-screen", 5),
      .exp(settings.shown()))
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
    try ios.run(
      .exp(opened.contains("general") && opened.contains("harnesses")), .btn("settings-done"),
      .exp(settings.gone()), .btn("sidebar-search"), .type("Settings"),
      .clk(ios.btnMatch("label CONTAINS 'Settings'").firstMatch, "Settings", 5),
      .exp(settings.shown()), .shot("settings-palette"), .btn("settings-done"),
      .exp(settings.gone()))
    if TouchAppSession.env["OMNIGENT_UITEST_SESSION"] != nil {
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
          ios.match("identifier BEGINSWITH 'palette-result-'").allElementsBoundByIndex.map(
            \.identifier))
      }
      var before = Set<String>()
      try ios.run(
        .tap("sidebar-search"), .see("palette-search", 15), .type("Fix"),
        .exp(
          ios.waitUntil(120) {
            if !showMore.exists, !searching.exists { scrollDown() }
            return showMore.exists && !searching.exists
          }),
        .act { _ in
          before = resultIDs()
          showMore.tap()
        },
        .exp(
          ios.waitUntil(120) {
            if !searching.exists { scrollDown() }
            return !searching.exists && !resultIDs().isSubset(of: before)
          } && !ios.elem("palette-search-retry").exists))
    }
  }

  @MainActor func testBrowserTabsAndTranscriptLinks() throws {
    guard let server = TouchAppSession.env["OMNIGENT_E2E_SERVER_URL"],
      let sid = TouchAppSession.env["OMNIGENT_LINK_SESSION_ID"]
    else {
      throw XCTSkip(
        "Set TEST_RUNNER_OMNIGENT_E2E_SERVER_URL and TEST_RUNNER_OMNIGENT_LINK_SESSION_ID.")
    }
    let ios = TouchAppSession.launch(
      self, server: server, opening: sid, extra: ["-omnigent:open-links-in-app", "YES"])
    let (example, omnibox) = (
      ios.app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'example'"))
        .firstMatch, ios.app.textFields["browser.omnibox"]
    )
    try ios.run(
      .see("transcript-\(sid)", 30),
      .clk(ios.app.links["Example Domain"].firstMatch, "transcript link", 20),
      .exp(
        omnibox.shown() && example.shown(20)
          && (omnibox.value as? String ?? "").contains("example.com")), .browser,
      .exp(omnibox.shown() && ios.app.buttons["browser.reload"].shown(30)),
      .act { $0.type("example.com\n", into: omnibox) },
      .exp(example.shown(20) && ios.app.buttons["browser.back"].isEnabled), .btn("browser.share"),
      .exp(
        ios.app.otherElements["ActivityListView"].shown()
          || ios.app.navigationBars["UIActivityContentView"].shown(5)), .shot("browser-example"))
  }

  @MainActor func testWorkspaceMentionsFileEditAndPhoneTitleMenu() throws {
    let sid = try TouchAppSession.fixtureSession()
    let ios = TouchAppSession.launch(self, opening: sid)
    let (header, save) = (
      ios.elem("composer-completion-folder"), ios.app.buttons["workspace.editor.save"]
    )
    try ios.run(
      .see("transcript-\(sid)", 30), .fill(ios.app.textViews["composer-input"], "@", "composer"),
      .exp(header.shown()), .tap("composer-completion-@src/"),
      .exp(ios.waitUntil { header.label == "/src" }),
      .tap("composer-completion-attach-@src/model/"),
      .exp(ios.elem("composer-mention-src/model/").shown(5) && !header.exists))
    if ios.isPhone {
      let title = ios.app.navigationBars.firstMatch.descendants(matching: .any)
        .matching(NSPredicate(format: "label == 'UI test fixture'")).firstMatch
      let filesItem = ios.btnMatch("label BEGINSWITH 'Files'").firstMatch
      try ios.run(.clk(title, "title", 20), .exp(filesItem.shown(5)))
      if ios.app.buttons["Terminal"].exists {
        try ios.run(
          .act { $0.app.buttons["Terminal"].tap() },
          .exp(
            ios.match("identifier IN {'session-terminal', 'terminal-offline', 'terminal-starting'}")
              .firstMatch.shown()), .clk(title, "title", 20), .btn("Chat"),
          .see("transcript-\(sid)", 30), .clk(title, "title", 20))
      }
      try ios.run(.clk(filesItem, "Files"), .see("README.md", 15), .shot("title-menu-files"))
    } else {
      ios.tap(ios.app.buttons["toggle-inspector"], "toggle-inspector")
    }
    try ios.run(
      .tap("src", 15), .tap("main.swift"),
      .clk(ios.elem("workspace.viewer.mode").buttons["Edit"], "Edit"),
      .fill(ios.elem("workspace.editor"), "// edited by the UI test\n", "editor"),
      .exp(ios.waitUntil { save.isEnabled }), .act { _ in save.tap() },
      .exp(ios.app.staticTexts["Saved"].shown() || !save.isEnabled),
      .exp(
        try TouchAppSession.env["OMNIGENT_UITEST_WORKSPACE"].map {
          try String(contentsOfFile: "\($0)/src/main.swift", encoding: .utf8).contains(
            "edited by the UI test")
        } ?? true), .shot("file-edit-saved"))
  }
}
