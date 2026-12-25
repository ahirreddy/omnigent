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
    (self.server, self.banner, self.isSubmitting, self.actions) = (
      server, banner, isSubmitting, actions
    )
  }
  /// Keeps editors in place while the server reports a submission or a banner.
  public func render(in view: AuthView) {
    view.serverHeader(
      "Sign in", icon: "person.badge.key", subtitle: "Use your account on this server.",
      server: server)
    if server.needsSetup {
      view.banner(
        .notice("This server has no administrator yet. Create the admin account to set it up."),
        key: "setup-notice")
      var buttons = [
        AuthButton(
          "Create Admin Account\u{2026}", icon: "person.badge.shield.checkmark",
          id: "auth.create-admin"
        ) { actions.showAccountForm(.createAdmin) }
      ]
      if let url = server.webURL {
        let open = view.options.openURL
        buttons.append(
          AuthButton("Open Setup in Browser", icon: "safari", id: "auth.open-setup") { open(url) })
      }
      view.buttons(buttons, key: "setup", gap: 8)
    }
    let bannerTitle: String? =
      if case .error(let error) = banner {
        switch error.failure {
        case .signInRequired, .refused: "Couldn\u{2019}t sign in"
        default: nil
        }
      } else { nil }
    view.banner(banner, title: bannerTitle, retry: actions.retry)
    view.credentials(
      server: server.baseUrl, form: .signIn, invite: "", submitting: isSubmitting, actions: actions)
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
    (self.server, self.form, self.banner, self.isSubmitting, self.actions, initialInvite) = (
      server, form, banner, isSubmitting, actions, inviteLink ?? ""
    )
  }
  /// Displays registration or first-administrator setup, preserving drafts for this server.
  public func render(in view: AuthView) {
    let invited = form == .register
    let adminSubtitle =
      "This server has no administrator yet. Choose the username and password for its admin;"
      + " you can invite others once you\u{2019}re in."
    view.serverHeader(
      invited ? "Join your team" : "Create the admin account",
      icon: invited ? "person.badge.plus" : "person.badge.shield.checkmark",
      subtitle: invited
        ? "Paste the invite link you were sent, then choose your username and password."
        : adminSubtitle,
      server: server, banner: banner, bannerTitle: "Couldn\u{2019}t create the account",
      retry: actions.retry)
    view.credentials(
      server: server.baseUrl, form: form, invite: initialInvite, submitting: isSubmitting,
      actions: actions)
  }
}

extension AuthView {
  func textField(
    _ key: String, title: String, content: NativeTextContentType, prompt: String? = nil,
    next: Bool = false, initial: Bool = false, enabled: Bool = true, lowercasesInput: Bool = false
  ) -> NativeTextField {
    label("\(key).title", title, weight: .medium, gap: 12).hideFromAccessibility()
    let (secure, placeholderText) = (
      content == .password || content == .newPassword, prompt ?? title
    )
    let field: NativeTextField = row(
      key, gap: AuthMetrics.fieldSpacing, minHeight: AuthMetrics.minControlHeight
    ) {
      let control = NativeTextField(
        placeholderText, id: key, label: title, isSecure: secure, contentType: content,
        verbatim: true, clearOnDetach: secure, lowercasesInput: lowercasesInput)
      #if os(macOS)
        control.textField.cell?.setAccessibilityIdentifier(key)
      #else
        control.textField.clearButtonMode = .whileEditing
      #endif
      return control
    }
    if field.placeholder != placeholderText { field.placeholder = placeholderText }
    if field.contentType != content { field.contentType = content }
    let editable = enabled && options.isEnabled
    if field.isEnabled != editable { field.isEnabled = editable }
    #if os(iOS)
      let desiredFont = authFont(.body)
      if field.font != desiredFont { field.font = desiredFont }
      field.textField.returnKeyType = next ? .next : .go
      field.began = { [weak self, weak field] in
        if let field { self?.focus(on: field.textField) }
      }
    #endif
    field.attachmentDidChange =
      initial
      ? { [weak field] attached in
        guard attached, let field, field.isEnabled else { return }
        #if os(macOS)
          guard let window = unsafe field.window, window.firstResponder === window else { return }
          window.initialFirstResponder = field.textField
          if window.isKeyWindow { window.makeFirstResponder(field.textField) }
        #else
          Task { @MainActor [weak field] in
            if let field, field.isAttachedToWindow, field.isEnabled { field.focus() }
          }
        #endif
      } : nil
    return field
  }
  private final class CredentialIdentity {
    var server: String?
    var form: AccountForm?
    var inviteDraft = SyncedFieldDraft()
  }
  fileprivate func credentials(
    server: String, form: AccountForm, invite: String, submitting: Bool, actions: AuthActions
  ) {
    let identity = state(CredentialIdentity())
    let reset = identity.server != server || identity.form != form
    (identity.server, identity.form) = (server, form)
    let (invited, signIn) = (form == .register, form == .signIn)
    let inviteField =
      invited
      ? textField(
        "auth.invite-link", title: String(localized: "Invite link"), content: .URL,
        prompt: "https://omnigent.example.com/register?invite=\u{2026}", next: true,
        initial: true, enabled: !submitting)
      : nil
    if let inviteField {
      identity.inviteDraft.sync(invite, in: inviteField, force: reset)
      if !inviteField.value.isEmpty, actions.inviteToken(inviteField.value) == nil {
        fieldMessage("invalid-invite", CreateAccountView.invalidInviteMessage, error: true)
      }
    } else if reset {
      identity.inviteDraft = .init()
    }
    let username = textField(
      signIn ? "auth.username" : "auth.new-username", title: String(localized: "Username"),
      content: .username, next: true, initial: !invited, enabled: !submitting,
      lowercasesInput: AuthMetrics.usesNativeLowercasing && !signIn)
    if !signIn { fieldMessage("username-hint", CreateAccountView.usernameHint, error: false) }
    let password = textField(
      signIn ? "auth.password" : "auth.new-password", title: String(localized: "Password"),
      content: signIn ? .password : .newPassword, next: !signIn, enabled: !submitting)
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
  private func bindFields(
    _ fields: [NativeTextField], escaped: @escaping @MainActor () -> Void,
    onUpdate: @escaping @MainActor () -> Void
  ) {
    let synced = refreshing(onUpdate)
    for field in fields {
      (field.changed, field.ended, field.escaped) = ({ _ in synced() }, synced, escaped)
    }
  }
  private func signInControls(
    username: NativeTextField, password: NativeTextField, submitting: Bool, actions: AuthActions
  ) {
    let clearPassword = refreshing { [weak password] in password?.replace("") }
    let cancel: @MainActor () -> Void = {
      clearPassword()
      actions.cancel()
    }
    let submit: @MainActor () -> Void = { [weak username, weak password] in
      guard let username, let password, username.isEnabled, password.isEnabled,
        !username.hasMarkedText,
        CredentialsInput.canSubmit(
          username: username.value, password: password.value, isSubmitting: submitting)
      else { return }
      let credentials = AccountCredentials(username: username.value, password: password.value)
      clearPassword()
      password.focus()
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
    bindFields([username, password], escaped: cancel) {}
    (username.submitted, password.submitted) = ({ advance(false) }, { advance(true) })
    row("invite-row", minHeight: AuthMetrics.minControlHeight) { InvitePromptRow(frame: .zero) }
      .update(enabled: !submitting, host: self) {
        clearPassword()
        actions.showAccountForm(.register)
      }
    confirm(
      cancel: .cancel(String(localized: "Use Another Server"), action: cancel),
      primary: submitting
        ? String(localized: "Signing In\u{2026}") : String(localized: "Sign In"),
      id: "auth.sign-in", busy: submitting,
      enabled: CredentialsInput.canSubmit(
        username: username.value, password: password.value, isSubmitting: submitting),
      action: submit)
  }
  private func creationControls(
    identity: CredentialIdentity, invite: NativeTextField?, username: NativeTextField,
    password: NativeTextField, confirmation: NativeTextField, submitting: Bool,
    actions: AuthActions
  ) {
    let clearSecrets = refreshing { [weak password, weak confirmation] in
      password?.replace("")
      confirmation?.replace("")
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
    bindFields([invite, username, password, confirmation].compactMap(\.self), escaped: cancel) {
      [weak invite, weak username] in
      if let username { Self.normalizeLowercase(username) }
      if let invite { identity.inviteDraft.flush(into: invite) }
    }
    invite?.submitted = { [weak username] in username?.focus() }
    username.submitted = { [weak password] in password?.focus() }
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
    confirm(
      cancel: .cancel(
        String(localized: "Sign In Instead"), id: "auth.sign-in-instead", action: cancel),
      primary: submitting
        ? String(localized: "Creating\u{2026}") : String(localized: "Create Account"),
      id: "auth.create-account", busy: submitting, enabled: !submitting && valid, action: submit)
  }
  /// Lowercases committed text while preserving UTF-16 caret position across expanding mappings.
  private static func normalizeLowercase(_ field: NativeTextField) {
    let (raw, lower) = (field.value, field.value.lowercased())
    guard raw != lower, !field.hasMarkedText else { return }
    #if os(macOS)
      guard let editor = field.textField.currentEditor() else {
        field.replace(lower)
        return
      }
      let selection = editor.selectedRange
      func offset(_ end: Int) -> Int {
        String(decoding: raw.utf16.prefix(end), as: UTF16.self).lowercased().utf16.count
      }
      let start = offset(selection.location)
      field.replace(
        lower, selection: NSRange(location: start, length: offset(NSMaxRange(selection)) - start))
    #else
      field.replace(lower)
    #endif
  }
}

private final class InvitePromptRow: NativeSlot {
  private let prompt = NativeLabel(String(localized: "Have an invite?"), secondary: true, lines: 1)
  private let link = NativeButton("")
  override init(frame: CGRect) {
    super.init(frame: frame)
    let row = NativeStack(.horizontal, spacing: 4, alignment: .center, views: [prompt, link])
    row.appendSpace(1)
    content = row
  }
  func update(enabled: Bool, host: AuthView, action: @escaping @MainActor () -> Void) {
    let callout = host.authFont(.callout)
    prompt.font = callout
    link.configureAuth(
      AuthButton(
        String(localized: "Create an account"), role: .link, enabled: enabled,
        id: "auth.show-register", action: action),
      context: host.context)
    link.configureAccessibility(role: .link)
    #if os(macOS)
      link.attributedTitle = NSAttributedString(
        string: link.title, attributes: [.foregroundColor: NSColor.linkColor, .font: callout])
    #endif
    applyDirection(host.context.rtl)
    invalidateMeasurement()
  }
}
