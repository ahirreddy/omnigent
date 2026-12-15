#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The browser chip among the conversation's real toolbar items, in a window with a titlebar.
  @Suite("Conversation toolbar: browser chip", .serialized)
  @MainActor
  struct BrowserTargetToolbarTests {
    init() {
      SystemSideEffects.reset()
    }

    private func titled(
      _ browser: BrowserTargetState?, offersChoice: Bool = true
    ) async throws -> OffscreenWindow<NSView> {
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: [TranscriptFixture.answer("a")])
      state.summary = SessionSummary(id: "session-1", title: "A session")
      state.browserTarget = browser
      var extras = ConversationExtras()
      if offersChoice { extras.chooseBrowserTarget = { _ in } }
      return try await inspectorToolbarWindow(state: state, extras: extras)
    }

    /// What the shown chip says (its accessibility label, or a menu item's tooltip), or `nil`
    /// when the toolbar has none.
    private func chip(_ screen: OffscreenWindow<NSView>) throws -> String? {
      try screen.withAccessibilityTree {
        for item in screen.window.toolbar?.items ?? [] where item.isVisible {
          if let view = item.view, let label = label(under: view) { return label }
          if item.view == nil, item.toolTip?.hasPrefix("Browser:") == true { return item.toolTip }
        }
        return nil
      }
    }

    /// The accessibility label of the chip under `root`.
    private func label(under root: NSObject) -> String? {
      var pending: [Any] = [root]
      while let next = pending.popLast() {
        guard let element = next as? NSObject else { continue }
        if element.responds(to: NSSelectorFromString("accessibilityIdentifier")),
          element.value(forKey: "accessibilityIdentifier") as? String == "header-browser-target"
        {
          return element.value(forKey: "accessibilityLabel") as? String ?? ""
        }
        if element.responds(to: NSSelectorFromString("accessibilityChildren")) {
          pending.append(contentsOf: element.value(forKey: "accessibilityChildren") as? [Any] ?? [])
        }
      }
      return nil
    }

    @Test("The chip names the current browser where the server offers the agent browser")
    func shown() async throws {
      let screen = try await titled(BrowserTargetState(choice: .remote))
      defer { screen.close() }
      let label = try #require(try chip(screen), "the toolbar has no browser chip")
      #expect(label.contains("Agent\u{2019}s machine"), "\(label)")
    }

    @Test("No chip without the agent browser or without a way to switch")
    func absent() async throws {
      let off = try await titled(nil)
      #expect(try chip(off) == nil)
      off.close()
      let readOnly = try await titled(BrowserTargetState(choice: .auto), offersChoice: false)
      #expect(try chip(readOnly) == nil)
      readOnly.close()
    }
  }
#endif
