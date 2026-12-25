public import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Complete sign-in and connection flow rendering the screen for one ``AuthViewState``.
public struct AuthFlowView: AuthContent {
  private let state: AuthViewState
  private let actions: AuthActions
  private let validator: ServerURLValidator
  private let presentation: AuthPresentation
  /// Creates the sign-in flow for `state`.
  public init(
    state: AuthViewState, actions: AuthActions, validator: ServerURLValidator,
    presentation: AuthPresentation = .window
  ) {
    (self.state, self.actions, self.validator, self.presentation) = (
      state, actions, validator, presentation
    )
  }
  /// Displays the current connection state in a window or sheet.
  public func render(in view: AuthView) {
    view.presentation = presentation
    screenContent(state.screen).render(in: view)
  }
  private func screenContent(_ screen: AuthScreen) -> any AuthContent {
    switch screen {
    case .serverPicker(let banner):
      OnboardingFlowView(
        directory: state.directory, prefill: state.prefillServerUrl, banner: banner,
        localSetup: state.localSetup, validator: validator, actions: actions)
    case .discovering(let serverUrl):
      ConnectingView(title: "Connecting\u{2026}", serverUrl: serverUrl, actions: actions)
    case .connecting(let server):
      ConnectingView(
        title: "Confirming your account\u{2026}", serverUrl: server.baseUrl, actions: actions)
    case .password(let server, let banner, let isSubmitting):
      PasswordSignInView(
        server: server, banner: banner, isSubmitting: isSubmitting, actions: actions)
    case .createAccount(let server, let form, let banner, let isSubmitting):
      CreateAccountView(
        server: server, form: form, banner: banner, isSubmitting: isSubmitting,
        inviteLink: state.inviteLink, actions: actions)
    case .signedIn(let account): SignedInView(account: account, actions: actions)
    default: browserOrFallbackScreen(screen)
    }
  }
  private func browserOrFallbackScreen(_ screen: AuthScreen) -> any AuthContent {
    switch screen {
    case .browserSignIn(let server, let option, let alternatives, let banner):
      BrowserSignInView(
        server: server, option: option, alternatives: alternatives, banner: banner,
        actions: actions)
    case .reauthenticate(let server, let cause, let option):
      ReauthPromptView(server: server, cause: cause, option: option, actions: actions)
    case .workspaceSignIn(let server, let workspaceHost, let banner, let isSigningIn):
      WorkspaceSignInView(
        server: server, workspaceHost: workspaceHost, banner: banner, isSigningIn: isSigningIn,
        actions: actions)
    case .signingIn(let server, let option):
      SigningInView(server: server, option: option, actions: actions)
    case .awaitingBrowserApproval(let server, let approval):
      BrowserApprovalView(server: server, approval: approval, actions: actions)
    case .unsupported(let server, let mode):
      UnsupportedModeView(server: server, mode: mode, actions: actions)
    default: ConnectingView(title: "Connecting\u{2026}", serverUrl: "", actions: actions)
    }
  }
}

/// Notice or retryable error banner rendered above a sign-in form.
public struct AuthBannerView: AuthContent {
  private let banner: AuthBanner
  private let title: String?
  private let retry: (@MainActor () -> Void)?
  /// Creates a banner with an optional title override and retry handler.
  public init(_ banner: AuthBanner, title: String? = nil, retry: (@MainActor () -> Void)? = nil) {
    (self.banner, self.title, self.retry) = (banner, title, retry)
  }
  /// Displays this notice or error and its available recovery action.
  public func render(in view: AuthView) { add(to: view) }
  func add(to view: AuthView, key: String = "banner") {
    view.row(key) { AuthBannerCard(frame: .zero) }
      .show(banner, title: title, retry: retry, host: view)
  }
}

private final class AuthBannerCard: NativeCardView {
  private let icon = NativeIcon(pointSize: 16)
  private let headline = NativeLabel()
  private let detail = NativeLabel("", secondary: true)
  private let reasonSection: NativeStack
  private let reasonCaption = NativeLabel(String(localized: "The server said:"), secondary: true)
  private let reasonText = NativeSelectableText()
  private let retryRow = NativeStack(.horizontal, alignment: .center)
  private let retryButton = NativeButton(
    String(localized: "Retry"), symbol: "arrow.clockwise", role: .standard, id: "auth.retry")
  init(frame: CGRect) {
    let reasonCard = NativeCardView(
      cornerRadius: 6, borderWidth: 0, insets: ContentInsets(8), content: reasonText)
    reasonCard.fillColor = AuthMetrics.fieldBackground
    reasonSection = NativeStack(.vertical, spacing: 4, views: [reasonCaption, reasonCard])
    let headerRow = NativeStack(.horizontal, spacing: 8, alignment: .start)
    headerRow.append(icon, fixed: 18)
    headerRow.append(NativeStack(.vertical, spacing: 4, views: [headline, detail]), share: 1)
    retryRow.appendSpace(1)
    retryRow.append(retryButton)
    super.init(insets: ContentInsets(12))
    configureAccessibility(role: .group, isElement: true)
    #if os(macOS)
      retryButton.controlSize = .small
    #else
      retryButton.configuration = .authGray(
        title: String(localized: "Retry"), symbol: "arrow.clockwise", size: .small)
    #endif
    content = NativeStack(.vertical, spacing: 8, views: [headerRow, reasonSection, retryRow])
  }
  func show(
    _ value: AuthBanner, title override: String?, retry action: (@MainActor () -> Void)?,
    host: AuthView
  ) {
    let context = host.context
    applyDirection(context.rtl)
    for label in [headline, detail, reasonCaption] { label.align(rtl: context.rtl) }
    reasonText.alignment = context.textAlignment
    (detail.font, reasonCaption.font) = (host.authFont(.callout), host.authFont(.caption1))
    reasonText.font = .monospaced(size: host.authFont(.callout).pointSize)
    (retryButton.isEnabled, retryButton.onPress) = (context.isEnabled, action)
    switch value {
    case .notice(let text):
      (fillColor, borderColor) = (nil, nil)
      icon.show(symbol: "info.circle.fill", pointSize: 16)
      (headline.font, headline.value) = (host.authFont(.callout), ServerText.escaped(text))
      for section in [detail, reasonSection, retryRow] as [NativeView] { section.isHidden = true }
      identify("auth.notice")
      #if os(macOS)
        setAccessibilityLabel(headline.value)
        setAccessibilityChildren([])
      #endif
    case .error(let error):
      (fillColor, borderColor) = (
        NativeColor.systemRed.withAlphaComponent(0.08),
        NativeColor.systemRed.withAlphaComponent(0.25)
      )
      let symbol =
        error.category == .invalidUrl
        ? "link.badge.plus"
        : (error.category == .transport || error.failure == .transport
          ? "wifi.exclamationmark" : "exclamationmark.triangle.fill")
      icon.show(symbol: symbol, pointSize: 16, tintColor: .systemRed)
      (headline.font, headline.value) = (
        host.authFont(.callout, weight: .semibold), override ?? error.title
      )
      let detailText = error.detail.map { ServerText.escaped($0) } ?? ""
      (detail.value, detail.isHidden) = (detailText, detailText.isEmpty)
      let reason = error.refusalReason.map { ServerText.escaped($0) } ?? ""
      reasonText.text = reason
      reasonText.setAccessibility(
        "auth.server-reason", label: reason.isEmpty ? nil : "The server said: \(reason)")
      (reasonSection.isHidden, retryRow.isHidden) = (
        reason.isEmpty, !error.isRetryable || action == nil
      )
      identify("auth.error")
      #if os(macOS)
        let children: [NativeView] =
          [headline] + (detail.isHidden ? [] : [detail])
          + (reasonSection.isHidden ? [] : [reasonCaption, reasonText.textField])
          + (retryRow.isHidden ? [] : [retryButton])
        setAccessibilityLabel(nil)
        setAccessibilityChildren(children)
      #endif
    }
    invalidateMeasurement()
  }
}

/// Start of an OIDC browser sign-in offering primary and alternative browser options.
public struct BrowserSignInView: AuthContent {
  private let server: ServerIdentity
  private let option: SignInOption
  private let alternatives: [SignInOption]
  private let banner: AuthBanner?
  private let actions: AuthActions
  /// Creates the OIDC browser sign-in screen.
  public init(
    server: ServerIdentity, option: SignInOption, alternatives: [SignInOption],
    banner: AuthBanner?, actions: AuthActions
  ) {
    (self.server, self.option, self.alternatives, self.banner, self.actions) = (
      server, option, alternatives, banner, actions
    )
  }
  /// Displays the browser sign-in options and optional banner.
  public func render(in view: AuthView) {
    let subtitle =
      option == .browserTicket
      ? "A sign-in page opens in your browser. Approve the request there, then come back."
      : "You\u{2019}ll continue in your browser, where your saved passwords and passkeys work."
    view.serverHeader(
      "Sign in", icon: "person.crop.circle.badge.checkmark", subtitle: subtitle,
      server: server, banner: banner, retry: actions.retry)
    for (index, alternative) in alternatives.enumerated() {
      view.buttons(
        [
          AuthButton(
            alternative.actionTitle, role: .link, icon: "link", id: "auth.alternative-sign-in"
          ) { actions.startBrowserSignIn(alternative) }
        ], key: "alternative-\(index)", fill: true)
    }
    view.confirm(
      cancel: .cancel("Use Another Server", action: actions.cancel), primary: option.actionTitle,
      id: "auth.browser-sign-in"
    ) { actions.startBrowserSignIn(option) }
  }
}

/// Progress screen shown while a browser sign-in or credential renewal is running.
public struct SigningInView: AuthContent {
  private let server: ServerIdentity
  private let option: SignInOption?
  private let actions: AuthActions
  /// Creates the signing-in progress view.
  public init(server: ServerIdentity, option: SignInOption?, actions: AuthActions) {
    (self.server, self.option, self.actions) = (server, option, actions)
  }
  /// Displays the signing-in progress heading, server summary, and cancel action.
  public func render(in view: AuthView) {
    let subtitle =
      option?.usesBrowser == true
      ? "Finish signing in to \(server.displayName) in the browser window."
      : "Signing in to \(server.displayName)."
    view.serverHeader(
      "Signing in\u{2026}", icon: "person.crop.circle", subtitle: subtitle, progress: true,
      id: "auth.signing-in", server: server)
    view.buttons([.cancel(action: actions.cancel)])
  }
}

/// Browser-ticket sign-in screen showing the verification code and browser launch action.
public struct BrowserApprovalView: AuthContent {
  private let server: ServerIdentity
  private let approval: BrowserApproval
  private let actions: AuthActions
  /// Creates the browser-ticket approval screen.
  public init(server: ServerIdentity, approval: BrowserApproval, actions: AuthActions) {
    (self.server, self.approval, self.actions) = (server, approval, actions)
  }
  /// Displays the verification code, expiration notice, and Open Sign-In Page action.
  public func render(in view: AuthView) {
    view.serverHeader(
      "Approve in your browser", icon: "checkmark.shield",
      subtitle:
        "Approve the sign-in request on the page that opened. This window continues on its own.",
      server: server)
    if let code = approval.userCode, !code.isEmpty {
      view.label(
        "code-prompt", "Confirm the page shows this code", style: .caption1, secondary: true)
      let escaped = ServerText.escaped(code, limit: 32)
      view.selectable(
        "auth.user-code", escaped,
        font: .monospaced(size: view.authFont(.title1).pointSize, weight: .semibold),
        label: "Code \(escaped.map(String.init).joined(separator: " "))")
    }
    let time = approval.expiresAt.formatted(.dateTime.hour().minute().locale(view.context.locale))
    view.waiting("Waiting for approval\u{2026} The request expires at \(time).")
    let (openURL, url) = (view.options.openURL, URL(string: approval.loginUrl))
    view.confirm(
      cancel: .cancel(action: actions.cancel), primary: "Open Sign-In Page", id: "auth.open-login",
      enabled: url != nil
    ) { if let url { openURL(url) } }
  }
}

/// Prompt asking the user to sign in again when a saved session stops working.
public struct ReauthPromptView: AuthContent {
  private let server: ServerIdentity
  private let cause: ReauthCause
  private let option: SignInOption
  private let actions: AuthActions
  /// Creates the reauthentication prompt.
  public init(
    server: ServerIdentity, cause: ReauthCause, option: SignInOption, actions: AuthActions
  ) { (self.server, self.cause, self.option, self.actions) = (server, cause, option, actions) }
  /// Displays why reauthentication is needed and lets the user sign in or defer.
  public func render(in view: AuthView) {
    view.serverHeader(
      "Sign in again?", icon: cause.systemImage, subtitle: cause.explanation, id: "auth.reauth",
      server: server)
    view.confirm(
      cancel: .cancel("Not Now", action: actions.cancel), primary: "Sign In",
      id: "auth.reauth-sign-in"
    ) { actions.startBrowserSignIn(option) }
  }
}

/// Databricks workspace OAuth sign-in screen.
public struct WorkspaceSignInView: AuthContent {
  private let server: ServerIdentity
  private let workspaceHost: String
  private let banner: AuthBanner?
  private let isSigningIn: Bool
  private let actions: AuthActions
  /// Creates the workspace sign-in screen.
  public init(
    server: ServerIdentity, workspaceHost: String, banner: AuthBanner?, isSigningIn: Bool,
    actions: AuthActions
  ) {
    (self.server, self.workspaceHost, self.banner, self.isSigningIn, self.actions) = (
      server, workspaceHost, banner, isSigningIn, actions
    )
  }
  /// Displays the workspace sign-in prompt or in-flight status.
  public func render(in view: AuthView) {
    let host = ServerText.escaped(workspaceHost, limit: 120)
    let subtitle =
      isSigningIn
      ? "Finish signing in to \(host) in the browser window."
      : "This server runs in the Databricks workspace \(host). Sign in with your workspace account."
    view.serverHeader(
      isSigningIn ? "Waiting for Databricks\u{2026}" : "Sign in with Databricks",
      icon: "building.columns", subtitle: subtitle, progress: isSigningIn, server: server,
      banner: banner, retry: actions.retry)
    if isSigningIn {
      view.buttons([.cancel(action: actions.cancel)])
    } else {
      let option = SignInOption.databricksWorkspace(workspaceHost: workspaceHost)
      view.confirm(
        cancel: .cancel("Use Another Server", action: actions.cancel), primary: option.actionTitle,
        id: "auth.workspace-sign-in"
      ) { actions.startBrowserSignIn(option) }
    }
  }
}

/// Discovery or identity confirmation in progress, with Cancel.
public struct ConnectingView: AuthContent {
  private let title: String
  private let serverUrl: String
  private let actions: AuthActions
  /// Creates the connecting progress screen.
  public init(title: String, serverUrl: String, actions: AuthActions) {
    (self.title, self.serverUrl, self.actions) = (title, serverUrl, actions)
  }
  /// Displays the connecting spinner, heading, host subtitle, and cancel action.
  public func render(in view: AuthView) {
    view.heading(
      title, icon: "server.rack", subtitle: ServerIdentity.hostLabel(serverUrl), progress: true,
      identifier: "auth.connecting")
    view.buttons([
      .cancel(String(localized: "Cancel", locale: view.context.locale), action: actions.cancel)
    ])
  }
}

/// Fallback screen for servers whose sign-in mode requires a browser.
public struct UnsupportedModeView: AuthContent {
  private let server: ServerIdentity
  private let mode: SignInMode
  private let actions: AuthActions
  /// Creates the unsupported sign-in mode explanation view.
  public init(server: ServerIdentity, mode: SignInMode, actions: AuthActions) {
    (self.server, self.mode, self.actions) = (server, mode, actions)
  }
  /// Displays why native sign-in is unavailable and offers opening the server in a browser.
  public func render(in view: AuthView) {
    view.serverHeader(
      "Open this server in your browser", icon: "lock.trianglebadge.exclamationmark",
      subtitle: explanation, id: "auth.unsupported", server: server)
    var buttons: [AuthButton] = [.cancel("Use Another Server", action: actions.cancel)]
    if let url = server.webURL {
      let openURL = view.options.openURL
      buttons.append(
        AuthButton("Open in Browser", role: .primary, id: "auth.open-in-browser") { openURL(url) })
    }
    view.buttons(buttons)
  }
  var explanation: String {
    let name = server.displayName
    switch mode {
    case .proxy:
      return "\(name) gets your identity from a proxy in front of it, which this app "
        + "can\u{2019}t sign in through yet."
    case .unsupported(let raw):
      return "\(name) uses the sign-in mode \u{201C}\(ServerText.escaped(raw, limit: 40))\u{201D},"
        + " which this version of the app doesn\u{2019}t support. Update the app, or use the"
        + " server in your browser."
    case .accounts, .oidc, .localSingleUser:
      return "This app can\u{2019}t offer a sign-in method that \(name) accepts."
    }
  }
}

/// Signed-in account control rendered as a compact chip or sidebar footer row with a menu.
public struct AccountChip: AuthContent {
  /// Visual presentation style for the account control.
  public enum Style: Sendable { case chip, sidebarFooter }
  private let account: SignedInAccount
  private let style: Style
  private let signOut: (@MainActor () -> Void)?
  /// Creates a chip wired to `actions.signOut`.
  public init(account: SignedInAccount, actions: AuthActions) {
    self.init(account: account, style: .chip, signOut: actions.signOut)
  }
  /// Creates an account control with an explicit style and optional sign-out handler.
  public init(account: SignedInAccount, style: Style, signOut: (@MainActor () -> Void)?) {
    (self.account, self.style, self.signOut) = (account, style, signOut)
  }
  /// Presents the account menu at its natural width or across the sidebar footer.
  public func render(in view: AuthView) {
    let button = add(to: view)
    if style == .chip { view.preferredWidth = button.chipWidth }
  }
  @discardableResult
  fileprivate func add(to view: AuthView) -> AccountMenu {
    let button = view.row("account") { AccountMenu(frame: .zero) }
    button.show(account, chip: style == .chip, signOut: signOut, host: view)
    return button
  }
}

private final class AccountMenu: NativeLayoutView {
  private let surface = NativeCardView(cornerRadius: 8, borderWidth: 0)
  private let avatar = NativeLayoutView(frame: .zero)
  private let initial = NativeLabel("", lines: 1)
  private let name = NativeLabel("", lines: 1)
  private let server = NativeLabel("", secondary: true, lines: 1)
  private let chevron = NativeIcon(symbol: "chevron.up.chevron.down")
  private let menuButton = NativeMenuButton()
  private var hoverTracker: NativeHoverTracker?
  private var hovered = false
  private var chip = false
  private var layout: AuthLayout?
  private var account: SignedInAccount?
  private var signOut: (@MainActor () -> Void)?
  private var rtl: Bool { layout?.rtl ?? false }
  private var avatarSize: CGFloat { max(22, ceil(initial.font?.lineHeight ?? 14) + 2) }
  var chipWidth: CGFloat { ceil(max(name.lineWidth, server.lineWidth)) + avatarSize + 54 }
  var rowHeight: CGFloat {
    let textHeight = ceil((name.font?.lineHeight ?? 16) + (server.font?.lineHeight ?? 14))
    return max(AuthMetrics.minControlHeight, max(22, textHeight) + 12)
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    initial.textColor = .white
    initial.align(.center)
    (name.lineBreakMode, server.lineBreakMode) = (.byTruncatingTail, .byTruncatingMiddle)
    avatar.addSubview(initial)
    #if os(macOS)
      (menuButton.isBordered, menuButton.imagePosition) = (false, .noImage)
      (menuButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      menuButton.item(at: 0)?.title = ""
      menuButton.item(at: 0)?.image = nil
    #else
      menuButton.isPointerInteractionEnabled = true
    #endif
    menuButton.items = { [weak self] in self?.buildMenuItems() ?? [] }
    for decorative in [avatar, initial, name, server, chevron] as [NativeView] {
      decorative.hideFromAccessibility()
    }
    surface.addSubviews([avatar, name, server, chevron, menuButton])
    addSubview(surface)
    hoverTracker = surface.onHover { [weak self] inside in
      guard let self, hovered != inside else { return }
      hovered = inside
      applySurface()
    }
  }
  func show(
    _ value: SignedInAccount, chip: Bool, signOut: (@MainActor () -> Void)?, host: AuthView
  ) {
    let context = host.context
    (self.chip, self.signOut, account, layout) = (chip, signOut, value, context)
    menuButton.isEnabled = context.isEnabled
    chevron.setOpacity(context.isEnabled ? 1 : 0.5)
    let detailFont = host.authFont(.caption1)
    (name.font, server.font) = (host.authFont(.callout, weight: .medium), detailFont)
    initial.font = .systemFont(ofSize: detailFont.pointSize, weight: .semibold)
    chevron.show(symbol: "chevron.up.chevron.down", pointSize: detailFont.pointSize)
    let avatarChar =
      value.userLabel.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? "?"
    (initial.value, name.value, server.value) = (
      avatarChar, value.userLabel, value.server.displayName
    )
    name.align(rtl: context.rtl)
    server.align(rtl: context.rtl)
    applyDirection(context.rtl)
    let summary = "\(value.userLabel) on \(value.server.displayName)"
    let help =
      value.canSignOut && signOut != nil
      ? String(localized: "Shows the account menu with Sign Out", locale: context.locale) : nil
    menuButton.configureAccessibility(
      id: "auth.account-chip",
      label: String(localized: "Account: \(summary)", locale: context.locale), help: help)
    menuButton.setToolTip(summary)
    applySurface()
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? AuthMetrics.cardWidth, height: rowHeight)
  }
  override func arrange(in rect: CGRect) {
    let width = chip ? min(rect.width, chipWidth) : rect.width
    surface.placeLeading(in: rect, inset: 0, width: width, height: rect.height, top: 0, rtl: rtl)
    let (bounds, side) = (surface.bounds, avatarSize)
    avatar.setSurface(
      background: layout?.accent ?? .controlAccent, cornerRadius: side / 2, continuous: false)
    avatar.placeLeading(in: bounds, inset: 8, width: side, height: side, rtl: rtl)
    let initialHeight = ceil(initial.font?.lineHeight ?? 14)
    initial.place(x: 0, y: floor((side - initialHeight) / 2), width: side, height: initialHeight)
    chevron.placeTrailing(in: bounds, inset: 8, width: 16, height: 16, rtl: rtl)
    let (textInset, textWidth) = (side + 16, max(0, bounds.width - side - 48))
    let (nameHeight, serverHeight) = (
      ceil(name.font?.lineHeight ?? 16), ceil(server.font?.lineHeight ?? 14)
    )
    let top = floor((bounds.height - (nameHeight + serverHeight)) / 2)
    name.placeLeading(
      in: bounds, inset: textInset, width: textWidth, height: nameHeight, top: top, rtl: rtl)
    server.placeLeading(
      in: bounds, inset: textInset, width: textWidth, height: serverHeight, top: top + nameHeight,
      rtl: rtl)
    menuButton.place(in: bounds)
  }
  private func applySurface() {
    (surface.cornerRadius, surface.borderWidth) = (chip ? rowHeight / 2 : 8, chip ? 0.5 : 0)
    surface.fillColor = chip ? .surfaceFill : (hovered ? .quaternaryFill : .clear)
    surface.borderColor = chip ? .separator : .clear
  }
  private func buildMenuItems() -> [NativeMenuItem] {
    guard let captured = account else { return [] }
    var titles = ["Signed in as \(captured.userLabel)", captured.server.displayName]
    if captured.server.hostLabel != captured.server.displayName {
      titles.append(captured.server.hostLabel)
    }
    var items = titles.map { NativeMenuItem(title: $0, isEnabled: false) {} }
    if captured.canSignOut, let action = signOut {
      items.append(
        NativeMenuItem(
          title: String(localized: "Sign Out", locale: layout?.locale ?? .current),
          symbol: "rectangle.portrait.and.arrow.right", identifier: "auth.sign-out",
          isDestructive: true, separatorBefore: true
        ) { [weak self] in
          if let self, menuButton.isEnabled, account == captured, captured.canSignOut { action() }
        })
    }
    return items
  }
}

/// The connected state inside the sign-in flow: confirms who is signed in where.
public struct SignedInView: AuthContent {
  private let account: SignedInAccount
  private let actions: AuthActions
  /// Creates the signed-in confirmation view.
  public init(account: SignedInAccount, actions: AuthActions) {
    (self.account, self.actions) = (account, actions)
  }
  /// Shows the connected user and any available sign-out action.
  public func render(in view: AuthView) {
    view.heading(
      "Signed in", icon: "checkmark.circle",
      subtitle: "You\u{2019}re connected to \(account.server.displayName).",
      identifier: "auth.signed-in")
    AccountChip(account: account, actions: actions).add(to: view)
    if account.canSignOut {
      view.buttons([AuthButton("Sign Out", id: "auth.sign-out-button", action: actions.signOut)])
    }
  }
}
