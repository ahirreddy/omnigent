#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  @testable import OmnigentAuthUI

  @MainActor
  @Suite("Mac account registration", .serialized)
  struct MacCreateAccountFormTests {
    private let server = "https://team.example.com"
    private let invitation = "https://team.example.com/register?invite=sample"

    private func flow(
      _ section: AccountForm, spy: AuthSpy, url: String? = nil, link: String? = nil,
      banner: SignInError? = nil
    ) -> AuthFlowView {
      let base = url ?? server
      return AuthFlowView(
        state: .init(
          phase: .signInRequired(
            baseUrl: base, serverName: "Team", mode: .accounts, methods: [.password], reason: banner
          ), accountForm: section, inviteLink: link), actions: spy.actions(), validator: .preview)
    }

    @Test("Return advances through the actual invite, username and two secure fields")
    func returnSequence() throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(
        flow(.register, spy: spy, link: invitation), width: 560, height: 720)
      defer { screen.close() }
      let fields = screen.fields
      try #require(fields.count == 4)
      #expect(fields[0].contentType == .URL && fields[1].contentType == .username)
      for field in fields.suffix(2) {
        #expect(field is NSSecureTextField && field.contentType == .newPassword)
      }
      try screen.click(fields[0])
      try screen.pressReturn()
      #expect(fields[1].currentEditor() === screen.window.firstResponder)
      try screen.type(" Member ")
      try screen.pressReturn()
      #expect(fields[2].currentEditor() === screen.window.firstResponder)
      try screen.type("fixture input ")
      try screen.pressReturn()
      #expect(fields[3].currentEditor() === screen.window.firstResponder)
      try screen.type("fixture input ")
      try screen.click(fields[1])
      try screen.pressReturn()
      #expect(spy.creations.isEmpty && fields[2].currentEditor() === screen.window.firstResponder)
      try screen.pressReturn()
      try screen.pressReturn()
      let request = try #require(spy.creations.first)
      #expect(request.kind == .invited(token: "sample") && request.credentials.username == "member")
      let valid = request.credentials.password == "fixture input "
      #expect(valid && fields.suffix(2).allSatisfy { $0.stringValue.isEmpty })
      try screen.pressReturn()
      #expect(spy.creations.count == 1)
    }

    @Test(
      "Username normalization preserves composition and the insertion point after an expanding lowercase mapping"
    )
    func lowercaseComposition() async throws {
      let first = AuthSpy()
      let latest = AuthSpy()
      let screen = OffscreenWindow(flow(.createAdmin, spy: first), width: 560, height: 720)
      defer { screen.close() }
      let user = try #require(screen.fields.first)
      try screen.fill(0, "member")
      let editor = try #require(user.currentEditor() as? NSTextView)
      editor.setMarkedText(
        "İ", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: 2, length: 0))
      let marked = editor.markedRange()
      screen.host.rootView = flow(
        .createAdmin, spy: latest,
        banner: .init(category: .auth, message: "Test validation response."))
      await screen.settleTasks()
      #expect(
        user.currentEditor() === editor && editor.markedRange() == marked && editor.hasMarkedText())
      editor.insertText("İ", replacementRange: marked)
      #expect(editor.string == "mei\u{307}mber")
      #expect(editor.selectedRange() == NSRange(location: 4, length: 0))
      try screen.fill(1, "test input")
      try screen.fill(2, "test input")
      try screen.pressReturn()
      #expect(first.creations.isEmpty && latest.creations.count == 1)
    }

    @Test(
      "A compact right-to-left form keeps the error above reachable actions and Escape returns to sign-in"
    )
    func compactError() throws {
      let spy = AuthSpy()
      let root = flow(.createAdmin, spy: spy)
      let screen = OffscreenWindow(
        root.environment(\.horizontalSizeClass, .compact).environment(
          \.layoutDirection, .rightToLeft), width: 320, height: 740)
      defer { screen.close() }
      try screen.fill(0, "member")
      try screen.fill(1, "short")
      try screen.fill(2, "short")
      let fields = screen.fields
      let text = try #require(AccountFormInput.problem(password: "short", confirmation: "short"))
      let message = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == text && !$0.isHiddenOrHasHiddenAncestor
        })
      let buttons = screen.allViews.compactMap { $0 as? NSButton }
      let create = try #require(
        buttons.first { $0.accessibilityIdentifier() == "auth.create-account" })
      let cancel = try #require(
        buttons.first { $0.accessibilityIdentifier() == "auth.sign-in-instead" })
      let messageBounds = message.convert(message.bounds, to: screen.host)
      let actionBounds = create.convert(create.bounds, to: screen.host)
      #expect(!create.isEnabled && messageBounds.maxY < actionBounds.minY)
      #expect(create.frame.width == cancel.frame.width && create.frame.maxY < cancel.frame.minY)
      try screen.pressEscape()
      #expect(spy.log == ["form signIn"] && fields.suffix(2).allSatisfy { $0.stringValue.isEmpty })
    }

    @Test(
      "A registration link arriving during composition waits, and switching routes clears both secrets"
    )
    func incomingLink() async throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(flow(.register, spy: spy), width: 560, height: 720)
      defer { screen.close() }
      let field = try #require(screen.fields.first)
      try screen.fill(2, "test input")
      try screen.fill(3, "test input")
      let secrets = screen.fields.suffix(2)
      try screen.click(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.setMarkedText(
        "編", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: 0, length: 0))
      screen.host.rootView = flow(.register, spy: spy, link: invitation)
      await screen.settleTasks()
      #expect(editor.hasMarkedText() && editor.string == "編")
      editor.insertText("編集", replacementRange: editor.markedRange())
      #expect(editor.string == invitation)
      screen.host.rootView = flow(.createAdmin, spy: spy, url: "https://next.example.com")
      await screen.settleTasks()
      #expect(screen.fields.count == 3 && secrets.allSatisfy { $0.stringValue.isEmpty })
      try screen.fill(1, "fixture input")
      try screen.fill(2, "fixture input")
      screen.host.rootView = flow(.signIn, spy: spy)
      await screen.settleTasks()
      #expect(secrets.allSatisfy { $0.stringValue.isEmpty })
    }
  }
#endif
