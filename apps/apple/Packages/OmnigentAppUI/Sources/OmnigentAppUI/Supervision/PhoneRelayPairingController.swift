#if os(iOS)
  import Foundation
  import Observation
  import OmnigentAuthUI
  import OmnigentPlatform
  import OmnigentServices
  import OmnigentStores

  /// Shares the origin list with all scenes. Only the camera confirmation holds the scanned link.
  @Observable
  final class PhoneRelayPairingController {
    static let shared = PhoneRelayPairingController()
    private let routes: PhoneRelayRoutes
    private let sessions = NSHashTable<ServerSession>.weakObjects()
    private var servers: [PairedPhoneServer] = []

    init(routes: PhoneRelayRoutes = .shared) {
      self.routes = routes
      refresh()
    }

    func actions(for session: ServerSession?) -> PhonePairingActions {
      if let session { sessions.add(session) }
      return PhonePairingActions(
        servers: servers,
        readCameraCode: { [self] text in
          guard text.hasPrefix(PhoneRelayLink.qrPrefix) else { return nil }
          let link: PhoneRelayLink
          do {
            link = try PhoneRelayLink(scanned: text)
          } catch PhoneRelayLink.LinkError.unsupportedServer {
            throw ServerURLRejection.unsupportedForMacSharing
          }
          guard let origin = PhoneRelayLink.origin(for: link.serverURL),
            case .valid(let server) = ServerURLValidator.app.check(link.serverURL.absoluteString),
            let normalized = URL(string: server), PhoneRelayLink.origin(for: normalized) == origin
          else { throw PhoneRelayLink.LinkError.invalidLink }
          return ScannedPhoneRelay(host: link.host, origin: origin, serverURL: server) {
            try self.routes.install(link)
            self.refresh()
          }
        },
        disconnect: { [self] origin in
          disconnect(origin)
        },
        forget: { [self] origin in
          guard let url = URL(string: origin) else { return }
          disconnect(origin)
          routes.forget(serverURL: url)
          refresh()
        })
    }

    private func disconnect(_ origin: String) {
      guard let url = URL(string: origin) else { return }
      routes.disconnect(serverURL: url)
      for session in sessions.allObjects {
        let connection = session.connection
        let address =
          connection.supervisedServerURL ?? connection.state.serverURL
          ?? session.signIn.lastServerUrl
        if let address, let server = URL(string: address),
          PhoneRelayLink.origin(for: server) == origin
        {
          connection.disconnect()
        }
      }
      refresh()
    }

    private func refresh() {
      servers = routes.pairedServerURLs.map { url in
        PairedPhoneServer(
          origin: url.absoluteString, needsScan: routes.requiresPairing(serverURL: url))
      }
    }
  }
#endif
