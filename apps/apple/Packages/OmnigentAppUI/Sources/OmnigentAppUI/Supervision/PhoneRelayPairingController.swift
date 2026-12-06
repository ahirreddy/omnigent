#if os(iOS)
  public import Foundation
  import Observation
  import OmnigentAuthUI
  public import OmnigentPlatform
  import OmnigentServices
  import OmnigentStores

  /// A confirmed camera scan. The identity changes even when the same code is scanned again.
  public struct ConfirmedPhonePairing: Identifiable, Sendable {
    /// Identifies this confirmation across the app’s windows.
    public let id = UUID()
    /// The encrypted route confirmed by the user.
    public let link: PhoneRelayLink
  }

  /// Shares the origin list with all scenes. Only the camera confirmation holds the scanned link.
  @Observable
  public final class PhoneRelayPairingController {
    /// The pairing registry for all scenes of the app.
    public static let shared = PhoneRelayPairingController()
    private let routes: PhoneRelayRoutes
    private let sessions = NSHashTable<ServerSession>.weakObjects()
    private var confirmed: [String: ConfirmedPhonePairing] = [:]

    /// A pairing available to other scenes of this app until the phone disconnects.
    public func pairing(for url: URL) -> ConfirmedPhonePairing? {
      guard let origin = PhoneRelayLink.origin(for: url), let pairing = confirmed[origin],
        pairing.link.serverURL == url
      else { return nil }
      return pairing
    }

    private var servers: [PairedPhoneServer] = []

    init(routes: PhoneRelayRoutes = .shared) {
      self.routes = routes
      refresh()
    }

    var needsScan: Bool { servers.contains { $0.needsScan } }

    func actions(
      for session: ServerSession?,
      openWorkspace: @escaping @MainActor @Sendable (PhoneRelayLink) -> Void
    ) -> PhonePairingActions {
      if let session { sessions.add(session) }
      return PhonePairingActions(
        servers: servers,
        readCameraCode: { [self] text in
          if text.hasPrefix(PhoneRelayLink.qrPrefix) { throw PairingError.oldMac }
          guard text.hasPrefix(PhoneRelayLink.workspacePrefix) else { return nil }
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
            self.confirmed[origin] = ConfirmedPhonePairing(link: link)
            session?.signIn.leaveForPairedWorkspace()
            self.refresh()
            openWorkspace(link)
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

    func disconnectPairedSession(_ connection: ConnectionStore) -> Bool {
      guard let scene = sessions.allObjects.first(where: { $0.connection === connection }),
        let disconnect = scene.signIn.pairedDisconnect
      else { return false }
      disconnect()
      return true
    }

    /// Ends sharing for every window using this origin.
    public func disconnect(_ origin: String) {
      guard let url = URL(string: origin) else { return }
      confirmed[origin] = nil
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

    private enum PairingError: LocalizedError {
      case oldMac
      var errorDescription: String? {
        "Update Omnigent on the Mac and start sharing its signed-in workspace."
      }
    }

    private func refresh() {
      servers = routes.pairedServerURLs.map { url in
        PairedPhoneServer(
          origin: url.absoluteString, needsScan: routes.requiresPairing(serverURL: url))
      }
    }
  }
#endif
