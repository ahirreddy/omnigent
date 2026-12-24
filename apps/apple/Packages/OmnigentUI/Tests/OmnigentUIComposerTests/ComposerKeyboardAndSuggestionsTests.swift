#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing
  import UniformTypeIdentifiers

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor private func makeState(
    base: ComposerViewState = ComposerSamples.idle,
    _ edit: (inout ComposerViewState) -> Void = { _ in }
  ) -> ComposerViewState {
    var state = base
    edit(&state)
    return state
  }
  extension ComposerScreenModel {
    fileprivate func apply(
      draft: String? = nil, base: ComposerViewState = .init(),
      log: ComposerActionLog? = nil, on screen: OffscreenWindow<NSView>,
      _ edit: (inout ComposerViewState) -> Void = { _ in }
    ) async {
      log?.events = []
      if let draft { self.draft = draft }
      state = makeState(base: base, edit)
      await screen.settleTasks()
    }
  }

  @Suite("Composer: keyboard, controls & completions", .serialized)
  @MainActor struct ComposerKeyboardAndControlsTests {
    private let log = ComposerActionLog()

    @Test func keyboardSendingAndBlockedSends() async throws {
      let model = ComposerScreenModel(state: ComposerSamples.idle)
      let sending = makeState { $0.delivery = .sending }
      try await withComposer(model, log.actions) { screen in
        try screen.pressReturn()
        let emptySend = log.events.isEmpty
        try screen.type("hi \u{1F600}")
        try screen.pressReturn(.shift)
        try screen.pressReturn(.option)
        try screen.pressEscape()
        let keptDraft = model.draft == "hi \u{1F600}" && log.events.isEmpty
        try screen.pressReturn()
        try screen.pressTab(.shift)
        let sentAndCycled = log.take() == ["send", "mode:full-access"]
        await model.apply(draft: "line", base: ComposerSamples.idle, log: log, on: screen) {
          $0.submitWithCommandReturn = true
        }
        try screen.pressReturn()
        let blockedRet = log.events.isEmpty
        try screen.pressReturn(.command)
        #expect(emptySend && keptDraft && sentAndCycled && blockedRet && log.take() == ["send"])
        for blocked in [
          makeState { $0.delivery = .uncertain(message: "Unknown") },
          makeState {
            $0.attachments = [
              .init(id: "a", title: "a.png", kind: .image, state: .uploading(progress: 0.5))
            ]
          },
        ] {
          await model.apply(base: blocked, log: log, on: screen)
          try screen.pressReturn()
          #expect(log.events.isEmpty)
        }
        await model.apply(base: sending, log: log, on: screen)
        try screen.pressReturn()
        #expect(log.take() == ["send"])
      }
      var unqueued = log.actions
      unqueued.extras.queueDraft = nil
      try await withComposer(ComposerScreenModel(draft: "text", state: sending), unqueued) {
        try $0.pressReturn()
        #expect(log.events.isEmpty)
      }
      try await withComposer(
        ComposerScreenModel(
          draft: "line",
          state: makeState { $0.approvalModes = ComposerSamples.codexModes(selected: "unknown") }),
        log.actions, owner: .approve
      ) { owned in
        try owned.pressReturn(.command)
        try owned.pressTab(.shift)
        #expect(log.events.isEmpty)
        try owned.pressReturn()
        #expect(log.take() == ["send"])
      }
    }

    @Test func steerQueueFocusAndControls() async throws {
      let model = ComposerScreenModel(
        draft: "more", state: makeState { ($0.isRunning, $0.canSteer) = (true, true) })
      try await withComposer(model, log.actions) { screen in
        try screen.pressReturn()
        try screen.pressReturn([.command, .option])
        try screen.pressEscape()
        model.state.isStopping = true
        await screen.settleTasks()
        try screen.pressEscape()
        try #require(screen.window.makeFirstResponder(nil))
        let unfocused = screen.window.firstResponder !== screen.textView
        model.focusRequest += 1
        await screen.settleTasks()
        #expect(
          log.take() == ["send", "queueDraft", "stop"] && unfocused
            && screen.window.firstResponder === screen.textView)
        await model.apply(draft: "", log: log, on: screen)
        let menu = try screen.menu(at: 0)
        let titles = menuTitles(menu)
        for item in ["Start a new side chat", "Goal", "Plan"] { try screen.choose(item, in: menu) }
        #expect(
          screen.buttons.count == 1 && titles.contains("Files and images\u{2026}")
            && titles.contains("Start a new side chat")
            && log.take() == ["sideChat", "goal", "plan"])
        model.draft = "hello"
        await screen.settleTasks()
        #expect(screen.buttons.count == 2)
        try screen.tapButton(0)
        #expect(log.take() == ["send"])
        let sendFrame = try #require(screen.buttons.first)
        model.state.availability = .unavailable(reason: "Host offline")
        await screen.settleTasks()
        try screen.click(sendFrame.center)
        #expect(log.events.isEmpty)
        await model.apply(draft: "", log: log, on: screen) { $0.isRunning = true }
        try screen.tapButton(0)
        let cmdDot = try screen.pressShortcut(keyCode: 47, characters: ".", modifiers: .command)
        #expect(cmdDot && log.events == ["stop", "stop"])
        let stopFrame = try #require(screen.buttons.first)
        model.state.isStopping = true
        await screen.settleTasks()
        try screen.click(stopFrame.center)
        #expect(log.take() == ["stop", "stop"])
        await model.apply(draft: "", log: log, on: screen) { $0.acceptsAttachments = false }
        #expect(screen.menus.isEmpty)
      }
      var historyActions = log.actions
      historyActions.extras.history = log.history
      let queueModel = ComposerScreenModel(
        draft: "typed",
        state: makeState {
          ($0.isRunning, $0.canSteer, $0.prefersSteer) = (true, true, false)
          $0.queue = [QueuedMessage(id: "q", text: "first")]
        })
      try await withComposer(queueModel, historyActions) { queueScreen in
        for mods: NSEvent.ModifierFlags in [[], [.command, .option], .command] {
          try queueScreen.pressReturn(mods)
        }
        #expect(log.take() == ["queueDraft", "send", "queueDraft", "sendAll"])
        queueModel.draft = ""
        queueScreen.settle()
        try queueScreen.pressReturn(.command)
        #expect(log.take() == ["sendAll"])
      }
    }

    @Test func bannersReadOnlyAndCompletions() async throws {
      let model = ComposerScreenModel(
        state: makeState(base: .init()) { $0.delivery = .uncertain(message: "May have arrived.") })
      let readOnly = makeState {
        ($0.availability, $0.isReadOnly) = (.unavailable(reason: "Read-only session."), true)
      }
      var compState = ComposerViewState(
        slashCommands: [
          SlashCommand(name: "compact", description: "Compact"), SlashCommand(name: "clear"),
          SlashCommand(name: "skill-one", isSkill: true),
        ], mentionCandidates: ["Package.swift", "Sources/", "Sources/App.swift"])
      compState.isRunning = true
      try await withComposer(model, log.actions) { screen in
        try screen.tapButton(0)
        #expect(log.take() == ["acknowledge"])
        await model.apply(draft: "newer", log: log, on: screen) {
          ($0.delivery, $0.offersUnsentMessage) = (.failed(message: "Network down."), true)
        }
        try screen.clickElement("composer-delivery-error-retry")
        try screen.clickElement("composer-delivery-error-dismiss")
        #expect(log.take() == ["restoreUnsent", "dismissDelivery"])
        await model.apply(draft: "", base: ComposerSamples.idle, log: log, on: screen)
        screen.focusEditor()
        try screen.type("a")
        await model.apply(base: readOnly, log: log, on: screen)
        try screen.type("b")
        #expect(model.draft == "a")
        await model.apply(base: ComposerSamples.idle, log: log, on: screen)
        screen.focusEditor()
        try screen.type("c")
        #expect(model.draft == "ac")
        await model.apply(draft: "/c", base: compState, log: log, on: screen)
        screen.focusEditor()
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
        #expect(log.take() == ["stop"])
        for (draft, usesTab, wantDraft, wantEvents): (String, Bool, String, [String]) in [
          ("see @Pa", false, "see ", ["attachMention:Package.swift"]),
          ("@So", false, "@Sources/", []), ("@So", true, "", ["attachMention:Sources/"]),
        ] {
          model.draft = draft
          screen.settle()
          if usesTab { try screen.pressTab() } else { try screen.pressReturn() }
          #expect(model.draft == wantDraft && log.take() == wantEvents)
        }
      }
      var (forkCount, forkActions) = (0, log.actions)
      forkActions.extras.forkToContinue = { forkCount += 1 }
      let forkDraft = NativeValue.constant("Draft on the original")
      try withSlot { screen in
        for layout in [ComposerLayoutStyle.card, .touch] {
          let ctx = NativeViewContext().setting(\.composerLayoutStyle, layout)
          for view in [
            ComposerView(draft: forkDraft, state: readOnly, actions: forkActions).makeView(in: ctx),
            CLIComposer(draft: forkDraft, state: readOnly, actions: forkActions).makeView(in: ctx),
          ] {
            forkCount = 0
            screen.show(view)
            try screen.clickElement("composer-fork-to-continue")
            #expect(forkCount == 1 && log.take().isEmpty)
          }
        }
      }
      var textOnly = log.actions
      textOnly.extras.attachMention = nil
      let plainModel = ComposerScreenModel(draft: "@Pa", state: compState)
      try await withComposer(plainModel, textOnly) {
        try $0.pressTab()
        #expect(plainModel.draft == "@Package.swift ")
      }
    }

    private static let twoQueued = [
      QueuedMessage(id: "one", text: "first"), QueuedMessage(id: "two", text: "second"),
    ]

    @Test func recallAccessoriesAndNotices() async throws {
      (log.lastQueued, log.prompts) = ("queued text", ["older", "newest"])
      var historyActions = log.actions
      historyActions.extras.history = log.history
      let model = ComposerScreenModel(state: .init())
      try await withComposer(model, historyActions) { screen in
        try screen.pressUp()
        #expect(model.draft == "queued text")
        model.draft = ""
        screen.settle()
        for (up, mods, want): (Bool, NSEvent.ModifierFlags, String) in [
          (true, [], "newest"), (true, .command, "newest"), (true, [], "older"),
          (false, .command, "older"), (false, [], "newest"), (false, [], ""),
        ] {
          if up { try screen.pressUp(mods) } else { try screen.pressDown(mods) }
          #expect(model.draft == want)
        }
        model.draft = "typed"
        screen.settle()
        try screen.pressUp()
        #expect(model.draft == "typed")
        await model.apply(draft: "", log: log, on: screen) {
          $0.quotes = [ComposerQuote(text: "My quotation")]
        }
        try screen.pressUp()
        #expect(model.draft.isEmpty)
        await model.apply(log: log, on: screen) {
          $0.attachments = [
            .init(id: "ready", title: "ready.png", kind: .image, state: .ready),
            .init(id: "up", title: "a", kind: .file, state: .uploading(progress: 0.25)),
            .init(id: "bad", title: "b", kind: .file, state: .failed(message: "Refused")),
          ]
        }
        for id in ["draft-attachment-remove-up", "draft-attachment-retry-bad"] {
          try screen.clickElement(id)
        }
        #expect(log.take() == ["removeAttachment:up", "retryAttachment:bad"])
        await model.apply(log: log, on: screen) {
          $0.attachments = [.init(id: "a", title: "a.png", kind: .image, state: .ready)]
        }
        try screen.pressReturn()
        #expect(log.take() == ["send"])
        await model.apply(log: log, on: screen) { $0.mentions = ["src/main.swift", "docs/"] }
        try screen.expectShows("src/main.swift")
        try screen.tapButton(1)
        try screen.pressReturn()
        #expect(log.take() == ["removeMention:docs/", "send"])
        await model.apply(log: log, on: screen) {
          $0.quotes = [.init(text: "quoted"), .init(before: "lead", text: "again")]
        }
        try screen.expectShows("quoted")
        try screen.tapButton(0)
        #expect(log.take() == ["removeQuote:0"])
        try screen.type("x", intoField: 0)
        #expect(log.take().first?.hasPrefix("lead:1:") == true)
        await model.apply(log: log, on: screen) {
          ($0.quotes, $0.availability) = ([.init(text: "quoted")], .unavailable(reason: "Archived"))
        }
        let nonPopUps = screen.views(NSButton.self).filter { !($0 is NSPopUpButton) }
        #expect(!nonPopUps.isEmpty && nonPopUps.allSatisfy { !$0.isEnabled })
        await model.apply(log: log, on: screen) {
          ($0.isRunning, $0.commandNotice) = (true, "Usage: /help")
        }
        screen.focusEditor()
        try screen.pressEscape()
        model.state.commandNotice = nil
        screen.settle()
        try screen.pressEscape()
        #expect(log.take() == ["dismissNotice", "stop"])
        await model.apply(log: log, on: screen) {
          $0.connection = .init(message: "Disconnected", isFailure: true)
        }
        try screen.expectShows("Disconnected")
        try screen.tapButton(1)
        #expect(log.take() == ["reconnect"])
      }
      let singleModel = ComposerScreenModel(state: .init())
      try await withComposer(singleModel, log.actions) {
        try $0.pressUp()
        #expect(singleModel.draft == "newest" && log.take() == ["recallPrevious"])
      }
    }

    @Test func pasteFlowsAndHelpers() async throws {
      let image = NSImage(size: CGSize(width: 2, height: 2), flipped: false) { rect in
        NSColor.red.setFill()
        rect.fill()
        return true
      }
      let tiff = try #require(image.tiffRepresentation)
      let png = try #require(
        NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
      func clipboard(_ data: Data?, type: NSPasteboard.PasteboardType = .png, text: String? = nil) {
        SystemSideEffects.reset()
        let board = SystemSideEffects.pasteboard
        board.clearContents()
        let item = NSPasteboardItem()
        if let data { item.setData(data, forType: type) }
        if let text { item.setString(text, forType: .string) }
        board.writeObjects([item])
      }
      func paste(_ screen: OffscreenWindow<NSView>) async throws {
        NSApp.sendEvent(
          try #require(
            NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
              windowNumber: screen.window.windowNumber, context: nil, characters: "v",
              charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)))
        await screen.drainTasks()
      }
      let model = ComposerScreenModel(state: ComposerViewState())
      try await withComposer(model, log.actions) { screen in
        clipboard(png)
        try await paste(screen)
        #expect(log.attachments.count == 1)
        log.attachments = []
        clipboard(Data([1, 2, 3]), type: .tiff)
        try await paste(screen)
        try screen.expectShows("could not be read as an image")
        #expect(log.attachments.isEmpty)
        try screen.tapButton(1)
        try screen.expectShows(hidden: ["could not be read as an image"])
        model.state.acceptsAttachments = false
        await screen.settleTasks()
        clipboard(png)
        try await paste(screen)
        try screen.expectShows("can't take attachments right now.")
      }
      clipboard(png, text: "a whole sentence here")
      let skipSentence = !PasteboardImages.shouldAttach(SystemSideEffects.pasteboard)
      clipboard(png, text: "https://example.com/a.png")
      let lines = String(repeating: "word\r\n", count: 39)
      let file = try #require(
        PastedTextAttachment(lines + "last", names: ["pasted-text.txt", "pasted-text (2).txt"]))
      #expect(
        log.attachments.isEmpty && skipSentence
          && PasteboardImages.shouldAttach(SystemSideEffects.pasteboard)
          && PastedTextAttachment(lines, names: []) == nil
          && file.filename == "pasted-text (3).txt")
      let (url, provider) = (URL(filePath: "/tmp/a.txt"), NSItemProvider())
      provider.registerDataRepresentation(for: .fileURL, visibility: .all) { done in
        done(url.dataRepresentation, nil)
        return nil
      }
      if case .file(let loaded) = try await ItemProviderLoader.load(provider, index: 0) {
        #expect(loaded == url)
      } else {
        Issue.record("expected file URL")
      }
    }

    @Test func queueControlsEditAndReorder() async throws {
      let model = ComposerScreenModel(state: .init())
      try await withComposer(model, log.actions) { screen in
        await model.apply(log: log, on: screen) {
          ($0.isRunning, $0.canSteer, $0.queue) = (true, true, Self.twoQueued)
        }
        try screen.expectShows("2 messages")
        for idx in [4, 5, 1] { try screen.tapButton(idx) }
        #expect(log.take() == ["sendNow:two", "remove:two", "sendNow:one"])
        let frames = screen.buttons
        for (btnIdx, disabled, moveTitle) in [
          (0, "Move Up", "Move Down"), (3, "Move Down", "Move Up"),
        ] {
          let menu = try #require(try screen.contextMenu(at: frames[btnIdx].center))
          #expect(menu.items.first { $0.title == disabled }?.isEnabled == false)
          try screen.choose(moveTitle, in: menu)
        }
        #expect(log.take() == ["move:[0]:2", "move:[1]:0"])
        await model.apply(log: log, on: screen) {
          ($0.isRunning, $0.canSteer) = (true, true)
          $0.queue = [
            .init(id: "bad", text: "b", state: .failed(message: "Offline")),
            .init(id: "wait", text: "w", state: .waitingForHost),
          ]
        }
        try screen.expectShows("Retry", "Waiting for host")
        try screen.tapButton(1)
        #expect(log.take() == ["sendNow:bad"])
        await model.apply(log: log, on: screen) {
          ($0.isRunning, $0.queue) = (true, [.init(id: "going", text: "g", state: .sending)])
        }
        try screen.expectShows("Sending", hidden: ["Remove"])
        await model.apply(log: log, on: screen) {
          ($0.isRunning, $0.canSteer, $0.queue) = (true, false, Self.twoQueued)
        }
        try screen.expectShows(hidden: ["Send now"])
        model.state.isRunning = false
        await screen.settleTasks()
        try screen.expectShows("Send now")
        await model.apply(log: log, on: screen) {
          ($0.isRunning, $0.queue) = (true, [.init(id: "one", text: "first")])
        }
        try screen.clickElement("queued-edit-one")
        try screen.type("  more ", intoField: 0)
        try screen.clickElement("queued-edit-save-one")
        let edited = log.take()
        #expect(
          edited.count == 1 && edited.first?.hasPrefix("edit:one:") == true
            && edited.first?.hasSuffix(" ") == false)
        await model.apply(draft: "draft", log: log, on: screen) {
          $0.queue = [.init(id: "one", text: "first")]
        }
        try screen.tapButton(0)
        try screen.pressEscape()
        #expect(log.events.isEmpty && model.draft == "draft")
        await model.apply(log: log, on: screen) {
          $0.isRunning = true
          $0.queue = [
            .init(
              id: "two", text: "", files: [.init(name: "a.png", isImage: true)],
              mentions: ["main.swift"])
          ]
        }
        try screen.tapButton(0)
        try screen.pressReturn()
        #expect(log.take() == ["edit:two:"])
      }
      var noMoveActions = log.actions
      noMoveActions.extras.moveQueued = nil
      try await withComposer(
        ComposerScreenModel(state: ComposerViewState(queue: Self.twoQueued)), noMoveActions
      ) { noMove in
        let titles = menuTitles(try #require(try noMove.contextMenu(at: noMove.buttons[0].center)))
        #expect(!titles.contains("Move Up") && titles.contains("Remove"))
      }
    }
  }

  @Suite("Composer: indicators, pickers & sheets", .serialized)
  @MainActor struct ComposerIndicatorsAndSheetsTests {
    private let log = ComposerActionLog()
    private final class SheetLog {
      var events: [String] = []
      var choices: [HostMoveChoice] = []
      var (closes, browsed, homes): (Int, [String], [String]) = (0, [], [])
      func takeEvents() -> [String] {
        defer { events.removeAll() }
        return events
      }
    }
    private let sheetLog = SheetLog()
    private static let hosts = [
      HostMoveTarget(id: "old", name: "Old Mac", isOnline: true),
      HostMoveTarget(id: "new", name: "New Mac", isOnline: true),
      HostMoveTarget(id: "gone", name: "Gone", isOnline: false),
    ]
    private func moveActions(
      hosts: Result<[HostMoveTarget], FolderBrowseError> = .success(hosts),
      home: String? = "/Users/me", outcome: HostMoveOutcome = .moved,
      sandboxProblem: @escaping @MainActor (String, String) -> HostMoveRepoProblem? = { _, _ in nil
      }
    ) -> HostMoveActions {
      let sheetLog = sheetLog
      return HostMoveActions(
        loadHosts: { hosts },
        home: {
          sheetLog.homes.append($0)
          return home
        },
        browse: { host, _ in
          sheetLog.browsed.append(host)
          return .failure(FolderBrowseError(message: "No"))
        },
        submit: {
          sheetLog.choices.append($0)
          return outcome
        }, sandboxProblem: sandboxProblem)
    }
    private static func notice(_ liveness: SessionLiveness) -> SessionLivenessNotice {
      SessionLivenessNotice(
        liveness: liveness, sessionID: "conv_1", serverURL: "http://127.0.0.1:6767", wrapper: nil,
        harness: "codex-native")
    }
    private func hostSheet(_ kind: HostMoveKind, _ actions: HostMoveActions) -> NSView {
      let sheetLog = sheetLog
      return HostMoveSheet(kind: kind, actions: actions) { sheetLog.closes += 1 }.makeView(
        in: .init())
    }

    @Test func indicatorsAndCommandPickers() async throws {
      var tray = ComposerTray()
      tray.indicators = ComposerTaskIndicators(subagents: [
        .init(id: "a", title: "Agent a", agent: "Survey the docs", status: .working),
        .init(id: "b", title: "Agent b", agent: "Agent b", status: .needsYou),
      ])
      func popoverRows(_ screen: OffscreenWindow<NSView>) -> [CGRect] {
        screen.popoverViews.compactMap { ($0 as? MacSubagentRow)?.button }
          .filter(\.isEnabled).map { $0.convert($0.bounds, to: nil) }.sorted { $0.midY > $1.midY }
      }
      func clickChip(_ screen: OffscreenWindow<NSView>) throws {
        try screen.click(screen.clickPoint(try #require(screen.chips.first)))
      }
      func openPopover(_ screen: OffscreenWindow<NSView>) throws -> NSView {
        try clickChip(screen)
        _ = MainLoop.settle(until: { screen.popoverWindow?.contentView != nil })
        return try #require(screen.popoverWindow?.contentView)
      }
      let model = ComposerScreenModel(state: ComposerViewState(tray: tray))
      try await withComposer(model, log.actions) { screen in
        let shown = try screen.shownText(under: try openPopover(screen))
        let rows = popoverRows(screen)
        try #require(rows.count == 2)
        try screen.clickInPopover(at: rows[1].center)
        #expect(
          shown.contains("Agent a") && shown.contains("Survey the docs")
            && log.take() == ["subagent:b"]
            && MainLoop.settle(until: { screen.popoverWindow == nil }))
        _ = try openPopover(screen)
        model.state.tray?.indicators.subagents = []
        let closed = await screen.waitUntil { screen.popoverWindow == nil }
        #expect(closed && screen.chips.isEmpty)
        @MainActor func showTray(_ edit: (inout ComposerTray) -> Void) async throws {
          var next = ComposerTray()
          edit(&next)
          model.state = ComposerViewState(tray: next)
          await screen.settleTasks()
          try clickChip(screen)
        }
        try await showTray {
          $0.indicators = .init(goal: .init(objective: "Ship it", status: "active"))
        }
        #expect(log.take() == ["openGoal"])
        try await showTray {
          $0.indicators = .init(
            backgroundTasks: 1,
            backgroundTaskList: [.init(id: "1", title: "Server", command: "npm run dev")])
        }
        #expect(MainLoop.settle(until: { screen.popoverWindow != nil }))
        model.state.tray?.indicators.backgroundTasks = 0
        #expect(try await screen.eventually { screen.popoverWindow == nil })
        try await showTray { ($0.pullRequest, $0.pullRequestStatus) = ("#2041", .open) }
        #expect(log.take() == ["pullRequests"])
        model.state = ComposerViewState(
          configuration: ComposerSamples.codexConfiguration,
          approvalModes: ComposerSamples.codexModes())
        await screen.settleTasks()
        @MainActor func pick(_ id: String) async throws {
          try #require(try await screen.eventually { screen.window.attachedSheet != nil })
          let btn = try screen.button(id)
          #expect(btn.isEnabled)
          try screen.click(btn)
          try #require(try await screen.eventually { screen.window.attachedSheet == nil })
        }
        model.state.approvalPickerRequest += 1
        try await pick("composer-approval-picker-approve-for-me")
        for id in ["composer-model-picker-default", "composer-model-picker-gpt-5.2-codex"] {
          model.state.modelPickerRequest += 1
          try await pick(id)
        }
        #expect(log.take() == ["mode:approve-for-me", "model:default", "model:gpt-5.2-codex"])
        model.state = ComposerViewState()
        await screen.settleTasks()
        (model.state.approvalPickerRequest, model.state.modelPickerRequest) = (1, 1)
        await screen.settleTasks()
        #expect(screen.window.attachedSheet == nil)
      }
      var noOpenActions = log.actions
      noOpenActions.extras.indicators.openSubagent = nil
      try await withComposer(ComposerScreenModel(state: .init(tray: tray)), noOpenActions) {
        _ = try openPopover($0)
        #expect(popoverRows($0).isEmpty)
      }
      try withSlot(
        ComposerPullRequestPreview(pullRequests: [
          .init(
            id: "1", number: 12, title: "Fix the thing", repo: "omnigent", url: "https://x",
            status: .open, detail: "")
        ]).makeView()
      ) { screen in
        try screen.expectShows("omnigent #12", "Fix the thing")
        screen.show(ExecutionContextDetails(context: ComposerSamples.context).makeView(in: .init()))
        try screen.expectShows("Mac Studio \u{00B7} online", "auth-refresh")
      }
    }

    @Test func reconnectAndHostMoveSheets() async throws {
      let (sheetLog, sheets) = (sheetLog, SessionLivenessSheets())
      var actions = SessionLivenessActions(
        checkAgain: { sheetLog.events.append("check") }, fork: { sheetLog.events.append("fork") })
      (actions.resume, actions.sheets) = (
        HostMoveRoute(
          kind: .resume(preferredHostID: nil, workspace: nil),
          actions: moveActions(hosts: .success([]), home: nil)), sheets
      )
      let ownerNotice = Self.notice(.hostOffline(isOwner: true))
      var shownSheets: [SessionLivenessSheet?] = []
      var ownerActions = SessionLivenessActions(
        checkAgain: { sheetLog.events.append("check") }, fork: { sheetLog.events.append("fork") })
      ownerActions.switchHost = HostMoveRoute(
        kind: .switchHost(currentHostID: nil), actions: moveActions(hosts: .success([]), home: nil))
      try withWindow(
        ComposerSheetHost {
          ReconnectSessionSheet(notice: ownerNotice, actions: ownerActions) {
            shownSheets.append($0)
          }.makeView(in: $0)
        }
      ) { ownerSheet in
        #expect(ownerSheet.waitSheet())
        try ownerSheet.tapButton(1)
        #expect(copiedText() == ownerNotice.command)
        for offset in [3, 2, 1, 0] { try ownerSheet.tapButton(fromEnd: offset) }
        #expect(
          shownSheets == [.switchHost, nil, nil, nil]
            && sheetLog.takeEvents() == ["check", "fork"])
      }
      try await withSlot(
        SessionLivenessRow(notice: Self.notice(.stranded), actions: actions).makeView(in: .init()),
        resetSideEffects: false
      ) { screen in
        try screen.tapButton(0)
        let showedResume = try MainLoop.settle(until: {
          try screen.shows("Resume on a Machine\u{2026}")
        })
        #expect(showedResume && sheets.shown == .reconnect)
        try screen.tapButton(fromEnd: 3)
        let showedStart = try await screen.eventually { try screen.shows("Start Session") }
        #expect(sheets.shown == .resume && showedStart && sheetLog.events.isEmpty)
        if let sheet = screen.window.attachedSheet { screen.window.endSheet(sheet) }
        screen.show(hostSheet(.switchHost(currentHostID: "old"), moveActions()))
        #expect(await screen.waitUntil { sheetLog.homes == ["new"] })
        try screen.tapButton(fromEnd: 2)
        #expect(await screen.waitUntil { sheetLog.browsed == ["new"] })
        try screen.tapButton(fromEnd: 0)
        let (submitted, closed) = (
          await screen.waitUntil { !sheetLog.choices.isEmpty },
          await screen.waitUntil { sheetLog.closes == 1 }
        )
        #expect(
          submitted && closed
            && sheetLog.choices == [HostMoveChoice(hostID: "new", workspace: "/Users/me")])
        sheetLog.homes = []
        let multi = Self.hosts + [HostMoveTarget(id: "third", name: "Third", isOnline: true)]
        screen.show(
          hostSheet(.switchHost(currentHostID: "old"), moveActions(hosts: .success(multi))))
        await screen.drainTasks()
        try screen.choose("Third", in: try screen.menu(at: 0))
        await screen.drainTasks()
        #expect(sheetLog.homes == ["new", "third"])
        sheetLog.choices = []
        screen.show(
          hostSheet(.resume(preferredHostID: "new", workspace: "/src/app"), moveActions()))
        await screen.drainTasks()
        for (idx, text) in [(1, "feature"), (2, "main")] {
          try screen.type(text, intoField: idx)
          screen.settle()
        }
        try screen.tapButton(fromEnd: 0)
        await screen.drainTasks()
        var expected = HostMoveChoice(hostID: "new", workspace: "/src/app")
        (expected.branch, expected.baseBranch) = ("feature", "main")
        #expect(sheetLog.choices == [expected])
      }
    }

    @Test func hostMoveErrorsSandboxGoalAndRewind() async throws {
      let sheetLog = sheetLog
      let sandboxHost = [HostMoveTarget.sandbox("modal", name: "Modal Sandbox")]
      try await withSlot(
        hostSheet(.switchHost(currentHostID: "old"), moveActions(outcome: .failed("Denied")))
      ) { screen in
        @MainActor func showHost(_ kind: HostMoveKind, _ actions: HostMoveActions) async {
          screen.show(hostSheet(kind, actions))
          await screen.drainTasks()
        }
        await screen.drainTasks()
        try screen.tapButton(fromEnd: 0)
        await screen.drainTasks()
        #expect(sheetLog.closes == 0)
        await showHost(.switchHost(currentHostID: "old"), moveActions())
        try screen.replaceText(in: try #require(screen.fields.first), with: "relative")
        try screen.click(screen.clickPoint(try #require(screen.buttons.last)))
        await screen.drainTasks()
        #expect(sheetLog.closes == 1)
        await showHost(
          .switchHost(currentHostID: "old"),
          moveActions(hosts: .success(sandboxHost), home: nil) { repo, branch in
            repo.isEmpty && !branch.isEmpty
              ? HostMoveRepoProblem(
                isBranch: false, message: "Add the repository this branch belongs to.") : nil
          })
        try screen.type("main", intoField: 1)
        screen.settle()
        try screen.expectShows("Add the repository this branch belongs to.")
        try screen.type("https://github.com/org/repo", intoField: 0)
        screen.settle()
        try screen.tapButton(fromEnd: 0)
        #expect(await screen.waitUntil { !sheetLog.choices.isEmpty })
        var expected = HostMoveChoice(hostID: "__sandbox__:modal", workspace: "")
        expected.sandbox = HostMoveSandbox(
          provider: "modal", repository: "https://github.com/org/repo", branch: "main")
        #expect(sheetLog.choices == [expected])
        await showHost(
          .switchHost(currentHostID: "old"),
          moveActions(
            hosts: .success(sandboxHost), home: nil, outcome: .unconfirmed("Sandbox quota reached"))
        )
        try screen.tapButton(fromEnd: 0)
        #expect(await screen.waitUntil { sheetLog.choices.count == 2 })
        screen.settle()
        try screen.expectShows("Sandbox quota reached")
        for (kind, hosts, message):
          (HostMoveKind, Result<[HostMoveTarget], FolderBrowseError>, String) in [
            (
              .resume(preferredHostID: nil, workspace: nil),
              .failure(FolderBrowseError(message: "Server down")), "Server down"
            ),
            (
              .switchHost(currentHostID: "only"),
              .success([HostMoveTarget(id: "only", name: "O", isOnline: true)]),
              "No other hosts are online."
            ),
          ]
        {
          screen.show(hostSheet(kind, moveActions(hosts: hosts)))
          #expect(try MainLoop.settle(until: { try screen.shows(message) }))
        }
        screen.show(
          GoalSheet(
            state: GoalSheetState(mode: .managed(goal: nil)),
            actions: GoalSheetActions(
              submit: { sheetLog.events.append("submit:\($0):\($1.map(String.init) ?? "none")") },
              setActive: { _ in }, clear: {}, dismiss: { sheetLog.events.append("dismiss") })
          ).makeView())
        let editor = try screen.view(NSTextView.self, id: "goal-objective")
        try #require(screen.activeWindow.makeFirstResponder(editor))
        try screen.type("Ship it")
        try screen.type("1,000", intoField: 0)
        await screen.settleTasks()
        try screen.tapButton(fromEnd: 0)
        #expect(sheetLog.takeEvents() == ["submit:Ship it:1000"])
        screen.show(
          RewindPickerSheet(
            state: RewindPickerState(
              phase: .loaded,
              prompts: [
                RewindPickerState.Prompt(id: "msg_3", text: "Add a test for the parser"),
                RewindPickerState.Prompt(id: "msg_1", text: "Fix the parser"),
              ], older: .available),
            actions: RewindPickerActions(
              choose: { sheetLog.events.append("choose:\($0)") },
              loadOlder: { sheetLog.events.append("older") },
              dismiss: { sheetLog.events.append("dismiss") })
          ).makeView())
        try screen.type("fix", intoField: 0)
        try screen.pressReturn()
        let dismissed = try screen.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: [])
        #expect(dismissed && sheetLog.takeEvents() == ["choose:msg_1", "dismiss"])
      }
    }
  }
#endif
