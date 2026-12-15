#if os(iOS)
  import UIKit

  extension AuthView {
    private final class CredentialIdentity {
      var server: String?
      var form: AccountForm?
      var initialInvite: String?
    }

    func credentials(
      server: String, form: AccountForm, invite: String, submitting: Bool,
      actions: AuthActions
    ) {
      let identity = state(CredentialIdentity())
      let reset = identity.server != server || identity.form != form
      identity.server = server
      identity.form = form
      let invited = form == .register
      let signIn = form == .signIn
      let inviteField =
        invited
        ? field(
          "auth.invite-link", title: "Invite link", content: .URL,
          prompt: "https://omnigent.example.com/register?invite=\u{2026}", next: true,
          initial: true, enabled: !submitting) : nil
      if reset || invite != identity.initialInvite {
        inviteField?.text = invite
        identity.initialInvite = invite
      }
      if let inviteField, !inviteField.value.isEmpty, actions.inviteToken(inviteField.value) == nil
      {
        fieldMessage("invalid-invite", CreateAccountView.invalidInviteMessage, error: true)
      }
      let username = field(
        signIn ? "auth.username" : "auth.new-username",
        title: "Username", content: .username, next: true, initial: !invited, enabled: !submitting)
      username.lowersUsername = !signIn
      inviteField?.submit = { [weak username] in username?.becomeFirstResponder() }
      if !signIn { fieldMessage("username-hint", CreateAccountView.usernameHint, error: false) }
      let password = field(
        signIn ? "auth.password" : "auth.new-password",
        title: "Password", content: signIn ? .password : .newPassword, next: !signIn,
        enabled: !submitting)
      if reset {
        username.text = ""
        password.text = ""
      }
      if signIn {
        signInControls(
          username: username, password: password, submitting: submitting, actions: actions)
      } else {
        let confirmation = field(
          "auth.confirm-password", title: "Confirm password", content: .newPassword,
          enabled: !submitting)
        if reset { confirmation.text = "" }
        creationControls(
          username: username, password: password, invite: inviteField,
          confirmation: confirmation, form: Creation(submitting: submitting, actions: actions))
      }
    }

    func fieldMessage(_ key: String, _ text: String, error: Bool) {
      let detail = label(key, text, style: .caption1, secondary: !error, gap: 6)
      detail.identify(key)
      if error { detail.textColor = .systemRed }
    }

    private func signInControls(
      username: MobileAuthField, password: MobileAuthField,
      submitting: Bool, actions: AuthActions
    ) {
      let submit: () -> Void = { [weak username, weak password, weak self] in
        guard let username, let password, username.isEnabled, password.isEnabled,
          CredentialsInput.canSubmit(
            username: username.value, password: password.value,
            isSubmitting: submitting)
        else { return }
        let credentials = AccountCredentials(username: username.value, password: password.value)
        password.text = ""
        password.becomeFirstResponder()
        self?.refresh()
        actions.submitCredentials(credentials)
      }
      let advance: (Bool) -> Void = { [weak username, weak password] fromPassword in
        guard let username, let password else { return }
        switch CredentialsInput.returnStep(
          fromPassword: fromPassword, username: username.value,
          password: password.value, isSubmitting: submitting)
        {
        case .focusUsername: username.becomeFirstResponder()
        case .focusPassword: password.becomeFirstResponder()
        case .submit: submit()
        case .none: break
        }
      }
      username.submit = { advance(false) }
      password.submit = { advance(true) }
      label("invite-prompt", "Have an invite?", secondary: true)
      action(
        AuthButton(
          title: "Create an account", kind: .link, enabled: !submitting,
          identifier: "auth.show-register"
        ) { [weak password] in
          password?.text = ""
          actions.showAccountForm(.register)
        })
      let cancel: () -> Void = { [weak password] in
        password?.text = ""
        actions.cancel()
      }
      buttons([
        AuthButton(
          title: "Use Another Server", kind: .cancel, identifier: "auth.cancel", action: cancel),
        AuthButton(
          title: submitting ? "Signing In\u{2026}" : "Sign In", kind: .primary, isBusy: submitting,
          enabled: CredentialsInput.canSubmit(
            username: username.value, password: password.value,
            isSubmitting: submitting), identifier: "auth.sign-in", action: submit),
      ])
    }

    private struct Creation {
      let submitting: Bool
      let actions: AuthActions
    }

    private func creationControls(
      username: MobileAuthField, password: MobileAuthField,
      invite: MobileAuthField?, confirmation: MobileAuthField, form: Creation
    ) {
      let submitting = form.submitting
      let actions = form.actions
      username.submit = { [weak password] in password?.becomeFirstResponder() }
      password.submit = { [weak confirmation] in confirmation?.becomeFirstResponder() }
      let clear: () -> Void = { [weak password, weak confirmation, weak self] in
        password?.text = ""
        confirmation?.text = ""
        self?.refresh()
      }
      let submit: () -> Void = { [weak username, weak password, weak confirmation, weak invite] in
        guard !submitting, let username, let password, let confirmation, confirmation.isEnabled,
          let request = AccountFormInput.request(
            username: username.value, password: password.value,
            confirmation: confirmation.value, requiresInvite: invite != nil,
            invite: invite.flatMap { actions.inviteToken($0.value) })
        else { return }
        clear()
        actions.createAccount(request)
      }
      confirmation.submit = submit
      if let problem = AccountFormInput.problem(
        password: password.value, confirmation: confirmation.value)
      {
        fieldMessage("password-problem", problem, error: true)
      }
      let valid = AccountFormInput.canSubmit(
        username: username.value, password: password.value,
        confirmation: confirmation.value, requiresInvite: invite != nil,
        invite: invite.flatMap { actions.inviteToken($0.value) })
      buttons([
        AuthButton(title: "Sign In Instead", kind: .cancel, identifier: "auth.sign-in-instead") {
          clear()
          actions.showAccountForm(.signIn)
        },
        AuthButton(
          title: submitting ? "Creating\u{2026}" : "Create Account", kind: .primary,
          isBusy: submitting, enabled: !submitting && valid, identifier: "auth.create-account",
          action: submit),
      ])
    }
  }
#endif
