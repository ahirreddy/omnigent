#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacCreateAccountForm: NSViewRepresentable {
    let serverURL: String
    let invited: Bool
    let initialInvite: String
    let isSubmitting: Bool
    let actions: AuthActions

    func makeNSView(context: Context) -> Form { Form(invited: invited) }
    func updateNSView(_ form: Form, context: Context) {
      form.update(
        self, enabled: context.environment.isEnabled,
        compact: context.environment.horizontalSizeClass == .compact,
        direction: context.environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      )
    }
    static func dismantleNSView(_ form: Form, coordinator: Void) { form.clearPasswords() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Form, context: Context) -> CGSize? {
      let width = min(AuthMetrics.cardWidth, max(0, proposal.width ?? AuthMetrics.cardWidth))
      return CGSize(width: width, height: nsView.layoutFields(width: width, place: false))
    }
  }

  extension MacCreateAccountForm {
    final class Form: NSView, NSTextFieldDelegate {
      private let invite = MacCredentialField(
        String(localized: "Invite link"), identifier: "auth.invite-link", contentType: .URL)
      private let username = MacCredentialField(
        String(localized: "Username"), identifier: "auth.new-username", contentType: .username)
      private let password = MacCredentialField(
        String(localized: "Password"), identifier: "auth.new-password", contentType: .newPassword)
      private let confirmation = MacCredentialField(
        String(localized: "Confirm password"), identifier: "auth.confirm-password",
        contentType: .newPassword)
      private let usernameHint = NSTextField(
        wrappingLabelWithString: CreateAccountView.usernameHint)
      private let inviteHint = NSTextField(
        wrappingLabelWithString: CreateAccountView.invalidInviteMessage)
      private let passwordHint = NSTextField(wrappingLabelWithString: "")
      private let footer = MacCredentialFooter(
        primary: String(localized: "Create Account"),
        busyTitle: String(localized: "Creating\u{2026}"), primaryID: "auth.create-account",
        cancel: String(localized: "Sign In Instead"), cancelID: "auth.sign-in-instead")
      private var input: MacCreateAccountForm?
      private var enabled = true
      private var invited: Bool
      private var pendingInvite: String?

      override var isFlipped: Bool { true }
      override var intrinsicContentSize: NSSize {
        NSSize(
          width: NSView.noIntrinsicMetric,
          height: layoutFields(
            width: bounds.width > 0 ? bounds.width : AuthMetrics.cardWidth, place: false))
      }

      init(invited: Bool) {
        self.invited = invited
        super.init(frame: .zero)
        if invited { invite.install(in: self, delegate: self) }
        for field in [username, password, confirmation] { field.install(in: self, delegate: self) }
        invite.field.placeholderString = "https://omnigent.example.com/register?invite=\u{2026}"
        for hint in [usernameHint, inviteHint, passwordHint] {
          hint.font = .preferredFont(forTextStyle: .caption1)
          hint.textColor = hint === usernameHint ? .secondaryLabelColor : .systemRed
          addSubview(hint)
        }
        inviteHint.isHidden = true
        passwordHint.isHidden = true
        footer.submit = { [weak self] in self?.submit() }
        footer.leave = { [weak self] in
          self?.clearPasswords()
          self?.input?.actions.showAccountForm(.signIn)
        }
        addSubview(footer)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        unsafe (invited ? invite : username).focusInitially(in: window)
      }

      func update(
        _ current: MacCreateAccountForm, enabled: Bool, compact: Bool,
        direction: NSUserInterfaceLayoutDirection
      ) {
        let previous = input
        let newAccount = previous?.serverURL != current.serverURL || invited != current.invited
        input = current
        self.enabled = enabled
        invited = current.invited
        let priorHeight = footer.height
        footer.update(
          busy: current.isSubmitting, enabled: enabled, compact: compact, direction: direction)
        let newLayout =
          newAccount || priorHeight != footer.height || userInterfaceLayoutDirection != direction
        userInterfaceLayoutDirection = direction
        if newAccount {
          clearPasswords()
          username.replace("")
          pendingInvite = nil
          invite.replace(invited ? current.initialInvite : "")
        } else if previous?.initialInvite != current.initialInvite, invited {
          if (invite.field.currentEditor() as? NSTextView)?.hasMarkedText() == true {
            pendingInvite = current.initialInvite
          } else {
            pendingInvite = nil
            invite.replace(current.initialInvite)
          }
        }
        if invited, unsafe invite.field.superview == nil {
          invite.install(in: self, delegate: self)
        } else if !invited, unsafe invite.field.superview != nil {
          invite.field.removeFromSuperview()
          invite.label.removeFromSuperview()
        }
        let editable = enabled && !current.isSubmitting
        for control in [invite, username, password, confirmation]
        where control.field.isEnabled != editable {
          control.field.isEnabled = editable
        }
        validate()
        if newLayout {
          invalidateIntrinsicContentSize()
          needsLayout = true
        }
      }

      func clearPasswords() {
        password.replace("")
        confirmation.replace("")
      }

      private var inviteToken: String? { invited ? input?.actions.inviteToken(invite.text) : nil }

      private func validate() {
        let token = inviteToken
        let error = AccountFormInput.problem(
          password: password.text, confirmation: confirmation.text)
        let hideInvite = !invited || invite.text.isEmpty || token != nil
        let layoutChanged =
          inviteHint.isHidden != hideInvite || passwordHint.stringValue != (error ?? "")
        inviteHint.isHidden = hideInvite
        passwordHint.isHidden = error == nil
        if passwordHint.stringValue != (error ?? "") { passwordHint.stringValue = error ?? "" }
        let allowed =
          enabled && input?.isSubmitting == false
          && AccountFormInput.canSubmit(
            username: username.text, password: password.text, confirmation: confirmation.text,
            requiresInvite: invited, invite: token)
        if footer.primary.isEnabled != allowed { footer.primary.isEnabled = allowed }
        if layoutChanged {
          invalidateIntrinsicContentSize()
          needsLayout = true
        }
      }

      private func submit() {
        guard enabled, let input, !input.isSubmitting,
          (invite.field.currentEditor() as? NSTextView)?.hasMarkedText() != true,
          (username.field.currentEditor() as? NSTextView)?.hasMarkedText() != true,
          let request = AccountFormInput.request(
            username: username.text, password: password.text, confirmation: confirmation.text,
            requiresInvite: invited, invite: inviteToken)
        else { return }
        clearPasswords()
        validate()
        input.actions.createAccount(request)
      }

      func controlTextDidBeginEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
          let editor = field.currentEditor() as? NSTextView
        else { return }
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
      }

      func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === username.field { normalizeUsername() }
        if let pendingInvite, (invite.field.currentEditor() as? NSTextView)?.hasMarkedText() != true
        {
          self.pendingInvite = nil
          invite.replace(pendingInvite)
        }
        validate()
      }

      private func normalizeUsername() {
        let raw = username.text
        let lower = raw.lowercased()
        guard raw != lower else { return }
        guard let editor = username.field.currentEditor() as? NSTextView else {
          username.replace(lower)
          return
        }
        guard !editor.hasMarkedText() else { return }
        let selection = editor.selectedRange()
        func offset(_ end: Int) -> Int {
          String(decoding: raw.utf16.prefix(end), as: UTF16.self).lowercased().utf16.count
        }
        let start = offset(selection.location)
        username.replace(
          lower, selection: NSRange(location: start, length: offset(NSMaxRange(selection)) - start))
      }

      func controlTextDidEndEditing(_ notification: Notification) {
        if let pendingInvite {
          self.pendingInvite = nil
          invite.replace(pendingInvite)
        }
        normalizeUsername()
        validate()
      }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)
        -> Bool
      {
        guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
          return false
        }
        guard enabled, input?.isSubmitting == false else { return true }
        if control === invite.field {
          unsafe window?.makeFirstResponder(username.field)
        } else if control === username.field {
          unsafe window?.makeFirstResponder(password.field)
        } else if control === password.field {
          unsafe window?.makeFirstResponder(confirmation.field)
        } else if control === confirmation.field {
          submit()
        }
        return true
      }

      override func layout() {
        super.layout()
        _ = layoutFields(width: bounds.width, place: true)
      }
    }
  }

  extension MacCreateAccountForm.Form {
    func layoutFields(width: CGFloat, place: Bool) -> CGFloat {
      var top: CGFloat = 0
      func field(_ row: MacCredentialField) {
        if place { row.place(top: top, width: width, direction: userInterfaceLayoutDirection) }
        top += row.height + 12
      }
      func hint(_ label: NSTextField) {
        guard !label.isHidden else { return }
        let height = ceil(
          label.cell?.cellSize(
            forBounds: CGRect(x: 0, y: 0, width: max(1, width), height: .greatestFiniteMagnitude)
          ).height ?? label.intrinsicContentSize.height)
        if place {
          label.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
          label.frame = CGRect(x: 0, y: top, width: width, height: height)
        }
        top += height + 12
      }
      if invited {
        field(invite)
        hint(inviteHint)
      }
      field(username)
      hint(usernameHint)
      field(password)
      field(confirmation)
      hint(passwordHint)
      top += AuthMetrics.sectionSpacing - 12
      if place { footer.frame = CGRect(x: 0, y: top, width: width, height: footer.height) }
      return top + footer.height
    }
  }
#endif
