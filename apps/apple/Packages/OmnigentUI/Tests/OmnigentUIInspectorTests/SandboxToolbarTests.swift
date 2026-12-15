#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The sandbox control among the conversation's real toolbar items, in a window with a
  /// titlebar.
  @Suite("Conversation toolbar: sandbox status", .serialized)
  @MainActor
  struct SandboxToolbarTests {
    private let log = HostLog()

    init() {
      SystemSideEffects.reset()
    }

    private func titled(_ sandbox: SandboxStatusState?) async throws -> OffscreenWindow<NSView> {
      var state = ConversationViewState(
        header: TranscriptFixture.header, rows: [TranscriptFixture.answer("a")])
      state.summary = SessionSummary(id: "session-1", title: "A session")
      state.sandbox = sandbox
      let extras = ConversationExtras(sandbox: SandboxFixture.actions(log))
      return try await inspectorToolbarWindow(state: state, extras: extras)
    }

    /// The accessibility identifiers under `root`, itself included.
    private func identifiers(under root: NSObject) -> Set<String> {
      var found: Set<String> = []
      var pending: [Any] = [root]
      while let next = pending.popLast() {
        guard let element = next as? NSObject else { continue }
        if element.responds(to: NSSelectorFromString("accessibilityIdentifier")),
          let identifier = element.value(forKey: "accessibilityIdentifier") as? String
        {
          found.insert(identifier)
        }
        if element.responds(to: NSSelectorFromString("accessibilityChildren")) {
          pending.append(contentsOf: element.value(forKey: "accessibilityChildren") as? [Any] ?? [])
        }
      }
      return found
    }

    /// The shown toolbar item holding the sandbox control, and every identifier it exposes.
    private func sandboxItem(
      _ screen: OffscreenWindow<NSView>
    ) throws -> (view: NSView, identifiers: Set<String>)? {
      try screen.withAccessibilityTree {
        for item in screen.window.toolbar?.items ?? [] where item.isVisible {
          guard let view = item.view else { continue }
          let found = identifiers(under: view)
          if found.contains("header-sandbox") { return (view, found) }
        }
        return nil
      }
    }

    @Test("A sandbox session's titlebar shows the control with its mark; a click opens the panel")
    func shown() async throws {
      var sandbox = SandboxFixture.state(.resting, "Asleep")
      sandbox.hint = "The next message wakes it."
      let screen = try await titled(sandbox)
      defer { screen.close() }
      let item = try #require(try sandboxItem(screen), "the toolbar has no sandbox control")
      #expect(item.identifiers.contains("sandbox-mark-resting"))
      #expect(screen.popoverWindow == nil)
      try screen.click(item.view)
      #expect(await screen.waitUntil { screen.popoverWindow != nil })
      let panel = try #require(screen.popoverWindow?.contentView)
      let shown = try screen.shownText(under: panel)
      for text in ["Modal Sandbox", "Asleep", "The next message wakes it.", "Wake", "Stop Agent"] {
        #expect(shown.contains { $0.contains(text) }, "\(text) in \(shown)")
      }
    }

    @Test("A session without a sandbox has no sandbox control at all")
    func absent() async throws {
      let screen = try await titled(nil)
      defer { screen.close() }
      #expect(try sandboxItem(screen) == nil)
    }
  }
#endif
