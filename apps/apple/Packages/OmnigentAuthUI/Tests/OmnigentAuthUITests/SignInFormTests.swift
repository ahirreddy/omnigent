#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentAuthUI

  /// Username/password sign-in flows.
  @MainActor
  @Suite("Password sign-in form", .serialized)
  struct SignInFormTests {
    private func hosted(
      server: ServerIdentity = AuthSamples.accountsServer, banner: AuthBanner? = nil,
      isSubmitting: Bool = false, spy: AuthSpy
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        PasswordSignInView(
          server: server, banner: banner, isSubmitting: isSubmitting, actions: spy.actions()),
        width: 560, height: 640)
    }

    @Test("Sign In waits for both fields, trims username, submits, and clears password")
    func submits() throws {
      let spy = AuthSpy()
      let screen = hosted(spy: spy)
      defer { screen.close() }
      let before = screen.authControlFrames.count
      try screen.fill(0, " ada ")
      #expect(screen.authControlFrames.count == before)
      try screen.fill(1, "hunter2")
      #expect(screen.authControlFrames.count == before + 1)
      try screen.clickFromEnd()
      #expect(spy.credentials.map(\.username) == ["ada"])
      #expect(spy.credentials.map(\.password) == ["hunter2"])
      #expect(screen.fields[1].stringValue.isEmpty)
    }

    @Test("Return advances from username to password and submits on password")
    func returnKey() throws {
      let spy = AuthSpy()
      let screen = hosted(spy: spy)
      defer { screen.close() }
      try screen.fill(0, "ada")
      try screen.pressReturn()
      #expect(spy.credentials.isEmpty)
      #expect(screen.fields[1].currentEditor() === screen.window.firstResponder)
      try screen.fill(1, "hunter2")
      try screen.pressReturn()
      #expect(spy.credentials.map(\.username) == ["ada"])
    }

    @Test("Cancel leaves the form and Have an invite opens registration")
    func navigationActions() throws {
      let spy = AuthSpy()
      let screen = hosted(spy: spy)
      defer { screen.close() }
      try screen.clickFromEnd()
      try screen.clickFromEnd(1)
      #expect(spy.log == ["cancel", "form register"])
    }

    @Test("a server needing setup offers admin creation and opening browser setup")
    func needsSetup() throws {
      SystemSideEffects.reset()
      var server = AuthSamples.accountsServer
      server.needsSetup = true
      let spy = AuthSpy()
      let screen = hosted(server: server, spy: spy)
      defer { screen.close() }
      let controls = screen.authControlFrames
      try #require(controls.count >= 2)
      try screen.click(controls[0])
      #expect(spy.log == ["form createAdmin"])
      try screen.click(controls[1])
      #expect(SystemSideEffects.record.openedURLs.count == 1)
    }

    @Test("a transport failure offers Retry")
    func retry() throws {
      let error = SignInError(category: .transport, failure: .transport, message: "Timed out.")
      let spy = AuthSpy()
      let screen = hosted(banner: .error(error), spy: spy)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      #expect(spy.log == ["retry"])
    }
  }

  /// Creating the first admin or an invited account.
  @MainActor
  @Suite("Create account form", .serialized)
  struct CreateAccountFormTests {
    private func hosted(
      form: AccountForm, banner: AuthBanner? = nil, inviteLink: String? = nil, spy: AuthSpy
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        CreateAccountView(
          server: AuthSamples.accountsServer, form: form, banner: banner,
          isSubmitting: false, inviteLink: inviteLink, actions: spy.actions()),
        width: 560, height: 720)
    }

    private static let invite = "https://omnigent.example.com/register?invite=tok-1"

    @Test("first-admin creation lowercases username, submits, and clears both password fields")
    func createsAdmin() throws {
      let spy = AuthSpy()
      let screen = hosted(form: .createAdmin, spy: spy)
      defer { screen.close() }
      #expect(screen.fields.count == 3)
      try screen.fill(0, "Ada")
      #expect(screen.fields[0].stringValue == "ada")
      try screen.fill(1, "correct-horse-1")
      try screen.fill(2, "correct-horse-1")
      try screen.clickFromEnd()
      let request = try #require(spy.creations.first)
      #expect(request.kind == .firstAdmin && request.credentials.username == "ada")
      #expect(request.credentials.password == "correct-horse-1")
      #expect(screen.fields[1].stringValue.isEmpty && screen.fields[2].stringValue.isEmpty)
    }

    @Test("mismatched passwords block account creation")
    func mismatch() throws {
      let spy = AuthSpy()
      let screen = hosted(form: .createAdmin, spy: spy)
      defer { screen.close() }
      try screen.fill(0, "ada")
      try screen.fill(1, "correct-horse-1")
      try screen.fill(2, "different-horse")
      let problem = try #require(
        AccountFormInput.problem(password: "correct-horse-1", confirmation: "different-horse"))
      #expect(try screen.shows(problem))
      try screen.pressReturn()
      #expect(spy.creations.isEmpty)
    }

    @Test("registration requires a valid invite and submits a prefilled invite token")
    func invitedAndPrefilled() throws {
      let invalidSpy = AuthSpy()
      let invalid = hosted(form: .register, spy: invalidSpy)
      defer { invalid.close() }
      try invalid.fill(0, "https://omnigent.example.com/register")
      #expect(try invalid.shows("That isn\u{2019}t an invite link."))
      try invalid.fill(1, "ada")
      try invalid.fill(2, "correct-horse-1")
      try invalid.fill(3, "correct-horse-1")
      try invalid.pressReturn()
      #expect(invalidSpy.creations.isEmpty)

      let spy = AuthSpy()
      let screen = hosted(form: .register, inviteLink: Self.invite, spy: spy)
      defer { screen.close() }
      #expect(screen.fields[0].stringValue == Self.invite)
      try screen.fill(1, "ada")
      try screen.fill(2, "correct-horse-1")
      try screen.fill(3, "correct-horse-1")
      try screen.pressReturn()
      #expect(spy.creations.first?.kind == .invited(token: "tok-1"))
    }

    @Test("a retryable failure offers Retry above the fields")
    func retry() throws {
      let spy = AuthSpy()
      let error = SignInError(category: .transport, message: "Couldn\u{2019}t reach the server.")
      let screen = hosted(form: .createAdmin, banner: .error(error), spy: spy)
      defer { screen.close() }
      let retry = try #require(screen.controlsAboveFields.first)
      try screen.click(retry)
      #expect(spy.log == ["retry"] && spy.creations.isEmpty)
    }
  }
#endif
