#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentAuthUI

  @MainActor @Suite("Native phone sign-in controls", .serialized)
  struct MobileAuthFormTests {
    @Test("A banner refresh keeps the same editors and sends credentials only to the current owner")
    func signIn() async throws {
      var actions = AuthActions.inert
      actions.submitCredentials = { _ in Issue.record("Dispatched to a stale owner") }
      let server = AuthSamples.accountsServer
      let root = PasswordSignInView(
        server: server, banner: nil, isSubmitting: false, actions: actions
      ).makeView()
      let screen = try InProcessWindow(view: root)
      defer { screen.close() }
      await screen.settle()
      let user = try screen.editor("auth.username")
      let password = try screen.editor("auth.password")
      #expect(password.isSecureTextEntry && password.textContentType == .password)
      user.enter("  Ada ")
      password.enter("example input")
      var submitted: [AccountCredentials] = []
      actions.submitCredentials = { submitted.append($0) }
      PasswordSignInView(
        server: server, banner: .notice("Try again"),
        isSubmitting: false, actions: actions
      ).update(root)
      #expect(try screen.editor("auth.username") === user)
      #expect(try screen.editor("auth.password") === password)
      #expect(password.text == "example input")
      try await screen.activate("auth.sign-in")
      #expect(submitted.map(\.username) == ["Ada"])
      #expect(password.text?.isEmpty == true)
      password.enter("another value")
      SignInTestState.nextServer(actions).update(root)
      #expect(password.text?.isEmpty == true && user.text?.isEmpty == true)
    }

    @Test("Invite changes, case normalization and mismatched passwords control account creation")
    func register() async throws {
      var actions = AuthActions.inert
      var requests: [AccountCreationRequest] = []
      actions.inviteToken = { $0 == "example-invite" ? "test" : nil }
      actions.createAccount = { requests.append($0) }
      let root = CreateAccountView(
        server: AuthSamples.accountsServer, form: .register,
        banner: nil, isSubmitting: false, actions: actions
      ).makeView()
      let screen = try InProcessWindow(view: root)
      defer { screen.close() }
      await screen.settle()
      let user = try screen.editor("auth.new-username")
      let password = try screen.editor("auth.new-password")
      let confirmation = try screen.editor("auth.confirm-password")
      let create = try #require(
        screen.views(UIButton.self).first { $0.accessibilityIdentifier == "auth.create-account" })
      user.enter("ADA")
      #expect(user.text == "ada")
      password.enter("first example")
      confirmation.enter("second example")
      #expect(!create.isEnabled)
      confirmation.enter("first example")
      #expect(!create.isEnabled)
      try screen.editor("auth.invite-link").enter("example-invite")
      #expect(create.isEnabled)
      try await screen.activate("auth.create-account")
      #expect(requests.map(\.kind) == [.invited(token: "test")])
      #expect(password.text?.isEmpty == true && confirmation.text?.isEmpty == true)
      #expect(!create.isEnabled)
    }

    @Test("URL edits survive probe updates, and managed and recent rows retain distinct actions")
    func picker() async throws {
      var actions = AuthActions.inert
      var calls: [String] = []
      actions.connect = { calls.append("connect \($0)") }
      actions.forgetServer = { calls.append("forget \($0)") }
      let recent = "https://recent.example.com"
      let directory = ServerDirectory(
        managed: Array(AuthSamples.directory.managed.prefix(1)), recentServers: [recent])
      let root = ServerPickerView(
        directory: directory, prefill: "", banner: nil,
        validator: .preview, actions: actions
      ).makeView()
      let screen = try InProcessWindow(view: root)
      defer { screen.close() }
      let url = try screen.editor("auth.server-url")
      url.enter("https://team.example.com")
      await screen.settle()
      #expect(try screen.editor("auth.server-url") === url)
      try await screen.activate("auth.connect")
      let forget = screen.views(UIButton.self).filter {
        $0.accessibilityIdentifier == "auth.forget-server" && !$0.isHidden
      }
      #expect(forget.count == 1)
      try await screen.activate("auth.forget-server")
      try await screen.activate("auth.recent-server")
      #expect(
        calls == ["connect https://team.example.com", "forget \(recent)", "connect \(recent)"])
    }
  }

  private enum SignInTestState {
    static func nextServer(_ actions: AuthActions) -> PasswordSignInView {
      let server = ServerIdentity(
        baseUrl: "https://other.example.com", serverName: "Other",
        serverVersion: nil, mode: .accounts)
      return PasswordSignInView(server: server, banner: nil, isSubmitting: false, actions: actions)
    }
  }

  extension InProcessWindow {
    fileprivate func editor(_ identifier: String) throws -> UITextField {
      try #require(views(UITextField.self).first { $0.accessibilityIdentifier == identifier })
    }
  }

  extension UITextField {
    fileprivate func enter(_ value: String) {
      text = value
      sendActions(for: .editingChanged)
    }
  }
#endif
