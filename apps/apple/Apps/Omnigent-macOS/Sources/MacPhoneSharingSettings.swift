import OmnigentAppUI
import OmnigentAuthUI
import OmnigentPlatform
import OmnigentServices
import SwiftUI

/// The pairing code stays in this pane. The app owns the listener across Settings presentations.
struct MacPhoneSharingSettings: View {
  let servers: [String]
  let relay: MacPhoneRelay
  @State private var startError: String?

  var body: some View {
    PairingSettingsView(
      servers: servers, sharingServer: relay.link?.serverURL.absoluteString,
      isStarting: relay.isStarting
    ) { selected in
      if selected != nil || relay.isStarting || relay.link != nil {
        Section("Connect through this Mac") {
          if let link = relay.link {
            LabeledContent("Mac", value: link.host)
            LabeledContent(
              "Server",
              value: PhoneRelayLink.origin(for: link.serverURL) ?? link.serverURL.absoluteString)
            HStack {
              Spacer()
              QRCodeTile(text: link.qrText, label: "In-app Mac pairing code")
                .frame(width: 220, height: 220)
                .accessibilityIdentifier("pairing.relay-qr")
              Spacer()
            }
            Text(
              "Anyone who scans this code can read and reply to sessions as you while sharing is on. On your iPhone, scan it in Omnigent and tap Connect."
            )
            .foregroundStyle(.secondary)
            stop
          } else if relay.isStarting {
            ProgressView("Starting sharing…")
            stop
          } else {
            let url = selected.flatMap { URL(string: $0) }
            let supported = url.map(PhoneRelayLink.supportsUpstream) ?? false
            Text(
              "Share this Mac’s signed-in account so a paired iPhone can read and reply to its sessions."
            )
            .foregroundStyle(.secondary)
            Button("Start Sharing") {
              guard let url else { return }
              do {
                startError = nil
                guard let workspace = SupervisionConnections.shared.phoneWorkspace(for: url) else {
                  startError = "Open this workspace and sign in on this Mac first."
                  return
                }
                try relay.start(serverURL: url, workspace: workspace)
              } catch {
                startError = error.localizedDescription
              }
            }
            .disabled(!supported)
            .accessibilityIdentifier("pairing.start-sharing")
            if !supported {
              Text(ServerURLRejection.unsupportedForMacSharing.message)
                .foregroundStyle(.secondary)
            }
          }
          if let error = relay.errorMessage ?? startError {
            Label(error, systemImage: "exclamationmark.circle")
              .accessibilityIdentifier("pairing.sharing-error")
          }
        }
      }
    }
  }

  private var stop: some View {
    Button("Stop Sharing") {
      relay.stop()
      startError = nil
    }
    .accessibilityIdentifier("pairing.stop-sharing")
  }
}
