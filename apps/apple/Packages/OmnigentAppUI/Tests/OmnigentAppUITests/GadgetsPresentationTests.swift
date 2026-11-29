#if os(macOS)
  import Foundation
  import OmnigentCoreFFI
  import OmnigentStores
  import OmnigentTestSupport
  import OmnigentUIComponents
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing
  import WebKit

  @testable import OmnigentAppUI

  extension ConnectedWindowFlowTests {
    @Test("A server must offer the gadget library; linked gadgets are read as the session viewer")
    func gadgetDirectoryAndGate() async throws {
      let server = threeSessionServer()
      let disabled = try await mounted(server, page: .inbox)
      #expect(try !disabled.screen.shows("Gadgets"))
      disabled.screen.close()
      server.route(
        "/v1/info",
        .json(#"{"single_user":true,"accounts_enabled":false,"features":{"gadgets":true}}"#))
      server.route(
        "/v1/gadgets/sessions/conv_a",
        .json(
          #"{"items":[{"id":"checklist","name":"Release checklist","permissions":{"read":true,"write_data":false}},{"id":"hidden","name":"Owner's board","permissions":{"read":false,"write_data":true}}],"next_cursor":null}"#
        ))
      server.route(
        "/v1/gadgets/shelf",
        .json(#"{"pinned":[{"id":"board","name":"Pinned dashboard"}],"next_cursor":null}"#))
      let mounted = try await mounted(server, page: .inbox)
      defer { mounted.screen.close() }
      try await settle(mounted.screen, untilShowing: "Gadgets")
      try await settle(mounted.screen, until: "the viewer’s pinned gadgets") {
        !server.requests("GET", "/v1/gadgets/shelf").isEmpty
      }
      try await settle(mounted.screen, untilShowing: "Pinned dashboard")
      let core = try #require(mounted.session.connection.core)
      let url = try #require(URL(string: "https://example.org/workspace"))
      let sheet = OffscreenWindow(
        GadgetsSheet(core: core, server: url, sessionID: "conv_a", websiteData: .nonPersistent()),
        width: 800, height: 600)
      defer { sheet.close() }
      try await settle(sheet, untilShowing: "Release checklist")
      #expect(try sheet.shows("Read only"))
      #expect(try sheet.shows("New Gadget"))
      #expect(try !sheet.shows("Owner's board"))
      #expect(server.requests("GET", "/v1/gadgets/sessions/conv_a").count == 1)
    }
  }
#endif
