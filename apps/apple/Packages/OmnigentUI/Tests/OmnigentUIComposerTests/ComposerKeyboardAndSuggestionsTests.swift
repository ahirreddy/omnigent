#if os(macOS)
  import enum OmnigentCoreFFI.AttachmentKind
  import struct OmnigentCoreFFI.SlashCommand
  import AppKit
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Composer: typing and sending from the keyboard", .serialized)
  @MainActor
  struct ComposerKeyTests {
    private let log = ComposerActionLog()

    private func with(_ change: (inout ComposerViewState) -> Void) -> ComposerViewState {
      var state = ComposerSamples.idle
      change(&state)
      return state
    }

    @Test("typed text reaches the draft and Return sends it; blank and Shift/Option-Return do not")
    func typeAndSend() throws {
      let model = ComposerScreenModel(state: ComposerSamples.idle)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.pressReturn()
      #expect(log.events.isEmpty)
      try screen.type("hi \u{1F600}")
      #expect(model.draft == "hi \u{1F600}")
      try screen.pressReturn(.shift)
      try screen.pressReturn(.option)
      #expect(log.events.isEmpty)
      try screen.pressReturn()
      #expect(log.events == ["send"])
    }

    @Test("Command-Return setting and pending Approve shortcut ownership")
    func commandReturnSetting() throws {
      var state = ComposerSamples.idle
      state.submitWithCommandReturn = true
      let model = ComposerScreenModel(draft: "line", state: state)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.pressReturn()
      #expect(log.events.isEmpty)
      try screen.pressReturn(.command)
      #expect(log.events == ["send"])

      log.events = []
      let owned = openComposer(
        ComposerScreenModel(draft: "line", state: ComposerSamples.idle), log.actions,
        owner: .approve)
      defer { owned.close() }
      try owned.pressReturn(.command)
      #expect(log.events.isEmpty)
      try owned.pressReturn()
      #expect(log.events == ["send"])
    }

    @Test("blocked sends stay in the draft; Return during a send queues only when a queue exists")
    func blockedAndInFlightSends() throws {
      let blocked: [ComposerViewState] = [
        with { $0.delivery = .uncertain(message: "Unknown") },
        with {
          $0.attachments = [
            DraftAttachment(id: "a", title: "a.png", kind: .image, state: .uploading(progress: 0.5))
          ]
        },
      ]
      for state in blocked {
        let screen = openComposer(ComposerScreenModel(draft: "text", state: state), log.actions)
        defer { screen.close() }
        try screen.pressReturn()
        #expect(log.events.isEmpty)
      }

      var unqueued = log.actions
      unqueued.extras.queueDraft = nil
      let alone = openComposer(
        ComposerScreenModel(draft: "text", state: with { $0.delivery = .sending }), unqueued)
      defer { alone.close() }
      try alone.pressReturn()
      #expect(log.events.isEmpty)

      let queued = openComposer(
        ComposerScreenModel(draft: "text", state: with { $0.delivery = .sending }), log.actions)
      defer { queued.close() }
      try queued.pressReturn()
      #expect(log.events == ["send"])
    }

    @Test("mid-turn Return steers or joins queue; Option-Command-Return toggles and Command-Return sends all")
    func steerQueueAndSendAll() throws {
      let running = with {
        $0.isRunning = true
        $0.canSteer = true
      }
      let screen = openComposer(ComposerScreenModel(draft: "more", state: running), log.actions)
      defer { screen.close() }
      try screen.pressReturn()
      try screen.pressReturn([.command, .option])
      #expect(log.events == ["send", "queueDraft"])

      log.events = []
      var actions = log.actions
      actions.extras.history = log.history
      let queuedState = with {
        $0.isRunning = true
        $0.canSteer = true
        $0.prefersSteer = false
        $0.queue = [QueuedMessage(id: "q", text: "first")]
      }
      let model = ComposerScreenModel(draft: "typed", state: queuedState)
      let queuedScreen = openComposer(model, actions)
      defer { queuedScreen.close() }
      try queuedScreen.pressReturn()
      try queuedScreen.pressReturn([.command, .option])
      try queuedScreen.pressReturn(.command)
      #expect(log.events == ["queueDraft", "send", "queueDraft", "sendAll"])
      log.events = []
      model.draft = ""
      queuedScreen.settle()
      try queuedScreen.pressReturn(.command)
      #expect(log.events == ["sendAll"])
    }

    @Test("Esc stops a running turn once and does nothing while idle")
    func escapeStops() async throws {
      let idle = openComposer(ComposerScreenModel(state: ComposerSamples.idle), log.actions)
      defer { idle.close() }
      try idle.pressEscape()
      #expect(log.events.isEmpty)

      let model = ComposerScreenModel(state: with { $0.isRunning = true })
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.pressEscape()
      #expect(log.events == ["stop"])
      model.state.isStopping = true
      await screen.settleTasks()
      try screen.pressEscape()
      #expect(log.events == ["stop"])
    }

    @Test("Shift-Tab cycles switchable approval modes and ignores unknown ones")
    func shiftTabCycles() throws {
      let screen = openComposer(ComposerScreenModel(state: ComposerSamples.idle), log.actions)
      defer { screen.close() }
      try screen.pressTab(.shift)
      #expect(log.events == ["mode:full-access"])

      log.events = []
      let unknown = openComposer(
        ComposerScreenModel(
          state: with { $0.approvalModes = ComposerSamples.codexModes(selected: "unknown") }),
        log.actions)
      defer { unknown.close() }
      try unknown.pressTab(.shift)
      #expect(log.events.isEmpty)
    }

    @Test("a focus request gives the editor the keyboard")
    func focusRequest() async throws {
      let model = ComposerScreenModel(state: ComposerSamples.idle)
      let screen = OffscreenWindow(ComposerScreen(model: model, actions: log.actions))
      defer { screen.close() }
      try #require(screen.window.makeFirstResponder(nil))
      #expect(screen.window.firstResponder !== screen.textView)
      model.focusRequest += 1
      await screen.settleTasks()
      #expect(screen.window.firstResponder === screen.textView)
    }
  }

  @Suite("Composer: Send, Stop and Add controls", .serialized)
  @MainActor
  struct ComposerControlTests {
    private let log = ComposerActionLog()

    private func bare(_ change: (inout ComposerViewState) -> Void = { _ in }) -> ComposerViewState {
      var state = ComposerViewState()
      change(&state)
      return state
    }

    @Test("Send appears with a draft, sends on click, and stays inactive when blocked")
    func sendControl() async throws {
      let model = ComposerScreenModel(state: bare())
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      #expect(screen.buttons.count == 1)
      model.draft = "hello"
      await screen.settleTasks()
      #expect(screen.buttons.count == 2)
      try screen.tapButton(0)
      #expect(log.events == ["send"])

      log.events = []
      let send = try #require(screen.buttons.first)
      model.state.availability = .unavailable(reason: "Host offline")
      await screen.settleTasks()
      try screen.click(CGPoint(x: send.midX, y: send.midY))
      #expect(log.events.isEmpty)
    }

    @Test("Stop button and Command-Period interrupt a running turn once")
    func stopControl() async throws {
      let model = ComposerScreenModel(state: bare { $0.isRunning = true })
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.tapButton(0)
      let handled = try screen.pressShortcut(keyCode: 47, characters: ".", modifiers: .command)
      #expect(handled)
      #expect(log.events == ["stop", "stop"])

      let stop = try #require(screen.buttons.first)
      model.state.isStopping = true
      await screen.settleTasks()
      try screen.click(CGPoint(x: stop.midX, y: stop.midY))
      #expect(log.events == ["stop", "stop"])
    }

    @Test("the Add menu offers attachments and session actions and omits unavailable ones")
    func addMenu() throws {
      let screen = openComposer(ComposerScreenModel(state: bare()), log.actions)
      defer { screen.close() }
      let menu = try screen.menu(at: 0)
      let titles = menuTitles(menu)
      #expect(titles.contains("Files and images\u{2026}"))
      #expect(titles.contains("Start a new side chat"))
      try screen.choose("Start a new side chat", in: menu)
      try screen.choose("Goal", in: menu)
      try screen.choose("Plan", in: menu)
      #expect(log.events == ["sideChat", "goal", "plan"])

      let empty = openComposer(
        ComposerScreenModel(state: bare { $0.acceptsAttachments = false }),
        ComposerActions(send: {}))
      defer { empty.close() }
      #expect(empty.menus.isEmpty)
    }

    @Test("uncertain and failed delivery banners acknowledge, restore or dismiss")
    func deliveryBanners() throws {
      let uncertain = openComposer(
        ComposerScreenModel(state: bare { $0.delivery = .uncertain(message: "May have arrived.") }),
        log.actions)
      defer { uncertain.close() }
      try uncertain.tapButton(0)
      #expect(log.events == ["acknowledge"])

      log.events = []
      let state = bare {
        $0.delivery = .failed(message: "Network down.")
        $0.offersUnsentMessage = true
      }
      let failed = openComposer(ComposerScreenModel(draft: "newer", state: state), log.actions)
      defer { failed.close() }
      try failed.clickElement("composer-delivery-error-retry")
      try failed.clickElement("composer-delivery-error-dismiss")
      #expect(log.events == ["restoreUnsent", "dismissDelivery"])
    }
  }

  @Suite("Composer: suggestions and recall", .serialized)
  @MainActor
  struct ComposerSuggestionKeyTests {
    private let log = ComposerActionLog()
    private static let commands = [
      SlashCommand(name: "compact", description: "Compact the context"),
      SlashCommand(name: "clear"),
      SlashCommand(name: "skill-one", isSkill: true),
    ]

    private func state(mentions: [String] = []) -> ComposerViewState {
      var state = ComposerViewState(slashCommands: Self.commands, mentionCandidates: mentions)
      state.isRunning = true
      return state
    }

    @Test("Down/Up move highlight, Return/Tab apply command, and Esc closes before stopping")
    func commandCompletions() throws {
      let model = ComposerScreenModel(draft: "/c", state: state())
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.pressDown()
      try screen.pressReturn()
      #expect(model.draft == "/clear " && log.events.isEmpty)

      model.draft = "/"
      screen.settle()
      try screen.pressUp()
      try screen.pressReturn()
      #expect(model.draft == "/skill-one ")

      model.draft = "/"
      screen.settle()
      try screen.pressEscape()
      #expect(log.events.isEmpty)
      try screen.pressEscape()
      #expect(log.events == ["stop"])
    }

    @Test("Picking a file creates a mention chip or stays text; folders open on Return and attach on Tab")
    func mentionCompletions() throws {
      let model = ComposerScreenModel(
        draft: "see @Pa", state: state(mentions: ["Package.swift"]))
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.pressReturn()
      #expect(log.events == ["attachMention:Package.swift"] && model.draft == "see ")

      var textOnly = log.actions
      textOnly.extras.attachMention = nil
      let plainModel = ComposerScreenModel(
        draft: "@Pa", state: state(mentions: ["Package.swift"]))
      let plainScreen = openComposer(plainModel, textOnly)
      defer { plainScreen.close() }
      try plainScreen.pressTab()
      #expect(plainModel.draft == "@Package.swift ")

      log.events = []
      let folderModel = ComposerScreenModel(
        draft: "@", state: state(mentions: ["Sources/", "Sources/App.swift"]))
      let folderScreen = openComposer(folderModel, log.actions)
      defer { folderScreen.close() }
      try folderScreen.pressReturn()
      #expect(folderModel.draft == "@Sources/" && log.events.isEmpty)
      folderModel.draft = "@"
      folderScreen.settle()
      try folderScreen.pressTab()
      #expect(log.events == ["attachMention:Sources/"] && folderModel.draft.isEmpty)
    }

    @Test("Up recalls newest queued message then walks prompt history; Down returns to empty")
    func recallOrder() throws {
      log.lastQueued = "queued text"
      log.prompts = ["older", "newest"]
      var actions = log.actions
      actions.extras.history = log.history
      let model = ComposerScreenModel(state: ComposerViewState())
      let screen = openComposer(model, actions)
      defer { screen.close() }
      try screen.pressUp()
      #expect(model.draft == "queued text")
      model.draft = ""
      screen.settle()
      try screen.pressUp()
      #expect(model.draft == "newest")
      try screen.pressUp(.command)
      try screen.pressUp()
      #expect(model.draft == "older")
      try screen.pressDown(.command)
      try screen.pressDown()
      #expect(model.draft == "newest")
      try screen.pressDown()
      #expect(model.draft.isEmpty)
    }

    @Test("Recall respects typed text, quotes, and single-recall fallback")
    func recallGuards() throws {
      log.prompts = ["older"]
      var actions = log.actions
      actions.extras.history = log.history
      let typed = ComposerScreenModel(draft: "typed", state: ComposerViewState())
      let typedScreen = openComposer(typed, actions)
      defer { typedScreen.close() }
      try typedScreen.pressUp()
      #expect(typed.draft == "typed")

      var quotedState = ComposerViewState()
      quotedState.quotes = [ComposerQuote(text: "My quotation")]
      let quoted = ComposerScreenModel(state: quotedState)
      let quotedScreen = openComposer(quoted, actions)
      defer { quotedScreen.close() }
      try quotedScreen.pressUp()
      #expect(quoted.draft.isEmpty)

      let single = ComposerScreenModel(state: ComposerViewState())
      let singleScreen = openComposer(single, log.actions)
      defer { singleScreen.close() }
      try singleScreen.pressUp()
      #expect(single.draft == "older" && log.events == ["recallPrevious"])
    }
  }

  @Suite("Composer: a session that takes no messages", .serialized)
  @MainActor
  struct ComposerReadOnlyTests {
    private let log = ComposerActionLog()

    private var readOnly: ComposerViewState {
      var state = ComposerSamples.idle
      state.availability = .unavailable(reason: "You can read this session but not send to it.")
      return state
    }

    @Test("read-only transitions block typing and resume when available again")
    func readOnlyTransitions() async throws {
      let model = ComposerScreenModel(state: ComposerSamples.idle)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.type("a")
      #expect(model.draft == "a")

      model.state = readOnly
      await screen.settleTasks()
      try screen.type("b")
      #expect(model.draft == "a")

      model.state = ComposerSamples.idle
      await screen.settleTasks()
      screen.focusEditor()
      try screen.type("c")
      #expect(model.draft == "ac")
    }

    @Test(
      "A read-only reader can open a fork without sending",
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
      #expect(forkCount == 1 && log.events.isEmpty)
    }
  }
#endif
