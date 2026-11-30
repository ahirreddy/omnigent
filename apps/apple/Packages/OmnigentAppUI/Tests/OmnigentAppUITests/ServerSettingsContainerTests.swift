import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import SwiftUI
import Testing

@testable import OmnigentAppUI

/// Settings > Servers: which server and pane it shows, and what leaves the window.
@MainActor
@Suite("Server settings window", .serialized, .timeLimit(.minutes(1)))
struct ServerSettingsContainerTests {
  private final class Opened {
    var urls: [URL] = []
    var sessions: [String] = []
    var succeeds = true
  }

  private struct Page {
    let screen: OffscreenWindow<ServerSettingsContainer>
    let navigator: SettingsNavigator
    let opened: Opened
    let connection: ConnectionStore
  }

  private func page(
    _ server: AppServer = settingsServer(), info: String = everyPageInfo,
    also other: ConnectionStore? = nil
  ) async throws -> Page {
    SystemSideEffects.install()
    let connection = try await signedInStore(server)
    server.route("/v1/info", .json(info))
    server.route("/v1/me", .json(#"{"user_id":"ada","is_admin":true}"#))
    let navigator = SettingsNavigator()
    let opened = Opened()
    let container = ServerSettingsContainer(
      connections: { [connection] + (other.map { [$0] } ?? []) },
      opener: ExternalURLOpener { url in
        opened.urls.append(url)
        return opened.succeeds
      },
      navigator: navigator,
      openSession: { _, id in opened.sessions.append(id) })
    let screen = OffscreenWindow(container, width: 1000, height: 800)
    try await pause(screen, .milliseconds(100))
    return Page(screen: screen, navigator: navigator, opened: opened, connection: connection)
  }

  private func show(_ pane: ServerSettingsPane, url: String? = nil, on page: Page) async throws {
    page.navigator.show(.server(url: url, pane: pane))
    try await pause(page.screen, .milliseconds(150))
  }

  /// Clicks a control of the window: the server picker is the first, then the pane's.
  private func clickInPane(_ index: Int, on page: Page) throws {
    let frame = page.screen.controlFrames[index]
    try page.screen.click(CGPoint(x: frame.midX, y: frame.midY))
  }

  @Test("It opens on the first signed-in server, and a request moves it to a pane")
  func showsARequest() async throws {
    let page = try await page()
    defer { page.screen.close() }
    #expect(try page.screen.shows("Signed in as"))
    try await show(.mcp, on: page)
    #expect(page.navigator.serverRequest == nil, "the request was taken")
    try await settle(page.screen, untilShowing: "Docs")
    #expect(try !page.screen.shows("Signed in as"))
  }

  /// The middle of the sidebar row that draws `title`, once the sidebar has drawn it.
  private func rowPoint(titled title: String, on page: Page) async throws -> CGPoint {
    let screen = page.screen
    func row() -> (list: NSTableView, row: Int)? {
      guard let list = screen.allViews.lazy.compactMap({ $0 as? NSTableView }).first else {
        return nil
      }
      let row = (0..<list.numberOfRows).first { row in
        guard let view = list.rowView(atRow: row, makeIfNecessary: false) else { return false }
        return (try? screen.shownText(under: view).contains(title)) == true
      }
      return row.map { (list, $0) }
    }
    // A busy machine can draw the sidebar's rows a moment after the page.
    try await settle(screen, until: "a row titled \(title)") { row() != nil }
    let found = try #require(row(), "no row titled \(title)")
    let frame = found.list.convert(
      found.list.rect(ofRow: found.row), to: screen.activeWindow.contentView)
    return CGPoint(x: frame.midX, y: frame.midY)
  }

  @Test("Clicking a pane in the sidebar shows it and reads its data from the server")
  func clickingAPane() async throws {
    let server = settingsServer()
    let page = try await page(server)
    defer { page.screen.close() }
    try await settle(page.screen, untilShowing: "Signed in as")
    #expect(server.requests("GET", "/v1/mcp-registry/services").isEmpty)
    try page.screen.click(try await rowPoint(titled: ServerSettingsPane.mcp.title, on: page))
    try await settle(page.screen, untilShowing: "Docs")
    #expect(!server.requests("GET", "/v1/mcp-registry/services").isEmpty)
    #expect(try !page.screen.shows("Signed in as"))
  }

  @Test("A request can name another signed-in server, however its address is spelled")
  func anotherServer() async throws {
    let otherServer = settingsServer()
    let other = try await signedInStore(otherServer, url: "http://127.0.0.1:7777")
    otherServer.route("/v1/info", .json(everyPageInfo))
    otherServer.route("/v1/me", .json(#"{"user_id":"ada","is_admin":false}"#))
    let page = try await page(also: other)
    defer { page.screen.close() }
    func offersMembers() -> Bool {
      ServerSettingsContainer.searchablePanes(
        navigator: page.navigator, connections: [page.connection, other]
      ).contains(.members)
    }
    try await settle(page.screen, until: "the first server's Members result", offersMembers)
    #expect(otherServer.requests("GET", "/v1/mcp-registry/services").isEmpty)
    try await show(.mcp, url: "HTTP://127.0.0.1:7777/", on: page)
    try await settle(page.screen, until: "the other server's services") {
      !otherServer.requests("GET", "/v1/mcp-registry/services").isEmpty
    }
    #expect(
      ServerSettingsContainer.searchServerURL(
        navigator: page.navigator, connections: [page.connection, other])
        == other.connectedServer?.baseUrl)
    #expect(!offersMembers())
  }

  @Test("A browser-only MCP service opens the server's web settings; a failure says so")
  func connectingInTheBrowser() async throws {
    let server = settingsServer()
    server.route(
      "/v1/mcp-registry/services",
      .json(
        #"{"data":[{"id":"empty","title":"Empty","auth":"bearer","connected":false},{"id":"web","title":"Web","auth":"oauth","connected":false}],"has_more":false}"#
      ))
    let page = try await page(server)
    defer { page.screen.close() }
    try await show(.mcp, on: page)
    try await settle(page.screen, untilShowing: "Web")
    page.opened.succeeds = false
    try clickInPane(2, on: page)
    try await settle(page.screen, untilShowing: "Could not open", contains: true)
    #expect(page.opened.urls.map(\.absoluteString) == ["http://127.0.0.1:6767/settings/mcp"])
  }

  @Test("A provider that isn't connected opens the integrations page")
  func anIntegrationInTheBrowser() async throws {
    let server = settingsServer()
    server.route(
      "/v1/connections/github/status", .json(#"{"enabled":true,"connected":false}"#))
    let page = try await page(server)
    defer { page.screen.close() }
    try await show(.integrations, on: page)
    try await settle(page.screen, untilShowing: "Not connected")
    try clickInPane(1, on: page)
    try await settle(page.screen, until: "the link") { !page.opened.urls.isEmpty }
    #expect(page.opened.urls.first?.path() == "/settings/integrations")
  }

  @Test("Sign Out signs the server out, and the page lets it go")
  func signingOut() async throws {
    let page = try await page()
    defer { page.screen.close() }
    // The pane reads the server as it opens; Sign Out is clicked where it rests.
    try await settle(page.screen, untilShowing: "Signed in as", contains: true)
    _ = try await settledControlFrames(page.screen)
    // Sign Out is the confirmation's first button.
    SystemSideEffects.answer(alert: .alertFirstButtonReturn, for: page.screen.window)
    try clickInPane(1, on: page)
    // The confirmation and the sign-out request can take seconds on a busy machine.
    try await settle(page.screen, until: "the sign out", timeout: .seconds(15)) {
      !page.connection.isSignedIn
    }
  }

  @Test("Harnesses and Custom Agents show over the server's own stores")
  func hostedPanes() async throws {
    let server = settingsServer()
    server.route("/v1/harnesses", .json(#"{"data":[{"id":"claude-native","label":"Claude"}]}"#))
    server.route("/v1/agents", .json(#"{"data":[],"has_more":false}"#))
    let page = try await page(
      server,
      info:
        #"{"single_user":true,"agent_install":true,"agent_detail":true,"agent_config_edit":true}"#

    )
    defer { page.screen.close() }
    try await show(.harnesses, on: page)
    try await settle(page.screen, until: "the harnesses") {
      !server.requests("GET", "/v1/harnesses").isEmpty
    }
    try await show(.customAgents, on: page)
    try await settle(page.screen, until: "the agents") {
      !server.requests("GET", "/v1/agents").isEmpty
    }
    #expect(page.navigator.serverRequest == nil)
  }

  @Test("Custom Agents without agent_detail says the server needs an update and lists nothing")
  func customAgentsOnAnOlderServer() async throws {
    let server = settingsServer()
    server.route("/v1/agents", .json(#"{"data":[],"has_more":false}"#))
    let page = try await page(server, info: #"{"single_user":true,"agent_install":true}"#)
    defer { page.screen.close() }
    try await show(.customAgents, on: page)
    try await settle(
      page.screen, untilShowing: "Custom agents settings is unavailable", contains: true)
    #expect(server.requests("GET", "/v1/agents").isEmpty)
  }
}
