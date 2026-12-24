import XCTest

/// Live-server Mac workflows: browser tab loading, terminal command execution, per-session tabs,
/// and right-panel inspector / workspace file navigation.
final class MacWorkflowUITests: XCTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }

  #if OMNIGENT_CHROMIUM
    @MainActor
    func testBrowserTabLoadsAPage() throws {
      let live = MacLiveUITestSupport(self)
      let session = try live.fixtureSession()
      let page = try live.writePage(title: "Omnigent UI check \(UUID().uuidString.prefix(8))")
      let app = live.launch()
      defer { app.terminate() }
      live.open(session, in: app)

      live.openBrowserTab(loading: page, in: app)
      live.assertRunning(app, "after loading the page")
      live.shot(app, "browser-page")
    }
  #endif

  @MainActor
  func testTerminalTabRunsACommand() throws {
    let live = MacLiveUITestSupport(self)
    try live.requireTerminals()
    let session = try live.fixtureSession()
    let marker = try live.fixtureWorkspace().appending(
      path: "terminal-check-\(UUID().uuidString).txt")
    defer { try? FileManager.default.removeItem(at: marker) }
    let app = live.launch()
    defer { app.terminate() }
    live.open(session, in: app)

    let surface = live.openShellTab(in: app)
    surface.click()
    app.typeText("echo terminal-ok > '\(marker.path)'\r")
    XCTAssertTrue(
      live.waitUntil(timeout: 30) { FileManager.default.fileExists(atPath: marker.path) },
      "the command did not run (no \(marker.lastPathComponent))")
    XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "terminal-ok\n")
    live.assertRunning(app, "after the command")

    app.typeKey("`", modifierFlags: .control)
    XCTAssertTrue(live.element("transcript-\(session)", in: app).appears(within: 10))
    app.typeKey("`", modifierFlags: .control)
    let ownTerminal = live.element("session-terminal", in: app)
    XCTAssertTrue(
      live.waitUntil(timeout: 30) { ownTerminal.exists || (surface.exists && surface.isHittable) },
      "Control-` showed no terminal\n\(app.debugDescription)")
    app.typeKey("`", modifierFlags: .control)
    XCTAssertTrue(
      live.waitUntil(timeout: 10) {
        !ownTerminal.exists && !(surface.exists && surface.isHittable)
          && live.element("transcript-\(session)", in: app).exists
      }, "Control-` did not come back to the chat")
    live.assertRunning(app, "after toggling the terminal")
  }

  @MainActor
  func testSessionsKeepTheirOwnTabs() throws {
    let live = MacLiveUITestSupport(self)
    let session = try live.fixtureSession()
    let other = try live.longSession()
    let app = live.launch()
    defer { app.terminate() }
    live.open(session, in: app)
    if MacLiveUITestSupport.hostHasTmux { live.openShellTab(in: app) }
    #if OMNIGENT_CHROMIUM
      app.typeKey("b", modifierFlags: [.command, .option])
      XCTAssertTrue(
        live.tabs("browser", in: app).firstMatch.appears(within: 20), "no browser tab")
    #endif
    let ownTabs = otherTabCount(live, app)
    try XCTSkipIf(ownTabs == 0, "This edition and host can open neither a browser nor a terminal.")

    live.open(other, in: app)
    XCTAssertTrue(
      live.waitUntil { otherTabCount(live, app) == 0 },
      "the other session shows the first one's tabs")

    live.open(session, in: app)
    XCTAssertTrue(
      live.waitUntil { otherTabCount(live, app) == ownTabs }, "coming back lost the session's tabs")
    live.assertRunning(app, "back in the first session")
  }

  @MainActor
  private func otherTabCount(_ live: MacLiveUITestSupport, _ app: XCUIApplication) -> Int {
    live.tabs("terminal", in: app).count + live.tabs("browser", in: app).count
  }
}

/// Inspector sections, file tree browsing/filtering, and workspace `@` mentions on the live server.
final class MacWorkspaceFlowUITests: XCTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }

  @MainActor
  func testInspectorShowsEverySection() throws {
    let live = MacLiveUITestSupport(self)
    let session = try live.fixtureSession()
    let app = live.launch()
    defer { app.terminate() }
    live.open(session, in: app)
    live.showInspector(in: app)

    let sections = [
      ("files", live.element("workspace.tree", in: app)),
      ("changes", live.element("workspace.changes", in: app)),
      ("info", live.text(containing: "Session ID", in: app)),
    ]
    for (section, content) in sections {
      live.click(live.element("inspector-tab-\(section)", in: app), "the \(section) tab")
      XCTAssertTrue(content.appears(within: 20), "the \(section) section shows nothing")
    }
    for section in ["pullRequests", "agents"] {
      let tab = live.element("inspector-tab-\(section)", in: app)
      if tab.exists { tab.click() }
      live.assertRunning(app, "on the \(section) section")
    }
  }

  @MainActor
  func testSingleClickOpensAFileAndFilterNarrowsTheTree() throws {
    let live = MacLiveUITestSupport(self)
    let session = try live.fixtureSession()
    let app = live.launch()
    defer { app.terminate() }
    live.open(session, in: app)
    live.showInspector(in: app)
    live.click(live.element("inspector-tab-files", in: app), "the Files tab")

    let notes = live.element("workspace.tree.row.notes.md", in: app)
    XCTAssertTrue(notes.appears(within: 30), "the tree did not load")
    let filter = live.element("workspace.tree.filter", in: app)
    live.click(filter, "the filter")
    filter.typeText("README")
    XCTAssertTrue(notes.disappears(within: 15), "the filter left a file that differs")

    live.click(live.element("workspace.tree.row.README.md", in: app), "README.md", timeout: 10)
    XCTAssertTrue(
      live.element("workspace.viewer", in: app).appears(within: 20),
      "one click did not open the file")
  }

  @MainActor
  func testAtMentionAttachesAFolder() throws {
    let live = MacLiveUITestSupport(self)
    let session = try live.fixtureSession()
    let app = live.launch()
    defer { app.terminate() }
    live.open(session, in: app)

    clearDraft(live, in: app)
    app.typeText("@")
    XCTAssertTrue(
      live.element("composer-completions", in: app).appears(within: 20), "no completions")
    live.click(live.element("composer-completion-@src/", in: app), "the src folder", timeout: 20)
    live.click(
      live.element("composer-completion-attach-@src/model/", in: app), "Attach model", timeout: 20)
    XCTAssertTrue(
      live.element("composer-mention-src/model/", in: app).appears(within: 10),
      "the folder is not in the composer")
    clearDraft(live, in: app)
    XCTAssertTrue(
      live.element("composer-mention-src/model/", in: app).disappears(within: 10),
      "the folder stayed in the draft")
    XCTAssertEqual(live.composerText(in: app), "")
  }

  @MainActor
  private func clearDraft(_ live: MacLiveUITestSupport, in app: XCUIApplication) {
    let remove = app.buttons["Remove src/model/"]
    if remove.exists { remove.click() }
    live.focusComposer(in: app)
    app.typeKey("a", modifierFlags: .command)
    app.typeKey(.delete, modifierFlags: [])
  }
}
