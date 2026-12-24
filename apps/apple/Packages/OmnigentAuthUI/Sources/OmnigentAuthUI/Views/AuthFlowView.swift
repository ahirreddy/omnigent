public import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The whole sign-in and connection flow for one ``AuthViewState``: it picks the screen from
/// ``AuthViewState/screen`` and lays it out for a window or a sheet.
///
/// Each screen is also public on its own (``ServerPickerView``, ``PasswordSignInView``, ...) for
/// hosts that compose them differently.
public struct AuthFlowView: AuthContent {
  private let state: AuthViewState
  private let actions: AuthActions
  private let validator: ServerURLValidator
  private let presentation: AuthPresentation

  /// Creates the flow.
  /// - Parameters:
  ///   - state: What to render.
  ///   - actions: The store's actions.
  ///   - validator: Checks typed server URLs with the core's normalizer.
  ///   - presentation: A window or a sheet.
  public init(
    state: AuthViewState, actions: AuthActions, validator: ServerURLValidator,
    presentation: AuthPresentation = .window
  ) {
    self.state = state
    self.actions = actions
    self.validator = validator
    self.presentation = presentation
  }

  /// Displays the current connection state in a window or sheet.
  public func render(in view: AuthView) {
    view.presentation = presentation
    AuthScreenView(screen: state.screen, state: state, actions: actions, validator: validator)
      .render(in: view)
  }
}

/// One screen, without a container.
private struct AuthScreenView: AuthContent {
  let screen: AuthScreen
  let state: AuthViewState
  let actions: AuthActions
  let validator: ServerURLValidator

  func render(in view: AuthView) {
    switch screen {
    case .serverPicker(let banner):
      OnboardingFlowView(
        directory: state.directory, prefill: state.prefillServerUrl, banner: banner,
        localSetup: state.localSetup, validator: validator, actions: actions
      ).render(in: view)
    case .discovering, .connecting:
      progressCard?.render(in: view)
    case .password, .createAccount:
      accountForm?.render(in: view)
    case .browserSignIn(let server, let option, let alternatives, let banner):
      BrowserSignInView(
        server: server, option: option, alternatives: alternatives, banner: banner,
        actions: actions
      ).render(in: view)
    case .reauthenticate(let server, let cause, let option):
      ReauthPromptView(server: server, cause: cause, option: option, actions: actions).render(
        in: view)
    case .workspaceSignIn(let server, let workspaceHost, let banner, let isSigningIn):
      WorkspaceSignInView(
        server: server, workspaceHost: workspaceHost, banner: banner, isSigningIn: isSigningIn,
        actions: actions
      ).render(in: view)
    case .signingIn(let server, let option):
      SigningInView(server: server, option: option, actions: actions).render(in: view)
    case .awaitingBrowserApproval(let server, let approval):
      BrowserApprovalView(server: server, approval: approval, actions: actions).render(in: view)
    case .unsupported(let server, let mode):
      UnsupportedModeView(server: server, mode: mode, actions: actions).render(in: view)
    case .signedIn(let account):
      SignedInView(account: account, actions: actions).render(in: view)
    }
  }

  private var accountForm: (any AuthContent)? {
    switch screen {
    case .password(let server, let banner, let isSubmitting):
      PasswordSignInView(
        server: server, banner: banner, isSubmitting: isSubmitting, actions: actions)
    case .createAccount(let server, let form, let banner, let isSubmitting):
      CreateAccountView(
        server: server, form: form, banner: banner, isSubmitting: isSubmitting,
        inviteLink: state.inviteLink, actions: actions)
    default: nil
    }
  }

  /// Discovery can hand directly to confirmation. Keep the same progress controls and keyboard focus.
  private var progressCard: ConnectingView? {
    switch screen {
    case .discovering(let serverUrl):
      ConnectingView(title: "Connecting\u{2026}", serverUrl: serverUrl, actions: actions)
    case .connecting(let server):
      ConnectingView(
        title: "Confirming your account\u{2026}", serverUrl: server.baseUrl, actions: actions)
    default: nil
    }
  }
}

/// A notice or a connection error above a form.
///
/// Errors show a short title, the core's message, and the server's refusal reason verbatim in its
/// own box as plain text after ``ServerText/escaped(_:limit:)``,
/// and selectable so it can be copied into a support request. Retryable errors offer Retry.
public struct AuthBannerView: AuthContent {
  private let banner: AuthBanner
  private let title: String?
  private let retry: (@MainActor () -> Void)?

  /// Creates a banner.
  /// - Parameters:
  ///   - banner: The notice or error.
  ///   - title: Replaces the error's own title, for a form that knows better (for example
  ///     "Couldn't sign in" on the password form).
  ///   - retry: Called by Retry; omit to hide Retry.
  public init(_ banner: AuthBanner, title: String? = nil, retry: (@MainActor () -> Void)? = nil) {
    self.banner = banner
    self.title = title
    self.retry = retry
  }

  /// Displays this notice or error and its available recovery action.
  public func render(in view: AuthView) { add(to: view) }

  func add(to view: AuthView, key: String = "banner") {
    let box = view.row(
      key, make: { AuthBannerCard(frame: .zero) },
      height: { $0.contentSizeThatFits(width: $1).height })
    box.show(banner, title: title, retry: retry, host: view)
  }
}

private final class AuthBannerCard: NativeCardView {
  private let stack = NativeStack(.vertical, spacing: 8)
  private let headerRow = NativeStack(.horizontal, spacing: 8, alignment: .start)
  private let icon = NativeIcon(pointSize: 16)
  private let textColumn = NativeStack(.vertical, spacing: 4)
  private let headline = NativeLabel()
  private let detail = NativeLabel("", secondary: true)
  private let reasonSection = NativeStack(.vertical, spacing: 4)
  private let reasonCaption = NativeLabel(String(localized: "The server said:"), secondary: true)
  private let reasonText = NativeSelectableText()
  private let reasonCard: NativeCardView
  private let retryRow = NativeStack(.horizontal, alignment: .center)
  private let retryButton = NativeButton(
    String(localized: "Retry"), symbol: "arrow.clockwise", role: .standard, id: "auth.retry")

  init(frame: CGRect) {
    reasonCard = NativeCardView(
      cornerRadius: 6, borderWidth: 0, insets: ContentInsets(8), content: reasonText)
    super.init(cornerRadius: AuthMetrics.radius, borderWidth: 0.5, insets: ContentInsets(12))
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      reasonCard.fillColor = .textBackgroundColor
      retryButton.controlSize = .small
    #else
      reasonCard.fillColor = .systemBackground
      var style = UIButton.Configuration.gray()
      style.title = String(localized: "Retry")
      style.image = UIImage(systemName: "arrow.clockwise")
      style.imagePadding = 6
      style.buttonSize = .small
      retryButton.configuration = style
    #endif
    textColumn.append(headline)
    textColumn.append(detail)
    headerRow.append(icon, fixed: 18)
    headerRow.append(textColumn, share: 1)
    reasonSection.append(reasonCaption)
    reasonSection.append(reasonCard)
    retryRow.appendSpace(1)
    retryRow.append(retryButton)
    stack.append(headerRow)
    stack.append(reasonSection)
    stack.append(retryRow)
    content = stack
  }

  func show(
    _ value: AuthBanner, title override: String?, retry action: (@MainActor () -> Void)?,
    host: AuthView
  ) {
    let context = host.context
    let rtl = context.rtl
    let alignment: NSTextAlignment = rtl ? .right : .left
    for view in [self, stack, headerRow, textColumn, reasonSection, reasonCard, retryRow]
      as [NativeView]
    {
      view.applyDirection(rtl)
    }
    headline.align(alignment)
    detail.align(alignment)
    reasonCaption.align(alignment)
    reasonText.alignment = alignment
    detail.font = host.authFont(.callout)
    reasonCaption.font = host.authFont(.caption1)
    reasonText.font = .monospacedSystemFont(
      ofSize: host.authFont(.callout).pointSize, weight: .regular)
    retryButton.isEnabled = context.isEnabled
    retryButton.onPress = action

    switch value {
    case .notice(let text):
      fillColor = nil
      borderColor = nil
      icon.show(symbol: "info.circle.fill", pointSize: 16)
      headline.font = host.authFont(.callout)
      headline.value = ServerText.escaped(text)
      detail.isHidden = true
      reasonSection.isHidden = true
      retryRow.isHidden = true
      identify("auth.notice")
      #if os(macOS)
        setAccessibilityLabel(headline.value)
        setAccessibilityChildren([])
      #endif
    case .error(let error):
      fillColor = NativeColor.systemRed.withAlphaComponent(0.08)
      borderColor = NativeColor.systemRed.withAlphaComponent(0.25)
      icon.show(symbol: error.symbol, pointSize: 16, tintColor: .systemRed)
      headline.font = host.authFont(.callout, weight: .semibold)
      headline.value = override ?? error.title
      let detailText = error.detail.map { ServerText.escaped($0) } ?? ""
      detail.value = detailText
      detail.isHidden = detailText.isEmpty
      let reason = error.refusalReason.map { ServerText.escaped($0) } ?? ""
      reasonText.text = reason
      reasonText.setAccessibility(
        "auth.server-reason", label: reason.isEmpty ? nil : "The server said: \(reason)")
      reasonSection.isHidden = reason.isEmpty
      retryRow.isHidden = !error.isRetryable || action == nil
      identify("auth.error")
      #if os(macOS)
        setAccessibilityLabel(nil)
        var children: [NSView] = [headline]
        if !detail.isHidden { children.append(detail) }
        if !reasonSection.isHidden { children.append(contentsOf: [reasonCaption, reasonText.textField]) }
        if !retryRow.isHidden { children.append(retryButton) }
        setAccessibilityChildren(children)
      #endif
    }
    invalidateMeasurement()
  }
}

private extension SignInError {
  var symbol: String {
    switch category {
    case .transport: "wifi.exclamationmark"
    case .invalidUrl: "link.badge.plus"
    case .httpStatus, .decode, .auth, .oidc, .secureStore, .other:
      failure == .transport ? "wifi.exclamationmark" : "exclamationmark.triangle.fill"
    }
  }
}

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
    let card = view.row(
      "connection", make: { ConnectingCard(frame: .zero) },
      height: { $0.contentSizeThatFits(width: $1).height })
    card.update(title: title, host: host, cancel: actions.cancel, hostView: view)
    #if os(iOS)
      view.cancelKey = actions.cancel
    #endif
  }
}

/// Shared discovery and account-confirmation card preserving focus and spinner across transitions.
final class ConnectingCard: NativeLayoutView {
  #if os(macOS)
    private let progress = NSProgressIndicator()
  #else
    private let progress = UIActivityIndicatorView(style: .large)
  #endif
  private let heading = NativeLabel()
  private let hostname = NativeLabel("", secondary: true)
  private let cancelButton = NativeButton(
    String(localized: "Cancel"), role: .cancel, id: "auth.cancel")
  private var stacked = false
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("auth.connecting")
    heading.isHeading = true
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      progress.style = .spinning
      progress.controlSize = .large
      progress.isIndeterminate = true
    #else
      progress.hidesWhenStopped = false
      progress.isAccessibilityElement = true
    #endif
    for child in [progress, heading, hostname, cancelButton] as [NativeView] { addSubview(child) }
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      #if os(macOS)
        if attached { self.progress.startAnimation(nil) } else { self.progress.stopAnimation(nil) }
      #else
        if attached { self.progress.startAnimating() } else { self.progress.stopAnimating() }
      #endif
    }
  }

  func update(
    title: String, host: String, cancel: @escaping @MainActor () -> Void, hostView: AuthView
  ) {
    let context = hostView.context
    rtl = context.rtl
    stacked = context.compact
    applyDirection(rtl)
    heading.font = hostView.authFont(.title2, weight: .semibold)
    heading.value = title
    heading.align(rtl ? .right : .left)
    hostname.font = hostView.authFont(.callout)
    hostname.value = host
    hostname.align(rtl ? .right : .left)
    #if os(macOS)
      progress.setAccessibilityLabel(title)
    #else
      progress.accessibilityLabel = title
    #endif
    let label = String(localized: "Cancel", locale: context.locale)
    cancelButton.configureAuth(
      AuthButton(title: label, kind: .cancel, identifier: "auth.cancel", action: cancel),
      context: context)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? AuthMetrics.cardWidth
    let height =
      36 + 10 + heading.height(for: width) + 10 + hostname.height(for: width)
      + AuthMetrics.sectionSpacing + cancelButton.authSize(at: width).height
    return CGSize(width: width, height: height)
  }

  override func arrange(in rect: CGRect) {
    let width = rect.width
    let indicator = progress.intrinsicContentSize
    progress.place(
      x: rtl ? width - indicator.width : 0, y: (36 - indicator.height) / 2,
      width: indicator.width, height: indicator.height)
    let headingHeight = heading.height(for: width)
    heading.place(x: 0, y: 46, width: width, height: headingHeight)
    let hostHeight = hostname.height(for: width)
    hostname.place(x: 0, y: heading.frame.maxY + 10, width: width, height: hostHeight)
    let buttonSize = cancelButton.authSize(at: width)
    let buttonWidth = stacked ? width : min(width, buttonSize.width)
    cancelButton.place(
      x: rtl ? 0 : width - buttonWidth, y: hostname.frame.maxY + AuthMetrics.sectionSpacing,
      width: buttonWidth, height: buttonSize.height)
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if cancelButton.isEnabled, event.charactersIgnoringModifiers == ".",
        event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
      {
        cancelButton.performPress()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #endif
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

private extension AuthActions {
  func cancelButton(_ title: String = "Cancel") -> AuthButton {
    AuthButton(title: title, kind: .cancel, identifier: "auth.cancel", action: cancel)
  }
}
