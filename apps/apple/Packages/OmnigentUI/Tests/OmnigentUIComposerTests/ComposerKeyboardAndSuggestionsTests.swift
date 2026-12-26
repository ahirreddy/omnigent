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

  private typealias Samp = ComposerSamples
  private typealias CState = ComposerViewState
  private typealias CModel = ComposerScreenModel
  private typealias HMChoice = HostMoveChoice
  private typealias HMTarget = HostMoveTarget
  private func mkSt(_ base: CState = Samp.idle, _ edit: (inout CState) -> Void = { _ in }) -> CState
  {
    var val = base
    edit(&val)
    return val
  }
  private func qMsg(_ id: String, _ text: String, _ state: QueuedMessage.State = .queued)
    -> QueuedMessage
  { QueuedMessage(id: id, text: text, state: state) }
  private func att(
    _ id: String, _ title: String = "a", _ kind: AttachmentKind = .file,
    _ state: DraftAttachmentState = .ready
  ) -> OmnigentUIComponents.DraftAttachment {
    OmnigentUIComponents.DraftAttachment(id: id, title: title, kind: kind, state: state)
  }
  private func hst(_ id: String, _ online: Bool = true) -> HMTarget {
    HMTarget(id: id, name: id.capitalized, isOnline: online)
  }
  extension UIStep {
    fileprivate static func retMod(_ mods: Mod) -> Self { Self { try $0.pressReturn(mods) } }
    fileprivate static func tabKey(_ mods: Mod = []) -> Self { Self { try $0.pressTab(mods) } }
    fileprivate static func upKey(_ mods: Mod = []) -> Self { Self { try $0.pressUp(mods) } }
    fileprivate static func downMod(_ mods: Mod) -> Self { Self { try $0.pressDown(mods) } }
    fileprivate static func put(_ mod: CModel, _ txt: String) -> Self {
      Self {
        mod.draft = txt
        $0.settle()
      }
    }
    fileprivate static func endS(_ offsets: Int...) -> Self {
      Self { for off in offsets { try $0.tapButton(fromEnd: off) } }
    }
    fileprivate static let foc = Self { $0.focusEditor() }
  }
  @Suite("Composer: keyboard, controls, indicators & sheets", .serialized) @MainActor
  struct ComposerKeyboardAndControlsTests {
    private final class SheetSpy {
      let log = ActionLog()
      var choices: [HMChoice] = []
      var closes = 0
      var (browsed, homes): ([String], [String]) = ([], [])
    }
    private let log = ComposerActionLog()
    private let sSpy = SheetSpy()
    private static let twoQ = [qMsg("one", "first"), qMsg("two", "second")]
    private static let hosts = [hst("old"), hst("new"), hst("gone", false)]
    private func set(
      _ mod: CModel, _ draft: String? = nil, _ base: CState = .init(),
      _ edit: @escaping @MainActor (inout CState) -> Void = { _ in }
    ) -> UIStep {
      let log = log
      return .act { win in
        log.events = []
        if let draft { mod.draft = draft }
        mod.state = mkSt(base, edit)
        await win.settleTasks()
      }
    }
    private func mov(
      _ list: Result<[HMTarget], FolderBrowseError> = .success(hosts), home: String? = "/Users/me",
      out: HostMoveOutcome = .moved,
      prob: @escaping @MainActor (String, String) -> HostMoveRepoProblem? = { _, _ in nil }
    ) -> HostMoveActions {
      let sSpy = sSpy
      return HostMoveActions(
        loadHosts: { list }, home: { host in also({ sSpy.homes.append(host) }, home) },
        browse: { host, _ in
          also({ sSpy.browsed.append(host) }, .failure(FolderBrowseError(message: "No")))
        }, submit: { choice in also({ sSpy.choices.append(choice) }, out) }, sandboxProblem: prob)
    }
    private func notice(_ live: SessionLiveness) -> SessionLivenessNotice {
      SessionLivenessNotice(
        liveness: live, sessionID: "conv_1", serverURL: "http://127.0.0.1:6767", wrapper: nil,
        harness: "codex-native")
    }
    private func hostSheet(_ kind: HostMoveKind, _ acts: HostMoveActions) -> NSView {
      let sSpy = sSpy
      return HostMoveSheet(kind: kind, actions: acts) { sSpy.closes += 1 }.makeView(in: .init())
    }
    private func swSheet(_ acts: HostMoveActions? = nil) -> NSView {
      hostSheet(.switchHost(currentHostID: "old"), acts ?? mov())
    }
    @Test func keyboardSendingSteerQueueAndControls() async throws {
      let (mod, sending) = (CModel(state: Samp.idle), mkSt { $0.delivery = .sending })
      try await withComposer(mod, log.actions) { win in
        try await win.drive(
          .ret, log.none(), .type("hi \u{1F600}"), .retMod(.shift), .esc,
          .exp(mod.draft == "hi \u{1F600}"), log.none(), .ret, .tabKey(.shift),
          log.got(["send", "mode:full-access"]),
          set(mod, "line", Samp.idle) { $0.submitWithCommandReturn = true }, .ret, log.none(),
          .cmdRet, log.got(["send"]),
          set(mod, nil, Samp.idle) { $0.delivery = .uncertain(message: "x") }, .ret, log.none(),
          set(mod, nil, Samp.idle) {
            $0.attachments = [att("a", "a.png", .image, .uploading(progress: 0.5))]
          }, .ret, log.none(), set(mod, nil, sending), .ret, log.got(["send"]),
          set(mod, "more", Samp.idle) { ($0.isRunning, $0.canSteer) = (true, true) }, .ret,
          .retMod([.command, .option]), .esc, .run { mod.state.isStopping = true }, .wait, .esc,
          .exp(win.focus(nil) && win.responder !== win.textView),
          .run { mod.focusRequest += 1 }, .wait,
          .exp(log.take() == ["send", "queueDraft", "stop"] && win.responder === win.textView),
          set(mod, ""))
        let menu = try win.menu(at: 0)
        for item in ["Start a new side chat", "Goal", "Plan"] { try win.choose(item, in: menu) }
        try await win.drive(
          log.got(["sideChat", "goal", "plan"]), .put(mod, "hi"), .tap(0), log.got(["send"]),
          set(mod, "") { $0.isRunning = true }, .tap(0),
          .exp(try win.pressShortcut(keyCode: 47, characters: ".", modifiers: .command)),
          log.got(["stop", "stop"]), set(mod, "") { $0.acceptsAttachments = false },
          .exp(win.menus.isEmpty))
      }
      var hist = log.actions
      hist.extras.history = log.history
      let qMod = CModel(
        draft: "t",
        state: mkSt {
          ($0.isRunning, $0.canSteer, $0.prefersSteer, $0.queue) = (
            true, true, false, [qMsg("q", "first")]
          )
        })
      try await withComposer(qMod, hist) {
        try await $0.drive(
          .ret, .retMod([.command, .option]), .cmdRet,
          log.got(["queueDraft", "send", "queueDraft", "sendAll"]))
      }
      try await withComposer(CModel(draft: "line", state: Samp.idle), log.actions, owner: .approve)
      {
        try await $0.drive(.cmdRet, log.none(), .ret, log.got(["send"]))
      }
    }
    @Test func bannersReadOnlyCompletionsAndRecall() async throws {
      (log.lastQueued, log.prompts) = ("queued text", ["older", "newest"])
      var hist = log.actions
      hist.extras.history = log.history
      let mod = CModel(state: mkSt(.init()) { $0.delivery = .uncertain(message: "x") })
      let readOnly = mkSt { ($0.availability, $0.isReadOnly) = (.unavailable(reason: "x"), true) }
      var compSt = CState(
        slashCommands: [
          .init(name: "compact"), .init(name: "clear"), .init(name: "skill-one", isSkill: true),
        ],
        mentionCandidates: ["Package.swift", "Sources/", "Sources/App.swift"])
      compSt.isRunning = true
      try await withComposer(mod, hist) { win in
        try await win.drive(
          .tap(0), log.got(["acknowledge"]),
          set(mod, "n") { ($0.delivery, $0.offersUnsentMessage) = (.failed(message: "x"), true) },
          .hit("composer-delivery-error-retry", "composer-delivery-error-dismiss"),
          log.got(["restoreUnsent", "dismissDelivery"]), set(mod, "", Samp.idle), .foc, .type("a"),
          set(mod, nil, readOnly), .type("b"), .exp(mod.draft == "a"), set(mod, "/c", compSt), .foc,
          .down, .ret, .exp(mod.draft == "/clear "), log.none(), .put(mod, "/"), .esc, log.none(),
          .esc, log.got(["stop"]), .put(mod, "see @Pa"), .ret, .exp(mod.draft == "see "),
          log.got(["attachMention:Package.swift"]), .put(mod, "@So"), .tabKey(),
          .exp(mod.draft.isEmpty), log.got(["attachMention:Sources/"]), set(mod, ""), .upKey(),
          .exp(mod.draft == "queued text"), .put(mod, ""), .upKey(), .exp(mod.draft == "newest"),
          .upKey(), .exp(mod.draft == "older"), .downMod([]), .exp(mod.draft == "newest"),
          .downMod([]), .exp(mod.draft.isEmpty), .put(mod, "typed"), .upKey(),
          .exp(mod.draft == "typed"),
          set(mod) {
            $0.attachments = [
              att("up", "a", .file, .uploading(progress: 0.25)),
              att("bad", "b", .file, .failed(message: "x")),
            ]
          }, .hit("draft-attachment-remove-up", "draft-attachment-retry-bad"),
          log.got(["removeAttachment:up", "retryAttachment:bad"]),
          set(mod) { $0.mentions = ["src/main.swift", "docs/"] }, .has("src/main.swift"), .tap(1),
          .ret, log.got(["removeMention:docs/", "send"]),
          set(mod) { $0.quotes = [.init(text: "quoted"), .init(before: "lead", text: "again")] },
          .tap(0), log.got(["removeQuote:0"]), .typ(0, "x"),
          .exp(log.take().first?.hasPrefix("lead:1:") == true),
          set(mod) { ($0.isRunning, $0.commandNotice) = (true, "x") }, .foc, .esc,
          .run { mod.state.commandNotice = nil }, .tick, .esc, log.got(["dismissNotice", "stop"]),
          set(mod) { $0.connection = .init(message: "Disconnected", isFailure: true) },
          .has("Disconnected"), .tap(1), log.got(["reconnect"]))
      }
      var (forks, forkActs) = (0, log.actions)
      forkActs.extras.forkToContinue = { forks += 1 }
      try await withSlot { win in
        let env = ctx(\.composerLayoutStyle, .card)
        var cliComposer = ComposerView(draft: .constant("d"), state: readOnly, actions: forkActs)
        cliComposer.isCLI = true
        for view in [
          ComposerView(draft: .constant("d"), state: readOnly, actions: forkActs).makeView(in: env),
          cliComposer.makeView(in: env),
        ] {
          try await win.drive(
            .run { forks = 0 }, .show(view), .hit("composer-fork-to-continue"), .exp(forks == 1))
        }
      }
    }
    @Test func pasteQueueControlsAndIndicators() async throws {
      let img = NSImage(size: dim(2, 2), flipped: false) { rect in
        _ = (NSColor.red.setFill(), rect.fill())
        return true
      }
      let png = try req(
        NSBitmapImageRep(data: req(img.tiffRepresentation))?.representation(
          using: .png, properties: [:]))
      func clip(_ data: Data?, _ type: NSPasteboard.PasteboardType = .png, text: String? = nil) {
        Side.reset()
        let (board, item) = (Side.pasteboard, NSPasteboardItem())
        board.clearContents()
        if let data { item.setData(data, forType: type) }
        if let text { item.setString(text, forType: .string) }
        board.writeObjects([item])
      }
      let paste = UIStep.act { win in
        NSApp.sendEvent(
          try req(
            NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
              windowNumber: win.window.windowNumber, context: nil, characters: "v",
              charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)))
        await win.drainTasks()
      }
      var tray = ComposerTray()
      tray.indicators = .init(subagents: [
        .init(id: "a", title: "Agent a", agent: "Survey the docs", status: .working),
        .init(id: "b", title: "Agent b", agent: "Agent b", status: .needsYou),
      ])
      let mod = CModel(state: CState())
      try await withComposer(mod, log.actions) { win in
        try await win.drive(
          .run { clip(png) }, paste, .exp(log.attachments.count == 1),
          .run { log.attachments = [] }, .run { clip(Data([1, 2, 3]), .tiff) }, paste,
          .has("could not be read as an image"), .exp(log.attachments.isEmpty), .tap(1),
          .not("could not be read as an image"), .run { mod.state.acceptsAttachments = false },
          .wait, .run { clip(png) }, paste, .has("can't take attachments right now."),
          set(mod) { ($0.isRunning, $0.canSteer, $0.queue) = (true, true, Self.twoQ) },
          .has("2 messages"), .tap(4, 5, 1), log.got(["sendNow:two", "remove:two", "sendNow:one"]))
        let frames = win.buttons
        let menu = try req(win.contextMenu(at: frames[0].center))
        try win.choose("Move Down", in: menu)
        try await win.drive(
          .exp(menu.items.first { $0.title == "Move Up" }?.isEnabled == false),
          log.got(["move:[0]:2"]),
          set(mod) {
            ($0.isRunning, $0.canSteer, $0.queue) = (
              true, true,
              [qMsg("bad", "b", .failed(message: "x")), qMsg("wait", "w", .waitingForHost)]
            )
          }, .has("Retry", "Waiting for host"), .tap(1), log.got(["sendNow:bad"]),
          set(mod) { ($0.isRunning, $0.queue) = (true, [qMsg("one", "first")]) },
          .hit("queued-edit-one"), .typ(0, "  more "), .hit("queued-edit-save-one"),
          .exp(log.take().first?.hasPrefix("edit:one:") == true),
          set(mod, nil, CState(tray: tray)))
        try win.click(win.clickPoint(try req(win.chips.first)))
        _ = settled { win.popoverWindow?.contentView != nil }
        let popRows = win.popoverViews.compactMap { ($0 as? SubagentRowView)?.button }
          .filter(\.isEnabled).map { $0.frameIn() }.sorted { $0.midY > $1.midY }
        try #require(popRows.count == 2)
        try win.clickInPopover(at: popRows[1].center)
        try await win.drive(
          log.got(["subagent:b"]),
          set(
            mod, nil,
            CState(configuration: Samp.codexConfiguration, approvalModes: Samp.codexModes())),
          .run { mod.state.approvalPickerRequest += 1 }, .evn { $0.sheet != nil },
          .btnID("composer-approval-picker-approve-for-me"), .evn { $0.sheet == nil },
          .run { mod.state.modelPickerRequest += 1 }, .evn { $0.sheet != nil },
          .btnID("composer-model-picker-gpt-5.2-codex"), .evn { $0.sheet == nil },
          log.got(["mode:approve-for-me", "model:gpt-5.2-codex"]))
      }
      clip(png, text: "a whole sentence here")
      let skipSent = !PasteboardImages.shouldAttach(Side.pasteboard)
      clip(png, text: "https://example.com/a.png")
      let lines = rep("word\r\n", 39)
      let file = try req(
        PastedTextAttachment(lines + "last", names: ["pasted-text.txt", "pasted-text (2).txt"]))
      chk(
        skipSent, PasteboardImages.shouldAttach(Side.pasteboard),
        PastedTextAttachment(lines, names: []) == nil, file.filename == "pasted-text (3).txt")
      let (url, prov) = (URL(filePath: "/tmp/a.txt"), NSItemProvider())
      prov.registerDataRepresentation(for: .fileURL, visibility: .all) { done in
        done(url.dataRepresentation, nil)
        return nil
      }
      if case .file(let loaded) = try await ItemProviderLoader.load(prov, index: 0) {
        #expect(loaded == url)
      } else {
        Issue.record("expected file URL")
      }
    }
    @Test func reconnectHostMoveGoalAndRewindSheets() async throws {
      let (sSpy, sheets, ownerNotice) = (
        sSpy, SessionLivenessSheets(), notice(.hostOffline(isOwner: true))
      )
      func liveActs() -> SessionLivenessActions {
        SessionLivenessActions(checkAgain: sSpy.log.tap("check"), fork: sSpy.log.tap("fork"))
      }
      var (acts, ownerActs, shownSheets) = (liveActs(), liveActs(), [] as [SessionLivenessSheet?])
      (acts.resume, acts.sheets) = (
        HostMoveRoute(
          kind: .resume(preferredHostID: nil, workspace: nil), actions: mov(.success([]), home: nil)
        ), sheets
      )
      ownerActs.switchHost = HostMoveRoute(
        kind: .switchHost(currentHostID: nil), actions: mov(.success([]), home: nil))
      try await withWindow(
        ComposerSheetHost {
          ReconnectSessionSheet(notice: ownerNotice, actions: ownerActs) { shownSheets.append($0) }
            .makeView(in: $0)
        }
      ) {
        try await $0.drive(
          .sht(), .tap(1), .exp(copiedText() == ownerNotice.command), .endS(3, 2, 1, 0),
          .exp(shownSheets == [.switchHost, nil, nil, nil]), sSpy.log.got(["check", "fork"]))
      }
      let sbxHost = [HMTarget.sandbox("modal", name: "Modal Sandbox")]
      let sbxActs = mov(.success(sbxHost), home: nil) {
        $0.isEmpty && !$1.isEmpty
          ? HostMoveRepoProblem(
            isBranch: false, message: "Add the repository this branch belongs to.") : nil
      }
      var expectedSbx = HMChoice(hostID: "__sandbox__:modal", workspace: "")
      expectedSbx.sandbox = HostMoveSandbox(
        provider: "modal", repository: "https://github.com/org/repo", branch: "main")
      var expectedRes = HMChoice(hostID: "new", workspace: "/src/app")
      (expectedRes.branch, expectedRes.baseBranch) = ("feature", "main")
      let goalView = GoalSheet(
        state: .init(mode: .managed(goal: nil)),
        actions: .init(
          submit: { sSpy.log.add("submit:\($0):\($1.map(String.init) ?? "none")") },
          setActive: { _ in }, clear: {}, dismiss: sSpy.log.tap("dismiss"))
      ).makeView()
      let rewindView = RewindPickerSheet(
        state: .init(
          phase: .loaded,
          prompts: [.init(id: "msg_3", text: "Other"), .init(id: "msg_1", text: "Fix the parser")],
          older: .available),
        actions: .init(
          choose: { sSpy.log.add("choose:\($0)") }, loadOlder: sSpy.log.tap("older"),
          dismiss: sSpy.log.tap("dismiss"))
      ).makeView()
      try await withSlot(
        SessionLivenessRow(notice: notice(.stranded), actions: acts).makeView(in: .init()),
        resetSideEffects: false
      ) { win in
        try await win.drive(
          .tap(0), .sees("Resume on a Machine…"), .exp(sheets.shown == .reconnect), .tapEnd(3),
          .sees("Start Session"), .exp(sheets.shown == .resume), .endSht, .show(swSheet()),
          .til(sSpy.homes == ["new"]), .tapEnd(2), .til(sSpy.browsed == ["new"]), .tapEnd(0),
          .til(sSpy.closes == 1),
          .exp(sSpy.choices == [HMChoice(hostID: "new", workspace: "/Users/me")]),
          .run { sSpy.choices = [] },
          .show(hostSheet(.resume(preferredHostID: "new", workspace: "/src/app"), mov())), .drain,
          .typ(1, "feature"), .tick, .typ(2, "main"), .tick, .tapEnd(0), .drain,
          .exp(sSpy.choices == [expectedRes]), .run { sSpy.choices = [] }, .show(swSheet(sbxActs)),
          .drain, .typ(1, "main"), .tick, .has("Add the repository this branch belongs to."),
          .typ(0, "https://github.com/org/repo"), .tick, .tapEnd(0), .til(!sSpy.choices.isEmpty),
          .exp(sSpy.choices == [expectedSbx]),
          .show(hostSheet(.switchHost(currentHostID: "only"), mov(.success([hst("only")])))),
          .sees("No other hosts are online."), .show(goalView),
          .act {
            try #require(
              $0.activeWindow.makeFirstResponder($0.view(NSTextView.self, id: "goal-objective")))
          }, .type("Ship it"), .typ(0, "1,000"), .wait, .tapEnd(0),
          sSpy.log.got(["submit:Ship it:1000"]), .show(rewindView), .typ(0, "fix"), .ret,
          .exp(try win.pressShortcut(keyCode: 53, characters: "\u{1B}", modifiers: [])),
          sSpy.log.got(["choose:msg_1", "dismiss"]))
      }
    }
  }
#endif
