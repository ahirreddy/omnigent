import Foundation
import Testing

@testable import OmnigentDeepLinks

@Suite("Web links to the connected server")
struct WebLinkRouteTests {
  private func route(_ link: String, server: String = "http://127.0.0.1:6767") -> DeepLinkRoute? {
    guard let url = URL(string: link), let server = URL(string: server) else { return nil }
    return DeepLinkRoute(webURL: url, server: server)
  }

  @Test("routes the web app's session, message, page and settings paths on the same origin")
  func sameOrigin() {
    #expect(route("http://127.0.0.1:6767/c/conv_a") == .conversation(sessionID: "conv_a"))
    #expect(
      route("http://127.0.0.1:6767/c/conv_a?message=msg_1#top")
        == .message(sessionID: "conv_a", messageID: "msg_1"))
    #expect(route("http://127.0.0.1:6767/usage") == .page(.usage))
    #expect(route("http://127.0.0.1:6767/settings/mcp") == .settings(section: "mcp"))
    #expect(route("http://127.0.0.1:6767/") == .home)
    #expect(route("HTTP://127.0.0.1:6767/c/conv_a") == .conversation(sessionID: "conv_a"))
    #expect(
      route("http://127.0.0.1:6767/approve/conv_a/elic_1")
        == .approval(sessionID: "conv_a", elicitationID: "elic_1"))
  }

  @Test("comment links round-trip through the web format in their original workspace")
  func fileComment() throws {
    let server = "https://example.com/tools/?o=7"
    let page = try #require(URL(string: "https://example.com/tools/c/conv_child?o=7"))
    let path = "Guide + Notes/café & ?.md"
    let id = "comment+1"
    let link = try #require(DeepLinkRoute.fileCommentURL(session: page, path: path, commentID: id))
    #expect(link.absoluteString.contains("%2B"))
    #expect(
      route(link.absoluteString, server: server)
        == .file(sessionID: "conv_child", path: path, commentID: id))
    for other in [
      "https://other.example.com/tools/?o=7", "https://example.com/app/?o=7",
      "https://example.com/tools/?o=8", "https://example.com/tools/",
    ] {
      #expect(route(link.absoluteString, server: other) == nil)
    }
    #expect(
      route("https://example.com/a%20b/c/conv_a?file=notes.md", server: "https://example.com/a%20b")
        == .file(sessionID: "conv_a", path: "notes.md", commentID: nil))
    let base = "http://127.0.0.1:6767/c/conv_a"
    #expect(
      route(base + "?file=a+b.txt&message=earlier")
        == .file(sessionID: "conv_a", path: "a b.txt", commentID: nil))
    #expect(route(base + "?file=..%2Fsecret&comment=one") == .conversation(sessionID: "conv_a"))
    #expect(DeepLinkRoute.fileCommentURL(session: page, path: "/outside", commentID: id) == nil)
  }

  @Test("Mobile share links use the mobile origin and route, keeping only an explicit file")
  func mobileShare() throws {
    let page = try #require(URL(string: "https://example.com:8443/a%20b/c/conv_a?o=7#private"))
    let session = try #require(DeepLinkRoute.mobileShareURL(session: page))
    #expect(session.absoluteString == "omnigent://example.com:8443/c/conv_a")
    #expect(
      try OmnigentDeepLink(parsing: session.absoluteString).route
        == .conversation(sessionID: "conv_a"))
    let path = "Guide + Notes/café & ?.md"
    let file = try #require(DeepLinkRoute.mobileShareURL(session: page, file: path))
    #expect(
      file.absoluteString == session.absoluteString
        + "?file=Guide+%2B+Notes%2Fcaf%C3%A9+%26+%3F.md&fullscreen=1")
    #expect(
      try OmnigentDeepLink(parsing: file.absoluteString).route
        == .file(sessionID: "conv_a", path: path, commentID: nil))
    #expect(DeepLinkRoute.mobileShareURL(session: page, file: "../other") == nil)
    let other = try #require(URL(string: "https://example.com/a/c/conv_a/missing"))
    #expect(DeepLinkRoute.mobileShareURL(session: other) == nil)
  }

  @Test("routes an extension's page by its extension and route, as the web's routes take them")
  func extensionPages() throws {
    let page = route("http://127.0.0.1:6767/extensions/example.hello-page/hello")
    #expect(page == .extensionPage(extensionID: "example.hello-page", route: "hello"))
    #expect(page?.path == "/extensions/example.hello-page/hello")
    #expect(page?.sessionID == nil)
    #expect(
      route("http://127.0.0.1:6767/extensions/example.hello-page/hello/")
        == .extensionPage(extensionID: "example.hello-page", route: "hello"))
    // The web's routes take an extension id with a dot and exactly one page segment.
    #expect(route("http://127.0.0.1:6767/extensions/nodot/hello") == nil)
    #expect(route("http://127.0.0.1:6767/extensions/example.hello-page") == nil)
    #expect(route("http://127.0.0.1:6767/extensions/example.hello-page/a/b") == nil)
  }

  @Test("leaves other origins, API paths and invites to the browser")
  func otherLinks() {
    #expect(route("http://127.0.0.1:6768/c/conv_a") == nil)
    #expect(route("https://127.0.0.1:6767/c/conv_a") == nil)
    #expect(route("http://example.com/c/conv_a") == nil)
    #expect(route("http://127.0.0.1:6767/v1/sessions/conv_a") == nil)
    #expect(route("http://127.0.0.1:6767/register?invite=abc") == nil)
    #expect(route("mailto:someone@example.com") == nil)
  }

  @Test("strips the server's mount and ignores paths outside it")
  func mount() {
    let server = "https://dbc.example.com/omnigent/"
    #expect(
      route("https://dbc.example.com/omnigent/c/conv_a", server: server)
        == .conversation(sessionID: "conv_a"))
    #expect(route("https://dbc.example.com/omnigent", server: server) == .home)
    #expect(route("https://dbc.example.com/c/conv_a", server: server) == nil)
    #expect(route("https://dbc.example.com/omnigentx/c/conv_a", server: server) == nil)
  }
}
