public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One step of the harness setup checklist.
public struct HarnessSetupStepState: Identifiable, Equatable, Sendable {
  /// Done, to do, or something the host cannot tell.
  public enum Status: Equatable, Sendable { case done, todo, unknown }
  /// What the step offers.
  public enum Control: Equatable, Sendable {
    /// Nothing.
    case none
    /// One-click install.
    case install
    /// The credential form; disabled until the harness is installed.
    case credential(enabled: Bool)
    /// A command to copy and run on the host.
    case command(String)
  }

  /// The step kind, unique within the checklist.
  public let id: String
  /// Title.
  public let title: String
  /// Detail.
  public let detail: String
  /// Status.
  public let status: Status
  /// What it offers.
  public let control: Control
  /// The subscription login command, offered in the credential form.
  public let loginCommand: String?

  /// Creates a step.
  public init(
    id: String, title: String, detail: String, status: Status, control: Control,
    loginCommand: String?
  ) {
    self.id = id
    self.title = title
    self.detail = detail
    self.status = status
    self.control = control
    self.loginCommand = loginCommand
  }
}

/// The "Set up <harness> on <host>" sheet.
public struct HarnessSetupSheetState: Equatable, Sendable {
  /// The harness name.
  public var name: String
  /// The host name.
  public var hostName: String
  /// The checklist.
  public var steps: [HarnessSetupStepState]
  /// Every step is done.
  public var allDone: Bool
  /// Nothing can be done here: say to run `omni setup` on the host.
  public var needsOmniSetup: Bool
  /// The install is running.
  public var isInstalling: Bool
  /// A credential is being saved.
  public var isSavingCredential: Bool
  /// A credential found on the host the harness can adopt, e.g. `$OPENAI_API_KEY`.
  public var adoptableSource: String?
  /// Still loading the steps.
  public var isLoading: Bool
  /// What the last action did.
  public var notice: String?
  /// Why the last action or the load failed.
  public var errorMessage: String?

  /// Creates the state.
  public init(
    name: String, hostName: String, steps: [HarnessSetupStepState] = [], allDone: Bool = false,
    needsOmniSetup: Bool = false, isInstalling: Bool = false, isSavingCredential: Bool = false,
    adoptableSource: String? = nil, isLoading: Bool = false, notice: String? = nil,
    errorMessage: String? = nil
  ) {
    self.name = name
    self.hostName = hostName
    self.steps = steps
    self.allDone = allDone
    self.needsOmniSetup = needsOmniSetup
    self.isInstalling = isInstalling
    self.isSavingCredential = isSavingCredential
    self.adoptableSource = adoptableSource
    self.isLoading = isLoading
    self.notice = notice
    self.errorMessage = errorMessage
  }
}

/// A credential to save from the sheet.
public enum HarnessCredentialChoice: Equatable, Sendable {
  /// An API key.
  case apiKey(String)
  /// An OpenAI-compatible gateway.
  case gateway(baseURL: String, apiKey: String)
  /// The credential found on the host.
  case adopt
}

/// What the setup sheet can do.
public struct HarnessSetupActions {
  /// Installs the harness.
  public var install: @MainActor () -> Void
  /// Saves a credential.
  public var saveCredential: @MainActor (HarnessCredentialChoice) -> Void
  /// Opens the host-specific authentication choices when available.
  public var authenticate: (@MainActor () -> Void)?
  /// The credential form opened: look for credentials already on the host.
  public var credentialFormOpened: @MainActor () -> Void
  /// Closes the sheet.
  public var close: @MainActor () -> Void

  /// Creates the actions.
  public init(
    install: @escaping @MainActor () -> Void,
    saveCredential: @escaping @MainActor (HarnessCredentialChoice) -> Void,
    credentialFormOpened: @escaping @MainActor () -> Void = {},
    close: @escaping @MainActor () -> Void
  ) {
    self.install = install
    self.saveCredential = saveCredential
    self.credentialFormOpened = credentialFormOpened
    self.close = close
  }
}

/// The web's harness setup dialog: the server's steps as a checklist, each with Install, the
/// credential form (adopt a credential found on the host, sign in with a subscription, an API
/// key, or a gateway) or a command to copy. With nothing to do here it points at `omni setup`.
public struct HarnessSetupSheet: SettingsContent {
  private let state: HarnessSetupSheetState
  private let actions: HarnessSetupActions

  /// Creates the sheet.
  /// - Parameters:
  ///   - state: The checklist.
  ///   - actions: Install, save and close.
  public init(state: HarnessSetupSheetState, actions: HarnessSetupActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the setup form and credential selection for this harness.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ContentFormHost(self) { input in
      let credential = NativeValue<String?>.local(nil)
      let page = NativeStack(spacing: 12, insets: ContentInsets(16))
      page.identify("harness-setup-sheet")
      page.append(
        ObservedContent {
          context.formHeading("Set Up \(input.value.state.name) on \(input.value.state.hostName)")
        })
      let steps = ObservedContent(
        reading: { Checklist(input.value.state) },
        render: { checklist in
          checklist.view(input, credential: credential, in: context)
        })
      let messages = ObservedContent { input.value.messages(in: context) }
      let form = NativeStack(spacing: 12, views: [steps, messages])
      page.append(NativeScrollPane(content: form), share: 1)
      page.append(
        ObservedContent(
          reading: { input.value.state.allDone },
          render: { ready in
            let close = ContentAction(ready ? "Done" : "Close", in: context) {
              input.value.actions.close()
            }
            close.identify("harness-setup-close")
            #if os(macOS)
              close.keyEquivalent = "\u{1B}"
            #endif
            return context.settingsActions([close])
          }))
      return page
    }
  }

  /// Refreshes the form while keeping its current credential selection.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }

  /// A status notice or a credential check must not replace an active secure field.
  private enum Checklist: Equatable {
    case loading
    case manual(String, String)
    case steps([HarnessSetupStepState])

    init(_ state: HarnessSetupSheetState) {
      if state.isLoading {
        self = .loading
      } else if state.needsOmniSetup {
        self = .manual(state.name, state.hostName)
      } else {
        self = .steps(state.steps)
      }
    }

    func view(
      _ input: NativeValue<HarnessSetupSheet>, credential: NativeValue<String?>,
      in context: NativeViewContext
    ) -> NativeView {
      switch self {
      case .loading: return LoadingCaptionView(title: "Loading…")
      case .manual(let name, let host):
        let label = context.settingsCaption(
          "Run omni setup on \(host) to finish setting up \(name).")
        label.identify("harness-setup-omni")
        return settingsGroup(
          footer: "\(name) needs a bit more setup on \(host).", in: context, rows: [label])
      case .steps(let steps):
        let rows = steps.map {
          HarnessSetupSheet.row($0, input: input, credential: credential, in: context)
        }
        return settingsGroup(in: context, rows: rows)
      }
    }
  }

  private func messages(in context: NativeViewContext) -> NativeView {
    let messages = NativeStack(spacing: 8)
    if state.allDone && !state.isLoading && !state.needsOmniSetup {
      messages.append(context.formDetail("\(state.name) is ready on \(state.hostName)."))
    }
    if let notice = state.notice {
      let label = contentCaption(
        notice, symbol: "checkmark.circle.fill", in: context, color: .systemGreen)
      label.identify("harness-setup-notice")
      messages.append(label)
    }
    if let error = state.errorMessage {
      let label = context.settingsError(error)
      label.identify("harness-setup-error")
      messages.append(label)
    }
    return messages
  }

  private static func row(
    _ step: HarnessSetupStepState, input: NativeValue<Self>,
    credential: NativeValue<String?>, in context: NativeViewContext
  ) -> NativeView {
    let stack = NativeStack(spacing: 10)
    stack.identify("harness-setup-step-\(step.id)")
    let item = ObservedContent {
      let source = input.value
      let line = NativeStack(.horizontal, spacing: 10)
      line.append(icon(step.status))
      let installing = step.control == .install && source.state.isInstalling
      let detail =
        installing
        ? "Installing on \(source.state.hostName). This can take a few minutes."
        : step.detail
      line.append(
        context.settingsCaption(step.title, detail: detail.isEmpty ? nil : detail), share: 1)
      if let action = source.action(step, credential: credential, in: context) {
        line.append(action)
      }
      return line
    }
    stack.append(item)
    if step.control == .credential(enabled: true) {
      stack.append(
        ObservedContent(
          reading: { credential.value == step.id },
          render: { expanded in
            guard expanded else { return nil }
            let source = NativeValue(
              get: {
                let sheet = input.value
                return HarnessCredentialForm(
                  hostName: sheet.state.hostName, loginCommand: step.loginCommand,
                  adoptableSource: sheet.state.adoptableSource,
                  isSaving: sheet.state.isSavingCredential,
                  save: sheet.actions.saveCredential)
              }, set: { _ in })
            return HarnessCredentialForm.controls(source, in: context)
          }))
    }
    return stack
  }

  private func action(
    _ step: HarnessSetupStepState, credential: NativeValue<String?>,
    in context: NativeViewContext
  ) -> NativeView? {
    switch step.control {
    case .none: return nil
    case .command(let command): return CopyCommandButton(command: command).makeView(in: context)
    case .install:
      let install = ContentAction("Install", in: context, action: actions.install)
      install.identify("harness-setup-install")
      install.isEnabled = context.isEnabled && !state.isInstalling
      if state.isInstalling {
        return NativeStack(
          .horizontal, spacing: 5, views: [context.settingsProgress(.constant(true)), install])
      }
      return install
    case .credential(let enabled):
      let button = ContentAction(
        credential.value == step.id ? "Cancel" : "Set Up Sign-In", in: context
      ) {
        if let authenticate = actions.authenticate {
          authenticate()
        } else if credential.value == step.id {
          credential.value = nil
        } else {
          credential.value = step.id
          actions.credentialFormOpened()
        }
      }
      button.isEnabled = enabled && context.isEnabled
      button.explain(enabled ? nil : "Install first, then set up sign-in.")
      button.identify("harness-setup-add-credential")
      return button
    }
  }

  private static func icon(_ status: HarnessSetupStepState.Status) -> NativeView {
    let icon: NativeView
    switch status {
    case .done: icon = contentIcon("checkmark.circle.fill", color: .systemGreen)
    case .todo: icon = contentIcon("circle.dashed", color: .systemOrange)
    case .unknown: icon = contentIcon("info.circle")
    }
    icon.describeContent(status == .done ? "Done" : status == .todo ? "To do" : "Instruction")
    return icon
  }
}

// MARK: - HarnessCredentialForm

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
