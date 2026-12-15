#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The start of an OIDC browser sign-in: names the server and opens its sign-in page in the
/// system browser sheet, which shares Safari's saved passwords, passkeys and identity-provider
/// session.
public struct BrowserSignInView: AuthContent {
  private let server: ServerIdentity
  private let option: SignInOption
  private let alternatives: [SignInOption]
  private let banner: AuthBanner?
  private let actions: AuthActions

  /// Creates the view.
  /// - Parameters:
  ///   - server: The server to sign in to.
  ///   - option: The best browser option.
  ///   - alternatives: Other options, offered as secondary buttons.
  ///   - banner: A refusal, failure or notice.
  ///   - actions: The store's actions.
  public init(
    server: ServerIdentity, option: SignInOption, alternatives: [SignInOption],
    banner: AuthBanner?, actions: AuthActions
  ) {
    self.server = server
    self.option = option
    self.alternatives = alternatives
    self.banner = banner
    self.actions = actions
  }

  /// The view.
  public func render(in view: AuthView) {
    view.heading("Sign in", icon: "person.crop.circle.badge.checkmark", subtitle: subtitle)
    view.serverSummary(server)
    if let banner { AuthBannerView(banner, retry: actions.retry).render(in: view) }
    for (index, alternative) in alternatives.enumerated() {
      view.buttons(
        [
          AuthButton(
            title: alternative.actionTitle, kind: .link, icon: "link",
            identifier: "auth.alternative-sign-in"
          ) {
            actions.startBrowserSignIn(alternative)
          }
        ], key: "alternative-\(index)", fill: true)
    }
    view.buttons([
      actions.cancelButton("Use Another Server"),
      AuthButton(title: option.actionTitle, kind: .primary, identifier: "auth.browser-sign-in") {
        actions.startBrowserSignIn(option)
      },
    ])
  }

  private var subtitle: String {
    switch option {
    case .browserTicket:
      "A sign-in page opens in your browser. Approve the request there, then come back."
    case .password, .browser, .loopbackBrowser, .databricksWorkspace:
      "You\u{2019}ll continue in your browser, where your saved passwords and passkeys work."
    }
  }
}

/// "Signing in..." with Cancel, while the browser sign-in sheet is open or a saved sign-in renews.
/// Cancel, or closing the sheet, returns to the picker with the URL kept.
public struct SigningInView: AuthContent {
  private let server: ServerIdentity
  private let option: SignInOption?
  private let actions: AuthActions

  /// Creates the view.
  /// - Parameters:
  ///   - server: The server being signed in to.
  ///   - option: The option in progress, when known.
  ///   - actions: The store's actions.
  public init(server: ServerIdentity, option: SignInOption?, actions: AuthActions) {
    self.server = server
    self.option = option
    self.actions = actions
  }

  /// The view.
  public func render(in view: AuthView) {
    view.heading(
      "Signing in\u{2026}", icon: "person.crop.circle", subtitle: subtitle, progress: true,
      identifier: "auth.signing-in")
    view.serverSummary(server)
    view.buttons([actions.cancelButton()])
  }

  private var subtitle: String {
    switch option {
    case .browser, .loopbackBrowser, .browserTicket, .databricksWorkspace:
      "Finish signing in to \(server.displayName) in the browser window."
    case .password, nil:
      "Signing in to \(server.displayName)."
    }
  }
}

/// A browser-ticket sign-in waiting for approval: the code to match, a button that opens the
/// approval page (whose URL carries the ticket, so it is never printed), and Cancel.
public struct BrowserApprovalView: AuthContent {
  private let server: ServerIdentity
  private let approval: BrowserApproval
  private let actions: AuthActions

  /// Creates the view.
  /// - Parameters:
  ///   - server: The server being signed in to.
  ///   - approval: The pending ticket.
  ///   - actions: The store's actions.
  public init(server: ServerIdentity, approval: BrowserApproval, actions: AuthActions) {
    self.server = server
    self.approval = approval
    self.actions = actions
  }

  /// The view.
  public func render(in view: AuthView) {
    view.heading(
      "Approve in your browser", icon: "checkmark.shield",
      subtitle:
        "Approve the sign-in request on the page that opened. This window continues on its own.")
    view.serverSummary(server)
    if let code = approval.userCode, !code.isEmpty {
      view.label(
        "code-prompt", "Confirm the page shows this code", style: .caption1, secondary: true)
      let escaped = ServerText.escaped(code, limit: 32)
      view.selectable(
        "auth.user-code", escaped,
        font: .monospacedSystemFont(
          ofSize: view.authFont(.title1).pointSize, weight: .semibold),
        label: "Code \(escaped.map(String.init).joined(separator: " "))")
    }
    let time = approval.expiresAt.formatted(.dateTime.hour().minute().locale(view.context.locale))
    view.waiting("Waiting for approval\u{2026} The request expires at \(time).")
    let openURL = view.options.openURL
    let url = URL(string: approval.loginUrl)
    view.buttons([
      actions.cancelButton(),
      AuthButton(
        title: "Open Sign-In Page", kind: .primary, enabled: url != nil,
        identifier: "auth.open-login"
      ) {
        if let url { openURL(url) }
      },
    ])
  }
}

/// "Sign in again?": a saved sign-in stopped working. It names the cause (expired, ended by the
/// server, sign-in required) in the core's words, and only Sign In opens the browser.
public struct ReauthPromptView: AuthContent {
  private let server: ServerIdentity
  private let cause: ReauthCause
  private let option: SignInOption
  private let actions: AuthActions

  /// Creates the prompt.
  /// - Parameters:
  ///   - server: The server to sign in to again.
  ///   - cause: Why the saved sign-in stopped working.
  ///   - option: The option Sign In starts.
  ///   - actions: The store's actions.
  public init(
    server: ServerIdentity, cause: ReauthCause, option: SignInOption, actions: AuthActions
  ) {
    self.server = server
    self.cause = cause
    self.option = option
    self.actions = actions
  }

  /// The prompt.
  public func render(in view: AuthView) {
    view.heading(
      "Sign in again?", icon: cause.systemImage, subtitle: cause.explanation,
      identifier: "auth.reauth")
    view.serverSummary(server)
    view.buttons([
      actions.cancelButton("Not Now"),
      AuthButton(title: "Sign In", kind: .primary, identifier: "auth.reauth-sign-in") {
        actions.startBrowserSignIn(option)
      },
    ])
  }
}

/// Databricks workspace sign-in: the workspace's own OAuth in the browser sheet.
public struct WorkspaceSignInView: AuthContent {
  private let server: ServerIdentity
  private let workspaceHost: String
  private let banner: AuthBanner?
  private let isSigningIn: Bool
  private let actions: AuthActions

  /// Creates the view.
  /// - Parameters:
  ///   - server: The Omnigent server inside the workspace.
  ///   - workspaceHost: The workspace host.
  ///   - banner: A failure or notice.
  ///   - isSigningIn: Whether the browser is open.
  ///   - actions: The store's actions.
  public init(
    server: ServerIdentity, workspaceHost: String, banner: AuthBanner?, isSigningIn: Bool,
    actions: AuthActions
  ) {
    self.server = server
    self.workspaceHost = workspaceHost
    self.banner = banner
    self.isSigningIn = isSigningIn
    self.actions = actions
  }

  /// The view.
  public func render(in view: AuthView) {
    view.heading(
      isSigningIn ? "Waiting for Databricks\u{2026}" : "Sign in with Databricks",
      icon: "building.columns", subtitle: subtitle, progress: isSigningIn)
    view.serverSummary(server)
    if let banner { AuthBannerView(banner, retry: actions.retry).render(in: view) }
    if isSigningIn {
      view.buttons([actions.cancelButton()])
    } else {
      let option = SignInOption.databricksWorkspace(workspaceHost: workspaceHost)
      view.buttons([
        actions.cancelButton("Use Another Server"),
        AuthButton(title: option.actionTitle, kind: .primary, identifier: "auth.workspace-sign-in")
        {
          actions.startBrowserSignIn(option)
        },
      ])
    }
  }

  private var subtitle: String {
    let host = ServerText.escaped(workspaceHost, limit: 120)
    return isSigningIn
      ? "Finish signing in to \(host) in the browser window."
      : "This server runs in the Databricks workspace \(host). Sign in with your workspace account."
  }
}

/// Discovery or identity confirmation in progress, with Cancel.
public struct ConnectingView: AuthContent {
  private let title: String
  private let serverUrl: String
  private let actions: AuthActions

  /// Creates the view.
  /// - Parameters:
  ///   - title: What is happening, for example "Connecting...".
  ///   - serverUrl: The server.
  ///   - actions: The store's actions.
  public init(title: String, serverUrl: String, actions: AuthActions) {
    self.title = title
    self.serverUrl = serverUrl
    self.actions = actions
  }

  /// The view.
  public func render(in view: AuthView) {
    let host = ServerIdentity.hostLabel(serverUrl)
    #if os(macOS)
      let card = view.row(
        "connection", make: { MacConnectingCard.Card(frame: .zero) },
        height: { $0.height(for: $1) })
      card.update(title: title, host: host, environment: view.context, cancel: actions.cancel)
    #else
      let card = view.row(
        "connection", make: { MobileConnectingCard.Card(frame: .zero) },
        height: { control, width in
          control.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
          ).height
        })
      card.update(
        .init(title: title, host: host, cancel: actions.cancel), environment: view.context)
      view.cancelKey = actions.cancel
    #endif
  }
}

/// A server whose sign-in this app cannot do natively, with a link to its web app.
public struct UnsupportedModeView: AuthContent {
  private let server: ServerIdentity
  private let mode: SignInMode
  private let actions: AuthActions

  /// Creates the explanation.
  /// - Parameters:
  ///   - server: The server.
  ///   - mode: Its sign-in mode.
  ///   - actions: The store's actions.
  public init(server: ServerIdentity, mode: SignInMode, actions: AuthActions) {
    self.server = server
    self.mode = mode
    self.actions = actions
  }

  /// The explanation.
  public func render(in view: AuthView) {
    view.heading(
      "Open this server in your browser", icon: "lock.trianglebadge.exclamationmark",
      subtitle: explanation, identifier: "auth.unsupported")
    view.serverSummary(server)
    var buttons = [actions.cancelButton("Use Another Server")]
    if let url = server.webURL {
      let openURL = view.options.openURL
      buttons.append(
        AuthButton(title: "Open in Browser", kind: .primary, identifier: "auth.open-in-browser") {
          openURL(url)
        })
    }
    view.buttons(buttons)
  }

  /// Why the app cannot sign in, by mode.
  var explanation: String {
    let name = server.displayName
    switch mode {
    case .proxy:
      return
        "\(name) gets your identity from a proxy in front of it, which this app can\u{2019}t sign in through yet."
    case .unsupported(let raw):
      return
        "\(name) uses the sign-in mode \u{201C}\(ServerText.escaped(raw, limit: 40))\u{201D}, which this version of the app doesn\u{2019}t support. Update the app, or use the server in your browser."
    case .accounts, .oidc, .localSingleUser:
      return "This app can\u{2019}t offer a sign-in method that \(name) accepts."
    }
  }
}

extension AuthActions {
  func cancelButton(_ title: String = "Cancel") -> AuthButton {
    AuthButton(title: title, kind: .cancel, identifier: "auth.cancel", action: cancel)
  }
}
