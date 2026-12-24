import Foundation
import Testing

@testable import OmnigentDeepLinks

private func parse(_ raw: String) throws(DeepLinkError) -> OmnigentDeepLink {
  try OmnigentDeepLink(parsing: raw)
}

@Suite("Deep link parsing")
struct DeepLinkTests {
  @Test("normalizes schemes, case, default ports, and loopback vs remote origins")
  func originNormalization() throws {
    let loopback = try parse("omnigent://localhost:8000/c/conv_abc")
    #expect(loopback.origin.serialized == "http://localhost:8000")
    #expect(loopback.route == .conversation(sessionID: "conv_abc") && loopback.route.path == "/c/conv_abc")
    #expect(try parse("omnigent://127.0.0.1:8000/c/x").origin.serialized == "http://127.0.0.1:8000")
    let ipv6 = try parse("omnigent://[::1]:8000/c/x")
    #expect(ipv6.origin.serialized == "http://[::1]:8000" && ipv6.origin.isLoopback)
    #expect(try parse("omnigent://my-workspace.example.com/c/x").origin.serialized == "https://my-workspace.example.com")
    #expect(try parse("omnigent://example.com:8443/c/x").origin.serialized == "https://example.com:8443")
    #expect(try parse("  OMNIGENT://Example.COM:443/c/x\n").origin.serialized == "https://example.com")
    #expect(try parse("omnigent://LOCALHOST:80/").origin.serialized == "http://localhost")
    #expect(try parse("omnigent://10.0.0.5:8000/c/x").origin.serialized == "https://10.0.0.5:8000")
    #expect(try parse("omnigent://[fe80::1]/c/x").origin.serialized == "https://[fe80::1]")
  }

  @Test("parses conversation, message, home, page, settings, canvas, approval, and invite routes")
  func routes() throws {
    for raw in ["omnigent://localhost:8000/", "omnigent://localhost:8000"] {
      #expect(try parse(raw).route == .home)
    }
    #expect(try parse("omnigent://localhost:8000/c/conv_abc/").route == .conversation(sessionID: "conv_abc"))
    let stripped = try parse("omnigent://localhost:8000/c/conv%5Fabc?reply=1#frag")
    #expect(stripped.route == .conversation(sessionID: "conv_abc") && stripped.acknowledgment == nil)

    let msg = try parse("omnigent://localhost:8000/c/conv_abc?reply=1&message=resp%5F9#frag")
    #expect(msg.route == .message(sessionID: "conv_abc", messageID: "resp_9") && msg.route.sessionID == "conv_abc")
    #expect(try parse("omnigent://localhost/c/x?message=").route == .conversation(sessionID: "x"))
    #expect(try parse("omnigent://localhost/?message=m").route == .home)

    #expect(try parse("omnigent://127.0.0.1:6767/usage").route == .page(.usage))
    #expect(try parse("omnigent://127.0.0.1:6767/new/").route == .page(.newSession))
    #expect(try parse("omnigent://127.0.0.1:6767/tasks/task%3A7?share=1").route == .automation(id: "task:7"))
    #expect(try parse("omnigent://127.0.0.1:6767/settings/custom-agents").route == .settings(section: "custom-agents"))
    #expect(try parse("omnigent://127.0.0.1:6767/settings/harnesses/codex").route == .settings(section: "harnesses"))
    #expect(try parse("omnigent://127.0.0.1:6767/canvas?canvas=project%3Aalpha").route == .canvas(board: "project:alpha", sessionID: nil))
    let canvasSession = try parse("omnigent://127.0.0.1:6767/canvas/c/conv_1?canvas=p").route
    #expect(canvasSession == .canvas(board: "p", sessionID: "conv_1") && canvasSession.sessionID == nil)

    let approval = try parse("omnigent://127.0.0.1:6767/approve/conv_a/elic%3A1").route
    #expect(approval == .approval(sessionID: "conv_a", elicitationID: "elic:1") && !approval.appliesBeforeSignIn)
    let invite = try parse("omnigent://omni.example.com/register?invite=a%2Bb_1&x=y").route
    #expect(invite == .register(invite: "a+b_1") && invite.appliesBeforeSignIn)
  }

  @Test("rejects unsupported schemes, missing hosts, invalid paths, and invalid origins")
  func rejections() throws {
    for raw in ["https://localhost:8000/c/x", "vscode://localhost/c/x", "", "123"] {
      #expect(throws: DeepLinkError.unsupportedScheme) { try parse(raw) }
    }
    for raw in ["omnigent://", "omnigent:///c/x", "omnigent:c/x"] {
      #expect(throws: DeepLinkError.missingHost) { try parse(raw) }
    }
    for raw in ["not a url", "omnigent://local host/c/x"] {
      #expect(throws: DeepLinkError.invalidCharacters) { try parse(raw) }
    }
    for raw in [
      "omnigent://localhost:8000/members", "omnigent://localhost:8000/tasks/%2F",
      "omnigent://localhost:8000/settings/..", "omnigent://localhost:8000/c/",
      "omnigent://localhost/c/a%2Fb", "omnigent://127.0.0.1:6767/canvas/x/conv_1",
      "omnigent://127.0.0.1:6767/approve/conv_a", "omnigent://omni.example.com/register?invite=",
    ] {
      #expect(throws: DeepLinkError.self) { try parse(raw) }
    }

    let badOrigins: [(String, ServerOriginError)] = [
      ("omnigent://trusted.example.com@evil.example.com/c/x", .credentialsNotAllowed),
      ("omnigent://0x7f000001/c/x", .invalidHost("0x7f000001")),
      ("omnigent://2130706433/c/x", .invalidHost("2130706433")),
      ("omnigent://127.0.0.01/c/x", .invalidHost("127.0.0.01")),
      ("omnigent://exa%6Dple.com/c/x", .invalidHost("exa%6Dple.com")),
      ("omnigent://[::1/c/x", .invalidHost("[::1")),
      ("omnigent://localhost:99999/c/x", .invalidPort("99999")),
    ]
    for (raw, expected) in badOrigins {
      #expect(throws: DeepLinkError.invalidOrigin(expected)) { try parse(raw) }
    }
    #expect(throws: ServerOriginError.self) { try ServerOrigin(serialized: "omni.example.com") }
    #expect(throws: ServerOriginError.self) { try ServerOrigin(serialized: "http://[::1]junk") }
    #expect(try ServerOrigin(serialized: "http://[::1]:8000/").url?.absoluteString == "http://[::1]:8000")
  }
}

@Suite("CLI navigation acknowledgment")
struct DeepLinkAcknowledgmentTests {
  static let token = String(repeating: "a", count: 64)

  @Test("parses well-formed acknowledgments and rejects malformed or duplicate ones")
  func acknowledgmentParsing() throws {
    #expect(try parse("omnigent://localhost:6767/").acknowledgment == nil)
    let link = try parse("omnigent://localhost/?desktop_ack=1234:\(Self.token)")
    #expect(link.acknowledgment == DeepLinkAcknowledgment(port: 1234, nonce: Self.token))
    #expect(link.acknowledgment?.callbackPath == "/desktop-open/\(Self.token)")
    #expect(try parse("omnigent://localhost/?desktop_ack=1234%3A\(Self.token)").acknowledgment?.port == 1234)

    for bad in ["", "0:\(Self.token)", "65536:\(Self.token)", "123:bad", "1234:\(Self.token.uppercased())"] {
      #expect(throws: DeepLinkError.self) { try parse("omnigent://localhost/?desktop_ack=\(bad)") }
    }
    #expect(throws: DeepLinkError.invalidAcknowledgment("duplicate desktop_ack")) {
      try parse("omnigent://localhost/?desktop_ack=123:\(Self.token)&desktop_ack=123:\(Self.token)")
    }
    #expect(throws: DeepLinkError.unsupportedPath("/members")) {
      try parse("omnigent://localhost/members?desktop_ack=123:\(Self.token)")
    }
    #expect(throws: DeepLinkError.self) { try parse("omnigent://localhost/?desktop_ack") }
  }
}

@Suite("Deep link window routing")
struct DeepLinkRoutingTests {
  let origin: ServerOrigin
  let other: ServerOrigin

  init() throws {
    origin = try ServerOrigin(serialized: "https://my-workspace.example.com")
    other = try ServerOrigin(serialized: "https://other.example.com")
  }

  private func window(_ id: Int, _ origin: ServerOrigin?, ready: Bool = true)
    -> WindowRoutingSnapshot<Int>
  { WindowRoutingSnapshot(id: id, origin: origin, isReady: ready) }

  private func decide(
    _ windows: [WindowRoutingSnapshot<Int>], known: Set<ServerOrigin>, focused: Int? = nil
  ) -> DeepLinkStrategy<Int> {
    DeepLinkRouting.strategy(target: origin, windows: windows, knownOrigins: known, focused: focused)
  }

  @Test("chooses ready/connecting/focused windows, known servers, or consent appropriately")
  func routingStrategy() throws {
    #expect(decide([window(0, origin)], known: [origin]) == .navigate(0))
    #expect(decide([window(0, origin)], known: []) == .navigate(0))
    #expect(decide([window(0, origin), window(1, origin)], known: [origin], focused: 1) == .navigate(1))
    #expect(decide([window(0, origin), window(1, origin, ready: false)], known: [origin], focused: 1) == .navigate(0))
    #expect(decide([window(0, origin, ready: false), window(1, origin, ready: false)], known: [origin]) == .navigateWhenReady(0))
    #expect(decide([window(0, origin, ready: false), window(1, origin, ready: false)], known: [origin], focused: 1) == .navigateWhenReady(1))
    let spelled = try ServerOrigin(serialized: "HTTPS://My-Workspace.Example.com:443")
    #expect(decide([window(0, spelled)], known: []) == .navigate(0))
    #expect(decide([window(0, other)], known: [origin, other]) == .openKnownServer)
    #expect(decide([], known: [other]) == .requireConsent)
    #expect(decide([window(0, nil, ready: false)], known: []) == .requireConsent)
  }
}

@Suite("Web links to the connected server")
struct WebLinkRouteTests {
  private func route(_ link: String, server: String = "http://127.0.0.1:6767") -> DeepLinkRoute? {
    guard let url = URL(string: link), let server = URL(string: server) else { return nil }
    return DeepLinkRoute(webURL: url, server: server)
  }

  @Test("routes same-origin paths, mounts, and extensions while leaving other origins and APIs")
  func sameOriginAndMount() {
    #expect(route("http://127.0.0.1:6767/c/conv_a") == .conversation(sessionID: "conv_a"))
    #expect(route("http://127.0.0.1:6767/c/conv_a?message=msg_1#top") == .message(sessionID: "conv_a", messageID: "msg_1"))
    #expect(route("http://127.0.0.1:6767/settings/mcp") == .settings(section: "mcp"))
    #expect(route("http://127.0.0.1:6767/approve/conv_a/elic_1") == .approval(sessionID: "conv_a", elicitationID: "elic_1"))
    #expect(route("http://127.0.0.1:6767/extensions/example.hello-page/hello/") == .extensionPage(extensionID: "example.hello-page", route: "hello"))
    #expect(route("http://127.0.0.1:6767/extensions/nodot/hello") == nil)

    let mounted = "https://dbc.example.com/omnigent/"
    #expect(route("https://dbc.example.com/omnigent/c/conv_a", server: mounted) == .conversation(sessionID: "conv_a"))
    #expect(route("https://dbc.example.com/omnigent", server: mounted) == .home)
    #expect(route("https://dbc.example.com/c/conv_a", server: mounted) == nil)
    #expect(route("https://dbc.example.com/omnigentx/c/conv_a", server: mounted) == nil)

    for ignored in [
      "http://127.0.0.1:6768/c/conv_a", "https://127.0.0.1:6767/c/conv_a",
      "http://127.0.0.1:6767/v1/sessions/conv_a", "http://127.0.0.1:6767/register?invite=abc",
      "mailto:someone@example.com",
    ] {
      #expect(route(ignored) == nil)
    }
  }

  @Test("file comment and mobile share links round-trip and reject path traversal")
  func fileAndMobileShareLinks() throws {
    let server = "https://example.com/tools/?o=7"
    let page = try #require(URL(string: "https://example.com/tools/c/conv_child?o=7"))
    let path = "Guide + Notes/café & ?.md"
    let commentLink = try #require(DeepLinkRoute.fileCommentURL(session: page, path: path, commentID: "comment+1"))
    #expect(commentLink.absoluteString.contains("%2B"))
    #expect(route(commentLink.absoluteString, server: server) == .file(sessionID: "conv_child", path: path, commentID: "comment+1"))
    for mismatch in ["https://other.example.com/tools/?o=7", "https://example.com/app/?o=7", "https://example.com/tools/?o=8"] {
      #expect(route(commentLink.absoluteString, server: mismatch) == nil)
    }
    #expect(route("http://127.0.0.1:6767/c/conv_a?file=..%2Fsecret&comment=one") == .conversation(sessionID: "conv_a"))
    #expect(DeepLinkRoute.fileCommentURL(session: page, path: "/outside", commentID: "1") == nil)

    let sharePage = try #require(URL(string: "https://example.com:8443/a%20b/c/conv_a?o=7#private"))
    let share = try #require(DeepLinkRoute.mobileShareURL(session: sharePage))
    #expect(share.absoluteString == "omnigent://example.com:8443/c/conv_a")
    let fileShare = try #require(DeepLinkRoute.mobileShareURL(session: sharePage, file: path))
    #expect(try OmnigentDeepLink(parsing: fileShare.absoluteString).route == .file(sessionID: "conv_a", path: path, commentID: nil))
    #expect(DeepLinkRoute.mobileShareURL(session: sharePage, file: "../other") == nil)
  }
}
