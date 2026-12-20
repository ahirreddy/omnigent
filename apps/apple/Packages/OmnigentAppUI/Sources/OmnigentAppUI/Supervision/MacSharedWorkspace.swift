#if os(macOS)
  public import Foundation
  import OmnigentCoreFFI
  public import OmnigentServices
  import OmnigentStores

  extension SupervisionConnections {
    /// Shares the selected window's live account until it disconnects or changes.
    public func phoneWorkspace(for url: URL) -> MacPhoneRelay.Workspace? {
      guard let connection = connection(for: url.absoluteString),
        let account = connection.connectedServer, account.baseUrl == url.absoluteString,
        let core = connection.core
      else { return nil }
      let generation: UInt64
      do {
        generation = try core.pairedWorkspaceGeneration(accountId: account.accountId)
      } catch {
        // The window may still be showing a cached account after the live connection closed.
        return nil
      }
      let signedIn = connection.signedInGeneration
      let available: @MainActor () -> Bool = { [weak connection] in
        guard let connection, connection.signedInGeneration == signedIn,
          connection.connectedServer == account
        else { return false }
        do {
          return try core.pairedWorkspaceGeneration(accountId: account.accountId) == generation
        } catch { return false }
      }
      let chrome = MacSandboxChrome.installed(core: core)
      return MacPhoneRelay.Workspace(
        available: available,
        sandbox: chrome.map { ($0, account.accountId) },
        authorize: { kind, request in
          guard available() else { throw CoreError.InvalidState(message: "Mac sharing ended.") }
          return try core.preparePairedWorkspaceRequest(
            accountId: account.accountId, generation: generation, kind: kind.coreKind,
            request: request)
        },
        handle: { request in
          guard available() else {
            return .unavailable("Start sharing again on the signed-in Mac.")
          }
          switch request {
          case .identity:
            return .identity(
              PairedWorkspaceIdentity(server: account, sandboxChromeProvider: chrome?.provider))
          case .transport, .sandboxChrome:
            return .unavailable("This request needs a workspace transport.")
          case .sessions, .conversation, .send:
            return .unavailable("Update Omnigent on your phone to open the shared workspace.")
          }
        })
    }
  }
  extension PairedTransportRequest.Kind {
    fileprivate var coreKind: PairedRequestKind {
      switch self {
      case .http: .http
      case .events: .eventStream
      case .socket: .webSocket
      }
    }
  }
#endif
