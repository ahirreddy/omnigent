public import SwiftUI

/// The credential options, equally weighted: a credential found on the host, a subscription
/// sign-in command, an API key, or a gateway.
public struct HarnessCredentialForm: View {
  let hostName: String
  let loginCommand: String?
  let adoptableSource: String?
  let isSaving: Bool
  let save: @MainActor (HarnessCredentialChoice) -> Void

  /// Shows the explicit API-key, gateway URL and detected credential inputs for this host.
  public init(
    hostName: String, loginCommand: String?, adoptableSource: String?, isSaving: Bool,
    save: @escaping @MainActor (HarnessCredentialChoice) -> Void
  ) {
    self.hostName = hostName
    self.loginCommand = loginCommand
    self.adoptableSource = adoptableSource
    self.isSaving = isSaving
    self.save = save
  }

  @State private var apiKey = ""
  @State private var gatewayURL = ""
  @State private var gatewayKey = ""

  /// The credential inputs.
  public var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
      if let adoptableSource {
        option("Use a credential found on this host", systemImage: "key") {
          HStack {
            Text("Found \(Text(adoptableSource).font(Theme.codeFont)) on \(hostName).")
            Spacer()
            Button("Use It") { save(.adopt) }
              .disabled(isSaving)
              .accessibilityIdentifier("harness-credential-adopt")
          }
        }
      }
      if let loginCommand {
        option("Sign in with your subscription", systemImage: "person.crop.circle") {
          HStack {
            Text("Run on \(hostName):")
            CopyCommandButton(command: loginCommand)
          }
        }
      }
      option("Use an API key", systemImage: "key") {
        HStack {
          SecureField("Paste an API key", text: $apiKey)
            .font(Theme.codeFont)
            .onSubmit(saveKey)
            .accessibilityIdentifier("harness-credential-key")
          Button("Save", action: saveKey)
            .disabled(isSaving || Self.trimmed(apiKey).isEmpty)
            .accessibilityIdentifier("harness-credential-save")
        }
      }
      option("Connect a gateway", systemImage: "point.3.connected.trianglepath.dotted") {
        VStack(alignment: .leading) {
          Text("Route through an OpenAI-compatible proxy (for example OpenRouter).")
            .font(.caption).foregroundStyle(.secondary)
          TextField("Gateway base URL", text: $gatewayURL)
            .accessibilityIdentifier("harness-credential-gateway-url")
          HStack {
            SecureField("Gateway API key", text: $gatewayKey)
              .font(Theme.codeFont)
              .onSubmit(saveGateway)
            Button("Save", action: saveGateway)
              .disabled(
                isSaving || Self.trimmed(gatewayURL).isEmpty || Self.trimmed(gatewayKey).isEmpty
              )
              .accessibilityIdentifier("harness-credential-gateway-save")
          }
        }
      }
      if isSaving { ProgressView().controlSize(.small) }
    }
    .textFieldStyle(.roundedBorder)
    .padding(.leading, Theme.Spacing.large)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("harness-credential-form")
  }

  private func option(
    _ title: String, systemImage: String, @ViewBuilder content: () -> some View
  ) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      Label(title, systemImage: systemImage).font(.callout.weight(.medium))
      content()
    }
  }

  /// A pasted credential often brings a stray space or newline, which the provider would reject.
  private static func trimmed(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func saveKey() {
    guard !isSaving, !Self.trimmed(apiKey).isEmpty else { return }
    save(.apiKey(Self.trimmed(apiKey)))
    apiKey = ""
  }

  /// Return in the key field gets here too, so it checks what the Save button checks.
  private func saveGateway() {
    guard !isSaving, !Self.trimmed(gatewayURL).isEmpty, !Self.trimmed(gatewayKey).isEmpty else {
      return
    }
    save(.gateway(baseURL: Self.trimmed(gatewayURL), apiKey: Self.trimmed(gatewayKey)))
    gatewayKey = ""
  }
}
