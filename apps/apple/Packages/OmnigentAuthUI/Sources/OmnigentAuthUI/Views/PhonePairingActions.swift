#if os(iOS)
  public import SwiftUI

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

    func connect(using connect: @MainActor (String) -> Void) throws {
      try install()
      connect(serverURL)
    }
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

  extension EnvironmentValues {
    /// The current scene's phone pairing actions.
    @Entry public var phonePairingActions: PhonePairingActions?
  }

  struct PhoneRelayConfirmationView: View {
    let relay: ScannedPhoneRelay
    let cancel: () -> Void
    let connect: () -> Void

    var body: some View {
      AuthCard(
        systemImage: "laptopcomputer", title: "Connect through this Mac?",
        subtitle: "Your iPhone will sign in to the server through this Mac."
      ) {
        LabeledContent("Mac", value: relay.host)
        LabeledContent("Server", value: relay.origin)
      } buttons: {
        AuthButton(title: "Cancel", kind: .cancel, identifier: "pairing.cancel", action: cancel)
        AuthButton(title: "Connect", kind: .primary, identifier: "pairing.connect", action: connect)
      }
    }
  }

  /// Saved Mac relay routes, including ones that need a new camera scan.
  public struct PairedMacsSection: View {
    @Environment(\.phonePairingActions) private var actions

    /// Creates the controls for this phone.
    public init() {}

    /// The paired origins and their actions.
    public var body: some View {
      if let actions, !actions.servers.isEmpty {
        Section("Paired Mac connections") {
          ForEach(actions.servers) { server in
            VStack(alignment: .leading, spacing: 6) {
              Text(verbatim: server.id).font(.headline)
              if server.needsScan {
                Text("Scan the Mac’s code to reconnect.").font(.caption)
              } else {
                Button("Disconnect") { actions.disconnect(server.id) }
                  .accessibilityLabel("Disconnect \(server.id)")
              }
              Button("Forget Pairing", role: .destructive) { actions.forget(server.id) }
                .accessibilityLabel("Forget pairing for \(server.id)")
            }
            .buttonStyle(.borderless)
          }
        }
      }
    }
  }
#endif
