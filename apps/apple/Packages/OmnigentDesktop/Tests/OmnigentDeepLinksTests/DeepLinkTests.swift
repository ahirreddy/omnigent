import Foundation
import Testing

@testable import OmnigentDeepLinks

@Suite struct DeepLinkTests {
  private typealias Link = OmnigentDeepLink
  private typealias Route = DeepLinkRoute
  private static let tok = String(repeating: "a", count: 64)
  private func parse(_ raw: String) throws(DeepLinkError) -> Link { try Link(parsing: raw) }
  private func org(_ raw: String) throws -> ServerOrigin { try ServerOrigin(serialized: raw) }
  private func web(_ link: String, _ srv: String = "http://127.0.0.1:6767") -> Route? {
    guard let tgt = URL(string: link), let base = URL(string: srv) else { return nil }
    return Route(webURL: tgt, server: base)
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
    let (conv, sett, msg) = (Route.conversation, Route.settings, Route.message)
    let (canv, appr) = (Route.canvas, Route.approval)
    for (path, exp): (String, Route) in [
      ("/", .home), ("/?message=m", .home), ("/c/c1/", conv("c1")),
      ("/c/c%5F1?reply=1#f", conv("c_1")), ("/c/c1?message=m%5F9#f", msg("c1", "m_9")),
      ("/usage", .page(.usage)), ("/new/", .page(.newSession)),
      ("/tasks/t%3A7?share=1", .automation(id: "t:7")),
      ("/settings/custom-agents", sett("custom-agents")),
      ("/settings/harnesses/codex", sett("harnesses")),
      ("/canvas?canvas=p%3Aa", canv("p:a", nil)), ("/canvas/c/c1?canvas=p", canv("p", "c1")),
      ("/approve/c1/e%3A1", appr("c1", "e:1")),
      ("/register?invite=a%2Bb_1&x=y", .register(invite: "a+b_1")),
    ] {
      let got = try parse("omnigent://127.0.0.1:6767" + path)
      #expect(got.route == exp && got.acknowledgment == nil)
    }
    let (tok, loc) = (Self.tok, "omnigent://localhost")
    let ack = try parse("\(loc)/?desktop_ack=1234:\(tok)").acknowledgment
    let enc = try parse("\(loc)/?desktop_ack=1234%3A\(tok)").acknowledgment
    let trim = try parse("  OMNIGENT://Example.COM:443/c/x\n")
    #expect(trim.origin.serialized == "https://example.com" && conv("c1").path == "/c/c1")
    #expect(msg("c1", "m1").sessionID == "c1" && canv("p", "c1").sessionID == nil)
    #expect(!appr("a", "e").appliesBeforeSignIn)
    #expect(Route.register(invite: "a+b_1").appliesBeforeSignIn)
    #expect(ack == .init(port: 1234, nonce: tok) && enc?.port == 1234)
    #expect(ack?.callbackPath == "/desktop-open/\(tok)")
    for bad in [
      "?desktop_ack=", "?desktop_ack=0:\(tok)", "?desktop_ack=65536:\(tok)", "?desktop_ack=123:bad",
      "?desktop_ack=1234:\(tok.uppercased())", "/members", "/tasks/%2F", "/settings/..", "/c/a%2Fb",
      "/approve/c1", "/register?invite=",
    ] { #expect(throws: DeepLinkError.self) { try parse(loc + bad) } }
    let badH: (String) -> DeepLinkError = { .invalidOrigin(.invalidHost($0)) }
    let dup = "\(loc)/?desktop_ack=123:\(tok)&desktop_ack=123:\(tok)"
    for (raw, exp): (String, DeepLinkError) in [
      (dup, .invalidAcknowledgment("duplicate desktop_ack")),
      ("\(loc)/members?desktop_ack=123:\(tok)", .unsupportedPath("/members")),
      ("https://localhost:8000/c/x", .unsupportedScheme), ("omnigent:///c/x", .missingHost),
      ("omnigent://local host/c/x", .invalidCharacters),
      ("omnigent://a@b.example/c/x", .invalidOrigin(.credentialsNotAllowed)),
      ("omnigent://0x7f000001/c/x", badH("0x7f000001")), ("omnigent://[::1/c/x", badH("[::1")),
      ("omnigent://exa%6Dple.com/c/x", badH("exa%6Dple.com")),
      ("omnigent://localhost:99999/c/x", .invalidOrigin(.invalidPort("99999"))),
    ] { #expect(throws: exp) { try parse(raw) } }
    for bad in ["omni.example.com", "http://[::1]junk"] {
      #expect(throws: ServerOriginError.self) { try org(bad) }
    }
    let orig = try org("https://example.com:8443/")
    let rtOrig = try JSONDecoder().decode([ServerOrigin].self, from: JSONEncoder().encode([orig]))
    #expect(rtOrig == [orig] && ServerOrigin.inferredScheme(forHost: "localhost") == .http)
    #expect(ServerOrigin.inferredScheme(forHost: "127.0.0.2") == .https)
  }
  @Test func routingAndWebLinks() throws {
    let orig = try org("https://ws.example.com")
    let alt = try org("https://other.example.com")
    let spell = try org("HTTPS://Ws.Example.com:443")
    typealias Win = WindowRoutingSnapshot<Int>
    func win(_ id: Int, _ rdy: Bool = true, _ org: ServerOrigin = orig) -> Win {
      Win(id: id, origin: org, isReady: rdy)
    }
    for (wins, known, foc, exp) in [
      ([win(0), win(1)], Set([orig]), 1 as Int?, DeepLinkStrategy<Int>.navigate(1)),
      ([win(0), win(1, false)], [orig], 1, .navigate(0)),
      ([win(0, false), win(1, false)], [orig], 1, .navigateWhenReady(1)),
      ([win(0, true, spell)], [], nil, .navigate(0)),
      ([win(0, true, alt)], [orig, alt], nil, .openKnownServer), ([], [alt], nil, .requireConsent),
    ] {
      let strat = DeepLinkRouting.strategy(
        target: orig, windows: wins, knownOrigins: known, focused: foc)
      #expect(strat == exp)
    }
    let (loc, conv) = ("http://127.0.0.1:6767", Route.conversation)
    let dbc = "https://dbc.example.com"
    for (path, exp): (String, Route?) in [
      ("/c/c1", conv("c1")), ("/settings/mcp", .settings(section: "mcp")),
      ("/c/c1?message=m1#top", .message(sessionID: "c1", messageID: "m1")),
      ("/approve/c1/e1", .approval(sessionID: "c1", elicitationID: "e1")),
      ("/extensions/a.b/hi/", .extensionPage(extensionID: "a.b", route: "hi")),
      ("/extensions/nodot/hi", nil), ("/v1/sessions/c1", nil), ("/register?invite=abc", nil),
      ("/c/c1?file=..%2Fsecret&comment=1", conv("c1")),
    ] { #expect(web(loc + path, loc) == exp) }
    for (tail, exp): (String, Route?) in [
      ("/omnigent/c/c1", conv("c1")), ("/omnigent", .home), ("/c/c1", nil),
      ("/omnigentx/c/c1", nil),
    ] { #expect(web(dbc + tail, dbc + "/omnigent/") == exp) }
    for bad in ["http://127.0.0.1:6768/c/a", "https://127.0.0.1:6767/c/a", "mailto:x@example.com"] {
      #expect(web(bad, loc) == nil)
    }
    let (srv, path) = ("https://example.com/tools/?o=7", "Guide + Notes/café & ?.md")
    let page = try #require(URL(string: "https://example.com/tools/c/c1?o=7"))
    let cmt = try #require(Route.fileCommentURL(session: page, path: path, commentID: "c+1"))
    let expFile = Route.file(sessionID: "c1", path: path, commentID: "c+1")
    #expect(cmt.absoluteString.contains("%2B") && web(cmt.absoluteString, srv) == expFile)
    for bad in [
      "https://o.example/tools/?o=7", "https://example.com/app/?o=7",
      "https://example.com/tools/?o=8",
    ] { #expect(web(cmt.absoluteString, bad) == nil) }
    let sharePage = try #require(URL(string: "https://example.com:8443/a%20b/c/c1?o=7#priv"))
    let share = try #require(Route.mobileShareURL(session: sharePage))
    let fShare = try #require(Route.mobileShareURL(session: sharePage, file: path))
    #expect(Route.fileCommentURL(session: page, path: "/outside", commentID: "1") == nil)
    #expect(share.absoluteString == "omnigent://example.com:8443/c/c1")
    #expect(Route.mobileShareURL(session: sharePage, file: "../other") == nil)
    #expect(
      try parse(fShare.absoluteString).route == .file(sessionID: "c1", path: path, commentID: nil))
  }
}
