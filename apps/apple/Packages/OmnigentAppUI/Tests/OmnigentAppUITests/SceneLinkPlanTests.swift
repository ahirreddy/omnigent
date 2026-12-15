import Foundation
import OmnigentDeepLinks
import Testing

@testable import OmnigentAppUI

@Suite("Scene deep-link plans")
struct SceneLinkPlanTests {
  private let local: URL
  private let team: URL

  init() throws {
    local = try #require(URL(string: "http://127.0.0.1:6767"))
    team = try #require(URL(string: "https://team.example.com/omnigent"))
  }

  private func link(_ raw: String) throws -> OmnigentDeepLink {
    try OmnigentDeepLink(parsing: raw)
  }

  @Test("a link to the signed-in server opens its session in place")
  func sameServer() throws {
    let plan = SceneLinkPlan.plan(
      try link("omnigent://127.0.0.1:6767/c/abc"), sceneServer: local, isReady: true,
      knownServers: [])
    #expect(plan == .apply(.conversation(sessionID: "abc")))
  }

  @Test("a link to the server the scene is connecting to waits for the sign-in")
  func connecting() throws {
    let plan = SceneLinkPlan.plan(
      try link("omnigent://127.0.0.1:6767/c/abc"), sceneServer: local, isReady: false,
      knownServers: [])
    #expect(plan == .applyWhenReady(.conversation(sessionID: "abc")))
  }

  @Test("an invite applies while the scene still signs in")
  func inviteBeforeSignIn() throws {
    let plan = SceneLinkPlan.plan(
      try link("omnigent://127.0.0.1:6767/register?invite=tok"), sceneServer: local,
      isReady: false, knownServers: [])
    #expect(plan == .apply(.register(invite: "tok")))
  }

  @Test("a link to a recent server switches to its recorded URL, mount included")
  func knownServer() throws {
    let plan = SceneLinkPlan.plan(
      try link("omnigent://team.example.com/c/abc"), sceneServer: local, isReady: true,
      knownServers: [local, team])
    #expect(plan == .switchServer(team, .conversation(sessionID: "abc")))
  }

  @Test("a link to a never-used server asks first, with or without a current server")
  func unknownServer() throws {
    let unknown = try link("omnigent://other.example.com/c/abc")
    #expect(
      SceneLinkPlan.plan(unknown, sceneServer: local, isReady: true, knownServers: [team])
        == .confirm)
    #expect(
      SceneLinkPlan.plan(unknown, sceneServer: nil, isReady: false, knownServers: []) == .confirm)
  }

  @Test("the scene on the server list switches to a recent server")
  func fromServerList() throws {
    let plan = SceneLinkPlan.plan(
      try link("omnigent://127.0.0.1:6767/"), sceneServer: nil, isReady: false,
      knownServers: [try #require(URL(string: "not a server")), local])
    #expect(plan == .switchServer(local, .home))
  }

  @Test("server URLs match ignoring case and trailing slashes, never when missing")
  func serverURLsMatch() throws {
    let spelled = try #require(URL(string: "HTTP://127.0.0.1:6767//"))
    #expect(ServerSession.sameServer(spelled, local))
    #expect(!ServerSession.sameServer(local, team))
    #expect(!ServerSession.sameServer(nil, local))
    #expect(!ServerSession.sameServer(nil, nil))
  }

  @Test("invite links keep the workspace mount and drop trailing slashes")
  func inviteLink() throws {
    let mounted = try #require(URL(string: "https://team.example.com/omnigent/"))
    #expect(
      SceneLinkPlan.inviteLink(server: mounted, invite: "a b")
        == "https://team.example.com/omnigent/register?invite=a%20b")
    #expect(
      SceneLinkPlan.inviteLink(server: local, invite: "tok")
        == "http://127.0.0.1:6767/register?invite=tok")
  }
}

#if os(iOS)
  import OmnigentAuthUI
  import OmnigentPlatform
  import OmnigentStores
  import OmnigentUIComponents

  extension SceneLinkPlanTests {
    @Test("Restoring an iPad window keeps its server and ID without replaying the original chat")
    func windowActivity() throws {
      let request = PhoneWindowRequest(serverURL: team.absoluteString, sessionID: "conv_a")
      let copy = try #require(PhoneWindowRequest(activity: request.activity()))
      #expect(copy == request)
      let saved = try #require(PhoneWindowRequest(activity: request.activity(restoring: true)))
      #expect(saved.window == request.window)
      #expect(saved.serverURL == request.serverURL)
      #expect(saved.sessionID == nil)
      #expect(!request.activity().isEligibleForHandoff)
      let other = PhoneWindowRequest(serverURL: team.absoluteString, sessionID: "conv_a")
      #expect(other.window != request.window)
      #expect(PhoneWindowRequest(activity: NSUserActivity(activityType: "other")) == nil)
    }

    @Test("An early link resolves once, keeping pairing links with their confirmation screen")
    @MainActor func receivedBeforeLaunch() throws {
      let session = try ServerSession.demo()
      let selection = NativeValue<SidebarDestination?>.local(nil)
      var switches = [URL]()
      let links = PhoneDeepLinks(selection: selection) { switches.append($0) }
      let destination = try #require(URL(string: "omnigent://team.example.com/c/conv_a"))
      #expect(links.receive(destination))
      #expect(switches.isEmpty)
      for _ in 0..<2 {
        links.update(session: session, restoringServer: local, knownServers: [team], in: .init())
      }
      #expect(switches == [team])
      let code = PairingCode(serverURL: team.absoluteString)
      let url = try #require(URL(string: code.text))
      #expect(!links.receive(url))
      #expect(switches == [team])
    }

    @Test("A launch link waits for the matching scene to finish signing in")
    @MainActor func waitingForSignIn() async throws {
      let session = try ServerSession.demo()
      defer { session.connection.disconnect() }
      let selection = NativeValue<SidebarDestination?>.local(nil)
      let links = PhoneDeepLinks(selection: selection) { _ in
        Issue.record("unexpected server change")
      }
      let page = try #require(URL(string: "omnigent://127.0.0.1:6767/usage"))
      links.update(session: session, restoringServer: local, knownServers: [], in: .init())
      #expect(links.receive(page))
      #expect(selection.value == nil)
      await session.signIn.connectNow(ServerSession.demoServerURL)
      links.update(session: session, knownServers: [], in: .init())
      #expect(selection.value == .usage)
      selection.value = .newSession
      links.update(session: session, knownServers: [], in: .init())
      #expect(selection.value == .newSession)
    }
  }
#endif
