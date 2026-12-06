import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentStores
import OmnigentTestSupport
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

  #if os(iOS)
    @Test("A paired scene enters the regular connected app using the Mac account")
    func pairedSceneOpensConnectedWorkspace() async throws {
      let origin = "https://team.example.com"
      let mac = try accountsStore(secureStore: InMemorySecureStore())
      await mac.connect(serverURL: origin)
      let account = try #require(await mac.signIn(username: "user", password: "test"))
      let phone = try accountsStore(secureStore: InMemorySecureStore())
      let core = try #require(phone.core)
      let session = ServerSession(connection: phone)
      var directRestoreWrites = 0
      session.signIn.onServerChange = { _ in directRestoreWrites += 1 }
      session.signIn.pairedConnect = { server in
        #expect(server == account.baseUrl)
        return try await core.connectPairedWorkspace(server: account)
      }
      await session.signIn.connectNow(origin)
      #expect(session.showsSessions && session.isSignedIn)
      #expect(session.connection.connectedServer == account)
      #expect(directRestoreWrites == 0)
      var disconnected = false
      session.signIn.pairedDisconnect = { disconnected = true }
      session.signIn.actions.signOut()
      #expect(disconnected)
      #expect(mac.isSignedIn)
    }
  #elseif os(macOS)
    @Test("The paired workspace follows the selected Mac account and expires at disconnect")
    func macWorkspaceSession() async throws {
      let registry = SupervisionConnections()
      let store = try accountsStore(secureStore: InMemorySecureStore())
      let server = try #require(URL(string: "https://team.example.com"))
      await store.connect(serverURL: server.absoluteString)
      let account = try #require(await store.signIn(username: "user", password: "test"))
      await store.eventsSentSoFarApplied()
      registry.register(store)
      #expect(registry.phoneWorkspace(for: server) != nil)
      #expect(registry.phoneWorkspace(for: server.appending(path: "other")) == nil)
      store.disconnect()
      #expect(registry.phoneWorkspace(for: server) == nil)
      #expect(account.baseUrl == server.absoluteString)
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
