import Foundation
import OmnigentDeepLinks
import OmnigentUIComponents
import Testing
import enum OmnigentCoreFFI.ApprovalRisk
import enum OmnigentCoreFFI.AttachmentKind
import enum OmnigentCoreFFI.AttentionState
import enum OmnigentCoreFFI.DecisionKind
import enum OmnigentCoreFFI.DecisionResponse
import enum OmnigentCoreFFI.FieldKind
import enum OmnigentCoreFFI.RowRole
import enum OmnigentCoreFFI.SessionFilter
import struct OmnigentCoreFFI.SessionHeader
import struct OmnigentCoreFFI.SessionSettings
import enum OmnigentCoreFFI.TurnStatus

@testable import OmnigentAppUI

#if os(iOS)
  import OmnigentAuthUI
  import OmnigentPlatform
  import OmnigentStores
#endif

// MARK: - Deep Link Destinations

@Suite("Page and settings links")
struct DeepLinkDestinationsTests {
  @Test("each page link selects its sidebar destination")
  func pages() {
    #expect(DeepLinkDestinations.selection(for: .newSession) == .newSession)
    #expect(DeepLinkDestinations.selection(for: .usage) == .usage)
    #expect(DeepLinkDestinations.selection(for: .automations) == .automations)
    #expect(DeepLinkDestinations.selection(for: .inbox) == .inbox)
    #expect(DeepLinkDestinations.selection(for: .canvas) == .canvas)
  }

  @Test("web settings sections open the app's tabs or the server's panes")
  func settings() {
    let server = "http://127.0.0.1:6767"
    let settings = { (section: String?) in
      DeepLinkDestinations.settings(section: section, server: server)
    }
    #expect(settings(nil) == .tab(SettingsNavigator.generalTab))
    #expect(settings("general") == .tab(SettingsNavigator.generalTab))
    #expect(settings("appearance") == .tab(SettingsNavigator.appearanceTab))
    #expect(settings("mcp") == .server(url: server, pane: .mcp))
    #expect(settings("custom-agents") == .server(url: server, pane: .customAgents))
    #expect(settings("import") == .server(url: server, pane: .importSessions))
    #expect(settings("archived") == .server(url: server, pane: .archived))
    #expect(settings("shortcuts") == .tab(SettingsNavigator.generalTab))
  }
}

@Suite("Message links")
struct MessageLinkTests {
  @Test("Answers link by turn, prompts by item, previews not at all")
  func links() throws {
    let session = try #require(URL(string: "https://omni.example/c/conv_1"))
    let answer = Row(id: "msg_2", role: .assistant, responseId: "resp_9")
    #expect(
      ConversationContainer.messageURL(answer, in: session)?.absoluteString
        == "https://omni.example/c/conv_1?message=resp_9")
    let prompt = Row(id: "msg_1", role: .user, responseId: "resp_9")
    #expect(
      ConversationContainer.messageURL(prompt, in: session)?.absoluteString
        == "https://omni.example/c/conv_1?message=msg_1")
    #expect(
      ConversationContainer.messageURL(
        Row(id: "live:x", role: .assistant, isEphemeral: true), in: session) == nil)
    #expect(ConversationContainer.messageURL(answer, in: nil) == nil)
  }
}

// MARK: - Scene Link Plan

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

// MARK: - Scene Return

@Suite("Scene return from the background")
struct SceneReturnTests {
  @Test("A cold launch that starts in the background to open a link is not a return")
  func coldLinkLaunch() {
    #expect(!SceneReturn.isReturn(from: .background, to: .inactive, hasBeenActive: false))
    #expect(!SceneReturn.isReturn(from: .background, to: .active, hasBeenActive: false))
  }

  @Test("Leaving the background after being on screen is a return; other moves are not")
  func returnAfterActive() {
    #expect(SceneReturn.isReturn(from: .background, to: .inactive, hasBeenActive: true))
    #expect(SceneReturn.isReturn(from: .background, to: .active, hasBeenActive: true))
    #expect(!SceneReturn.isReturn(from: .inactive, to: .active, hasBeenActive: true))
    #expect(!SceneReturn.isReturn(from: .active, to: .background, hasBeenActive: true))
  }
}

// MARK: - Page History

/// Back and Forward over the pages a window showed, as the web's history steps its routes.
@MainActor
@Suite("Page history")
struct PageHistoryTests {
  @Test("Back returns through the pages shown, Forward retraces them, and a new page drops ahead")
  func steps() {
    let tabs = SessionTabGroups()
    tabs.show(.session("a"))
    tabs.show(.inbox)
    tabs.show(.session("b"))
    #expect(tabs.history.canGoBack && !tabs.history.canGoForward)
    tabs.goBack()
    #expect(tabs.page == .inbox)
    tabs.goBack()
    #expect(tabs.page == .session("a"))
    #expect(!tabs.history.canGoBack)
    tabs.goBack()
    #expect(tabs.page == .session("a"), "Back stops at the first page")
    tabs.goForward()
    #expect(tabs.page == .inbox)
    tabs.show(.automations)
    #expect(!tabs.history.canGoForward, "a new page drops what was ahead")
    tabs.goBack()
    #expect(tabs.page == .inbox)
  }

  @Test("Showing the shown page again records nothing")
  func samePage() {
    let tabs = SessionTabGroups()
    tabs.show(.session("a"))
    tabs.show(.session("a"))
    #expect(!tabs.history.canGoBack)
  }

  @Test("A removed session leaves the history, without repeats side by side")
  func removed() {
    var history = PageHistory()
    history.leave(.inbox)
    history.leave(.session("gone"))
    history.leave(.inbox)
    history.remove(sessions: ["gone"])
    #expect(history.back == [.inbox])
    let tabs = SessionTabGroups()
    tabs.show(.session("a"))
    tabs.show(.session("b"))
    tabs.removeSessions(["a"])
    #expect(!tabs.history.canGoBack)
  }

  @Test("The history keeps the newest fifty pages")
  func limit() {
    var history = PageHistory()
    for index in 0..<60 { history.leave(.session("s\(index)")) }
    #expect(history.back.count == PageHistory.limit)
    #expect(history.back.first == .session("s10"))
  }
}
