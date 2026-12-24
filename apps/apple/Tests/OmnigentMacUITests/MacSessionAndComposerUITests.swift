import XCTest

/// Core Mac session creation, sidebar management, search/filters, and composer flows on the
/// offline demo server.
final class MacNewSessionFlowUITests: XCTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }

  @MainActor
  func testSidebarRowOpensTheForm() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-notes", in: app)

    live.click(live.element("sidebar-new-session", in: app), "New session")
    XCTAssertTrue(live.element("new-session-page", in: app).appears(within: 10), "no form")
    XCTAssertTrue(live.composer(in: app).appears(within: 10), "the form has no composer")
  }

  @MainActor
  func testChosenAgentIsWhatTheSessionUses() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openNewSession(in: app)

    let chip = live.element("composer-configuration", in: app)
    live.click(chip, "the agent picker")
    live.clickMenuItem("Sample Claude", in: app)
    XCTAssertTrue(
      live.waitUntil { chip.label.contains("Sample Claude") }, "the form shows \(chip.label)")
    live.send("Which agent is this?", in: app)
    XCTAssertTrue(live.anyTranscript(in: app).appears(within: 15), "the session did not start")
    XCTAssertTrue(
      live.waitUntil { chip.label.contains("Claude Code") }, "the session runs \(chip.label)")
  }

  @MainActor
  func testFolderBrowserSetsTheFolder() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openNewSession(in: app)

    let chip = live.element("new-session-folder", in: app)
    live.click(chip, "the folder chip")
    live.clickMenuItem("Browse Folders\u{2026}", in: app)
    let choose = live.element("folder-browser-choose", in: app)
    XCTAssertTrue(choose.appears(within: 10), "the folder browser did not open")
    live.click(live.element("folder-browser-row-demo", in: app), "the demo folder")
    XCTAssertTrue(live.waitUntil { choose.isEnabled }, "the browser offers no folder to choose")
    choose.click()
    XCTAssertTrue(choose.disappears(within: 10), "Choose left the browser open")
    XCTAssertTrue(
      live.waitUntil { chip.label.contains("demo") }, "the chip still says \(chip.label)")
  }

  @MainActor
  func testFirstMessageShowsAtOnceAndTheReplyArrives() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    let message = "First message \(UUID().uuidString.prefix(6))"

    live.startDemoSession(message, in: app)
    live.assertShows(message, in: app, timeout: 5)
    XCTAssertTrue(
      live.text(containing: "sample reply", in: app).appears(within: 60),
      "the reply never arrived")
    XCTAssertTrue(
      live.element("composer-stop", in: app).disappears(within: 60),
      "the turn did not end")
  }
}

/// Session sidebar lifecycle on the offline demo server: open, rename, pin, archive/undo, delete,
/// search, and Needs you filter.
final class MacSessionFlowUITests: XCTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }

  @MainActor
  func testSingleClickOpensASession() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-notes", in: app)

    live.clickTitle(of: live.row("demo-question", in: app), "the demo-question row")
    XCTAssertTrue(
      live.element("transcript-demo-question", in: app).appears(within: 10),
      "one click did not open the session")
    XCTAssertFalse(live.element("session-row-rename-field", in: app).exists, "it began a rename")
    XCTAssertFalse(live.element("transcript-demo-notes", in: app).exists, "the old session stayed")
  }

  @MainActor
  func testContextMenuRenamesASession() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    let title = "Renamed \(UUID().uuidString.prefix(6))"

    live.contextMenu(live.row("demo-question", in: app), choose: "Rename\u{2026}", in: app)
    XCTAssertTrue(app.sheets.firstMatch.appears(within: 10), "no rename prompt")
    app.typeKey("a", modifierFlags: .command)
    app.typeText(title)
    live.clickDialogButton("Rename", in: app)
    live.assertRow("demo-question", in: app, contains: title)
  }

  @MainActor
  func testPinAndUnpin() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    let row = live.row("demo-question", in: app)
    live.waitForDemoSessions(in: app)
    live.assertRow("demo-question", in: app, contains: "Pinned", false)

    live.contextMenu(row, choose: "Pin", in: app)
    live.assertRow("demo-question", in: app, contains: "Pinned")
    live.contextMenu(row, choose: "Unpin", in: app)
    live.assertRow("demo-question", in: app, contains: "Pinned", false)
  }

  @MainActor
  func testArchiveHidesASessionAndUndoRestoresIt() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    let row = live.row("demo-question", in: app)

    live.contextMenu(row, choose: "Archive", in: app)
    XCTAssertTrue(
      live.text(containing: "Archive running session?", in: app).appears(within: 10),
      "Archive did not ask about the working agent")
    live.clickDialogButton("Archive", in: app)
    XCTAssertTrue(row.disappears(within: 10), "the archived row stayed")
    live.click(live.element("undo-action", in: app), "Undo")
    XCTAssertTrue(row.appears(within: 10), "Undo did not restore the session")
    XCTAssertTrue(
      live.element("undo-banner", in: app).disappears(within: 10), "the banner stayed")
  }

  @MainActor
  func testDeleteAsksFirst() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    let row = live.row("demo-question", in: app)

    live.contextMenu(row, choose: "Delete\u{2026}", in: app)
    live.clickDialogButton("Cancel", in: app)
    XCTAssertTrue(app.sheets.firstMatch.disappears(within: 10), "the dialog stayed")
    XCTAssertTrue(row.exists, "Cancel deleted the session")

    live.contextMenu(row, choose: "Delete\u{2026}", in: app)
    live.clickDialogButton("Delete", in: app)
    XCTAssertTrue(row.disappears(within: 15), "Delete left the session")
  }

  @MainActor
  func testSearchAndNeedsYouFilterNarrowTheSidebar() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.waitForDemoSessions(in: app)
    let notes = live.row("demo-notes", in: app)

    let search = app.windows.firstMatch.searchFields.firstMatch
    live.click(search, "the sidebar's search field")
    search.typeText("first release")
    XCTAssertTrue(notes.disappears(within: 10), "search left a session that differs")
    XCTAssertTrue(live.row("demo-question", in: app).exists, "search hid the match")
    live.clear(search)
    XCTAssertTrue(notes.appears(within: 10), "clearing did not restore the list")

    live.click(live.element("quick-filter-needsResponse", in: app), "the Needs you filter")
    XCTAssertTrue(notes.disappears(within: 10), "an idle session stayed")
    XCTAssertTrue(live.row("demo-design", in: app).exists, "the approval is not listed")
    XCTAssertTrue(live.row("demo-question", in: app).exists, "the question is not listed")
  }
}

/// Core composer workflows on the offline demo server: follow-up turn, queueing, and model switch.
final class MacComposerFlowUITests: XCTestCase {
  private let turnTimeout: TimeInterval = 240

  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }

  @MainActor
  func testFollowUpMessageGetsItsOwnReply() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.startIdleDemoSession(in: app)
    let replies = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH 'message-' AND identifier CONTAINS '-reply-'"))
    let before = replies.count
    let working = live.element("transcript-working", in: app)
    XCTAssertTrue(working.disappears(within: 15), "the stopped reply still shows working")

    let followUp = "Follow up \(UUID().uuidString.prefix(6))"
    live.send(followUp, in: app)
    XCTAssertTrue(working.appears(within: 3), "Working did not show right after sending")
    live.assertShows(followUp, in: app)
    XCTAssertTrue(
      live.waitUntil(timeout: 60) { replies.count > before }, "the follow-up got no reply")
  }

  @MainActor
  func testMessageQueuedWhileRunningSendsAfterTheTurn() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.startDemoSession("Summarize the open questions in detail", in: app)
    XCTAssertTrue(live.element("composer-stop", in: app).appears(within: 15), "no turn ran")

    let message = "Queued \(UUID().uuidString.prefix(6))"
    live.focusComposer(in: app)
    app.typeText(message)
    let send = live.element("composer-send", in: app)
    if send.label == "Queue after this turn" {
      send.click()
    } else {
      app.typeKey(.return, modifierFlags: [.command, .option])
    }
    let queued = live.elements(prefix: "queued-", in: app).firstMatch
    XCTAssertTrue(queued.appears(within: 10), "the message did not join the queue")
    XCTAssertFalse(live.composerText(in: app).contains(message), "it stayed in the composer")
    XCTAssertTrue(queued.disappears(within: turnTimeout), "the queue never sent it")
    XCTAssertTrue(
      live.text(containing: message, in: app).appears(within: 15),
      "the queued message is not in the transcript")
  }

  @MainActor
  func testModelChipSwitchesTheModel() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.startIdleDemoSession(in: app)

    let chip = live.element("composer-configuration", in: app)
    live.click(chip, "the model chip")
    live.clickMenuItem("Sample Fast", in: app)
    XCTAssertTrue(
      live.waitUntil(timeout: 15) { chip.label.contains("Sample Fast") },
      "the chip still says \(chip.label)")
  }
}
