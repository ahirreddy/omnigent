#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  @testable import OmnigentAuthUI

  @MainActor
  @Suite("Retained Mac credential editor", .serialized)
  struct MacPasswordFormTests {
    private func flow(_ url: String, spy: AuthSpy, failure: SignInError? = nil) -> AuthFlowView {
      AuthFlowView(
        state: .init(
          phase: .signInRequired(
            baseUrl: url, serverName: "Team", mode: .accounts, methods: [.password], reason: failure
          )), actions: spy.actions(), validator: .preview)
    }

    @Test(
      "Autofill, composition and selected text survive a refreshed error and action replacement")
    func composition() async throws {
      let first = AuthSpy()
      let current = AuthSpy()
      let url = "https://team.example.com"
      let screen = OffscreenWindow(flow(url, spy: first), width: 560, height: 700)
      defer { screen.close() }
      let username = try #require(screen.fields.first)
      let password = try #require(screen.fields.last as? NSSecureTextField)
      #expect(username.contentType == .username && password.contentType == .password)
      let cell = try #require(password.cell as? NSSecureTextFieldCell)
      #expect(cell.echosBullets)
      try screen.fill(1, "fixture input ")
      try screen.click(username)
      let editor = try #require(username.currentEditor() as? NSTextView)
      editor.setMarkedText(
        "編", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: 0, length: 0))
      let marked = editor.markedRange()
      screen.host.rootView = flow(
        url, spy: current,
        failure: .init(category: .transport, message: "Test connection interrupted."))
      await screen.settleTasks()
      #expect(username.currentEditor() === editor && editor.markedRange() == marked)
      editor.insertText("Member", replacementRange: marked)
      try screen.pressReturn()
      let posted = current.credentials.first
      #expect(first.credentials.isEmpty && posted?.username == "Member")
      let keptWhitespace = posted?.password == "fixture input "
      #expect(keptWhitespace)
      #expect(password.stringValue.isEmpty && password.currentEditor()?.string.isEmpty == true)
      try screen.pressReturn()
      #expect(current.credentials.count == 1)
    }

    @Test("Switching servers or leaving the form discards a partially typed credential")
    func serverChanges() async throws {
      let first = "https://first.example.com"
      let next = "https://next.example.com"
      let spy = AuthSpy()
      let screen = OffscreenWindow(flow(first, spy: spy), width: 560, height: 700)
      defer { screen.close() }
      try screen.fill(0, "member")
      try screen.fill(1, "fixture input")
      screen.host.rootView = flow(next, spy: spy)
      await screen.settleTasks()
      let password = try #require(screen.fields.last as? NSSecureTextField)
      #expect(screen.fields.allSatisfy { $0.stringValue.isEmpty })
      #expect(password.currentEditor()?.string.isEmpty ?? true)
      try screen.fill(1, "fixture input")
      screen.host.rootView = AuthFlowView(
        state: .init(phase: .disconnected), actions: spy.actions(), validator: .preview)
      await screen.settleTasks()
      #expect(password.stringValue.isEmpty)
      #expect(spy.credentials.isEmpty)
    }

    @Test("Compact actions stack and regular actions mirror without disturbing the secure editor")
    func layout() throws {
      let spy = AuthSpy()
      let root = flow("https://team.example.com", spy: spy)
      let screen = OffscreenWindow(
        root.environment(\.layoutDirection, .rightToLeft).environment(
          \.horizontalSizeClass, .regular), width: 420, height: 660)
      defer { screen.close() }
      try screen.fill(1, "fixture")
      let password = try #require(screen.fields.last)
      let editor = try #require(password.currentEditor())
      let buttons = screen.allViews.compactMap { $0 as? NSButton }
      let signIn = try #require(buttons.first { $0.accessibilityIdentifier() == "auth.sign-in" })
      let cancel = try #require(buttons.first { $0.accessibilityIdentifier() == "auth.cancel" })
      #expect(signIn.frame.maxX < cancel.frame.minX)
      screen.host.rootView = root.environment(\.layoutDirection, .rightToLeft).environment(
        \.horizontalSizeClass, .compact)
      screen.settle()
      #expect(signIn.frame.width == cancel.frame.width && signIn.frame.maxY < cancel.frame.minY)
      #expect(password.currentEditor() === editor && editor === screen.window.firstResponder)
    }

    @Test("Return moves from an empty password to username; Escape cancels and clears the draft")
    func cancel() throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(
        flow("https://team.example.com", spy: spy), width: 560, height: 700)
      defer { screen.close() }
      let user = try #require(screen.fields.first)
      let secret = try #require(screen.fields.last as? NSSecureTextField)
      try screen.click(secret)
      try screen.pressReturn()
      #expect(user.currentEditor() === screen.window.firstResponder)
      try screen.fill(1, "fixture input")
      try screen.pressEscape()
      #expect(spy.log == ["cancel"] && secret.stringValue.isEmpty && spy.credentials.isEmpty)
    }
  }
#endif
