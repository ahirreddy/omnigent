#if os(macOS)
  import AppKit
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
      let selector = try #require(sheet.allViews.compactMap { $0 as? NSSegmentedControl }.first)
      #expect(selector.segmentCount == 2)
      #expect(try !sheet.shows("Owner's board"))
      #expect(server.requests("GET", "/v1/gadgets/sessions/conv_a").count == 1)
    }

    @Test(
      "The sidebar opens the viewer’s gadget directory on the first click and dismisses it when disabled"
    )
    func sharedGadgetDiscovery() async throws {
      let server = threeSessionServer()
      server.route(
        "/v1/info",
        .json(
          #"{"single_user":true,"accounts_enabled":false,"features":{"gadgets":true},"gadget_sharing":false,"gadget_shared_list":true,"gadget_shared_listing":false}"#
        ))
      let empty = HttpResponse.json(#"{"items":[],"next_cursor":null}"#)
      server.route("/v1/gadgets", empty)
      server.route("/v1/gadgets/shared", empty)
      let mounted = try await mounted(server, page: .inbox)
      defer { mounted.screen.close() }
      let sheet = mounted.screen
      try await settle(sheet, untilShowing: "Gadgets")
      let sidebarRow = try #require(
        try sheet.allViews.compactMap { $0 as? NSTableRowView }.first {
          try sheet.shownText(under: $0).contains("Gadgets")
        })
      let rowFrame = sidebarRow.convert(sidebarRow.bounds, to: sheet.window.contentView)
      let button = try #require(sheet.controlFrames.first { rowFrame.contains($0) })
      try sheet.click(CGPoint(x: button.midX, y: button.midY))
      try await settle(sheet, untilShowing: "No gadgets in this list.")
      #expect(sheet.window.attachedSheet != nil)
      #expect(!server.requests("GET", "/v1/gadgets").isEmpty)
      try chooseSegment(1, on: sheet)
      try await settle(
        sheet, untilShowing: "Gadgets shared with you show up here after you open their link.")
      #expect(!server.requests("GET", "/v1/gadgets/shared").isEmpty)
      server.route(
        "/v1/gadgets/shared",
        .json(
          #"{"items":[{"id":"board","name":"Shared dashboard","owner_email":"owner@example.org","opened_at":42,"shared_via":"user","permissions":{"read":true,"write_data":false}},{"id":"group","name":"Shared checklist","owner_email":"team@example.org","shared_via":"group","permissions":{"read":true,"write_data":true}}],"next_cursor":null}"#
        ))
      try chooseSegment(0, on: sheet)
      try await settle(sheet, untilShowing: "No gadgets in this list.")
      try chooseSegment(1, on: sheet)
      try await settle(sheet, untilShowing: "Shared dashboard")
      #expect(try sheet.shows("Read only"))
      #expect(try sheet.shows("Shared by owner@example.org"))
      #expect(try sheet.shows("Shared by team@example.org with a group you’re in"))
      server.route("/v1/info", .json(#"{"single_user":true,"accounts_enabled":false}"#))
      mounted.session.connection.reloadOfferedPages()
      try await settle(sheet, until: "the disabled gadget directory to close") {
        sheet.window.attachedSheet == nil
      }
    }
  }
#endif
