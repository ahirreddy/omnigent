#if os(macOS)
  import AppKit
#endif

/// Creates an account on an accounts server: the first administrator of a new server (the web's
/// Setup page) or an invited user (its Register page, with the invite link pasted here).
///
/// Usernames are lowercased as typed, as the server stores them. The passwords are cleared once
/// submitted and when the form goes away, and never logged.
public struct CreateAccountView: AuthContent {
  static let usernameHint =
    "Lowercase letters, digits, dots, hyphens and underscores, or an email address."
  static let invalidInviteMessage = "That isn\u{2019}t an invite link."

  private let server: ServerIdentity
  private let form: AccountForm
  private let banner: AuthBanner?
  private let isSubmitting: Bool
  private let actions: AuthActions

  private let initialInvite: String

  /// Creates the form.
  /// - Parameters:
  ///   - server: The server to create the account on.
  ///   - form: ``AccountForm/createAdmin`` or ``AccountForm/register``.
  ///   - banner: The last failure.
  ///   - isSubmitting: Whether the account is being created.
  ///   - inviteLink: The invite link that opened the app, prefilled.
  ///   - actions: The store's actions.
  public init(
    server: ServerIdentity, form: AccountForm, banner: AuthBanner?, isSubmitting: Bool,
    inviteLink: String? = nil, actions: AuthActions
  ) {
    self.server = server
    self.form = form
    self.banner = banner
    self.isSubmitting = isSubmitting
    self.actions = actions
    initialInvite = inviteLink ?? ""
  }

  /// Displays registration or first-administrator setup, preserving drafts for this server.
  public func render(in view: AuthView) {
    let invited = form == .register
    view.heading(
      invited ? "Join your team" : "Create the admin account",
      icon: invited ? "person.badge.plus" : "person.badge.shield.checkmark",
      subtitle: invited
        ? "Paste the invite link you were sent, then choose your username and password."
        : "This server has no administrator yet. Choose the username and password for its admin; you can invite others once you\u{2019}re in."
    )
    view.serverSummary(server)
    if let banner {
      AuthBannerView(banner, title: "Couldn\u{2019}t create the account", retry: actions.retry)
        .render(in: view)
    }
    #if os(macOS)
      let fields = view.row(
        "create", make: { MacCreateAccountForm.Form(invited: invited) },
        height: { $0.layoutFields(width: $1, place: false) })
      fields.sizeChanged = { [weak view] in view?.resize() }
      fields.update(
        .init(
          serverURL: server.baseUrl, invited: invited, initialInvite: initialInvite,
          isSubmitting: isSubmitting, actions: actions),
        enabled: view.context.isEnabled, compact: view.context.compact,
        direction: view.context.rtl ? .rightToLeft : .leftToRight)
    #else
      view.credentials(
        server: server.baseUrl, form: form, invite: initialInvite, submitting: isSubmitting,
        actions: actions)
    #endif
  }
}
