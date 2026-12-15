#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The pill's buttons, by real clicks. In reading order: Stop while running, Send once there
  /// is a draft, Mic. A disabled Stop or Send isn't in `buttons`, which proves it can't be pressed.
  @Suite("Composer: Send, Stop, Mic and Add", .serialized)
  @MainActor
  struct ComposerControlTests {
    private let log = ComposerActionLog()

    /// A state with nothing under the pill, so the pill's controls are the only ones.
    private func bare(_ change: (inout ComposerViewState) -> Void = { _ in }) -> ComposerViewState {
      var state = ComposerViewState()
      change(&state)
      return state
    }

    @Test("Send appears with a draft and sends on click")
    func sendAppearsWithDraft() async throws {
      let model = ComposerScreenModel(state: bare())
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      #expect(screen.buttons.count == 1)
      model.draft = "hello"
      await screen.settleTasks()
      #expect(screen.buttons.count == 2)
      try screen.tapButton(0)
      #expect(log.events == ["send"])
    }

    @Test("a click on a blocked Send does nothing")
    func sendBlocked() async throws {
      // Without a queue, a second message cannot wait behind the one being sent.
      var unqueued = log.actions
      unqueued.extras.queueDraft = nil
      let blocks: [(ComposerActions, (inout ComposerViewState) -> Void)] = [
        (log.actions, { $0.availability = .unavailable(reason: "Host offline") }),
        (log.actions, { $0.delivery = .uncertain(message: "Unknown") }),
        (unqueued, { $0.delivery = .sending }),
      ]
      for (actions, block) in blocks {
        let model = ComposerScreenModel(draft: "hello", state: bare())
        let screen = openComposer(model, actions)
        defer { screen.close() }
        let send = try #require(screen.buttons.first)
        block(&model.state)
        await screen.settleTasks()
        try screen.click(CGPoint(x: send.midX, y: send.midY))
        #expect(!log.events.contains("send"))
      }
    }

    @Test("text typed while a message is on its way can be sent, with no progress in its way")
    func sendDuringASend() throws {
      let model = ComposerScreenModel(draft: "and this", state: bare { $0.delivery = .sending })
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      #expect(!screen.allViews.contains { $0 is NSProgressIndicator })
      try screen.tapButton(0)
      #expect(log.events == ["send"])
    }

    @Test("Send shows progress while sending, even with no draft left")
    func sendingShowsProgress() throws {
      let model = ComposerScreenModel(state: bare { $0.delivery = .sending })
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      #expect(screen.allViews.contains { $0 is NSProgressIndicator })
    }

    @Test("Stop stays in reach while running and calls interrupt")
    func stopClick() throws {
      let model = ComposerScreenModel(state: bare { $0.isRunning = true })
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.tapButton(0)
      #expect(log.events == ["stop"])
    }

    @Test("Stop stops once: a second click during the interrupt does nothing")
    func stopDisabled() async throws {
      let model = ComposerScreenModel(state: bare { $0.isRunning = true })
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      let stop = try #require(screen.buttons.first)
      model.state.isStopping = true
      await screen.settleTasks()
      #expect(screen.allViews.contains { $0 is NSProgressIndicator })
      try screen.click(CGPoint(x: stop.midX, y: stop.midY))
      #expect(log.events.isEmpty)
    }

    @Test("Stop can't be pressed where the host can't interrupt")
    func stopUnavailable() throws {
      var actions = log.actions
      actions.interrupt = nil
      let model = ComposerScreenModel(state: bare { $0.isRunning = true })
      let screen = openComposer(model, actions)
      defer { screen.close() }
      #expect(screen.buttons.count == 1, "only Mic")
    }

    @Test("Command-Period is Stop's shortcut")
    func stopShortcut() throws {
      let model = ComposerScreenModel(state: bare { $0.isRunning = true })
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      let handled = try screen.pressShortcut(keyCode: 47, characters: ".", modifiers: .command)
      #expect(handled)
      #expect(log.events == ["stop"])
    }

    @Test("Mic starts the Mac's dictation; Option-Command-V is its shortcut")
    func dictation() async throws {
      let model = ComposerScreenModel(state: bare())
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      DictationStub.count = 0
      try screen.tapButton(0)
      #expect(try await screen.eventually { DictationStub.count == 1 })
      let handled = try screen.pressShortcut(
        keyCode: 9, characters: "v", modifiers: [.command, .option])
      #expect(handled)
      #expect(try await screen.eventually { DictationStub.count == 2 })
      #expect(log.events.isEmpty)
    }

    @Test("Mic is disabled where the composer takes no input")
    func dictationDisabled() throws {
      let state = bare { $0.availability = .unavailable(reason: "Archived") }
      let model = ComposerScreenModel(state: state)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      let started = DictationStub.count
      let mic = try #require(
        screen.allViews.compactMap { $0 as? ComposerEditorButtonView }
          .first { $0.accessibilityIdentifier() == "composer-mic" })
      #expect(!mic.isEnabled)
      try screen.click(mic)
      screen.settle()
      #expect(DictationStub.count == started)
    }

    @Test("Shift-Command-E expands the editor and again collapses it")
    func expandShortcut() async throws {
      let model = ComposerScreenModel(state: bare())
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      let editorHeight = { screen.textView?.enclosingScrollView?.frame.height ?? 0 }
      let collapsed = editorHeight()
      let expanded = try screen.pressShortcut(
        keyCode: 14, characters: "e", modifiers: [.command, .shift])
      #expect(expanded)
      #expect(await screen.waitUntil { editorHeight() > collapsed * 3 })
      _ = try screen.pressShortcut(keyCode: 14, characters: "e", modifiers: [.command, .shift])
      #expect(await screen.waitUntil { editorHeight() < collapsed + 1 })
    }

    private func transcript(
      _ model: ComposerScreenModel, style: TranscriptStyle, actions: ComposerActions
    ) -> OffscreenWindow<NSView> {
      let host = TranscriptComposer(
        draft: ComposerDraft(NativeValue.constant(model).draft), state: model.state,
        actions: actions, focusRequest: 0, hasTextChanged: { _ in })
      var context = NativeViewContext()
      context.transcriptAppearance = TranscriptAppearance(style: style)
      return OffscreenWindow(host.makeView(in: context), width: 320, height: 520)
    }

    @Test("Long drafts keep their full editable text when the measured height is capped")
    func editorGrows() async throws {
      for style in TranscriptStyle.allCases {
        let model = ComposerScreenModel(state: bare())
        let screen = transcript(model, style: style, actions: log.actions)
        defer { screen.close() }
        let editor = try #require(screen.textView)
        let height = { editor.enclosingScrollView?.frame.height ?? 0 }
        let one = height()
        model.draft = "1\n2\n3"
        #expect(await screen.waitUntil { height() > one * 2 })
        for ending in ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}"] {
          model.draft = "1"
          #expect(await screen.waitUntil { height() == one })
          model.draft = "1\(ending)2\(ending)"
          #expect(await screen.waitUntil { height() > one * 2 })
        }
        model.draft = String(repeating: "line\n", count: 100)
        #expect(await screen.waitUntil { editor.string == model.draft })
        let capped = height()
        #expect(capped > one * 3 && capped < 300)
        for separator in [" ", "\n"] {
          model.draft = String(repeating: "wrapped text" + separator, count: 500) + "end"
          #expect(await screen.waitUntil { editor.string == model.draft })
          #expect(height() == capped)
        }
        model.draft = "short"
        #expect(await screen.waitUntil { editor.string == "short" && height() == one })
      }
    }

    @Test("the Add menu offers attachments and the session's actions")
    func addMenu() throws {
      let model = ComposerScreenModel(state: bare())
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      let menu = try screen.menu(at: 0)
      let titles = menuTitles(menu)
      #expect(titles.contains("Files and images\u{2026}"))
      #expect(titles.contains("Photos\u{2026}"))
      #expect(titles.contains("Start a new side chat"))
      #expect(titles.contains("Goal"))
      #expect(titles.contains("Plan"))
      try screen.choose("Start a new side chat", in: menu)
      try screen.choose("Goal", in: menu)
      try screen.choose("Plan", in: menu)
      #expect(log.events == ["sideChat", "goal", "plan"])
    }

    @Test("Add leaves out what the host can't do, and hides itself when that's everything")
    func addMenuReducesToNothing() throws {
      let actions = ComposerActions(send: {})
      let model = ComposerScreenModel(state: bare { $0.acceptsAttachments = false })
      let screen = openComposer(model, actions)
      defer { screen.close() }
      #expect(screen.menus.isEmpty)

      let noExtras = ComposerActions(send: {}, addAttachments: { _ in })
      let other = ComposerScreenModel(state: bare())
      let otherScreen = openComposer(other, noExtras)
      defer { otherScreen.close() }
      let titles = menuTitles(try otherScreen.menu(at: 0))
      #expect(titles.contains("Start a new side chat") == false)
      #expect(titles.contains("Files and images\u{2026}"))
    }

    @Test("after an uncertain send, Allow another send acknowledges it")
    func uncertainDeliveryIsAcknowledged() throws {
      let model = ComposerScreenModel(
        state: bare { $0.delivery = .uncertain(message: "It may have arrived.") })
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.tapButton(0)
      #expect(log.events == ["acknowledge"])
    }

    @Test("a failed send can be dismissed")
    func failedDeliveryIsDismissed() throws {
      let model = ComposerScreenModel(
        state: bare { $0.delivery = .failed(message: "Network down.") })
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.clickElement("composer-delivery-error-dismiss")
      #expect(log.events == ["dismissDelivery"])
      #expect(try screen.shows("Dismiss"))
      #expect(try !screen.shows("Restore message"))
    }

    @Test("a failed message the field has no room for is restored or discarded from its banner")
    func failedDeliveryOffersTheMessage() throws {
      let state = bare {
        $0.delivery = .failed(message: "Network down.")
        $0.offersUnsentMessage = true
      }
      let screen = openComposer(ComposerScreenModel(draft: "newer", state: state), log.actions)
      defer { screen.close() }
      #expect(try screen.shows("Discard message"))
      #expect(try screen.shows("Restore message"))
      try screen.clickElement("composer-delivery-error-retry")
      try screen.clickElement("composer-delivery-error-dismiss")
      #expect(log.events == ["restoreUnsent", "dismissDelivery"])
    }
  }

  #if DEBUG
    extension ComposerControlTests {
      @MainActor private final class ShellPreview {
        var reads = 0
        var refusal: String? = "Command unavailable"

        func hint(for text: String) -> ComposerShellHint? {
          reads += 1
          return text == "!pwd" ? ComposerShellHint(refusal: refusal) : nil
        }
      }

      @Test("Typing resolves the live shell hint once per composer render in either style")
      func shellHintPerRender() async throws {
        for style in TranscriptStyle.allCases {
          let model = ComposerScreenModel(state: bare())
          let preview = ShellPreview()
          var actions = log.actions
          actions.extras.shellHint = preview.hint(for:)
          let screen = transcript(model, style: style, actions: actions)
          defer { screen.close() }
          restKeyboard(screen)
          try #require(await screen.waitUntil { screen.window.firstResponder is NSTextView })
          await screen.settleTasks()
          for text in ["a", "", "!pwd"] {
            preview.reads = 0
            let renders = await RenderTally.recordingAsync {
              model.draft = text
              await screen.settleTasks()
            }["composer", default: 0]
            #expect(renders > 0)
            #expect(preview.reads == renders, "\(style) draft '\(text)'")
          }
          let before = log.events.count
          try screen.pressReturn()
          #expect(log.events.count == before)
          #expect(model.draft == "!pwd")
          preview.refusal = nil
          try screen.pressReturn()
          #expect(Array(log.events.dropFirst(before)) == ["send"])
        }
      }
    }
  #endif

  extension ComposerControlTests {
    @Test(
      "The action group keeps both buttons in a narrow pane and mirrors the caption",
      arguments: [86, 320], [false, true])
    func actionGroupWidth(width: Int, rtl: Bool) throws {
      let state = bare {
        $0.isRunning = true
        $0.canSteer = true
      }
      let rules = ComposerSendRules(state: state, draft: "follow-up", canQueue: true)
      var submitted: [ComposerSendIntent] = []
      let screen = OffscreenWindow(
        ComposerSendControls(
          state: state, rules: rules, hasDraft: true,
          perform: { submitted.append($0) }, interrupt: {}
        )
        .makeView(in: NativeViewContext().setting(\.isRightToLeft, rtl)), width: CGFloat(width),
        height: 72)
      defer { screen.close() }
      let buttons = screen.allViews.compactMap { $0 as? ComposerActionButton }
      let send = try #require(buttons.first { $0.accessibilityIdentifier() == "composer-send" })
      let stop = try #require(buttons.first { $0.accessibilityIdentifier() == "composer-stop" })
      let caption = try #require(
        screen.allViews.first { $0.accessibilityIdentifier() == "composer-send-intent" })
      #expect(caption.isHidden == (width == 86))
      #expect(rtl ? send.frame.maxX < stop.frame.minX : stop.frame.maxX < send.frame.minX)
      #expect(send.bounds.width == ComposerLayoutStyle.card.sendTarget)
      #expect(max(send.frame.maxX, stop.frame.maxX) <= CGFloat(width))
      try screen.clickElement("composer-send")
      #expect(submitted == [rules.intent])
    }

    @Test("A running turn routes the native button and its menu to the current harness intent")
    func runningNativeChoices() async throws {
      var actions = log.actions
      var delivered: [ComposerSendIntent] = []
      actions.extras.submitToHarness = {
        delivered.append($0)
        return true
      }
      let model = ComposerScreenModel(
        draft: "follow-up",
        state: bare {
          $0.isRunning = true
          $0.canSteer = true
          $0.prefersSteer = false
        })
      let screen = openComposer(model, actions)
      defer { screen.close() }
      let send = try #require(
        screen.allViews.compactMap { $0 as? ComposerActionButton }
          .first { $0.accessibilityIdentifier() == "composer-send" })
      #expect(send.accessibilityLabel() == "Queue after this turn")
      try screen.clickElement("composer-send")
      let old = try #require(send.accessibilityCustomActions()?.first)
      #expect(old.name == ComposerSendIntent.steer.label)
      #expect(old.handler?() == true)
      model.state.prefersSteer = true
      await screen.settleTasks()
      #expect(send.accessibilityLabel() == "Send now and steer")
      #expect(old.handler?() == false)
      let menu = try #require(send.menu)
      #expect(menu.items.first?.title == ComposerSendIntent.queue.label)
      menu.performActionForItem(at: 0)
      model.state.availability = .unavailable(reason: "Waiting for host")
      await screen.settleTasks()
      #expect(!send.isEnabled)
      #expect(send.accessibilityValue() as? String == "Waiting for host")
      #expect(send.menu?.items.first?.isEnabled == false)
      #expect(delivered == [.queue, .steer, .queue])
      #expect(log.events.isEmpty)
    }
  }
#endif
