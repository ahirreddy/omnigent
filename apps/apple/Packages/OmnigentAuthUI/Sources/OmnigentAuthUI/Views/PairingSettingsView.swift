public import SwiftUI

/// Server selection and phone pairing codes in Mac Settings.
public struct PairingSettingsView: View {
  private let sharingServer: String?
  private let isStarting: Bool
  private let sharing: (String?) -> AnyView
  private let servers: [String]
  @State private var showDirectCode = false
  private var offersSharing: Bool = true
  @State private var selected: String?

  /// Creates the pane.
  /// - Parameter servers: Server URLs to offer, the most relevant first (open windows, then
  ///   recents).
  public init(servers: [String]) {
    self.init(servers: servers, sharingServer: nil, isStarting: false) { _ in EmptyView() }
    offersSharing = false
  }

  /// Creates the pane with app-owned Mac sharing controls for the selected server.
  public init<Sharing: View>(
    servers: [String], sharingServer: String?, isStarting: Bool,
    @ViewBuilder sharing: @escaping (String?) -> Sharing
  ) {
    self.servers = servers
    self.sharingServer = sharingServer
    self.isStarting = isStarting
    self.sharing = { AnyView(sharing($0)) }
    _selected = State(initialValue: sharingServer ?? servers.first)
  }

  private var choices: [String] {
    guard let sharingServer, !servers.contains(sharingServer) else { return servers }
    return [sharingServer] + servers
  }

  /// The pane.
  public var body: some View {
    Form {
      if choices.isEmpty {
        Section {
          Text("Connect to a server first. Its pairing code shows here.")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("pairing.no-servers")
        }
      } else {
        Section {
          Picker("Server", selection: $selected) {
            ForEach(choices, id: \.self) { url in
              Text(verbatim: ServerIdentity.hostLabel(url)).tag(Optional(url))
            }
          }
          .disabled(isStarting || sharingServer != nil)
          .accessibilityIdentifier("pairing.server-picker")
          if let selected, !isStarting, sharingServer == nil {
            if offersSharing {
              DisclosureGroup(
                "Connect directly with a separate sign-in", isExpanded: $showDirectCode
              ) {
                if showDirectCode { code(for: selected) }
              }
            } else {
              code(for: selected)
            }
          }
        } header: {
          Text("Pair your iPhone")
        } footer: {
          if !offersSharing, !isStarting, sharingServer == nil {
            Text("Scan the direct code with your iPhone to sign in to this server.")
          }
        }
      }
      sharing(sharingServer ?? selected)
    }
    .onChange(of: choices) { _, current in
      if selected.map({ !current.contains($0) }) != false { selected = current.first }
    }
    .onChange(of: sharingServer) { _, active in
      if let active { selected = active }
    }
    .formStyle(.grouped)
    .accessibilityIdentifier("pairing.settings")
  }

  @ViewBuilder private func code(for url: String) -> some View {
    HStack {
      Spacer()
      PairingQRCodeView(code: PairingCode(serverURL: url))
        .frame(width: 200, height: 200)
      Spacer()
    }
    LabeledContent("Address") {
      Text(verbatim: url)
        .textSelection(.enabled)
        .lineLimit(2)
        .truncationMode(.middle)
        .accessibilityIdentifier("pairing.address")
    }
    if PairingCode.isLoopback(url) {
      Label(
        """
        This server is only reachable from this Mac. To use it from your phone, connect to it \
        through an address your phone can reach, such as a tunnel or your network name.
        """,
        systemImage: "exclamationmark.triangle"
      )
      .font(.callout)
      .foregroundStyle(.secondary)
      .accessibilityIdentifier("pairing.loopback-warning")
    }
  }
}
