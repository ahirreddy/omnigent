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
      private let username = NSTextField()
      private let password = NSSecureTextField()
      private let usernameLabel = NSTextField(labelWithString: String(localized: "Username"))
      private let passwordLabel = NSTextField(labelWithString: String(localized: "Password"))
      private let invite = NSTextField(labelWithString: String(localized: "Have an invite?"))
      private let register = NSButton(
        title: String(localized: "Create an account"), target: nil, action: nil)
      private let cancel = NSButton(
        title: String(localized: "Use Another Server"), target: nil, action: nil)
      private let signIn = NSButton(title: String(localized: "Sign In"), target: nil, action: nil)
      private var progress: NSProgressIndicator?
      private var input: MacPasswordForm?
      private var compact = false
      private var enabled = true

      override var isFlipped: Bool { true }
      override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: formHeight)
      }

      override init(frame: CGRect) {
        super.init(frame: frame)
        configureCredentialFields()
        for (button, identifier, action) in [
          (register, "auth.show-register", #selector(openRegistration)),
          (cancel, "auth.cancel", #selector(leaveServer)),
          (signIn, "auth.sign-in", #selector(submit)),
        ] {
          button.target = self
          button.action = action
          button.setAccessibilityIdentifier(identifier)
          button.cell?.setAccessibilityIdentifier(identifier)
          addSubview(button)
        }
        for button in [cancel, signIn] {
          button.bezelStyle = .rounded
          button.controlSize = .large
          button.keyEquivalentModifierMask = []
        }
        signIn.keyEquivalent = "\r"
        cancel.keyEquivalent = "\u{1b}"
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

      private func configureCredentialFields() {
        username.contentType = .username
        password.contentType = .password
        for (field, label, identifier) in [
          (username, usernameLabel, "auth.username"), (password, passwordLabel, "auth.password"),
        ] {
          label.font = .systemFont(
            ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)
          label.setAccessibilityElement(false)
          label.cell?.setAccessibilityElement(false)
          field.bezelStyle = .roundedBezel
          field.usesSingleLineMode = true
          field.placeholderString = label.stringValue
          field.delegate = self
          field.setAccessibilityLabel(label.stringValue)
          field.cell?.setAccessibilityLabel(label.stringValue)
          field.setAccessibilityIdentifier(identifier)
          field.cell?.setAccessibilityIdentifier(identifier)
          addSubview(label)
          addSubview(field)
        }
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = unsafe window, username.isEnabled, window.firstResponder === window
        else { return }
        window.initialFirstResponder = username
        if window.isKeyWindow { window.makeFirstResponder(username) }
      }

      func update(
        _ new: MacPasswordForm, enabled: Bool, compact: Bool,
        direction: NSUserInterfaceLayoutDirection
      ) {
        let previous = input
        if let previous, previous.serverURL != new.serverURL {
          clearPassword()
          setText("", in: username)
        }
        input = new
        self.enabled = enabled
        let editable = enabled && !new.isSubmitting
        for control in [username, password, register] as [NSControl]
        where control.isEnabled != editable { control.isEnabled = editable }
        cancel.isEnabled = enabled
        if previous?.isSubmitting != new.isSubmitting {
          signIn.title =
            new.isSubmitting
            ? String(localized: "Signing In\u{2026}") : String(localized: "Sign In")
          if new.isSubmitting {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.setAccessibilityElement(false)
            addSubview(spinner)
            spinner.startAnimation(nil)
            progress = spinner
          } else {
            progress?.stopAnimation(nil)
            progress?.removeFromSuperview()
            progress = nil
          }
        }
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

      private func text(in field: NSTextField) -> String {
        field.currentEditor()?.string ?? field.stringValue
      }

      private func setText(_ text: String, in field: NSTextField) {
        if let editor = field.currentEditor() {
          if let textView = editor as? NSTextView, textView.hasMarkedText() {
            textView.unmarkText()
          }
          editor.string = text
          editor.selectedRange = NSRange(location: text.utf16.count, length: 0)
        }
        field.stringValue = text
      }

      func clearPassword() { setText("", in: password) }

      private func refreshSubmit() {
        let allowed =
          enabled
          && CredentialsInput.canSubmit(
            username: text(in: username),
            password: text(in: password), isSubmitting: input?.isSubmitting != false)
        if signIn.isEnabled != allowed { signIn.isEnabled = allowed }
      }

      func controlTextDidBeginEditing(_ notification: Notification) {
        if let editor = username.currentEditor() as? NSTextView {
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
          fromPassword: control === password, username: text(in: username),
          password: text(in: password), isSubmitting: input.isSubmitting)
        {
        case .submit: submit()
        case .focusPassword: unsafe window?.makeFirstResponder(password)
        case .focusUsername: unsafe window?.makeFirstResponder(username)
        case .none: break
        }
        return true
      }

      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if enabled, event.charactersIgnoringModifiers == ".",
          event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        {
          leaveServer()
          return true
        }
        return super.performKeyEquivalent(with: event)
      }

      @objc private func submit() {
        guard enabled, let input, (username.currentEditor() as? NSTextView)?.hasMarkedText() != true
        else { return }
        let user = text(in: username)
        let secret = text(in: password)
        guard
          CredentialsInput.canSubmit(
            username: user, password: secret, isSubmitting: input.isSubmitting)
        else { return }
        let credentials = AccountCredentials(username: user, password: secret)
        clearPassword()
        refreshSubmit()
        unsafe window?.makeFirstResponder(password)
        input.actions.submitCredentials(credentials)
      }

      @objc private func leaveServer() {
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
      usernameLabel.intrinsicContentSize.height + username.intrinsicContentSize.height
        + passwordLabel.intrinsicContentSize.height
        + password.intrinsicContentSize.height + 2 * AuthMetrics.fieldSpacing + 12 + 2
        * AuthMetrics.sectionSpacing + inviteHeight
    }
    var formHeight: CGFloat {
      actionsTop + signIn.intrinsicContentSize.height
        + (compact ? 10 + cancel.intrinsicContentSize.height : 0)
    }

    private func arrangeControls() {
      let width = bounds.width
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func rect(
        fromLeading offset: CGFloat, top: CGFloat, width itemWidth: CGFloat, height: CGFloat
      ) -> CGRect {
        CGRect(
          x: rtl ? width - offset - itemWidth : offset, y: top, width: itemWidth, height: height)
      }
      var top: CGFloat = 0
      for (label, field) in [(usernameLabel, username), (passwordLabel, password)] {
        label.alignment = rtl ? .right : .left
        label.frame = CGRect(x: 0, y: top, width: width, height: label.intrinsicContentSize.height)
        field.frame = CGRect(
          x: 0, y: label.frame.maxY + AuthMetrics.fieldSpacing, width: width,
          height: field.intrinsicContentSize.height)
        top = field.frame.maxY + 12
      }
      let inviteY = password.frame.maxY + AuthMetrics.sectionSpacing
      let linkWidth = min(width, register.intrinsicContentSize.width)
      let labelWidth = max(0, min(width - linkWidth - 4, invite.intrinsicContentSize.width))
      invite.frame = rect(
        fromLeading: 0, top: inviteY + (inviteHeight - invite.intrinsicContentSize.height) / 2,
        width: labelWidth, height: invite.intrinsicContentSize.height)
      register.frame = rect(
        fromLeading: labelWidth + 4,
        top: inviteY + (inviteHeight - register.intrinsicContentSize.height) / 2, width: linkWidth,
        height: register.intrinsicContentSize.height)
      let primary = signIn.intrinsicContentSize
      let secondary = cancel.intrinsicContentSize
      let extra: CGFloat = input?.isSubmitting == true ? 20 : 0
      let primaryWidth = compact ? width : min(width, primary.width + 12 + extra)
      let cancelWidth =
        compact ? width : min(max(0, width - primaryWidth - 10), secondary.width + 12)
      signIn.frame = rect(
        fromLeading: width - primaryWidth, top: actionsTop, width: primaryWidth,
        height: primary.height)
      cancel.frame = rect(
        fromLeading: compact ? 0 : width - primaryWidth - 10 - cancelWidth,
        top: compact ? signIn.frame.maxY + 10 : actionsTop, width: cancelWidth,
        height: secondary.height)
      progress?.frame = rect(
        fromLeading: width - primaryWidth / 2 - primary.width / 2 - 8,
        top: actionsTop + (primary.height - 12) / 2, width: 12, height: 12)
    }
  }
#endif
