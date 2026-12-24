import XCTest

/// Browser tabs on iPhone and iPad against a live server: opening a browser tab, navigating via
/// the omnibox, and opening transcript links in-app.
final class BrowserTabsUITests: XCTestCase {
  private var environment: [String: String] { ProcessInfo.processInfo.environment }

  @MainActor
  func testNewTabOpensABrowserThatLoadsAPage() throws {
    let support = LiveServerUITestSupport(self)
    let app = try launch(opening: try setting("OMNIGENT_LINK_SESSION_ID"), support: support)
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
    let omnibox = app.textFields["browser.omnibox"]
    XCTAssertTrue(omnibox.waitForExistence(timeout: 10), "the browser tab did not open")
    XCTAssertTrue(
      app.buttons["browser.reload"].waitForExistence(timeout: 30),
      "the server's page did not finish loading")

    support.type("example.com\n", into: omnibox)
    XCTAssertTrue(examplePage(app).waitForExistence(timeout: 20), "example.com did not load")
    XCTAssertTrue(app.buttons["browser.back"].isEnabled, "Back stays off after a navigation")
    support.tap(app.buttons["browser.share"], "Share")
    XCTAssertTrue(
      app.otherElements["ActivityListView"].waitForExistence(timeout: 10)
        || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 5),
      "the share sheet did not open")
    support.shot("browser-example")
  }

  @MainActor
  func testTranscriptLinkOpensInABrowserTab() throws {
    let support = LiveServerUITestSupport(self)
    let app = try launch(
      opening: try setting("OMNIGENT_LINK_SESSION_ID"),
      extra: ["-omnigent:open-links-in-app", "YES"], support: support)
    let link = app.links["Example Domain"].firstMatch
    support.tap(link, "the transcript link", timeout: 20)
    let omnibox = app.textFields["browser.omnibox"]
    XCTAssertTrue(omnibox.waitForExistence(timeout: 10), "the link did not open a browser tab")
    XCTAssertTrue(examplePage(app).waitForExistence(timeout: 20), "the linked page did not load")
    XCTAssertTrue((omnibox.value as? String ?? "").contains("example.com"))
  }

  @MainActor
  private func examplePage(_ app: XCUIApplication) -> XCUIElement {
    app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'example'"))
      .firstMatch
  }

  @MainActor
  private func setting(_ name: String) throws -> String {
    guard let value = environment[name] else {
      throw XCTSkip("Set TEST_RUNNER_\(name) to run.")
    }
    return value
  }

  @MainActor
  private func launch(
    opening sessionID: String, extra: [String] = [], support: LiveServerUITestSupport
  ) throws -> XCUIApplication {
    let server = try setting("OMNIGENT_E2E_SERVER_URL")
    let link = try XCTUnwrap(
      LiveServerUITestSupport.sessionLink(server: server, sessionID: sessionID))
    let app = XCUIApplication()
    app.launchArguments +=
      ["-omnigent.lastServer", server, "-OmnigentOpenURL", link]
      + LiveServerUITestSupport.freshStateArguments + extra
    app.launch()
    XCUIDevice.shared.orientation = support.isPhone ? .portrait : .landscapeLeft
    support.waitForTranscript(sessionID, in: app)
    return app
  }
}

/// Workspace inspector, file editing, `@` folder mentions, and iPhone title-menu navigation on the
/// live server's seeded fixture session.
final class WorkspaceUITests: XCTestCase {
  @MainActor
  func testMentionBrowsesAFolderAndAttachesOne() throws {
    let support = LiveServerUITestSupport(self)
    let sessionID = try support.fixtureSession()
    let app = support.launch(opening: sessionID)
    support.waitForTranscript(sessionID, in: app)
    let input = app.textViews["composer-input"]
    support.tap(input, "the composer")
    support.type("@", into: input)

    let header = support.element("composer-completion-folder", in: app)
    XCTAssertTrue(header.waitForExistence(timeout: 10), "@ listed no workspace")
    support.tap(support.element("composer-completion-@src/", in: app), "the src folder")
    XCTAssertTrue(support.waitUntil { header.label == "/src" }, "src did not open: \(header.label)")
    support.tap(support.element("composer-completion-attach-@src/model/", in: app), "Attach model")
    XCTAssertTrue(
      support.element("composer-mention-src/model/", in: app).waitForExistence(timeout: 5),
      "Attach did not add the folder chip")
    XCTAssertFalse(header.exists, "the completions stayed open after attaching")
  }

  @MainActor
  func testFileOpensInEditAndSaves() throws {
    let support = LiveServerUITestSupport(self)
    let sessionID = try support.fixtureSession()
    let app = support.launch(opening: sessionID)
    support.waitForTranscript(sessionID, in: app)
    support.tap(app.buttons["toggle-inspector"], "the right-panel toggle")
    support.tap(support.element("src", in: app), "the src folder", timeout: 15)
    support.tap(support.element("main.swift", in: app), "main.swift")
    support.tap(
      support.element("workspace.viewer.mode", in: app).buttons["Edit"], "the Edit mode")
    let editor = support.element("workspace.editor", in: app)
    support.tap(editor, "the editor")
    support.type("// edited by the UI test\n", into: editor)
    let save = app.buttons["workspace.editor.save"]
    XCTAssertTrue(support.waitUntil { save.isEnabled }, "the edit left Save off")
    save.tap()
    XCTAssertTrue(
      app.staticTexts["Saved"].waitForExistence(timeout: 10) || !save.isEnabled,
      "Save did not save")
    if let workspace = ProcessInfo.processInfo.environment["OMNIGENT_UITEST_WORKSPACE"] {
      let saved = try String(contentsOfFile: "\(workspace)/src/main.swift", encoding: .utf8)
      XCTAssertTrue(saved.contains("edited by the UI test"), "the file on disk is \(saved)")
    }
    support.shot("file-edit-saved")
  }

  @MainActor
  func testPhoneTitleMenuSwitchesViewAndOpensPanelTabs() throws {
    let support = LiveServerUITestSupport(self)
    try XCTSkipUnless(support.isPhone, "iPhone title menu only")
    let sessionID = try support.fixtureSession()
    let app = support.launch(opening: sessionID)
    support.waitForTranscript(sessionID, in: app)

    openTitleMenu(support, app)
    if app.buttons["Terminal"].exists {
      app.buttons["Terminal"].tap()
      let terminal = app.descendants(matching: .any).matching(
        NSPredicate(
          format: "identifier IN {'session-terminal', 'terminal-offline', 'terminal-starting'}")
      ).firstMatch
      XCTAssertTrue(terminal.waitForExistence(timeout: 10), "Terminal did not show the terminal")
      openTitleMenu(support, app)
      support.tap(app.buttons["Chat"], "Chat in the title menu")
      support.waitForTranscript(sessionID, in: app)
      openTitleMenu(support, app)
    }
    support.tap(filesItem(app), "Files in the title menu")
    XCTAssertTrue(
      app.descendants(matching: .any)["README.md"].firstMatch.waitForExistence(timeout: 15),
      "Files did not open the panel")
    support.shot("title-menu-files")
  }

  @MainActor
  private func openTitleMenu(_ support: LiveServerUITestSupport, _ app: XCUIApplication) {
    let title = app.navigationBars.firstMatch.descendants(matching: .any)
      .matching(NSPredicate(format: "label == 'UI test fixture'")).firstMatch
    support.tap(title, "the title", timeout: 20)
    XCTAssertTrue(filesItem(app).waitForExistence(timeout: 5), "the title menu did not open")
  }

  @MainActor
  private func filesItem(_ app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Files'")).firstMatch
  }
}
