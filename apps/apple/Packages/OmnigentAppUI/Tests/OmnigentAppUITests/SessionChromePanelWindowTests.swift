import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores
@testable import OmnigentUIComponents
@testable import OmnigentWorkspaceUI

/// The window's right panel: one column at the trailing edge, beside every pane, showing the
/// session's workspace whichever tab has the focus.
extension SessionChromeWindowTests {
  @Test("From a browser tab, the right-panel toggle shows the session's files at the trailing edge")
  func panelFromABrowserTab() async throws {
    let window = try await ChromeWindow.open()
    defer { window.screen.close() }
    try await window.loadPanelWorkspace()
    try await window.show(.browser(browserID: UUID()))
    #expect(window.panelColumn == nil, "the panel starts hidden")

    try window.click(control: ChromeWindow.panelToggle)
    #expect(window.chrome.panel.isShown)
    try await window.waitForPanelFile("alpha-notes.txt")
    try await window.settleUntilPanelOpen()
    let panel = try window.panelFrame()
    #expect(panel.maxX == window.screen.host.bounds.maxX, "at the window's trailing edge: \(panel)")
    #expect(window.panelSplits == 1, "one panel for the window, none per tab")
    let stored = window.preferences.string(forKey: InterfacePreferences.workspacePanelKey)
    #expect(stored == WorkspacePanelDefault.open.rawValue, "showing it is the next chat's default")

    // Option-Command-] is the toolbar button's own shortcut.
    let handled = try pressShortcut(
      window.screen, keyCode: 30, characters: "]", modifiers: [.command, .option])
    #expect(handled, "the toggle's shortcut answers from a browser tab")
    try await window.settleUntilPanelClosed()
    #expect(!window.chrome.panel.isShown)

    // Toggle Right Panel in the Conversation menu, which no conversation answers here.
    let toggle = try #require(window.probe.commands?.toggleInspector, "the menu's command")
    toggle()
    #expect(window.chrome.panel.isShown)
  }

  @Test("With a file of the session open in the panel, the controls stay and the toggle hides it")
  func fileOpenInThePanel() async throws {
    let window = try await ChromeWindow.open()
    defer { window.screen.close() }
    try await window.loadPanelWorkspace()
    let page = try await window.show(.browser(browserID: UUID()))
    try window.click(control: ChromeWindow.panelToggle)
    try await window.waitForPanelFile("alpha-notes.txt")
    // As the file's row in the panel opens it.
    let workspace = try #require(window.session.workspace(of: ChromeWindow.shown))
    await workspace.open(.file(path: "alpha-notes.txt", line: nil))
    try await settle(window.screen, untilShowing: "two", contains: true)
    #expect(window.sessionControls == ChromeWindow.controls, "with the panel's file open")
    #expect(window.tabs.selectedID == page.id, "the browser's tab is still the shown one")
    #expect(try window.panelFrame().maxX == window.screen.host.bounds.maxX)

    try window.click(control: ChromeWindow.panelToggle)
    try await window.settleUntilPanelClosed()
    #expect(!window.chrome.panel.isShown)

    window.session.tabs.show(.session(ChromeWindow.sideChat))
    try await settle(window.screen, until: "the other workspace") {
      window.session.workspace(of: ChromeWindow.sideChat) != nil
    }
    window.session.tabs.show(.session(ChromeWindow.shown))
    await window.screen.settleTasks()
    #expect(!window.chrome.panel.isShown, "a retained file does not reopen its closed panel")
  }

  @Test("In a split, the panel is one column at the trailing edge whichever pane has the focus")
  func panelBesideBothPanes() async throws {
    let window = try await ChromeWindow.open(width: 1_600)
    defer { window.screen.close() }
    try await window.loadPanelWorkspace()
    let page = try await window.show(.browser(browserID: UUID()))
    try await window.split(with: page, focus: .trailing)
    #expect(window.sessionControls == ChromeWindow.controls, "with the browser's pane focused")

    try window.click(control: ChromeWindow.panelToggle)
    try await window.waitForPanelFile("alpha-notes.txt")
    try await window.settleUntilPanelOpen()
    for focus in [TabPane.trailing, .leading] {
      window.tabs.focus(focus)
      try await settle(window.screen, until: "the panel with \(focus) focused") {
        let column = window.panelColumn
        let maxX = column.map { $0.convert($0.bounds, to: window.screen.host).maxX }
        return maxX == window.screen.host.bounds.maxX && window.panelSplits == 1
          && window.sessionControls == ChromeWindow.controls
          && window.showsPanelFile("alpha-notes.txt")
      }
      let panel = try window.panelFrame()
      #expect(panel.maxX == window.screen.host.bounds.maxX, "\(focus): \(panel)")
      #expect(window.panelSplits == 1, "\(focus): the window's one panel, no pane's own")
      #expect(window.sessionControls == ChromeWindow.controls, "with \(focus) focused")
      #expect(window.showsPanelFile("alpha-notes.txt"))
    }

    window.tabs.focus(.trailing)
    try await pause(window.screen, .milliseconds(200))
    try window.click(control: ChromeWindow.panelToggle)
    #expect(!window.chrome.panel.isShown, "the toggle hides it from the browser's pane")
    try await window.settleUntilPanelClosed()
  }

  @Test("With the chat alone, the panel is at the trailing edge and follows the session")
  func panelInASinglePane() async throws {
    let window = try await ChromeWindow.open()
    defer { window.screen.close() }
    try await window.loadPanelWorkspace()
    try window.click(control: ChromeWindow.panelToggle)
    try await window.waitForPanelFile("alpha-notes.txt")
    try await window.settleUntilPanelOpen()
    let panel = try window.panelFrame()
    #expect(panel.maxX == window.screen.host.bounds.maxX, "\(panel)")

    // Another session has its own panel state: this one's stays open for when it is back.
    let next = ChromeWindow.sideChat
    window.session.tabs.show(.session(next))
    try await settle(window.screen, until: "the incoming workspace") {
      window.session.workspace(of: next) != nil
    }
    try await window.loadPanelWorkspace(next)
    window.session.tabs.chrome(next).panel.isShown = true
    try await window.settleUntilPanelOpen()
    try await window.waitForPanelFile("beta-notes.txt")
    window.session.tabs.show(.session(ChromeWindow.shown))
    try await window.waitForPanelFile("alpha-notes.txt")
    window.session.tabs.show(.session(next))
    await window.screen.settleTasks()
    #expect(!window.showsPanelFile("alpha-notes.txt"))
    try await window.waitForPanelFile("beta-notes.txt")
    window.session.tabs.chrome(next).panel.isShown = false
    try await Task.sleep(for: .milliseconds(100))
    try await window.settleUntilPanelClosed("for the other session, by its own choice")
    window.session.tabs.show(.session(ChromeWindow.shown))
    try await window.settleUntilPanelOpen("as this session left it")
    #expect(try window.panelFrame().maxX == window.screen.host.bounds.maxX)
  }

  @Test("A rebuilt window restores a closed panel and uses its session width on reopening")
  func restoredPanel() async throws {
    let defaults = try scratchDefaults()
    do {
      let window = try await ChromeWindow.open(preferences: defaults)
      defer { window.screen.close() }
      window.chrome.panel.isShown = true
      try await window.settleUntilPanelOpen()
      window.chrome.panelWidth.value = 653
      window.chrome.panel.isShown = false
      try await window.settleUntilPanelClosed()
    }
    defaults.set(
      WorkspacePanelDefault.open.rawValue, forKey: InterfacePreferences.workspacePanelKey)
    let rebuilt = try await ChromeWindow.open(preferences: defaults)
    defer { rebuilt.screen.close() }
    #expect(rebuilt.chrome.panel.choice == .collapsed)
    #expect(rebuilt.panelColumn == nil)
    try rebuilt.click(control: ChromeWindow.panelToggle)
    try await rebuilt.settleUntilPanelOpen()
    #expect(try rebuilt.panelFrame().width == 653)
  }

  @Test("With its chat focused, the chat's own menu commands reach the window's panel")
  func chatCommandsReachTheWindowsPanel() async throws {
    let window = try await ChromeWindow.open()
    defer { window.screen.close() }
    try await window.loadPanelWorkspace()
    let openChanges = try #require(window.probe.commands?.openChanges, "the chat's command")
    openChanges()
    try await window.settleUntilPanelOpen()
    try await settle(window.screen, until: "the changes tab") {
      window.chrome.inspectorTab == .changes
    }
    #expect(window.chrome.inspectorTab == .changes)
    #expect(try window.panelFrame().maxX == window.screen.host.bounds.maxX)
    #expect(window.panelSplits == 1, "the window's panel, and none of the chat's own")
  }

  @Test("The window reads the panel's pull requests, and again when a turn ends, over any tab")
  func pullRequestsFollowTheSession() async throws {
    let window = try await ChromeWindow.open()
    defer { window.screen.close() }
    try await window.loadPanelWorkspace()
    try await settle(window.screen, until: "the pull requests") {
      !window.server.requests("GET", ChromeWindow.pullRequests).isEmpty
    }
    try await Task.sleep(for: .milliseconds(300))
    let atOpen = window.server.requests("GET", ChromeWindow.pullRequests).count
    #expect(atOpen == 1, "the window reads them once, the chat inside not at all: \(atOpen)")
    try await window.show(.newTab)
    let read = window.server.requests("GET", ChromeWindow.pullRequests).count
    #expect(read == atOpen, "a tab switch reads them no more: \(read)")
    let store = try #require(window.session.connection.conversations[ChromeWindow.shown])
    for status in [OmnigentCoreFFI.TurnStatus.running, .idle] {
      var header =
        store.header
        ?? OmnigentCoreFFI.SessionHeader(
          id: ChromeWindow.shown, title: "", status: .idle, readOnly: false, archived: false,
          permissionLevel: nil, failureMessage: nil, settings: nil)
      header.status = status
      store.apply(
        revision: store.revision + 1,
        change: TranscriptChange(rows: [], header: header, sections: nil))
      try await pause(window.screen, .milliseconds(200))
    }
    try await settle(window.screen, until: "the pull requests after the turn") {
      window.server.requests("GET", ChromeWindow.pullRequests).count == read + 1
    }
  }

  @Test("The end of a collapse or expand, reported after the session changed, chooses nothing")
  func lateReportAfterASwitch() async throws {
    let window = try await ChromeWindow.open()
    defer { window.screen.close() }
    try window.click(control: ChromeWindow.panelToggle)
    try await window.settleUntilPanelOpen()
    let column = try PanelColumnReports(window)
    // On a busy Mac, AppKit ends the expand begun for this session once the next one shows.
    window.session.tabs.show(.session("conv_c"))
    column.send(collapsed: false)
    #expect(window.session.tabs.chrome("conv_c").panel.choice == nil, "conv_c chose nothing")
    try await window.settleUntilPanelClosed("for the other session, by its default")

    window.session.tabs.show(.session(ChromeWindow.shown))
    try await window.settleUntilPanelOpen("as this session left it")
    window.session.tabs.show(.usage)
    try await settle(window.screen, until: "the page") { window.sessionControls.isEmpty }
    // The page's collapse ends once the session is back.
    window.session.tabs.show(.session(ChromeWindow.shown))
    column.send(collapsed: true)
    #expect(window.chrome.panel.choice == .open, "the session's own choice")
    try await window.settleUntilPanelOpen("the session's panel, back as it was")
  }

  @Test("A page without a session shows no session controls and no panel")
  func noChromeOverAPage() async throws {
    let window = try await ChromeWindow.open()
    defer { window.screen.close() }
    try window.click(control: ChromeWindow.panelToggle)
    try await window.settleUntilPanelOpen()
    window.session.tabs.show(.usage)
    try await settle(window.screen, until: "the page without session chrome") {
      window.sessionControls.isEmpty && !window.session.tabs.shownPanel.value
        && window.probe.commands == nil
    }
    #expect(window.sessionControls.isEmpty, "\(window.toolbarLabels)")
    #expect(!window.session.tabs.shownPanel.value, "a page has no panel to show")
    #expect(window.probe.commands == nil, "no session answers the Conversation menu")
    window.session.tabs.show(.session(ChromeWindow.shown))
    try await settle(window.screen, until: "the session's chrome") {
      window.sessionControls == ChromeWindow.controls && window.chrome.panel.isShown
    }
    #expect(window.sessionControls == ChromeWindow.controls)
    #expect(window.chrome.panel.isShown, "the page left the session's own choice alone")
    try await window.settleUntilPanelOpen("the session's panel, back as it was")
  }
}

extension ChromeWindow {
  /// The native row draws its name directly, with no child text field.
  fileprivate func showsPanelFile(_ name: String) -> Bool {
    guard let column = panelColumn else { return false }
    return screen.allViews.contains {
      $0.accessibilityIdentifier() == "workspace.tree.row." + name && $0.isDescendant(of: column)
        && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
    }
  }

  fileprivate func waitForPanelFile(_ name: String) async throws {
    try await settle(screen, until: "the file row \(name)") { showsPanelFile(name) }
  }

  /// The mock stream sends no session detail. Files require that detail's workspace grant.
  fileprivate func loadPanelWorkspace(_ id: String = ChromeWindow.shown) async throws {
    try await settle(screen, until: "the opened chat") {
      session.connection.conversations[id]?.hasOpened == true
    }
    let store = try #require(session.connection.conversations[id])
    server.route(
      "/v1/sessions/\(id)/resources/environments/default",
      .json(
        #"{"id":"default","type":"environment","name":"workspace","metadata":{"root":"/work/\#(id)"}}"#
      ))
    var header = ConversationFixtures.header()
    header.id = id
    header.workspaceFilesAllowed = true
    store.apply(
      revision: store.revision + 1,
      change: TranscriptChange(rows: [], header: header, sections: []))
    await screen.settleTasks()
  }
}

/// Repeats the native collapse notification, as when layout completes after a session switch.
@MainActor
private struct PanelColumnReports {
  let item: NSSplitViewItem

  init(_ window: ChromeWindow) throws {
    let split = try #require(window.panelSplit, "the right panel's split view")
    let controller = try #require(split.delegate as? InspectorSplitController)
    item = try #require(controller.splitViewItems.last, "the panel's item")
  }

  func send(collapsed: Bool) {
    #expect(item.isCollapsed == collapsed)
    let key = #keyPath(NSSplitViewItem.isCollapsed)
    item.willChangeValue(forKey: key)
    item.didChangeValue(forKey: key)
  }
}
