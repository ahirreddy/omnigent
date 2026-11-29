import Foundation
import Synchronization
import Testing

@testable import OmnigentServices

extension URLSessionHttpTransportTests {
  private func fixturePixel() throws -> Data {
    try #require(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
      ))
  }

  @Test func publicImageReadsOnlyTheProviderAndItsSignedRedirectWithoutCredentials() async throws {
    let asset = try #require(UUID(uuidString: "12345678-aaaa-bbbb-cccc-123456789abc"))
    let initial = "https://github.com/user-attachments/assets/" + asset.uuidString.lowercased()
    let signed = "https://private-user-images.githubusercontent.com/fixture/"
    let pixel = try fixturePixel()
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    config.httpAdditionalHeaders = [
      "Cookie": "fixture", "Authorization": "fixture", "Referer": "https://example.org",
    ]
    func redirect(_ next: String) -> StubURLProtocol.Reply {
      .response(status: 302, headers: ["Location": next, "Set-Cookie": "fixture=1"], body: Data())
    }
    StubURLProtocol.recorded.withLock { $0 = [] }
    StubURLProtocol.routes.withLock {
      $0 = [
        initial: redirect(signed + "first"), signed + "first": redirect("chart.png?sig=fixture"),
        signed + "chart.png?sig=fixture": .response(
          status: 200, headers: ["Content-Type": "image/png"], body: pixel),
      ]
    }
    defer { StubURLProtocol.routes.withLock { $0 = [:] } }
    #expect(try await PublicPullRequestImage.read(asset, configuration: config) == pixel)
    let requests = StubURLProtocol.recorded.withLock { $0 }
    #expect(
      requests.compactMap { $0.url?.absoluteString } == [
        initial, signed + "first", signed + "chart.png?sig=fixture",
      ])
    #expect(
      requests.allSatisfy { request in
        let names = Set(request.headers.keys.map { $0.lowercased() })
        return request.method == "GET"
          && names.isDisjoint(with: ["authorization", "cookie", "referer", "proxy-authorization"])
      })
    StubURLProtocol.routes.withLock { $0[initial] = redirect("https://example.org/chart.png") }
    await #expect(throws: PublicPullRequestImage.Unavailable.self) {
      try await PublicPullRequestImage.read(asset, configuration: config)
    }
    #expect(StubURLProtocol.recorded.withLock { $0.count } == requests.count + 1)
  }

  @Test func publicAttachmentRedirectsStayOnTheSignedImageHost() throws {
    let signed = try #require(
      URL(string: "https://private-user-images.githubusercontent.com/fixture/original"))
    let provider = try #require(URL(string: "https://github.com"))
    #expect(
      PublicPullRequestImage.signedDestination("chart?name=one%2Ftwo", relativeTo: signed)?
        .absoluteString
        == "https://private-user-images.githubusercontent.com/fixture/chart?name=one%2Ftwo")
    #expect(PublicPullRequestImage.signedDestination("chart", relativeTo: provider) == nil)
    for location in [
      "https://example.org/image", "http://private-user-images.githubusercontent.com/chart",
      "https://private-user-images.githubusercontent.com:8443/chart", "../chart",
    ] {
      #expect(PublicPullRequestImage.signedDestination(location, relativeTo: signed) == nil)
    }
  }

  @Test func publicImageChecksTheActualFormatAndTheDeclaredSize() async throws {
    let asset = UUID()
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    let pixel = try fixturePixel()
    let bodies = [
      (["Content-Type": "image/png"], Data("no raster data".utf8)),
      (["Content-Type": "image/gif"], pixel),
      (["Content-Type": "image/png", "Content-Length": "10485761"], pixel),
    ]
    for (headers, body) in bodies {
      StubURLProtocol.reply.withLock {
        $0 = .response(status: 200, headers: headers, body: body)
      }
      await #expect(throws: PublicPullRequestImage.Unavailable.self, "Headers: \(headers)") {
        try await PublicPullRequestImage.read(asset, configuration: config)
      }
    }
  }
}
