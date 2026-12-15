#if os(iOS)
  import UIKit

  /// A camera-read Mac relay, held in memory until the user confirms or dismisses it.
  public struct ScannedPhoneRelay: Sendable {
    let host: String
    let serverURL: String
    let origin: String
    let install: @MainActor @Sendable () throws -> Void

    /// Creates the confirmation from a validated camera payload.
    public init(
      host: String, origin: String, serverURL: String,
      install: @escaping @MainActor @Sendable () throws -> Void
    ) {
      self.origin = origin
      self.host = host
      self.serverURL = serverURL
      self.install = install
    }

    func connect() throws { try install() }
  }

  /// A paired upstream and whether its Mac code must be scanned again.
  public struct PairedPhoneServer: Equatable, Identifiable, Sendable {
    /// Canonical upstream origin identifying this route.
    public let id: String
    /// Whether this origin needs a new Mac pairing code.
    public let needsScan: Bool

    /// Creates a row for the upstream origin.
    public init(origin: String, needsScan: Bool) {
      self.id = origin
      self.needsScan = needsScan
    }
  }

  /// Routes the server picker and Settings through the app's phone pairing store.
  public struct PhonePairingActions: Sendable {
    let readCameraCode: @MainActor @Sendable (String) throws -> ScannedPhoneRelay?
    let servers: [PairedPhoneServer]
    let disconnect: @MainActor @Sendable (String) -> Void
    let forget: @MainActor @Sendable (String) -> Void

    /// Creates actions using the current list of paired server origins.
    public init(
      servers: [PairedPhoneServer],
      readCameraCode: @escaping @MainActor @Sendable (String) throws -> ScannedPhoneRelay?,
      disconnect: @escaping @MainActor @Sendable (String) -> Void,
      forget: @escaping @MainActor @Sendable (String) -> Void
    ) {
      self.servers = servers
      self.readCameraCode = readCameraCode
      self.disconnect = disconnect
      self.forget = forget
    }
  }

  struct PhoneRelayConfirmationView: AuthContent {
    let relay: ScannedPhoneRelay
    let cancel: () -> Void
    let connect: () -> Void

    func render(in view: AuthView) {
      view.heading(
        "Connect through this Mac?", icon: "laptopcomputer",
        subtitle: "Open the workspace using the account signed in on this Mac.")
      view.label("mac", "Mac", secondary: true)
      view.label("host", relay.host, style: .headline, gap: 4)
      view.label("server", "Server", secondary: true)
      view.label("origin", relay.origin, style: .headline, gap: 4)
      view.confirmPairing(cancel: cancel, connect: connect)
    }
  }

  /// Saved Mac relay routes, including ones that need a new camera scan.
  public struct PairedMacsSection: AuthContent {
    /// Creates the controls for this phone.
    public init() {}

    /// The paired origins and their actions.
    public func render(in view: AuthView) {
      guard let actions = view.options.phonePairingActions, !actions.servers.isEmpty else { return }
      view.label("paired", "Paired Mac connections", style: .headline)
      for server in actions.servers {
        let key = "paired.\(server.id)"
        view.label(key, server.id, style: .headline)
        if server.needsScan {
          view.label("\(key).scan", "Scan the Mac’s code to reconnect.", style: .caption1, gap: 6)
        } else {
          view.action(
            AuthButton(
              title: "Disconnect", kind: .link, label: "Disconnect \(server.id)",
              identifier: "\(key).disconnect"
            ) { actions.disconnect(server.id) }, gap: 6)
        }
        view.action(
          AuthButton(
            title: "Forget Pairing", kind: .destructive,
            label: "Forget pairing for \(server.id)",
            identifier: "\(key).forget"
          ) { actions.forget(server.id) }, gap: 6)
      }
    }
  }
#endif
