#if os(macOS)
  public import Foundation
  import OmnigentCoreFFI
  public import OmnigentServices
  import OmnigentStores

  extension SupervisionConnections {
    /// Shares only the selected, currently signed-in window and account.
    public func phoneWorkspace(for url: URL) -> MacPhoneRelay.Workspace? {
      guard let connection = connection(for: url.absoluteString),
        let account = connection.connectedServer, account.baseUrl == url.absoluteString
      else { return nil }
      let source = MacSharedWorkspace(connection: connection, account: account)
      return MacPhoneRelay.Workspace(available: { source.available }, handle: source.reply)
    }
  }

  @MainActor final class MacSharedWorkspace {
    weak var connection: ConnectionStore?
    let generation: UInt64
    let account: ConnectedServer
    var opened: String?

    init(connection: ConnectionStore, account: ConnectedServer) {
      self.connection = connection
      generation = connection.signedInGeneration
      self.account = account
      if !connection.sessionList.isLoaded { connection.refreshSessions() }
    }

    isolated deinit { releaseConversation() }

    var available: Bool {
      guard let connection, let current = connection.connectedServer else { return false }
      return connection.signedInGeneration == generation && current.baseUrl == account.baseUrl
        && current.accountId == account.accountId
    }

    func releaseConversation() {
      if let opened { connection?.releaseSharedConversation(opened) }
      opened = nil
    }

    func reply(_ request: PairedWorkspaceRequest) async -> PairedWorkspaceReply {
      guard available, let connection, let core = connection.core else {
        return .unavailable("Start sharing again on the signed-in Mac.")
      }
      let list = connection.sessionList
      switch request {
      case .sessions:
        let rows = list.sessionsByID.values.filter { !$0.isArchived }.sorted {
          if $0.isPinned != $1.isPinned { return $0.isPinned }
          return $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
        }
        return .sessions(
          rows.map { .init(id: $0.id, title: $0.title, readOnly: $0.isReadOnly) },
          loaded: list.isLoaded)
      case .conversation(let id):
        return transcript(id, in: connection)
      case .send(let id, let text):
        guard let row = list.sessionsByID[id], !row.isReadOnly,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
          return .unavailable("This session cannot accept this message.")
        }
        do {
          try await core.sendExternalMessage(sessionId: id, text: text, files: [])
          return .sent
        } catch let error as CoreError {
          if case .Session(_, let reason, _, _, false) = error { return .unavailable(reason) }
          return Self.unconfirmedDelivery
        } catch {
          return Self.unconfirmedDelivery
        }
      }
    }

    private static let unconfirmedDelivery = PairedWorkspaceReply.unavailable(
      "The Mac could not confirm delivery. Check the conversation before sending again.")

    private func transcript(_ id: String, in connection: ConnectionStore) -> PairedWorkspaceReply {
      guard connection.sessionList.sessionsByID[id] != nil else {
        return .unavailable("This session is unavailable.")
      }
      if opened != id {
        releaseConversation()
        opened = id
      }
      guard let conversation = connection.sharedConversation(id), !conversation.isClosed else {
        return .unavailable("This conversation is unavailable.")
      }
      let messages: [PairedWorkspaceReply.Message] = conversation.transcriptRows.suffix(300)
        .compactMap { row in
          guard !row.text.isEmpty else { return nil }
          let author =
            switch row.role {
            case .user: row.author ?? "You"
            case .assistant: row.agent ?? "Assistant"
            case .tool: "Tool"
            }
          return .init(id: row.id, author: author, text: row.text)
        }
      return .conversation(messages, loaded: conversation.isHydrated)
    }
  }
#endif
