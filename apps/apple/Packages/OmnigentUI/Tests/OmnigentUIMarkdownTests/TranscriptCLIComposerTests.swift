#if os(macOS)
  import AppKit
  import Observation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Observable
  private final class FocusRequests {
    var count = 0
    var isHidden = false
  }

  /// A composer whose focus requests and tab visibility a test changes from outside.
  private final class FocusRequestHost: NativeSlot {
    private let observation = NativeObservation()

    init(requests: FocusRequests, active: Bool = true) {
      super.init(frame: .zero)
      observation.observe { [weak self] in
        guard let self else { return }
        var context = NativeViewContext(view: self)
        context.isTabContentHidden = requests.isHidden
        context.isActiveTabPane = active
        let composer = CLIComposer(
          draft: .constant(""), state: ComposerViewState(), actions: ComposerActions(send: {}),
          focusRequest: requests.count)
        if let content {
          composer.update(content, in: context)
        } else {
          content = composer.makeView(in: context)
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  @Suite("CLI composer", .serialized)
  @MainActor
  struct TranscriptCLIComposerTests {
    private let log = HostLog()

    init() {
      SystemSideEffects.reset()
    }

    private func composer(
      _ state: ComposerViewState = ComposerViewState(), actions: ComposerActions? = nil,
      layoutStyle: ComposerLayoutStyle = .card, layout: LayoutWidth = .regular,
      draft: String = "", width: CGFloat = 800
    ) throws -> OffscreenWindow<NSView> {
      let log = self.log
      return try cliComposerScreen(
        state, actions: actions ?? ComposerActions(send: { log.add("send") }),
        layoutStyle: layoutStyle, layout: layout, draft: draft, width: width)
    }

    private func editor(on screen: OffscreenWindow<NSView>) throws -> NSTextView {
      try #require(screen.allViews.compactMap { $0 as? NSTextView }.first)
    }

    // MARK: Typing and sending

    @Test("The placeholder gives way to typing, and Return sends what was typed")
    func typeAndSend() async throws {
      let screen = try composer(ComposerViewState(placeholder: "Ask anything"))
      defer { screen.close() }
      let input = try #require(try editor(on: screen) as? MacComposerTextEditor.Input)
      #expect(input.string.isEmpty)
      #expect(input.placeholder?.string == "Ask anything")
      #expect(await screen.waitUntil { screen.window.firstResponder is NSTextView })
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.entries.isEmpty)
      try screen.type("hello")
      #expect(input.string == "hello")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.entries == ["send"])
    }

    @Test("A plain Tab with no suggestions acts on nothing")
    func plainTab() async throws {
      let screen = try composer(draft: "a")
      defer { screen.close() }
      _ = await screen.waitUntil { screen.window.firstResponder is NSTextView }
      try screen.press(keyCode: 48, characters: "\t")
      #expect(log.entries.isEmpty)
    }

    @Test("On the Mac the band shows Add alone, on hover or focus, and it adds no height")
    func hoverControls() async throws {
      let log = self.log
      var actions = ComposerActions(send: { log.add("send") })
      actions.addAttachments = { _ in log.add("attach") }
      let screen = try composer(actions: actions, draft: "ready")
      defer { screen.close() }
      // Focus shows the control too: the keyboard is given up to count the idle band.
      restKeyboard(screen)
      try #require(await screen.waitUntil { screen.window.firstResponder is NSTextView })
      restKeyboard(screen)
      await screen.settleTasks()
      let idle = screen.controlFrames.count
      let lines = try editor(on: screen)
      let band = lines.convert(lines.bounds, to: screen.host)
      let tracker = try #require(screen.allViews.compactMap { $0 as? ComposerHover }.first)
      try tracker.hoveredByPointer(true)
      await screen.settleTasks()
      let revealed = screen.controlFrames
      #expect(revealed.count == idle + 1, "Add, with no Send or Stop beside it")
      // The band is as tall as it was without the control: its text has not moved up or down.
      let hovered = lines.convert(lines.bounds, to: screen.host)
      #expect(hovered.minY == band.minY && hovered.height == band.height, "\(hovered) \(band)")
      _ = screen.window.makeFirstResponder(lines)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.entries == ["send"], "Return sends")
      _ = screen.window.makeFirstResponder(nil)
      try tracker.hoveredByPointer(false)
      await screen.settleTasks()
      #expect(screen.controlFrames.count == idle)
    }

    @Test("Touch always shows its controls")
    func touchControls() throws {
      let screen = try composer(layoutStyle: .touch, draft: "ready")
      defer { screen.close() }
      try screen.clickElement("composer-send")
      #expect(log.entries == ["send"])
    }

    @Test("A session that can't send doesn't send, whatever is typed")
    func unavailableDoesNotSend() async throws {
      let screen = try composer(ComposerViewState(availability: .unavailable(reason: "Offline")))
      defer { screen.close() }
      try await outlastFocusWait(screen)
      #expect(try !editor(on: screen).isEditable)
      try screen.type("x")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(log.entries.isEmpty)
    }

    @Test("A session that can't send doesn't take typing")
    func unavailableEditorIsLocked() async throws {
      let screen = try composer(ComposerViewState(availability: .unavailable(reason: "Offline")))
      defer { screen.close() }
      try await outlastFocusWait(screen)
      #expect(try !editor(on: screen).isEditable)
      try screen.type("x")
      #expect(try editor(on: screen).string.isEmpty)
    }

    // MARK: Focus

    /// Outlasts the composer's short wait before it takes the keyboard, in real time: a settle
    /// returns before a product's sleep ends.
    private func outlastFocusWait(_ screen: OffscreenWindow<NSView>) async throws {
      try await Task.sleep(for: .milliseconds(200))
      await screen.settleTasks()
    }

    @Test("The composer takes the keyboard when it comes on screen")
    func focusOnShowing() async throws {
      let screen = try composer()
      defer { screen.close() }
      restKeyboard(screen)
      #expect(!(screen.window.firstResponder is NSTextView))
      #expect(await screen.waitUntil { screen.window.firstResponder is NSTextView })
    }

    @Test("A composer in a hidden tab or an inactive pane leaves the keyboard alone")
    func noFocusWhenNotShowing() async throws {
      for (isHidden, isActive) in [(true, true), (false, false)] {
        let requests = FocusRequests()
        requests.isHidden = isHidden
        let screen = transcriptScreen(
          FocusRequestHost(requests: requests, active: isActive))
        defer { screen.close() }
        try await outlastFocusWait(screen)
        #expect(!(screen.window.firstResponder is NSTextView), "\(isHidden) \(isActive)")
      }
    }

    @Test("A menu command focuses the editor even in an inactive pane")
    func focusRequest() async throws {
      let requests = FocusRequests()
      let screen = transcriptScreen(
        FocusRequestHost(requests: requests, active: false))
      defer { screen.close() }
      try await outlastFocusWait(screen)
      #expect(!(screen.window.firstResponder is NSTextView))
      requests.count += 1
      try await letTasksRun(screen)
      #expect(screen.window.firstResponder is NSTextView)
    }

    @Test("A kept tab that leaves the screen gives up the keyboard")
    func hiddenTabGivesUpFocus() async throws {
      let requests = FocusRequests()
      let screen = transcriptScreen(FocusRequestHost(requests: requests))
      defer { screen.close() }
      #expect(await screen.waitUntil { screen.window.firstResponder is NSTextView })
      requests.isHidden = true
      try await letTasksRun(screen)
      #expect(!(screen.window.firstResponder is NSTextView))
    }

    @Test("A tab hidden while its composer waits to take the keyboard never takes it")
    func hiddenBeforeTakingTheKeyboard() async throws {
      let requests = FocusRequests()
      let screen = transcriptScreen(FocusRequestHost(requests: requests))
      defer { screen.close() }
      // The composer's wait has begun when the tab leaves the screen, which ends the wait. No
      // time passes between the two: the update that hides the tab runs as this test next waits.
      for _ in 0..<3 { await Task.yield() }
      requests.isHidden = true
      try await outlastFocusWait(screen)
      #expect(!(screen.window.firstResponder is NSTextView))
    }

    @Test("A read-only session on touch shows why instead of an editor")
    func readOnlyTouch() throws {
      var state = ComposerViewState(availability: .unavailable(reason: "Shared with you"))
      state.isReadOnly = true
      let touch = try composer(state, layoutStyle: .touch)
      defer { touch.close() }
      #expect(try touch.shows("Shared with you"))
      #expect(touch.allViews.compactMap { $0 as? NSTextView }.isEmpty)
      let card = try composer(state)
      defer { card.close() }
      #expect(!card.allViews.compactMap { $0 as? NSTextView }.isEmpty)
    }

    @Test("A failed send shows above the band and can be dismissed")
    func deliveryFailure() throws {
      let screen = try composer(
        ComposerViewState(delivery: .failed(message: "The server refused it")),
        actions: ComposerActions(
          send: {}, dismissDeliveryError: { [log] in log.add("dismissed") }))
      defer { screen.close() }
      #expect(try screen.shows("The server refused it"))
      try screen.clickControl(at: 1)
      #expect(log.entries == ["dismissed"])
    }

    @Test("A failed message the field has no room for can be restored from its banner")
    func deliveryFailureOffersTheMessage() throws {
      var state = ComposerViewState(delivery: .failed(message: "The server refused it"))
      state.offersUnsentMessage = true
      var actions = ComposerActions(send: {}, dismissDeliveryError: {})
      actions.extras.restoreUnsent = { [log] in log.add("restored") }
      let screen = try composer(state, actions: actions)
      defer { screen.close() }
      #expect(try screen.shows("Discard message"))
      try screen.clickControl(at: 2)
      #expect(log.entries == ["restored"])
    }

    @Test("Queued messages show above the band")
    func queue() throws {
      let screen = try composer(
        ComposerViewState(queue: [QueuedMessage(id: "q", text: "and then this")]))
      defer { screen.close() }
      #expect(try screen.shows("and then this"))
    }

    // MARK: Choosing the composer

    @Test("The screen's composer follows the style and reports when the draft gains text")
    func transcriptComposer() throws {
      let defaults = try #require(UserDefaults(suiteName: "cli-composer-\(UUID().uuidString)"))
      let preferences = TranscriptPreferences(defaults: defaults)
      var reported: [Bool] = []
      var text = "   "
      let draft = ComposerDraft(get: { text }, set: { text = $0 })
      func screen(_ style: TranscriptStyle) -> OffscreenWindow<NSView> {
        transcriptScreen(
          { context in
            TranscriptComposer(
              draft: draft, state: ComposerViewState(), actions: ComposerActions(send: {}),
              focusRequest: 0, hasTextChanged: { reported.append($0) }
            )
            .makeView(
              in: context.setting(\.transcriptAppearance, preferences.appearance(style: style)))
          }, height: 300)
      }
      let cli = screen(.cli)
      defer { cli.close() }
      #expect(reported == [false])
      #expect(try cli.shows("\u{203A}"))
      let chat = screen(.chat)
      defer { chat.close() }
      #expect(try !chat.shows("\u{203A}"))
    }

    @Test("Only whitespace isn't something to send")
    func draftText() {
      #expect(ComposerDraftText.hasText(" hi "))
      #expect(!ComposerDraftText.hasText(" \n\t"))
      #expect(!ComposerDraftText.hasText(""))
    }
  }
#endif
