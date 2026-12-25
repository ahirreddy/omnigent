public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One step of the harness setup checklist.
public struct HarnessSetupStepState: Identifiable, Equatable, Sendable {
  /// Step completion state.
  public enum Status: Equatable, Sendable {
    case done
    case todo
    case unknown
  }
  /// Interactive control offered by a step.
  public enum Control: Equatable, Sendable {
    case none
    case install
    case credential(enabled: Bool)
    case command(String)
  }
  /// Step kind unique within the checklist.
  public let id: String
  /// Step title.
  public let title: String
  /// Step detail text.
  public let detail: String
  /// Step completion status.
  public let status: Status
  /// Control rendered alongside the step.
  public let control: Control
  /// Optional subscription login command for the credential form.
  public let loginCommand: String?
  /// Creates a step.
  public init(
    id: String, title: String, detail: String, status: Status, control: Control,
    loginCommand: String?
  ) {
    (self.id, self.title, self.detail) = (id, title, detail)
    (self.status, self.control, self.loginCommand) = (status, control, loginCommand)
  }
}

/// The "Set up <harness> on <host>" sheet.
public struct HarnessSetupSheetState: Equatable, Sendable {
  /// Harness display name.
  public var name: String
  /// Host display name.
  public var hostName: String
  /// Setup checklist steps.
  public var steps: [HarnessSetupStepState]
  /// Whether every step is complete.
  public var allDone: Bool
  /// Whether manual `omni setup` on the host is required.
  public var needsOmniSetup: Bool
  /// Whether installation is in progress.
  public var isInstalling: Bool
  /// Whether a credential is being saved.
  public var isSavingCredential: Bool
  /// Adoptable host credential source, if detected.
  public var adoptableSource: String?
  /// Whether steps are still loading.
  public var isLoading: Bool
  /// Notice describing the last completed action.
  public var notice: String?
  /// Error message from the last failed action or load.
  public var errorMessage: String?
  /// Creates the state.
  public init(
    name: String, hostName: String, steps: [HarnessSetupStepState] = [], allDone: Bool = false,
    needsOmniSetup: Bool = false, isInstalling: Bool = false, isSavingCredential: Bool = false,
    adoptableSource: String? = nil, isLoading: Bool = false, notice: String? = nil,
    errorMessage: String? = nil
  ) {
    (self.name, self.hostName, self.steps, self.allDone, self.needsOmniSetup) = (
      name, hostName, steps, allDone, needsOmniSetup
    )
    (
      self.isInstalling, self.isSavingCredential, self.adoptableSource, self.isLoading,
      self.notice, self.errorMessage
    ) = (isInstalling, isSavingCredential, adoptableSource, isLoading, notice, errorMessage)
  }
}

/// A credential to save from the sheet.
public enum HarnessCredentialChoice: Equatable, Sendable {
  case apiKey(String)
  case gateway(baseURL: String, apiKey: String)
  case adopt
}

/// Actions exposed by the harness setup sheet.
public struct HarnessSetupActions {
  /// Installs the harness.
  public var install: @MainActor () -> Void
  /// Saves a credential choice.
  public var saveCredential: @MainActor (HarnessCredentialChoice) -> Void
  /// Opens host-specific authentication choices when available.
  public var authenticate: (@MainActor () -> Void)?
  /// Called when the credential form opens to scan for host credentials.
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
    (self.install, self.saveCredential, self.credentialFormOpened, self.close) = (
      install, saveCredential, credentialFormOpened, close
    )
  }
}

/// Checklist sheet for installing a harness and configuring its credentials.
public struct HarnessSetupSheet: SettingsContent {
  private let state: HarnessSetupSheetState
  private let actions: HarnessSetupActions
  /// Creates the harness setup sheet.
  public init(state: HarnessSetupSheetState, actions: HarnessSetupActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Builds the setup form and credential selection for this harness.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    hostForm { input in
      let credential = NativeValue<String?>.local(nil)
      let steps = ObservedContent(
        { Checklist(input.value.state) },
        { checklist in
          switch checklist {
          case .loading: LoadingCaptionView(title: "Loading…")
          case .manual(let name, let host):
            context.group(
              footer: "\(name) needs a bit more setup on \(host).",
              [
                context.caption("Run omni setup on \(host) to finish setting up \(name).")
                  .named("harness-setup-omni")
              ])
          case .steps(let items):
            context.group(
              items.map { Self.row($0, input: input, credential: credential, in: context) })
          }
        })
      let footer = ObservedContent(
        { input.value.state.allDone },
        { ready in
          let close = context.cancelButton(ready ? "Done" : "Close") { input.value.actions.close() }
          close.identify("harness-setup-close")
          return context.bar([close])
        })
      return context.sheetLayout(
        heading: ObservedContent {
          context.formHeading("Set Up \(input.value.state.name) on \(input.value.state.hostName)")
        }, id: "harness-setup-sheet",
        body: vStack(12, [steps, ObservedContent { input.value.messages(in: context) }]),
        footer: footer)
    }
  }
  /// Refreshes the form while keeping its current credential selection.
  public func update(_ view: NativeView, in context: NativeViewContext) { refreshForm(view) }

  private enum Checklist: Equatable {
    case loading
    case manual(String, String)
    case steps([HarnessSetupStepState])
    init(_ state: HarnessSetupSheetState) {
      self =
        state.isLoading
        ? .loading
        : state.needsOmniSetup ? .manual(state.name, state.hostName) : .steps(state.steps)
    }
  }

  private func messages(in ctx: NativeViewContext) -> NativeView {
    var views: [NativeView] = []
    if state.allDone && !state.isLoading && !state.needsOmniSetup {
      views.append(ctx.formDetail("\(state.name) is ready on \(state.hostName)."))
    }
    if let notice = state.notice {
      views.append(ctx.noticeView(notice).named("harness-setup-notice"))
    }
    if let error = state.errorMessage {
      views.append(ctx.errorView(error).named("harness-setup-error"))
    }
    return vStack(8, views)
  }

  private static func row(
    _ step: HarnessSetupStepState, input: NativeValue<Self>,
    credential: NativeValue<String?>, in ctx: NativeViewContext
  ) -> NativeView {
    let stack = vStack(
      10,
      [
        ObservedContent {
          let src = input.value
          let installing = step.control == .install && src.state.isInstalling
          let detail =
            installing
            ? "Installing on \(src.state.hostName). This can take a few minutes." : step.detail
          let trailing = src.action(step, credential: credential, in: ctx).map { [$0] } ?? []
          return settingsRow(
            leading: icon(step.status), ctx.caption(step.title, detail: detail.nilIfEmpty),
            trailing: trailing, spacing: 10)
        }
      ])
    stack.identify("harness-setup-step-\(step.id)")
    if step.control == .credential(enabled: true) {
      stack.append(
        ObservedContent(
          { credential.value == step.id },
          { expanded in
            guard expanded else { return nil }
            return HarnessCredentialForm.controls(
              .readOnly {
                let sheet = input.value
                return HarnessCredentialForm(
                  hostName: sheet.state.hostName, loginCommand: step.loginCommand,
                  adoptableSource: sheet.state.adoptableSource,
                  isSaving: sheet.state.isSavingCredential, save: sheet.actions.saveCredential)
              }, in: ctx)
          }))
    }
    return stack
  }

  private func action(
    _ step: HarnessSetupStepState, credential: NativeValue<String?>, in ctx: NativeViewContext
  ) -> NativeView? {
    switch step.control {
    case .none: return nil
    case .command(let command): return CopyCommandButton(command: command).makeView(in: ctx)
    case .install:
      let install = ctx.actionButton(
        "Install", id: "harness-setup-install", enabled: !state.isInstalling,
        action: actions.install)
      return state.isInstalling ? hStack(5, [ctx.spinner(.constant(true)), install]) : install
    case .credential(let enabled):
      return ctx.actionButton(
        credential.value == step.id ? "Cancel" : "Set Up Sign-In",
        id: "harness-setup-add-credential", enabled: enabled,
        help: enabled ? nil : "Install first, then set up sign-in."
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
    }
  }

  private static func icon(_ status: HarnessSetupStepState.Status) -> NativeView {
    let icon: NativeView =
      switch status {
      case .done: contentIcon("checkmark.circle.fill", color: .systemGreen)
      case .todo: contentIcon("circle.dashed", color: .systemOrange)
      case .unknown: contentIcon("info.circle")
      }
    icon.describeContent(status == .done ? "Done" : status == .todo ? "To do" : "Instruction")
    return icon
  }
}

/// Credential entry options: host adoption, subscription command, API key, or gateway.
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
    (self.hostName, self.loginCommand, self.adoptableSource, self.isSaving, self.save) = (
      hostName, loginCommand, adoptableSource, isSaving, save
    )
  }
  /// Builds credential entry controls for the selected harness.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    hostForm { Self.controls($0, in: context) }
  }
  /// Updates the current credential form with the latest state and actions.
  public func update(_ view: NativeView, in context: NativeViewContext) { refreshForm(view) }

  static func controls(_ input: NativeValue<Self>, in ctx: NativeViewContext) -> NativeView {
    let adopt = ObservedContent {
      guard let source = input.value.adoptableSource else { return nil }
      let button = ctx.submitButton(
        "Use It", id: "harness-credential-adopt", enabled: { !input.value.isSaving },
        action: { input.value.save(.adopt) })
      return option(
        "Use a credential found on this host", symbol: "key", in: ctx,
        content: ContentPair(ctx.caption("Found \(source) on \(input.value.hostName)."), button))
    }
    let login = ObservedContent {
      guard let command = input.value.loginCommand else { return nil }
      return option(
        "Sign in with your subscription", symbol: "person.crop.circle", in: ctx,
        content: ContentPair(
          ctx.caption("Run on \(input.value.hostName):"),
          CopyCommandButton(command: command).makeView(in: ctx)))
    }
    return vStack(
      14,
      [
        adopt, login, keyRow(input, gateway: false, in: ctx), keyRow(input, gateway: true, in: ctx),
        ctx.spinner(.readOnly { input.value.isSaving }),
      ]
    ).named("harness-credential-form")
  }

  private static func keyRow(_ input: NativeValue<Self>, gateway: Bool, in ctx: NativeViewContext)
    -> NativeView
  {
    let (key, address) = (NativeValue.local(""), NativeValue.local(""))
    let field = ContentField(
      gateway ? "Gateway API key" : "Paste an API key", text: key, secure: true, in: ctx)
    field.setFont(Theme.codeFont)
    field.field.identify(gateway ? "harness-credential-gateway-key" : "harness-credential-key")
    let save = ctx.submitButton(
      "Save", id: gateway ? "harness-credential-gateway-save" : "harness-credential-save",
      enabled: {
        !input.value.isSaving && !key.value.trimmed.isEmpty
          && (!gateway || !address.value.trimmed.isEmpty)
      },
      action: {
        let secret = key.value.trimmed
        input.value.save(
          gateway ? .gateway(baseURL: address.value.trimmed, apiKey: secret) : .apiKey(secret))
        key.value = ""
      })
    field.onSubmit = save.submit
    let row = ctx.bar([save], leading: field)
    guard gateway else { return option("Use an API key", symbol: "key", in: ctx, content: row) }
    let url = ContentField("Gateway base URL", text: address, in: ctx)
    url.field.identify("harness-credential-gateway-url")
    return option(
      "Connect a gateway", symbol: "point.3.connected.trianglepath.dotted", in: ctx,
      content: vStack(
        6,
        [
          ctx.formDetail("Route through an OpenAI-compatible proxy (for example OpenRouter)."),
          url, row,
        ]))
  }

  private static func option(
    _ title: String, symbol: String, in ctx: NativeViewContext, content: NativeView
  ) -> NativeView {
    vStack(6, [contentCaption(title, symbol: symbol, in: ctx, color: .primaryText), content])
  }
}
