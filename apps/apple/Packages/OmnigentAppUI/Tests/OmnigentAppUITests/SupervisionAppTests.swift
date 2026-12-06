import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentStores
import Testing
import UserNotifications

@testable import OmnigentAppUI

@MainActor
struct SupervisionAppTests {
  @Test("Approve requires authentication; Reply takes text; updates have no buttons")
  func categories() throws {
    let categories = SupervisionNotificationCategories.all
    #expect(Set(categories.map(\.identifier)) == Set(SupervisionCategory.allCases.map(\.rawValue)))
    let approval = try #require(
      categories.first { $0.identifier == SupervisionCategory.approvalWithReply.rawValue })
    #expect(
      approval.actions.map(\.identifier) == ["omnigent.approve", "omnigent.deny", "omnigent.reply"])
    let approve = try #require(approval.actions.first)
    #expect(approve.options.contains(.authenticationRequired))
    #expect(approval.actions[1].options.contains(.destructive))
    #expect(approval.actions[2] is UNTextInputNotificationAction)
    let update = try #require(
      categories.first { $0.identifier == SupervisionCategory.update.rawValue })
    #expect(update.actions.isEmpty)
  }

  @Test("Actions find the connection signed in to the notification's server")
  func registry() async throws {
    let registry = SupervisionConnections()
    let store = try await PreviewData.connectedDemoStore()
    let server = try #require(store.supervisedServerURL)
    #expect(registry.connection(for: server) == nil)
    registry.register(store)
    #expect(registry.connection(for: server) === store)
    #expect(registry.connection(for: server + "/") === store)
    #expect(registry.connection(for: "https://other.example.com") == nil)
    #expect(registry.serverURLs == [server])
  }

  #if os(macOS)
    @Test("The paired workspace follows the selected Mac account and expires at disconnect")
    func macWorkspaceSession() async throws {
      let registry = SupervisionConnections()
      let store = try await PreviewData.connectedDemoStore()
      let account = try #require(store.connectedServer)
      let source = MacSharedWorkspace(connection: store, account: account)
      registry.register(store)
      let server = try #require(URL(string: account.baseUrl))
      #expect(registry.phoneWorkspace(for: server) != nil)
      #expect(registry.phoneWorkspace(for: server.appending(path: "other")) == nil)
      let core = try #require(store.core)
      let created = try await core.createSession(
        selection: .init(
          hostId: "demo-host", agentId: "demo-codex", workspace: "/demo", model: nil),
        title: "Paired conversation")
      let deadline = ContinuousClock.now + .seconds(5)
      while store.sessionList.sessionsByID[created.sessionId] == nil, ContinuousClock.now < deadline
      {
        try await Task.sleep(for: .milliseconds(10))
      }
      guard case .sessions(let sessions, true) = await source.reply(.sessions) else {
        Issue.record("Pairing should open the account's session list")
        return
      }
      let first = try #require(sessions.first)
      _ = await source.reply(.conversation(id: first.id))
      #expect(store.openConversation(first.id) != nil)
      _ = store.conversation(first.id)
      source.releaseConversation()
      #expect(store.openConversation(first.id) != nil)
      #expect(sessions.contains { $0.id == created.sessionId && !$0.readOnly })
      #expect(await source.reply(.send(id: created.sessionId, text: "Paired reply")) == .sent)
      let denied = await source.reply(.send(id: "absent", text: "Hello"))
      #expect(denied == .unavailable("This session cannot accept this message."))
      store.disconnect()
      await store.eventsSentSoFarApplied()
      #expect(!source.available)
      #expect(registry.phoneWorkspace(for: server) == nil)
      #expect(
        await source.reply(.sessions) == .unavailable("Start sharing again on the signed-in Mac."))
    }
  #endif

  @Test("Settings lists the asking scene's connection before its sign-in registers it")
  func settingsIncludesScene() async throws {
    let registry = SupervisionConnections()
    let store = try await PreviewData.connectedDemoStore()
    #expect(registry.connections(including: nil).isEmpty)
    #expect(
      registry.connections(including: store).map(ObjectIdentifier.init) == [
        ObjectIdentifier(store)
      ])
    #expect(registry.connections(including: store).count == 1)
  }
}
