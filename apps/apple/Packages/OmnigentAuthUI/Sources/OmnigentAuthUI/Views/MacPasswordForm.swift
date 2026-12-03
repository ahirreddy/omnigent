#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacPasswordForm: NSViewRepresentable {
    let serverURL: String
    let isSubmitting: Bool
    let actions: AuthActions

    func makeNSView(context: Context) -> Form { Form(frame: .zero) }
    func updateNSView(_ form: Form, context: Context) {
      form.update(
        self, enabled: context.environment.isEnabled,
        compact: context.environment.horizontalSizeClass == .compact,
        direction: context.environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      )
    }

    static func dismantleNSView(_ form: Form, coordinator: Void) { form.clearPassword() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Form, context: Context) -> CGSize? {
      CGSize(
        width: min(AuthMetrics.cardWidth, max(0, proposal.width ?? AuthMetrics.cardWidth)),
        height: nsView.formHeight)
    }
  }

  extension MacPasswordForm {
    final class Form: NSView, NSTextFieldDelegate {
      private let username = MacCredentialField(
        String(localized: "Username"), identifier: "auth.username", contentType: .username)
      private let password = MacCredentialField(
        String(localized: "Password"), identifier: "auth.password", contentType: .password)
      private let invite = NSTextField(labelWithString: String(localized: "Have an invite?"))
      private let register = NSButton(
        title: String(localized: "Create an account"), target: nil, action: nil)
      private let footer = MacCredentialFooter(
        primary: String(localized: "Sign In"), busyTitle: String(localized: "Signing In\u{2026}"),
        primaryID: "auth.sign-in", cancel: String(localized: "Use Another Server"),
        cancelID: "auth.cancel")
      private var input: MacPasswordForm?
      private var compact = false
      private var enabled = true

      override var isFlipped: Bool { true }
      override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: formHeight)
      }

      override init(frame: CGRect) {
        super.init(frame: frame)
        username.install(in: self, delegate: self)
        password.install(in: self, delegate: self)
        footer.submit = { [weak self] in self?.submit() }
        footer.leave = { [weak self] in self?.leaveServer() }
        addSubview(footer)
        register.target = self
        register.action = #selector(openRegistration)
        register.setAccessibilityIdentifier("auth.show-register")
        register.cell?.setAccessibilityIdentifier("auth.show-register")
        addSubview(register)
        register.bezelStyle = .inline
        register.isBordered = false
        register.attributedTitle = NSAttributedString(
          string: register.title,
          attributes: [
            .foregroundColor: NSColor.linkColor,
            .font: NSFont.preferredFont(forTextStyle: .callout),
          ])
        register.setAccessibilityRole(.link)
        register.cell?.setAccessibilityRole(.link)
        invite.font = .preferredFont(forTextStyle: .callout)
        invite.textColor = .secondaryLabelColor
        addSubview(invite)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        unsafe username.focusInitially(in: window)
      }

      func update(
        _ new: MacPasswordForm, enabled: Bool, compact: Bool,
        direction: NSUserInterfaceLayoutDirection
      ) {
        let previous = input
        if let previous, previous.serverURL != new.serverURL {
          clearPassword()
          username.replace("")
        }
        input = new
        self.enabled = enabled
        let editable = enabled && !new.isSubmitting
        for control in [username.field, password.field, register] as [NSControl]
        where control.isEnabled != editable { control.isEnabled = editable }
        footer.update(
          busy: new.isSubmitting, enabled: enabled, compact: compact, direction: direction)
        if self.compact != compact || userInterfaceLayoutDirection != direction
          || previous?.isSubmitting != new.isSubmitting
        {
          self.compact = compact
          userInterfaceLayoutDirection = direction
          invalidateIntrinsicContentSize()
          needsLayout = true
        }
        refreshSubmit()
      }

      func clearPassword() { password.replace("") }

      private func refreshSubmit() {
        let allowed =
          enabled
          && CredentialsInput.canSubmit(
            username: username.text,
            password: password.text, isSubmitting: input?.isSubmitting != false)
        if footer.primary.isEnabled != allowed { footer.primary.isEnabled = allowed }
      }

      func controlTextDidBeginEditing(_ notification: Notification) {
        if let editor = username.field.currentEditor() as? NSTextView {
          editor.isAutomaticSpellingCorrectionEnabled = false
          editor.isAutomaticTextReplacementEnabled = false
        }
      }
      func controlTextDidChange(_ notification: Notification) { refreshSubmit() }
      func controlTextDidEndEditing(_ notification: Notification) { refreshSubmit() }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector)
        -> Bool
      {
        guard command == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
          return false
        }
        guard enabled, let input else { return true }
        switch CredentialsInput.returnStep(
          fromPassword: control === password.field, username: username.text,
          password: password.text, isSubmitting: input.isSubmitting)
        {
        case .submit: submit()
        case .focusPassword: unsafe window?.makeFirstResponder(password.field)
        case .focusUsername: unsafe window?.makeFirstResponder(username.field)
        case .none: break
        }
        return true
      }

      private func submit() {
        guard enabled, let input,
          (username.field.currentEditor() as? NSTextView)?.hasMarkedText() != true
        else { return }
        let user = username.text
        let secret = password.text
        guard
          CredentialsInput.canSubmit(
            username: user, password: secret, isSubmitting: input.isSubmitting)
        else { return }
        let credentials = AccountCredentials(username: user, password: secret)
        clearPassword()
        refreshSubmit()
        unsafe window?.makeFirstResponder(password.field)
        input.actions.submitCredentials(credentials)
      }

      private func leaveServer() {
        clearPassword()
        refreshSubmit()
        input?.actions.cancel()
      }

      @objc private func openRegistration() {
        clearPassword()
        refreshSubmit()
        input?.actions.showAccountForm(.register)
      }

      override func layout() {
        super.layout()
        arrangeControls()
      }
    }
  }

  extension MacPasswordForm.Form {
    private var inviteHeight: CGFloat {
      max(invite.intrinsicContentSize.height, register.intrinsicContentSize.height)
    }
    private var actionsTop: CGFloat {
      username.height + password.height + 12 + 2 * AuthMetrics.sectionSpacing + inviteHeight
    }
    var formHeight: CGFloat { actionsTop + footer.height }

    private func arrangeControls() {
      let width = bounds.width
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func rect(
        fromLeading offset: CGFloat, top: CGFloat, width itemWidth: CGFloat, height: CGFloat
      ) -> CGRect {
        CGRect(
          x: rtl ? width - offset - itemWidth : offset, y: top, width: itemWidth, height: height)
      }
      username.place(top: 0, width: width, direction: userInterfaceLayoutDirection)
      password.place(
        top: username.height + 12, width: width, direction: userInterfaceLayoutDirection)
      let inviteY = password.field.frame.maxY + AuthMetrics.sectionSpacing
      let linkWidth = min(width, register.intrinsicContentSize.width)
      let labelWidth = max(0, min(width - linkWidth - 4, invite.intrinsicContentSize.width))
      invite.frame = rect(
        fromLeading: 0, top: inviteY + (inviteHeight - invite.intrinsicContentSize.height) / 2,
        width: labelWidth, height: invite.intrinsicContentSize.height)
      register.frame = rect(
        fromLeading: labelWidth + 4,
        top: inviteY + (inviteHeight - register.intrinsicContentSize.height) / 2, width: linkWidth,
        height: register.intrinsicContentSize.height)
      footer.frame = CGRect(x: 0, y: actionsTop, width: width, height: footer.height)
    }
  }
#endif
