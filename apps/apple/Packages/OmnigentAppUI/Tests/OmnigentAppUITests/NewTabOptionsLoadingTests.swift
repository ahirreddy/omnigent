import Foundation
import OmnigentPlatform
import OmnigentRemoteBrowser
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

#if os(macOS)
  import AppKit
#endif

/// What the + menu offers is read when a session shows, without its New Tab page.
@MainActor
@Suite("New tab options", .serialized, .timeLimit(.minutes(1)))
struct NewTabOptionsLoadingTests {
  @Test("A shown session's terminals and remote browser profiles load for the + menu")
  func loadsForTheShownSession() async throws {
    let server = threeSessionServer()
    server.route("/v1/sessions/conv_a/agent", .json(#"{"terminals":["zsh","bash"]}"#))
    let connection = try await signedInStore(server)
    try await eventually("the session list") { connection.sessionList.isLoaded }
    let session = ServerSession(
      connection: connection, remoteBrowser: FixtureRemoteBrowser(latency: .milliseconds(1)))
    let screen = OffscreenWindow(
      AppWindowRoot(session: session, selection: WindowSelection(.session("conv_a"))).makeView(),
      width: 1200, height: 800)
    defer { screen.close() }
    try await settle(screen, until: "the session's options") {
      session.remoteBrowsers?.profiles["conv_a"] != nil
        && session.declaredTerminalNames(in: "conv_a") == .names(["zsh", "bash"])
    }
    #expect(session.tabs.current?.tabs.map(\.content) == [.chat(sessionID: "conv_a")])
    let window = WindowTabs(
      session: session, context: TabWindowContext(), showAll: {}, fail: { _ in })
    let menu = try #require(window.strip?.actions.newTabMenu)
    #expect(menu().state.terminals == .declared(["zsh", "bash"]))
    #expect(menu().state.remoteBrowserProfiles == ["default", "work"])
  }
  @Test(
    "New Tab explains confirmed unavailable streaming and retains the last capability on a network error"
  )
  func remoteBrowserAvailability() async throws {
    let server = threeSessionServer()
    let session = ServerSession(connection: try await signedInStore(server))
    session.tabs.show(.session("conv_a"))
    let window = WindowTabs(
      session: session, context: TabWindowContext(), showAll: {}, fail: { _ in })
    #expect(!window.newTabState.remoteBrowserUnavailable)
    #expect(window.newTabState.remoteBrowserIssue == .unconfirmed)
    server.route("/v1/info", .json(#"{"remote_browser":false}"#))
    await session.loadRemoteBrowserProfiles(nil)
    #expect(window.newTabState.remoteBrowserUnavailable)
    #expect(window.newTabActions(replacing: nil).openRemoteBrowser == nil)
    server.route("/v1/info", .json(#"{"remote_browser":true}"#))
    await session.loadRemoteBrowserProfiles(nil)
    #expect(!window.newTabState.remoteBrowserUnavailable)
    server.route("/v1/info", .json("{}", status: 503))
    await session.loadRemoteBrowserProfiles(nil)
    #expect(window.newTabActions(replacing: nil).openRemoteBrowser != nil)
    #expect(!window.newTabState.remoteBrowserUnavailable)
    session.connection.offlineServerURL = session.connectedURL?.absoluteString
    #expect(window.newTabState.remoteBrowserIssue == .offline)
    #expect(window.newTabActions(replacing: nil).openRemoteBrowser == nil)
    #expect(window.newTabActions(replacing: nil).recoverRemoteBrowser != nil)
  }

  @Test("An explicit retry checks the protocol before creating the streaming tab")
  func retryChecksSupport() async throws {
    let server = threeSessionServer()
    let session = ServerSession(connection: try await signedInStore(server))
    let window = WindowTabs(
      session: session, context: TabWindowContext(), showAll: {}, fail: { Issue.record("\($0)") })
    session.tabs.show(.session("conv_a"))
    let group = session.tabs.group("conv_a")
    let id = group.open(.newTab).id
    let path = "/v1/sessions/conv_a/resources/browsers"
    server.route("/v1/info", .json("{}", status: 503))
    let first = try #require(window.newTabActions(replacing: id).recoverRemoteBrowser)
    first()
    try await eventually("the capability read to fail") {
      group.remoteBrowserLaunchErrors[id] != nil
    }
    #expect(window.newTabState.remoteBrowserIssue == .unconfirmed)
    #expect(group.tab(id)?.content == .newTab)
    server.route("/v1/info", .json("{}"))
    first()
    try await eventually("the missing capability") {
      group.remoteBrowserLaunchErrors[id] == RemoteBrowserLaunchIssue.serverDisabled.detail
    }
    #expect(window.newTabState.remoteBrowserIssue == .serverDisabled)
    #expect(server.requests("POST", path).isEmpty)
    server.route("/v1/info", .json(#"{"remote_browser":true}"#))
    server.route(
      path, method: "POST",
      .json(#"{"id":"btab_enabled","type":"browser","metadata":{"url":"about:blank"}}"#))
    let retry = try #require(window.newTabActions(replacing: id).recoverRemoteBrowser)
    retry()
    try await eventually("the same page to become the streamed browser") {
      group.tab(id)?.content == .remoteBrowser(sessionID: "conv_a", tabID: "btab_enabled")
    }
    #expect(server.requests("POST", path).count == 1)
    #expect(group.remoteBrowserLaunchErrors[id] == nil)
  }

  @Test("New Tab on Inbox asks which session should host the browser")
  func chooseRemoteSession() async throws {
    let server = threeSessionServer()
    let connection = try await signedInStore(server)
    try await eventually("the session list") { connection.sessionList.isLoaded }
    let session = ServerSession(
      connection: connection, remoteBrowser: FixtureRemoteBrowser(latency: .milliseconds(1)))
    session.tabs.show(.session("conv_a"))
    session.tabs.show(.inbox)
    var presented = false
    let window = WindowTabs(
      session: session, context: TabWindowContext(), showAll: {}, fail: { Issue.record("\($0)") },
      chooseNewTabSession: { presented = true })
    window.commands.newTab()
    #expect(presented && session.tabs.currentSessionID == nil)
    #if os(macOS)
      let screen = OffscreenWindow(
        SessionlessNewTab(
          tabs: window, isPresented: NativeValue(get: { presented }, set: { presented = $0 })
        ).makeView(in: .init()),
        width: 600, height: 520)
      defer { screen.close() }
      try #require(await screen.waitUntil { screen.window.attachedSheet is SessionlessTabPanel })
      let sheet = try #require(screen.window.attachedSheet as? SessionlessTabPanel)
      #expect(sheet.sheetParent === screen.window)
      sheet.search.stringValue = "/WORK/CONV_B"
      sheet.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
      let table = sheet.choices.table
      #expect(table.numberOfRows == 1)
      let button = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSButton)
      #expect(button.accessibilityIdentifier() == "newtab-remote-session/conv_b")
      #expect(button.accessibilityPerformPress())
    #else
      let screen = OffscreenWindow(
        SessionlessNewTabPage(tabs: window, close: { presented = false }).makeView(in: .init()),
        width: 460, height: 430)
      defer { screen.close() }
      try await settle(screen, untilShowing: "/work/conv_b")
      try screen.click(try center(of: "newtab-remote-session/conv_b", in: screen))
    #endif
    try await eventually("the chosen session’s streamed tab") {
      guard case .remoteBrowser(sessionID: "conv_b", tabID: _) = session.tabs.selected?.content
      else { return false }
      return true
    }
    #expect(!presented && session.tabs.currentSessionID == "conv_b")
    #expect(session.tabs.group("conv_a").tabs.count == 1)
  }
}
