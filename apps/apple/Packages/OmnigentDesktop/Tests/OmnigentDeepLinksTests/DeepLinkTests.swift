import Foundation
import Testing

@testable import OmnigentDeepLinks

@Suite struct DeepLinkTests {
  private static let tok = String(repeating: "a", count: 64)
  private func parse(_ raw: String) throws(DeepLinkError) -> OmnigentDeepLink {
    try OmnigentDeepLink(parsing: raw)
  }
  private func web(_ link: String, _ srv: String = "http://127.0.0.1:6767") -> DeepLinkRoute? {
    guard let tgt = URL(string: link), let base = URL(string: srv) else { return nil }
    return DeepLinkRoute(webURL: tgt, server: base)
  }

  @Test func parsingAndRejections() throws {
    for (tail, ser, loop) in [
      ("127.0.0.1:8000/c/x", "http://127.0.0.1:8000", true),
      ("[::1]:8000/c/x", "http://[::1]:8000", true), ("LOCALHOST:80/", "http://localhost", true),
      ("ws.example.com/c/x", "https://ws.example.com", false),
      ("example.com:8443/c/x", "https://example.com:8443", false),
      ("10.0.0.5:8000/c/x", "https://10.0.0.5:8000", false),
    ] {
      let link = try parse("omnigent://" + tail)
      #expect(link.origin.serialized == ser && link.origin.isLoopback == loop)
    }
    let trim = try parse("  OMNIGENT://Example.COM:443/c/x\n")
    #expect(trim.origin.serialized == "https://example.com")
    let (conv, sett, msg) = (
      DeepLinkRoute.conversation, DeepLinkRoute.settings, DeepLinkRoute.message
    )
    let (canv, appr) = (DeepLinkRoute.canvas, DeepLinkRoute.approval)
    for (path, exp) in [
      ("/", .home), ("/?message=m", .home), ("/c/c1/", conv("c1")),
      ("/c/c%5F1?reply=1#f", conv("c_1")), ("/c/c1?message=m%5F9#f", msg("c1", "m_9")),
      ("/usage", .page(.usage)), ("/new/", .page(.newSession)),
      ("/tasks/t%3A7?share=1", .automation(id: "t:7")),
      ("/settings/custom-agents", sett("custom-agents")),
      ("/settings/harnesses/codex", sett("harnesses")),
      ("/canvas?canvas=p%3Aa", canv("p:a", nil)), ("/canvas/c/c1?canvas=p", canv("p", "c1")),
      ("/approve/c1/e%3A1", appr("c1", "e:1")),
      ("/register?invite=a%2Bb_1&x=y", .register(invite: "a+b_1")),
    ] as [(String, DeepLinkRoute)] {
      let got = try parse("omnigent://127.0.0.1:6767" + path)
      #expect(got.route == exp && got.acknowledgment == nil)
    }
    #expect(conv("c1").path == "/c/c1" && msg("c1", "m1").sessionID == "c1")
    #expect(canv("p", "c1").sessionID == nil && !appr("a", "e").appliesBeforeSignIn)
    #expect(DeepLinkRoute.register(invite: "a+b_1").appliesBeforeSignIn)
    let ack = try parse("omnigent://localhost/?desktop_ack=1234:\(Self.tok)").acknowledgment
    let enc = try parse("omnigent://localhost/?desktop_ack=1234%3A\(Self.tok)").acknowledgment
    #expect(ack == DeepLinkAcknowledgment(port: 1234, nonce: Self.tok) && enc?.port == 1234)
    #expect(ack?.callbackPath == "/desktop-open/\(Self.tok)")
    for bad in [
      "?desktop_ack=", "?desktop_ack=0:\(Self.tok)", "?desktop_ack=65536:\(Self.tok)",
      "?desktop_ack=123:bad", "?desktop_ack=1234:\(Self.tok.uppercased())", "/members",
      "/tasks/%2F", "/settings/..", "/c/a%2Fb", "/approve/c1", "/register?invite=",
    ] { #expect(throws: DeepLinkError.self) { try parse("omnigent://localhost" + bad) } }
    #expect(throws: DeepLinkError.invalidAcknowledgment("duplicate desktop_ack")) {
      try parse("omnigent://localhost/?desktop_ack=123:\(Self.tok)&desktop_ack=123:\(Self.tok)")
    }
    #expect(throws: DeepLinkError.unsupportedPath("/members")) {
      try parse("omnigent://localhost/members?desktop_ack=123:\(Self.tok)")
    }
    for (raw, exp) in [
      ("https://localhost:8000/c/x", .unsupportedScheme), ("omnigent:///c/x", .missingHost),
      ("omnigent://local host/c/x", .invalidCharacters),
      ("omnigent://a@b.example/c/x", .invalidOrigin(.credentialsNotAllowed)),
      ("omnigent://0x7f000001/c/x", .invalidOrigin(.invalidHost("0x7f000001"))),
      ("omnigent://exa%6Dple.com/c/x", .invalidOrigin(.invalidHost("exa%6Dple.com"))),
      ("omnigent://[::1/c/x", .invalidOrigin(.invalidHost("[::1"))),
      ("omnigent://localhost:99999/c/x", .invalidOrigin(.invalidPort("99999"))),
    ] as [(String, DeepLinkError)] { #expect(throws: exp) { try parse(raw) } }
    for bad in ["omni.example.com", "http://[::1]junk"] {
      #expect(throws: ServerOriginError.self) { try ServerOrigin(serialized: bad) }
    }
    let orig = try ServerOrigin(serialized: "https://example.com:8443/")
    let rtOrig = try JSONDecoder().decode([ServerOrigin].self, from: JSONEncoder().encode([orig]))
    #expect(rtOrig == [orig] && ServerOrigin.inferredScheme(forHost: "localhost") == .http)
    #expect(ServerOrigin.inferredScheme(forHost: "127.0.0.2") == .https)
  }

  @Test func routingAndWebLinks() throws {
    let orig = try ServerOrigin(serialized: "https://ws.example.com")
    let alt = try ServerOrigin(serialized: "https://other.example.com")
    let spell = try ServerOrigin(serialized: "HTTPS://Ws.Example.com:443")
    typealias Win = WindowRoutingSnapshot<Int>
    let (w0r, w1r) = (
      Win(id: 0, origin: orig, isReady: true), Win(id: 1, origin: orig, isReady: true)
    )
    let (w0u, w1u) = (
      Win(id: 0, origin: orig, isReady: false), Win(id: 1, origin: orig, isReady: false)
    )
    func checkRoute(
      _ wins: [Win], _ known: Set<ServerOrigin>, _ foc: Int?, _ exp: DeepLinkStrategy<Int>
    ) {
      #expect(
        DeepLinkRouting.strategy(target: orig, windows: wins, knownOrigins: known, focused: foc)
          == exp)
    }
    checkRoute([w0r, w1r], [orig], 1, .navigate(1))
    checkRoute([w0r, w1u], [orig], 1, .navigate(0))
    checkRoute([w0u, w1u], [orig], 1, .navigateWhenReady(1))
    checkRoute([Win(id: 0, origin: spell, isReady: true)], [], nil, .navigate(0))
    checkRoute([Win(id: 0, origin: alt, isReady: true)], [orig, alt], nil, .openKnownServer)
    checkRoute([], [alt], nil, .requireConsent)
    let (loc, conv) = ("http://127.0.0.1:6767", DeepLinkRoute.conversation)
    let mnt = "https://dbc.example.com/omnigent/"
    for (path, exp) in [
      ("/c/c1", conv("c1")), ("/settings/mcp", .settings(section: "mcp")),
      ("/c/c1?message=m1#top", .message(sessionID: "c1", messageID: "m1")),
      ("/approve/c1/e1", .approval(sessionID: "c1", elicitationID: "e1")),
      ("/extensions/a.b/hi/", .extensionPage(extensionID: "a.b", route: "hi")),
      ("/extensions/nodot/hi", nil), ("/v1/sessions/c1", nil), ("/register?invite=abc", nil),
      ("/c/c1?file=..%2Fsecret&comment=1", conv("c1")),
    ] as [(String, DeepLinkRoute?)] { #expect(web(loc + path, loc) == exp) }
    for (link, exp) in [
      ("https://dbc.example.com/omnigent/c/c1", conv("c1")),
      ("https://dbc.example.com/omnigent", .home), ("https://dbc.example.com/c/c1", nil),
      ("https://dbc.example.com/omnigentx/c/c1", nil),
    ] as [(String, DeepLinkRoute?)] { #expect(web(link, mnt) == exp) }
    for bad in ["http://127.0.0.1:6768/c/a", "https://127.0.0.1:6767/c/a", "mailto:x@example.com"] {
      #expect(web(bad, loc) == nil)
    }
    let (srv, path) = ("https://example.com/tools/?o=7", "Guide + Notes/café & ?.md")
    let page = try #require(URL(string: "https://example.com/tools/c/c1?o=7"))
    let cmt = try #require(
      DeepLinkRoute.fileCommentURL(session: page, path: path, commentID: "c+1"))
    let expFile = DeepLinkRoute.file(sessionID: "c1", path: path, commentID: "c+1")
    #expect(cmt.absoluteString.contains("%2B") && web(cmt.absoluteString, srv) == expFile)
    for bad in [
      "https://o.example/tools/?o=7", "https://example.com/app/?o=7",
      "https://example.com/tools/?o=8",
    ] { #expect(web(cmt.absoluteString, bad) == nil) }
    #expect(DeepLinkRoute.fileCommentURL(session: page, path: "/outside", commentID: "1") == nil)
    let sharePage = try #require(URL(string: "https://example.com:8443/a%20b/c/c1?o=7#priv"))
    let share = try #require(DeepLinkRoute.mobileShareURL(session: sharePage))
    let fShare = try #require(DeepLinkRoute.mobileShareURL(session: sharePage, file: path))
    let parsedShare = try OmnigentDeepLink(parsing: fShare.absoluteString).route
    #expect(share.absoluteString == "omnigent://example.com:8443/c/c1")
    #expect(parsedShare == .file(sessionID: "c1", path: path, commentID: nil))
    #expect(DeepLinkRoute.mobileShareURL(session: sharePage, file: "../other") == nil)
  }
}
