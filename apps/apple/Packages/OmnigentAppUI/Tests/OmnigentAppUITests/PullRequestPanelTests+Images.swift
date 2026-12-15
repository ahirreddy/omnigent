import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

extension PullRequestPanelTests {
  private func envelope(_ flags: UInt8, _ json: String) throws -> Data {
    let bytes = Data(json.utf8)
    let size = try #require(UInt8(exactly: bytes.count))
    return Data([flags, 0, 0, 0, size]) + bytes
  }

  private func imageResponse() throws -> (Data, HttpResponse) {
    let base64 =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    let pixel = try #require(Data(base64Encoded: base64))
    let response =
      try envelope(
        0, #"{"metadata":{"contentType":"image/png","size":"\#(pixel.count)"},"data":"\#(base64)"}"#
      ) + envelope(2, "{}")
    return (
      pixel,
      HttpResponse(
        status: 200, headers: [HttpHeader(name: "Content-Type", value: "application/connect+json")],
        body: response)
    )
  }

  @Test(
    "The PR description reads private images through its owner and discards an in-flight read after switching identity"
  )
  func protectedDescriptionImage() async throws {
    let server = AppServer()
    let url = "https://github.com/o/r/pull/7"
    let image = "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
    let detail =
      #"{"available":true,"auth":{"authenticated":true},"pr":{"number":7,"title":"Fixture","state":"OPEN","url":"\#(url)","body":"![Chart](\#(image))"}}"#
    servePendingReview(on: server, detail: detail)
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    let path = prefix + "ReadPullRequestImage"
    server.route(
      prefix + "GetCapabilities", method: "POST",
      .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","ReadPullRequestImage"]}"#
      ))
    let (pixel, response) = try imageResponse()
    server.route(path, method: "POST", response)
    let connection = try await signedInStore(server)
    let panel = try #require(connection.makePanelStore("conv_a"))
    let owner = PullRequestViewedScope(server: "https://example.org", user: "owner")
    panel.viewedScope = { owner }
    await panel.showPullRequest(url)
    let scope = try #require(panel.imageScope(for: url))
    #expect(scope == owner)
    #expect(try await panel.readPullRequestImage(image, on: url, scope: scope) == pixel)
    let extras = PullRequestPanelSlots.extras(panel, canEdit: false)
    let screen = OffscreenWindow(
      PullRequestsPanel(state: .loading, extras: extras, open: nil, refresh: nil).makeView(),
      width: 700,
      height: 850)
    defer { screen.close() }
    try await eventually("the PR description's image request") {
      server.requests("POST", path).count == 2
    }
    let gate = server.hold(path, method: "POST")
    defer { gate.release() }
    let pending = Task { try await panel.readPullRequestImage(image, on: url, scope: scope) }
    try await eventually("the pending image read") { gate.arrivals == 1 }
    panel.viewedScope = { PullRequestViewedScope(server: "https://example.org", user: "viewer") }
    gate.release()
    await #expect(throws: CancellationError.self) { try await pending.value }
    await #expect(throws: CoreError.self) {
      try await panel.readPullRequestImage(image, on: url, scope: scope)
    }
    #expect(server.requests("POST", path).count == 3)
    panel.hostPullRequestMethods = .loaded([])
    #expect(panel.imageScope(for: url) == nil)
    #expect(PullRequestPanelSlots.extras(panel, canEdit: true).imageReader != nil)
  }

  @Test("Only an absent image method or a not-found answer tries the anonymous reader")
  func publicImageFallback() async throws {
    let server = AppServer()
    let url = "https://github.com/o/r/pull/7"
    let image = "https://github.com/user-attachments/assets/12345678-aaaa-bbbb-cccc-123456789abc"
    servePendingReview(on: server, detail: #"{"available":true}"#)
    let prefix = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/"
    let method = prefix + "ReadPullRequestImage"
    server.route(
      prefix + "GetCapabilities", method: "POST",
      .json(
        #"{"capabilities":["GetPullRequest","ListPullRequestFiles","GetPullRequestDiff","ListPullRequestCommits","ListReviewThreads","ListReviewThreadComments","ReadPullRequestImage"]}"#
      ))
    let connection = try await signedInStore(server)
    let panel = try #require(connection.makePanelStore("conv_a"))
    let owner = PullRequestViewedScope(server: "https://example.org", user: "owner")
    panel.viewedScope = { owner }
    await panel.showPullRequest(url)
    let scope = try #require(panel.imageScope(for: url))
    var reads: [String] = []
    func readPublic(_ address: String) -> Data {
      reads.append(address)
      return Data([1])
    }
    let streamEnd = try envelope(2, #"{"error":{"code":"not_found","message":"Not found"}}"#)
    for answer in [
      HttpResponse.json("{}", status: 404), HttpResponse(status: 200, headers: [], body: streamEnd),
    ] {
      server.route(method, method: "POST", answer)
      #expect(
        try await panel.readPullRequestImage(image, on: url, scope: scope, publicReader: readPublic)
          == Data([1]))
    }
    server.route(method, method: "POST", .json("{}", status: 403))
    await #expect(throws: CoreError.self) {
      try await panel.readPullRequestImage(image, on: url, scope: scope, publicReader: readPublic)
    }
    #expect(reads == [image, image])
    panel.hostPullRequestMethods = .loaded([])
    #expect(
      try await panel.readPullRequestImage(
        image, on: url, scope: scope, readsThroughHost: false, publicReader: readPublic)
        == Data([1]))
    #expect(reads == [image, image, image])
    #expect(server.requests("POST", method).count == 3)
  }
}
