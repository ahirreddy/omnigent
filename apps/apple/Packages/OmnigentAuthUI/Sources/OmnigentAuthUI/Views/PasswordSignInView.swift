import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Accounts-mode username and password sign-in form with autofill support.
public struct PasswordSignInView: AuthContent {
  private let server: ServerIdentity
  private let banner: AuthBanner?
  private let isSubmitting: Bool
  private let actions: AuthActions

  /// Creates the password sign-in form.
  public init(
    server: ServerIdentity, banner: AuthBanner?, isSubmitting: Bool, actions: AuthActions
  ) {
    self.server = server
    self.banner = banner
    self.isSubmitting = isSubmitting
    self.actions = actions
  }

  /// Keeps editors in place while the server reports a submission or a banner.
  public func render(in view: AuthView) {
    view.heading("Sign in", icon: "person.badge.key", subtitle: "Use your account on this server.")
    view.serverSummary(server)
    if server.needsSetup { setupNotice(in: view) }
    if let banner {
      AuthBannerView(banner, title: bannerTitle, retry: actions.retry).render(in: view)
    }
    view.credentials(
      server: server.baseUrl, form: .signIn, invite: "", submitting: isSubmitting, actions: actions)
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

/// Form for creating the first administrator or registering an invited account.
public struct CreateAccountView: AuthContent {
  fileprivate static let usernameHint =
    "Lowercase letters, digits, dots, hyphens and underscores, or an email address."
  fileprivate static let invalidInviteMessage = "That isn\u{2019}t an invite link."

  private let server: ServerIdentity
  private let form: AccountForm
  private let banner: AuthBanner?
  private let isSubmitting: Bool
  private let actions: AuthActions
  private let initialInvite: String

  /// Creates the account-creation form.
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
    view.credentials(
      server: server.baseUrl, form: form, invite: initialInvite, submitting: isSubmitting,
      actions: actions)
  }
}

extension AuthView {
  /// Installs a labeled single-line text field retained across state refreshes on this screen.
  func textField(
    _ key: String, title: String, content: NativeTextContentType, prompt: String? = nil,
    next: Bool = false, initial: Bool = false, enabled: Bool = true,
    lowercasesInput: Bool = false
  ) -> NativeTextField {
    let caption = label("\(key).title", title, weight: .medium, gap: 12)
    caption.hideFromAccessibility()
    let secure = content == .password || content == .newPassword
    let field: NativeTextField = row(
      key, gap: AuthMetrics.fieldSpacing,
      make: {
        let control = NativeTextField(
          prompt ?? title, id: key, label: title, isSecure: secure, contentType: content,
          verbatim: true, clearOnDetach: secure, lowercasesInput: lowercasesInput)
        control.configureAuthField(key: key)
        return control
      },
      height: { control, width in
        max(AuthMetrics.minControlHeight, ceil(control.preferredSize(in: .init(width: width)).height))
      })
    let placeholderText = prompt ?? title
    if field.placeholder != placeholderText { field.placeholder = placeholderText }
    if field.contentType != content { field.contentType = content }
    let editable = enabled && options.isEnabled
    if field.isEnabled != editable { field.isEnabled = editable }
    field.updateAuthField(next: next, host: self)
    field.attachmentDidChange =
      initial
      ? { [weak field] attached in
        guard attached, let field, field.isEnabled else { return }
        field.focusWhenAttached()
      } : nil
    return field
  }

  private final class CredentialIdentity {
    var server: String?
    var form: AccountForm?
    var initialInvite: String?
    var pendingInvite: String?
  }

  /// Renders either the accounts sign-in form or the create-account form with retained fields.
  fileprivate func credentials(
    server: String, form: AccountForm, invite: String, submitting: Bool, actions: AuthActions
  ) {
    let identity = state(CredentialIdentity())
    let reset = identity.server != server || identity.form != form
    identity.server = server
    identity.form = form
    let invited = form == .register
    let signIn = form == .signIn

    let inviteField =
      invited
      ? textField(
        "auth.invite-link", title: String(localized: "Invite link"), content: .URL,
        prompt: "https://omnigent.example.com/register?invite=\u{2026}", next: true,
        initial: true, enabled: !submitting)
      : nil
    if let inviteField {
      if reset {
        identity.pendingInvite = nil
        identity.initialInvite = invite
        inviteField.replace(invite)
      } else if identity.initialInvite != invite {
        identity.initialInvite = invite
        if inviteField.hasMarkedText {
          identity.pendingInvite = invite
        } else {
          identity.pendingInvite = nil
          inviteField.replace(invite)
        }
      }
      if !inviteField.value.isEmpty, actions.inviteToken(inviteField.value) == nil {
        fieldMessage("invalid-invite", CreateAccountView.invalidInviteMessage, error: true)
      }
    } else if reset {
      identity.pendingInvite = nil
      identity.initialInvite = nil
    }

    let username = textField(
      signIn ? "auth.username" : "auth.new-username",
      title: String(localized: "Username"), content: .username, next: true, initial: !invited,
      enabled: !submitting, lowercasesInput: AuthMetrics.usesNativeLowercasing && !signIn)
    if !signIn {
      fieldMessage("username-hint", CreateAccountView.usernameHint, error: false)
    }
    let password = textField(
      signIn ? "auth.password" : "auth.new-password",
      title: String(localized: "Password"), content: signIn ? .password : .newPassword,
      next: !signIn, enabled: !submitting)
    if reset {
      username.replace("")
      password.replace("")
    }

    if signIn {
      signInControls(
        username: username, password: password, submitting: submitting, actions: actions)
    } else {
      let confirmation = textField(
        "auth.confirm-password", title: String(localized: "Confirm password"),
        content: .newPassword, enabled: !submitting)
      if reset { confirmation.replace("") }
      creationControls(
        identity: identity, invite: inviteField, username: username, password: password,
        confirmation: confirmation, submitting: submitting, actions: actions)
    }
  }

  private func signInControls(
    username: NativeTextField, password: NativeTextField, submitting: Bool, actions: AuthActions
  ) {
    let cancel: @MainActor () -> Void = { [weak password, weak self] in
      password?.replace("")
      self?.refresh()
      actions.cancel()
    }
    let submit: @MainActor () -> Void = { [weak username, weak password, weak self] in
      guard let username, let password, username.isEnabled, password.isEnabled,
        !username.hasMarkedText,
        CredentialsInput.canSubmit(
          username: username.value, password: password.value, isSubmitting: submitting)
      else { return }
      let credentials = AccountCredentials(username: username.value, password: password.value)
      password.replace("")
      password.focus()
      self?.refresh()
      actions.submitCredentials(credentials)
    }
    let advance: (Bool) -> Void = { [weak username, weak password] fromPassword in
      guard let username, let password, username.isEnabled, password.isEnabled else { return }
      switch CredentialsInput.returnStep(
        fromPassword: fromPassword, username: username.value, password: password.value,
        isSubmitting: submitting)
      {
      case .focusUsername: username.focus()
      case .focusPassword: password.focus()
      case .submit: submit()
      case .none: break
      }
    }
    for field in [username, password] {
      field.changed = { [weak self] _ in self?.refresh() }
      field.ended = { [weak self] in self?.refresh() }
      field.escaped = cancel
    }
    username.submitted = { advance(false) }
    password.submitted = { advance(true) }

    let inviteRow = row(
      "invite-row", make: { InvitePromptRow(frame: .zero) },
      height: { $0.contentSizeThatFits(width: $1).height })
    inviteRow.update(enabled: !submitting, host: self) { [weak password, weak self] in
      password?.replace("")
      self?.refresh()
      actions.showAccountForm(.register)
    }

    buttons([
      AuthButton(
        title: String(localized: "Use Another Server"), kind: .cancel, identifier: "auth.cancel",
        action: cancel),
      AuthButton(
        title: submitting ? String(localized: "Signing In\u{2026}") : String(localized: "Sign In"),
        kind: .primary, isBusy: submitting,
        enabled: CredentialsInput.canSubmit(
          username: username.value, password: password.value, isSubmitting: submitting),
        identifier: "auth.sign-in", action: submit),
    ])
  }

  private func creationControls(
    identity: CredentialIdentity, invite: NativeTextField?, username: NativeTextField,
    password: NativeTextField, confirmation: NativeTextField, submitting: Bool,
    actions: AuthActions
  ) {
    let applyPendingInvite: () -> Void = { [weak invite] in
      guard let invite, let pending = identity.pendingInvite, !invite.hasMarkedText else { return }
      identity.pendingInvite = nil
      invite.replace(pending)
    }
    let clearSecrets: @MainActor () -> Void = { [weak password, weak confirmation, weak self] in
      password?.replace("")
      confirmation?.replace("")
      self?.refresh()
    }
    let cancel: @MainActor () -> Void = {
      clearSecrets()
      actions.showAccountForm(.signIn)
    }
    let submit: @MainActor () -> Void = {
      [weak invite, weak username, weak password, weak confirmation] in
      guard !submitting, let username, let password, let confirmation, confirmation.isEnabled,
        invite?.hasMarkedText != true, !username.hasMarkedText,
        let request = AccountFormInput.request(
          username: username.value, password: password.value, confirmation: confirmation.value,
          requiresInvite: invite != nil, invite: invite.flatMap { actions.inviteToken($0.value) })
      else { return }
      clearSecrets()
      actions.createAccount(request)
    }

    let syncInvite: () -> Void = { [weak self] in
      applyPendingInvite()
      self?.refresh()
    }
    let syncUsername: () -> Void = { [weak username, weak self] in
      if let username { Self.normalizeLowercase(username) }
      applyPendingInvite()
      self?.refresh()
    }
    invite?.changed = { _ in syncInvite() }
    invite?.ended = syncInvite
    invite?.submitted = { [weak username] in username?.focus() }
    invite?.escaped = cancel

    username.changed = { _ in syncUsername() }
    username.ended = syncUsername
    username.submitted = { [weak password] in password?.focus() }
    username.escaped = cancel

    for field in [password, confirmation] {
      field.changed = { [weak self] _ in self?.refresh() }
      field.ended = { [weak self] in self?.refresh() }
      field.escaped = cancel
    }
    password.submitted = { [weak confirmation] in confirmation?.focus() }
    confirmation.submitted = submit

    if let problem = AccountFormInput.problem(
      password: password.value, confirmation: confirmation.value)
    {
      fieldMessage("password-problem", problem, error: true)
    }
    let valid = AccountFormInput.canSubmit(
      username: username.value, password: password.value, confirmation: confirmation.value,
      requiresInvite: invite != nil, invite: invite.flatMap { actions.inviteToken($0.value) })
    buttons([
      AuthButton(
        title: String(localized: "Sign In Instead"), kind: .cancel,
        identifier: "auth.sign-in-instead", action: cancel),
      AuthButton(
        title: submitting
          ? String(localized: "Creating\u{2026}") : String(localized: "Create Account"),
        kind: .primary, isBusy: submitting, enabled: !submitting && valid,
        identifier: "auth.create-account", action: submit),
    ])
  }

  /// Lowercases committed text while preserving UTF-16 caret position across expanding mappings.
  private static func normalizeLowercase(_ field: NativeTextField) {
    let raw = field.value
    let lower = raw.lowercased()
    guard raw != lower, !field.hasMarkedText else { return }
    field.replacePreservingLowercasedSelection(lower, raw: raw)
  }
}

private final class InvitePromptRow: NativeLayoutView {
  private let row = NativeStack(.horizontal, spacing: 4, alignment: .center)
  private let prompt = NativeLabel(String(localized: "Have an invite?"), secondary: true, lines: 1)
  private let link = NativeButton(
    String(localized: "Create an account"), role: .link, id: "auth.show-register")

  override init(frame: CGRect) {
    super.init(frame: frame)
    row.append(prompt)
    row.append(link)
    row.appendSpace(1)
    addSubview(row)
  }

  func update(enabled: Bool, host: AuthView, action: @escaping @MainActor () -> Void) {
    let context = host.context
    prompt.font = host.authFont(.callout)
    link.configureAuth(
      AuthButton(
        title: String(localized: "Create an account"), kind: .link, enabled: enabled,
        identifier: "auth.show-register", action: action),
      context: context)
    link.applyInlineLinkFont(host.authFont(.callout))
    applyDirection(context.rtl)
    row.applyDirection(context.rtl)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = row.preferredSize(in: limit)
    return CGSize(
      width: limit.width ?? measured.width,
      height: max(AuthMetrics.minControlHeight, measured.height))
  }
}
