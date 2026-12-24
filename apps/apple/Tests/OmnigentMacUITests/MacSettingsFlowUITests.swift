import XCTest

/// Settings as a page of the window: every category shows its pane, changes persist across
/// relaunch, and leaving returns cleanly to the open conversation and draft.
final class MacSettingsFlowUITests: XCTestCase {
  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }

  @MainActor
  func testEverySettingsTabShowsItsPane() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    openSettings(live, app)

    let panes: [(category: String, content: XCUIElement)] = [
      ("General", live.element("settings.submit-with-command-return", in: app)),
      ("Notifications", live.element("settings.notifications.play-sound", in: app)),
      ("Appearance", live.element("settings.appearance", in: app)),
      ("Terminal", live.element("settings.terminal-font-family", in: app)),
      ("Phone", live.text(containing: "iPhone", in: app)),
      ("Servers", live.element("server-settings", in: app)),
      ("Local Server", live.text(containing: "Start the server when Omnigent opens", in: app)),
      ("Advanced", live.text(containing: "Reset Window Position", in: app)),
    ]
    for pane in panes {
      live.click(category(pane.category, live, app), "the \(pane.category) category")
      XCTAssertTrue(
        pane.content.appears(within: 10), "the \(pane.category) category shows the wrong pane")
    }
    live.shot(app, "settings-advanced")
  }

  @MainActor
  func testChangedSettingSurvivesRelaunch() {
    let live = MacLiveUITestSupport(self)
    var app = live.launchDemo()
    defer { app.terminate() }
    let before = togglePlaySound(live, app, click: true)
    live.quit(app)

    app = live.launchDemo()
    let after = togglePlaySound(live, app, click: false)
    XCTAssertNotEqual(before, after, "the changed setting did not survive the relaunch")

    // Restore the preference for subsequent flows.
    _ = togglePlaySound(live, app, click: true, reopen: false)
  }

  @MainActor
  func testSettingsLeavesTheConversationAsItWas() {
    let live = MacLiveUITestSupport(self)
    let app = live.launchDemo()
    defer { app.terminate() }
    live.openDemo("demo-question", in: app)
    let draft = "draft \(UUID().uuidString.prefix(6))"
    live.focusComposer(in: app)
    app.typeText(draft)
    let transcript = live.element("transcript-demo-question", in: app)
    let row = live.row("demo-question", in: app)
    let window = app.windows.firstMatch
    let (windows, tabs, title) = (app.windows.count, live.tabs("chat", in: app).count, window.title)

    live.click(live.element("sidebar-settings", in: app), "the sidebar's Settings button")
    let back = live.element("settings-back", in: app)
    XCTAssertTrue(back.appears(within: 10), "the gear showed no Settings page")
    XCTAssertEqual(app.windows.count, windows, "Settings opened another window")
    XCTAssertTrue(live.waitUntil { window.title == "Settings" }, "the title is \(window.title)")
    XCTAssertFalse(transcript.exists, "the conversation shows through Settings")
    XCTAssertFalse(row.exists, "the session sidebar shows through Settings")

    live.click(category("Notifications", live, app), "the Notifications category")
    let toggle = live.element("settings.notifications.play-sound", in: app)
    XCTAssertTrue(toggle.appears(within: 10), "no Play sound toggle")
    let sound = String(describing: toggle.value ?? "")
    toggle.click()
    XCTAssertTrue(
      live.waitUntil { String(describing: toggle.value ?? "") != sound },
      "the toggle did not change")
    app.typeText("zz")

    live.click(back, "Back")
    XCTAssertTrue(transcript.appears(within: 10), "Back did not return to the conversation")
    XCTAssertTrue(row.exists, "the session sidebar did not come back")
    XCTAssertEqual(live.composerText(in: app), draft, "the draft changed under Settings")
    XCTAssertEqual(live.tabs("chat", in: app).count, tabs, "the session's tabs changed")
    XCTAssertTrue(live.waitUntil { window.title == title }, "the title stayed \(window.title)")

    // Reopen on Notifications, restore the preference, and leave with Escape.
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(toggle.appears(within: 10), "Settings did not reopen on Notifications")
    toggle.click()
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(transcript.appears(within: 10), "Escape did not return to the conversation")
    live.assertRunning(app, "after leaving Settings")
  }

  @MainActor
  private func category(
    _ title: String, _ live: MacLiveUITestSupport, _ app: XCUIApplication
  ) -> XCUIElement {
    live.element("settings-category-\(title)", in: app)
  }

  @MainActor
  private func openSettings(_ live: MacLiveUITestSupport, _ app: XCUIApplication) {
    live.waitForDemoSessions(in: app)
    let windows = app.windows.count
    app.typeKey(",", modifierFlags: .command)
    XCTAssertTrue(
      live.element("settings-back", in: app).appears(within: 10),
      "Command-Comma showed no Settings page")
    XCTAssertEqual(app.windows.count, windows, "Settings opened another window")
  }

  @MainActor
  private func togglePlaySound(
    _ live: MacLiveUITestSupport, _ app: XCUIApplication, click: Bool, reopen: Bool = true
  ) -> String {
    if reopen {
      openSettings(live, app)
      live.click(category("Notifications", live, app), "the Notifications category")
    }
    let toggle = live.element("settings.notifications.play-sound", in: app)
    XCTAssertTrue(toggle.appears(within: 10), "no Play sound toggle")
    let value = String(describing: toggle.value ?? "")
    if click { toggle.click() }
    return value
  }
}
