#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  @testable import OmnigentAuthUI

  @MainActor
  @Suite("Native Mac URL picker", .serialized)
  struct MacServerPickerTests {
    private func flow(spy: AuthSpy, urls: [String], prefill: String) -> AuthFlowView {
      AuthFlowView(
        state: .init(
          phase: .disconnected, directory: .init(recentServers: urls), lastServerUrl: prefill),
        actions: spy.actions(), validator: .preview)
    }

    @Test("Directory responses keep the active field editor, marked text and the latest actions")
    func retainedEditing() async throws {
      let old = AuthSpy()
      let latest = AuthSpy()
      let current = "https://team.example.com"
      let another = "https://another.example.com"
      let screen = OffscreenWindow(
        flow(spy: old, urls: [current], prefill: current), width: 520, height: 720)
      defer { screen.close() }
      let field = try #require(screen.fields.first)
      try screen.click(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      let position = NSRange(location: current.utf16.count, length: 0)
      editor.setMarkedText(
        "編", selectedRange: NSRange(location: 1, length: 0), replacementRange: position)
      let marked = editor.markedRange()
      screen.host.rootView = flow(spy: latest, urls: [another, current], prefill: current)
      await screen.settleTasks()
      #expect(field.currentEditor() === editor && editor.hasMarkedText())
      #expect(editor.markedRange() == marked && editor.string == current + "編")
      editor.unmarkText()
      let end = NSRange(location: 0, length: editor.string.utf16.count)
      editor.setSelectedRange(end)
      editor.insertText(another, replacementRange: end)
      try screen.pressReturn()
      #expect(old.log.isEmpty && latest.log == ["connect \(another)"])
    }

    @Test("A saved server retains focus and a previously opened menu calls the current actions")
    func savedRow() async throws {
      let previous = AuthSpy()
      let latest = AuthSpy()
      let url = "https://chosen.example.com"
      let screen = OffscreenWindow(
        flow(spy: previous, urls: [url], prefill: url), width: 520, height: 720)
      defer { screen.close() }
      await screen.settleTasks()
      let primary = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "auth.recent-server"
        })
      let bounds = primary.convert(primary.bounds, to: screen.host)
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: bounds.midX, y: bounds.midY)))
      #expect(screen.window.makeFirstResponder(primary))
      screen.host.rootView = flow(
        spy: latest, urls: ["https://another.example.com", url], prefill: url)
      await screen.settleTasks()
      #expect(screen.window.firstResponder === primary)
      try screen.choose("Forget Server", in: menu)
      #expect(primary.accessibilityLabel()?.contains("chosen.example.com") == true)
      try screen.press(keyCode: 49, characters: " ")
      #expect(previous.log.isEmpty && latest.log == ["forget \(url)", "connect \(url)"])
    }

    @Test("Compact and right-to-left buttons fit and keep their primary and cancel actions")
    func compactLayout() throws {
      let spy = AuthSpy()
      var returns = 0
      let picker = ServerPickerView(
        directory: .init(), prefill: "", banner: nil, validator: .preview, actions: spy.actions(),
        back: { returns += 1 })
      let screen = OffscreenWindow(
        picker.environment(\.layoutDirection, .rightToLeft).environment(
          \.horizontalSizeClass, .regular), width: 360, height: 420)
      defer { screen.close() }
      let buttons = screen.allViews.compactMap { $0 as? NSButton }
      let connect = try #require(buttons.first { $0.accessibilityIdentifier() == "auth.connect" })
      let back = try #require(buttons.first { $0.accessibilityIdentifier() == "auth.back" })
      #expect(connect.frame.maxX <= back.frame.minX)
      screen.host.rootView = picker.environment(\.layoutDirection, .rightToLeft).environment(
        \.horizontalSizeClass, .compact)
      screen.settle()
      #expect(connect.frame.width == back.frame.width && connect.frame.maxY < back.frame.minY)
      try screen.pressEscape()
      #expect(returns == 1 && spy.log.isEmpty)
    }

    @Test(
      "A connection error fits above the active URL editor and keeps the server reason selectable")
    func bannerAndDraft() throws {
      let spy = AuthSpy()
      let current = "https://team.example.com"
      func picker(_ banner: AuthBanner?) -> ServerPickerView {
        ServerPickerView(
          directory: .init(), prefill: current, banner: banner, validator: .preview,
          actions: spy.actions())
      }
      let screen = OffscreenWindow(picker(nil), width: 300, height: 700)
      defer { screen.close() }
      let field = try #require(screen.fields.first)
      try screen.click(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      let selection = NSRange(location: 8, length: 4)
      editor.setSelectedRange(selection)
      let source = "**Access** \u{202E}denied\nAsk the server owner for an invitation."
      screen.host.rootView = picker(
        .error(.init(category: .auth, message: "Sign-in refused.", serverReason: source)))
      screen.settle()
      let reason = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityIdentifier() == "auth.server-reason"
        })
      #expect(reason.isSelectable && !reason.isEditable)
      #expect(reason.stringValue == ServerText.escaped(source))
      let font = try #require(reason.font)
      #expect(reason.frame.height > font.pointSize * 2)
      let reasonFrame = reason.convert(reason.bounds, to: screen.host)
      let fieldFrame = field.convert(field.bounds, to: screen.host)
      #expect(!reasonFrame.intersects(fieldFrame))
      #expect(editor === field.currentEditor() && editor.selectedRange() == selection)
      screen.host.rootView = picker(nil)
      screen.settle()
      #expect(unsafe reason.window == nil)
      #expect(editor === field.currentEditor() && editor.string == current)
    }

    @Test("An incoming prefill waits for active composition and then replaces the draft")
    func prefillDuringComposition() async throws {
      let spy = AuthSpy()
      let updated = "https://changed.example.com"
      let screen = OffscreenWindow(flow(spy: spy, urls: [], prefill: ""), width: 480, height: 420)
      defer { screen.close() }
      let field = try #require(screen.fields.first)
      try screen.click(field)
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.setMarkedText(
        "編", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: 0, length: 0))
      screen.host.rootView = flow(spy: spy, urls: [], prefill: updated)
      await screen.settleTasks()
      #expect(editor.hasMarkedText() && editor.string == "編")
      editor.insertText("編集", replacementRange: editor.markedRange())
      await screen.settleTasks()
      #expect(editor.string == updated)
    }
  }
#endif
