#if os(iOS)
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentServices
  import OmnigentStores

  extension ServerSession {
    /// Creates the ordinary app session with each transport bound to this camera confirmation.
    public static func paired(_ pairing: ConfirmedPhonePairing) -> ServerSession {
      let link = pairing.link
      var config = HostConfig.app
      config.cacheDirectory = nil
      let connection = ConnectionStore(services: .pairedWorkspace(link), config: config)
      let session = ServerSession(connection: connection)
      session.signIn.pairedConnect = { [weak connection] url in
        guard url == link.serverURL.absoluteString,
          PhoneRelayPairingController.shared.pairing(for: link.serverURL)?.id == pairing.id,
          let core = connection?.core
        else { throw CoreError.InvalidState(message: "Scan the current sharing code on your Mac.") }
        let reply = try await PhoneRelayRoutes.shared.workspaceRequest(.identity, through: link)
        guard case .identity(let identity) = reply,
          identity.connectedServer.baseUrl == link.serverURL.absoluteString
        else {
          throw CoreError.InvalidState(
            message: "Start sharing from the updated Mac app and scan its code.")
        }
        try Task.checkCancellation()
        return try await core.connectPairedWorkspace(server: identity.connectedServer)
      }
      session.signIn.pairedDisconnect = {
        guard let origin = PhoneRelayLink.origin(for: link.serverURL),
          PhoneRelayPairingController.shared.pairing(for: link.serverURL)?.id == pairing.id
        else { return }
        PhoneRelayPairingController.shared.disconnect(origin)
      }
      return session
    }
  }
#endif
