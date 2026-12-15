#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The accounts-mode form: username and password.
///
/// The fields carry `textContentType(.username)` and `.password`, so the system offers saved
/// passwords (and, on iOS, the password AutoFill bar). Accounts mode has no WebAuthn endpoint, so
/// passkeys apply only to browser sign-in, where the system sheet shares Safari's passkeys.
///
/// Return in the username field moves to the password; Return in the password field signs in.
/// The password is cleared once submitted and when the form goes away, and never logged.
public struct PasswordSignInView: AuthContent {
  private let server: ServerIdentity
  private let banner: AuthBanner?
  private let isSubmitting: Bool
  private let actions: AuthActions

  /// Creates the form.
  /// - Parameters:
  ///   - server: The server to sign in to.
  ///   - banner: The last failure or a notice.
  ///   - isSubmitting: Whether the sign-in is running.
  ///   - actions: The store's actions.
  public init(
    server: ServerIdentity, banner: AuthBanner?, isSubmitting: Bool, actions: AuthActions
  ) {
    self.server = server
    self.banner = banner
    self.isSubmitting = isSubmitting
    self.actions = actions
  }

  /// Keeps the editors in place while the server reports a submission or a banner.
  public func render(in view: AuthView) {
    view.heading("Sign in", icon: "person.badge.key", subtitle: "Use your account on this server.")
    view.serverSummary(server)
    if server.needsSetup { setupNotice(in: view) }
    if let banner {
      AuthBannerView(banner, title: bannerTitle, retry: actions.retry).render(in: view)
    }
    #if os(macOS)
      let form = view.row(
        "sign-in", make: { MacPasswordForm.Form(frame: .zero) },
        height: { form, _ in form.formHeight })
      form.update(
        MacPasswordForm(serverURL: server.baseUrl, isSubmitting: isSubmitting, actions: actions),
        enabled: view.context.isEnabled, compact: view.context.compact,
        direction: view.context.rtl ? .rightToLeft : .leftToRight)
    #else
      view.credentials(
        server: server.baseUrl, form: .signIn, invite: "", submitting: isSubmitting,
        actions: actions)
    #endif
  }

  private func setupNotice(in view: AuthView) {
    AuthBannerView(
      .notice("This server has no administrator yet. Create the admin account to set it up.")
    )
    .add(to: view, key: "setup-notice")
    var buttons = [
      AuthButton(
        title: "Create Admin Account\u{2026}", icon: "person.badge.shield.checkmark",
        identifier: "auth.create-admin"
      ) { actions.showAccountForm(.createAdmin) }
    ]
    if let url = server.webURL {
      let open = view.options.openURL
      buttons.append(
        AuthButton(title: "Open Setup in Browser", icon: "safari", identifier: "auth.open-setup") {
          open(url)
        })
    }
    view.buttons(buttons, key: "setup", gap: 8)
  }

  private var bannerTitle: String? {
    guard case .error(let error) = banner else { return nil }
    switch error.failure {
    case .signInRequired, .refused: return "Couldn\u{2019}t sign in"
    case .expired, .endedByServer, .transport, .failed, nil: return nil
    }
  }

}
