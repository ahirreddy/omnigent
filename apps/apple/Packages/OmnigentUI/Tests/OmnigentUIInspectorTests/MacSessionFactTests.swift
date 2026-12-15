#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite(.serialized) @MainActor
  struct MacSessionFactTests {
    @Test(
      "Info keeps its Copy button and selected failure text as status and available facts change")
    func update() async throws {
      let model = EditedValue(
        ConversationViewState(
          header: SessionHeader(
            id: "facts-session", title: "Test", failureMessage: "Keep this selection"),
          rows: []))
      let view = SessionInspectorView(state: model.value).makeView()
      let screen = OffscreenWindow(view, width: 320, height: 610)
      defer { screen.close() }
      await screen.settleTasks()
      let copy = try #require(screen.allViews.compactMap { $0 as? MacToolCopyButton }.first)
      let failure = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == "Keep this selection"
        })
      #expect(failure.isSelectable)
      #expect(screen.window.makeFirstResponder(copy))
      model.value.header.settings = SessionSettings(harness: "codex", baseModel: "Late model")
      SessionInspectorView(state: model.value).update(view, in: .init())
      await screen.settleTasks()
      #expect(screen.window.firstResponder === copy)
      #expect(try #require(screen.allViews.compactMap { $0 as? MacToolCopyButton }.first) === copy)
      #expect(copy.accessibilityRole() == .button)
      #expect(copy.accessibilityPerformPress())
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "facts-session")
      #expect(copy.accessibilityLabel() == "Copied")
      failure.selectText(nil)
      let editor = try #require(failure.currentEditor())
      editor.selectedRange = NSRange(location: 5, length: 4)
      model.value.header.status = .running
      SessionInspectorView(state: model.value).update(view, in: .init())
      await screen.settleTasks()
      #expect(failure.currentEditor() === editor)
      #expect(editor.selectedRange == NSRange(location: 5, length: 4))
      let status = try #require(
        screen.allViews.compactMap { $0 as? MacSessionFactRow }.first {
          $0.factID == "status"
        })
      #expect(status.accessibilityLabel() == "Status")
      #expect(status.accessibilityValue() as? String == "Running")
    }

    @Test("Narrow right-to-left session metadata wraps without covering the copy target")
    func rightToLeft() async throws {
      let state = ConversationViewState(
        header: SessionHeader(
          id: "a-session-with-a-long-identifier-and-several-value-components", title: "Test",
          failureMessage:
            "There were several problems opening one of the remote files. Please try again later."
        ), rows: [])
      var context = NativeViewContext()
      context.layoutDirection = .rightToLeft
      let screen = OffscreenWindow(
        SessionInspectorView(state: state).makeView(in: context), width: 290, height: 540)
      defer { screen.close() }
      await screen.settleTasks()
      let rows = screen.allViews.compactMap { $0 as? MacSessionFactRow }
      let id = try #require(rows.first { $0.factID == "id" })
      let failure = try #require(rows.first { $0.factID == "failure" })
      let copy = try #require(id.subviews.compactMap { $0 as? NSButton }.first)
      let value = try #require(
        id.subviews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == state.header.id
        })
      #expect(copy.frame.width >= Theme.Control.target)
      #expect(copy.frame.maxX <= value.frame.minX)
      #expect(failure.bounds.height > id.bounds.height)
      #expect(id.accessibilityChildren()?.contains { ($0 as? NSButton) === copy } == true)
    }
  }
#endif
