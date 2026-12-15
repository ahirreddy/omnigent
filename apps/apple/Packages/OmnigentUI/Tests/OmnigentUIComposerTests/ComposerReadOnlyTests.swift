#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// A session that takes no messages (read-only, archived, closed): its editor takes no typing.
  @Suite("Composer: a session that takes no messages", .serialized)
  @MainActor
  struct ComposerReadOnlyTests {
    private let log = ComposerActionLog()

    private var readOnly: ComposerViewState {
      var state = ComposerSamples.idle
      state.availability = .unavailable(reason: "You can read this session but not send to it.")
      return state
    }

    @Test("a composer that opens read-only takes no typing")
    func opensReadOnly() throws {
      let model = ComposerScreenModel(state: readOnly)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.type("locked")
      #expect(model.draft.isEmpty)
      #expect(log.events.isEmpty)
    }

    @Test(
      "A read-only reader can open a fork without sending from either composer",
      arguments: [ComposerLayoutStyle.card, .touch], [false, true])
    func forkToContinue(layout: ComposerLayoutStyle, cli: Bool) throws {
      var state = readOnly
      state.isReadOnly = true
      var actions = log.actions
      var forkCount = 0
      actions.extras.forkToContinue = { forkCount += 1 }
      let draft = NativeValue.constant("Draft on the original")
      var context = NativeViewContext()
      context.composerLayoutStyle = layout
      let view =
        if cli {
          CLIComposer(draft: draft, state: state, actions: actions).makeView(in: context)
        } else {
          ComposerView(draft: draft, state: state, actions: actions).makeView(in: context)
        }
      let screen = OffscreenWindow(view)
      defer { screen.close() }
      try screen.clickElement("composer-fork-to-continue")
      #expect(forkCount == 1)
      #expect(log.events.isEmpty)
    }

    @Test("a composer that turns read-only while it has the keyboard stops taking typing")
    func turnsReadOnly() async throws {
      let model = ComposerScreenModel(state: ComposerSamples.idle)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.type("a")
      #expect(model.draft == "a")

      model.state = readOnly
      await screen.settleTasks()
      try screen.type("b")
      #expect(model.draft == "a")
      // A click on the editor does not give it the keyboard back.
      screen.focusEditor()
      try screen.type("c")
      #expect(model.draft == "a")
    }

    @Test("a composer shown while its session loads takes the keyboard once it has loaded")
    func focusWaitsForLoading() async throws {
      var loading = ComposerSamples.idle
      loading.availability = .unavailable(reason: "Waiting for the session to load\u{2026}")
      let model = ComposerScreenModel(state: loading)
      let screen = OffscreenWindow(ComposerScreen(model: model, actions: log.actions))
      defer { screen.close() }
      // Showing asks for the keyboard a moment later, while the editor still takes no input.
      // That wait is the composer's own sleep, which only real time outlasts.
      try await Task.sleep(for: .milliseconds(300))
      await screen.settleTasks()
      try screen.type("a")
      #expect(model.draft.isEmpty)

      model.state = ComposerSamples.idle
      await screen.settleTasks()
      _ = await screen.waitUntil { screen.window.firstResponder is NSTextView }
      try screen.type("b")
      #expect(model.draft == "b", "with no click on the editor")
    }

    @Test("a text field that took the keyboard while the session loaded keeps it")
    func owedFocusLeavesAFieldAlone() {
      #expect(OwedFocus.isFree(firstResponder: nil))
      #expect(OwedFocus.isFree(firstResponder: NSView()))
      #expect(!OwedFocus.isFree(firstResponder: NSTextView()), "a rename field's editor")
    }

    @Test("a composer that becomes available again takes typing")
    func turnsEditable() async throws {
      let model = ComposerScreenModel(state: readOnly)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      model.state = ComposerSamples.idle
      await screen.settleTasks()
      screen.focusEditor()
      try screen.type("a")
      #expect(model.draft == "a")
    }
  }
#endif
