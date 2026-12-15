public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The credential options, equally weighted: a credential found on the host, a subscription
/// sign-in command, an API key, or a gateway.
public struct HarnessCredentialForm: SettingsContent {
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

  /// Builds credential entry controls for the selected harness.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ContentFormHost(self) { Self.controls($0, in: context) }
  }

  /// Updates the current credential form with the latest state and actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  static func controls(_ input: NativeValue<Self>, in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: 14)
    column.identify("harness-credential-form")
    column.append(
      ObservedContent {
        guard let source = input.value.adoptableSource else { return nil }
        let adopt = SettingsSubmit("Use It", identifier: "harness-credential-adopt", in: context) {
          !input.value.isSaving
        } action: {
          input.value.save(.adopt)
        }
        let found = context.settingsCaption("Found \(source) on \(input.value.hostName).")
        return option(
          "Use a credential found on this host", symbol: "key", in: context,
          content: ContentPair(found, adopt))
      })
    column.append(
      ObservedContent {
        guard let command = input.value.loginCommand else { return nil }
        let label = context.settingsCaption("Run on \(input.value.hostName):")
        let copy = CopyCommandButton(command: command).makeView(in: context)
        return option(
          "Sign in with your subscription", symbol: "person.crop.circle", in: context,
          content: ContentPair(label, copy))
      })
    column.append(keyRow(input, gateway: false, in: context))
    column.append(keyRow(input, gateway: true, in: context))
    column.append(
      context.settingsProgress(NativeValue(get: { input.value.isSaving }, set: { _ in })))
    return column
  }

  private static func keyRow(
    _ input: NativeValue<Self>, gateway: Bool, in context: NativeViewContext
  ) -> NativeView {
    let key = NativeValue.local("")
    let address = NativeValue.local("")
    let field = ContentField(
      gateway ? "Gateway API key" : "Paste an API key", text: key, secure: true, in: context)
    field.setFont(Theme.codeFont)
    field.field.identify(gateway ? "harness-credential-gateway-key" : "harness-credential-key")
    let save = SettingsSubmit(
      "Save", identifier: gateway ? "harness-credential-gateway-save" : "harness-credential-save",
      in: context
    ) {
      !input.value.isSaving && !trimmed(key.value).isEmpty
        && (!gateway || !trimmed(address.value).isEmpty)
    } action: {
      let secret = trimmed(key.value)
      input.value.save(
        gateway ? .gateway(baseURL: trimmed(address.value), apiKey: secret) : .apiKey(secret))
      key.value = ""
    }
    field.onSubmit = save.submit
    let row = context.settingsActions([save], leading: field)
    guard gateway else { return option("Use an API key", symbol: "key", in: context, content: row) }
    let url = ContentField("Gateway base URL", text: address, in: context)
    url.field.identify("harness-credential-gateway-url")
    let help = context.formDetail(
      "Route through an OpenAI-compatible proxy (for example OpenRouter).")
    return option(
      "Connect a gateway", symbol: "point.3.connected.trianglepath.dotted", in: context,
      content: NativeStack(spacing: 6, views: [help, url, row]))
  }

  private static func option(
    _ title: String, symbol: String, in context: NativeViewContext,
    content: NativeView
  ) -> NativeView {
    NativeStack(
      spacing: 6,
      views: [
        contentCaption(title, symbol: symbol, in: context, color: .primaryText), content,
      ])
  }

  private static func trimmed(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
