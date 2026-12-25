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
    @Test func keyboardSendingAndBlockedSends() async throws {
      let (mod, sending) = (CModel(state: Samp.idle), mkSt { $0.delivery = .sending })
      try await withComposer(mod, log.actions) {
        try await $0.drive(
          .ret, log.none(), .type("hi \u{1F600}"), .retMod(.shift), .retMod(.option), .esc,
          .exp(mod.draft == "hi \u{1F600}"), log.none(), .ret, .tabKey(.shift),
          log.got(["send", "mode:full-access"]),
          set(mod, "line", Samp.idle) { $0.submitWithCommandReturn = true }, .ret, log.none(),
          .cmdRet, log.got(["send"]),
          set(mod, nil, Samp.idle) { $0.delivery = .uncertain(message: "x") }, .ret, log.none(),
          set(mod, nil, Samp.idle) {
            $0.attachments = [att("a", "a.png", .image, .uploading(progress: 0.5))]
          }, .ret, log.none(), set(mod, nil, sending), .ret, log.got(["send"]))
      }
      var unq = log.actions
      unq.extras.queueDraft = nil
      try await withComposer(CModel(draft: "t", state: sending), unq) {
        try await $0.drive(.ret, log.none())
      }
      try await withComposer(
        CModel(draft: "line", state: mkSt { $0.approvalModes = Samp.codexModes(selected: "x") }),
        log.actions, owner: .approve
      ) { try await $0.drive(.cmdRet, .tabKey(.shift), log.none(), .ret, log.got(["send"])) }
    }
    @Test func steerQueueFocusAndControls() async throws {
      let mod = CModel(draft: "more", state: mkSt { ($0.isRunning, $0.canSteer) = (true, true) })
      try await withComposer(mod, log.actions) { win in
        var (sendFrm, stopFrm) = (CGRect.zero, CGRect.zero)
        try await win.drive(
          .ret, .retMod([.command, .option]), .esc, .run { mod.state.isStopping = true }, .wait,
          .esc, .exp(win.focus(nil) && win.responder !== win.textView),
          .run { mod.focusRequest += 1 }, .wait,
          .exp(log.take() == ["send", "queueDraft", "stop"] && win.responder === win.textView),
          set(mod, ""))
        let menu = try win.menu(at: 0)
        let titles = menuTitles(menu)
        for item in ["Start a new side chat", "Goal", "Plan"] { try win.choose(item, in: menu) }
        try await win.drive(
          .exp(
            win.buttons.count == 1 && titles.contains("Files and images…")
              && titles.contains("Start a new side chat")), log.got(["sideChat", "goal", "plan"]),
          .run { mod.draft = "hi" }, .wait, .exp(win.buttons.count == 2), .tap(0),
          log.got(["send"]), .act { sendFrm = try req($0.buttons.first) },
          .run { mod.state.availability = .unavailable(reason: "x") }, .wait,
          .act { try $0.click(sendFrm.center) }, log.none(), set(mod, "") { $0.isRunning = true },
          .tap(0), .exp(try win.pressShortcut(keyCode: 47, characters: ".", modifiers: .command)),
          .exp(log.events == ["stop", "stop"]), .act { stopFrm = try req($0.buttons.first) },
          .run { mod.state.isStopping = true }, .wait, .act { try $0.click(stopFrm.center) },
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
          log.got(["queueDraft", "send", "queueDraft", "sendAll"]), .put(qMod, ""), .cmdRet,
          log.got(["sendAll"]))
      }
    }
    @Test func bannersReadOnlyAndCompletions() async throws {
      let mod = CModel(state: mkSt(.init()) { $0.delivery = .uncertain(message: "x") })
      let readOnly = mkSt { ($0.availability, $0.isReadOnly) = (.unavailable(reason: "x"), true) }
      var compSt = CState(
        slashCommands: [
          .init(name: "compact"), .init(name: "clear"), .init(name: "skill-one", isSkill: true),
        ], mentionCandidates: ["Package.swift", "Sources/", "Sources/App.swift"])
      compSt.isRunning = true
      try await withComposer(mod, log.actions) { win in
        try await win.drive(
          .tap(0), log.got(["acknowledge"]),
          set(mod, "n") { ($0.delivery, $0.offersUnsentMessage) = (.failed(message: "x"), true) },
          .hit("composer-delivery-error-retry", "composer-delivery-error-dismiss"),
          log.got(["restoreUnsent", "dismissDelivery"]), set(mod, "", Samp.idle), .foc, .type("a"),
          set(mod, nil, readOnly), .type("b"), .exp(mod.draft == "a"), set(mod, nil, Samp.idle),
          .foc, .type("c"), .exp(mod.draft == "ac"), set(mod, "/c", compSt), .foc, .down, .ret,
          .exp(mod.draft == "/clear "), log.none(), .put(mod, "/"), .upKey(), .ret,
          .exp(mod.draft == "/skill-one "), .put(mod, "/"), .esc, log.none(), .esc,
          log.got(["stop"]))
        for (draft, usesTab, wantD, wantEv) in [
          ("see @Pa", false, "see ", ["attachMention:Package.swift"]),
          ("@So", false, "@Sources/", []), ("@So", true, "", ["attachMention:Sources/"]),
        ] {
          try await win.drive(
            .put(mod, draft), usesTab ? .tabKey() : .ret, .exp(mod.draft == wantD), log.got(wantEv))
        }
      }
      var (forks, forkActs) = (0, log.actions)
      forkActs.extras.forkToContinue = { forks += 1 }
      try await withSlot { win in
        for style in [ComposerLayoutStyle.card, .touch] {
          let env = ctx(\.composerLayoutStyle, style)
          for view in [
            ComposerView(draft: .constant("d"), state: readOnly, actions: forkActs).makeView(
              in: env),
            CLIComposer(draft: .constant("d"), state: readOnly, actions: forkActs).makeView(
              in: env),
          ] {
            try await win.drive(
              .run { forks = 0 }, .show(view), .hit("composer-fork-to-continue"), .exp(forks == 1),
              log.none())
          }
        }
      }
      var txtOnly = log.actions
      txtOnly.extras.attachMention = nil
      let plain = CModel(draft: "@Pa", state: compSt)
      try await withComposer(plain, txtOnly) {
        try await $0.drive(.tabKey(), .exp(plain.draft == "@Package.swift "))
      }
    }
    @Test func recallAccessoriesAndNotices() async throws {
      (log.lastQueued, log.prompts) = ("queued text", ["older", "newest"])
      var hist = log.actions
      hist.extras.history = log.history
      let mod = CModel(state: .init())
      try await withComposer(mod, hist) { win in
        try await win.drive(.upKey(), .exp(mod.draft == "queued text"), .put(mod, ""))
        for (isUp, mods, want): (Bool, Mod, String) in [
          (true, [], "newest"), (true, .command, "newest"), (true, [], "older"),
          (false, .command, "older"), (false, [], "newest"), (false, [], ""),
        ] { try await win.drive(isUp ? .upKey(mods) : .downMod(mods), .exp(mod.draft == want)) }
        try await win.drive(
          .put(mod, "typed"), .upKey(), .exp(mod.draft == "typed"),
          set(mod, "") { $0.quotes = [.init(text: "q")] }, .upKey(), .exp(mod.draft.isEmpty),
          set(mod) {
            $0.attachments = [
              att("r", "r.png", .image), att("up", "a", .file, .uploading(progress: 0.25)),
              att("bad", "b", .file, .failed(message: "x")),
            ]
          }, .hit("draft-attachment-remove-up", "draft-attachment-retry-bad"),
          log.got(["removeAttachment:up", "retryAttachment:bad"]),
          set(mod) { $0.attachments = [att("a", "a.png", .image)] }, .ret, log.got(["send"]),
          set(mod) { $0.mentions = ["src/main.swift", "docs/"] }, .has("src/main.swift"), .tap(1),
          .ret, log.got(["removeMention:docs/", "send"]),
          set(mod) { $0.quotes = [.init(text: "quoted"), .init(before: "lead", text: "again")] },
          .has("quoted"), .tap(0), log.got(["removeQuote:0"]), .typ(0, "x"),
          .exp(log.take().first?.hasPrefix("lead:1:") == true),
          set(mod) {
            ($0.quotes, $0.availability) = ([.init(text: "q")], .unavailable(reason: "x"))
          },
          .act {
            let btns = $0.views(NSButton.self).filter { !($0 is NSPopUpButton) }
            chk(!btns.isEmpty, btns.allSatisfy { !$0.isEnabled })
          }, set(mod) { ($0.isRunning, $0.commandNotice) = (true, "x") }, .foc, .esc,
          .run { mod.state.commandNotice = nil }, .tick, .esc, log.got(["dismissNotice", "stop"]),
          set(mod) { $0.connection = .init(message: "Disconnected", isFailure: true) },
          .has("Disconnected"), .tap(1), log.got(["reconnect"]))
      }
      let single = CModel(state: .init())
      try await withComposer(single, log.actions) {
        try await $0.drive(.upKey(), .exp(single.draft == "newest"), log.got(["recallPrevious"]))
      }
    }
    @Test func pasteFlowsAndHelpers() async throws {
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
      let mod = CModel(state: CState())
      try await withComposer(mod, log.actions) {
        try await $0.drive(
          .run { clip(png) }, paste, .exp(log.attachments.count == 1),
          .run { log.attachments = [] }, .run { clip(Data([1, 2, 3]), .tiff) }, paste,
          .has("could not be read as an image"), .exp(log.attachments.isEmpty), .tap(1),
          .not("could not be read as an image"), .run { mod.state.acceptsAttachments = false },
          .wait, .run { clip(png) }, paste, .has("can't take attachments right now."))
      }
      clip(png, text: "a whole sentence here")
      let skipSent = !PasteboardImages.shouldAttach(Side.pasteboard)
      clip(png, text: "https://example.com/a.png")
      let lines = rep("word\r\n", 39)
      let file = try req(
        PastedTextAttachment(lines + "last", names: ["pasted-text.txt", "pasted-text (2).txt"]))
      chk(log.attachments.isEmpty, skipSent, PasteboardImages.shouldAttach(Side.pasteboard))
      chk(PastedTextAttachment(lines, names: []) == nil, file.filename == "pasted-text (3).txt")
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
    @Test func queueControlsEditAndReorder() async throws {
      let mod = CModel(state: .init())
      try await withComposer(mod, log.actions) { win in
        try await win.drive(
          set(mod) { ($0.isRunning, $0.canSteer, $0.queue) = (true, true, Self.twoQ) },
          .has("2 messages"), .tap(4, 5, 1), log.got(["sendNow:two", "remove:two", "sendNow:one"]))
        let frames = win.buttons
        for (idx, dis, move) in [(0, "Move Up", "Move Down"), (3, "Move Down", "Move Up")] {
          let menu = try req(win.contextMenu(at: frames[idx].center))
          chk(menu.items.first { $0.title == dis }?.isEnabled == false)
          try win.choose(move, in: menu)
        }
        try await win.drive(
          log.got(["move:[0]:2", "move:[1]:0"]),
          set(mod) {
            ($0.isRunning, $0.canSteer, $0.queue) = (
              true, true,
              [qMsg("bad", "b", .failed(message: "x")), qMsg("wait", "w", .waitingForHost)]
            )
          }, .has("Retry", "Waiting for host"), .tap(1), log.got(["sendNow:bad"]),
          set(mod) { ($0.isRunning, $0.queue) = (true, [qMsg("g", "g", .sending)]) },
          .see(["Sending"], hidden: ["Remove"]),
          set(mod) { ($0.isRunning, $0.canSteer, $0.queue) = (true, false, Self.twoQ) },
          .not("Send now"), .run { mod.state.isRunning = false }, .wait, .has("Send now"),
          set(mod) { ($0.isRunning, $0.queue) = (true, [qMsg("one", "first")]) },
          .hit("queued-edit-one"), .typ(0, "  more "), .hit("queued-edit-save-one"))
        let edited = log.take()
        try await win.drive(
          .exp(
            edited.count == 1 && edited.first?.hasPrefix("edit:one:") == true
              && edited.first?.hasSuffix(" ") == false),
          set(mod, "draft") { $0.queue = [qMsg("one", "first")] }, .tap(0), .esc, log.none(),
          .exp(mod.draft == "draft"),
          set(mod) {
            ($0.isRunning, $0.queue) = (
              true,
              [
                .init(
                  id: "two", text: "", files: [.init(name: "a.png", isImage: true)],
                  mentions: ["main.swift"])
              ]
            )
          }, .tap(0), .ret, log.got(["edit:two:"]))
      }
      var noMove = log.actions
      noMove.extras.moveQueued = nil
      try await withComposer(CModel(state: CState(queue: Self.twoQ)), noMove) {
        let titles = menuTitles(try req($0.contextMenu(at: $0.buttons[0].center)))
        chk(!titles.contains("Move Up"), titles.contains("Remove"))
      }
    }
    @Test func indicatorsAndCommandPickers() async throws {
      var tray = ComposerTray()
      tray.indicators = .init(subagents: [
        .init(id: "a", title: "Agent a", agent: "Survey the docs", status: .working),
        .init(id: "b", title: "Agent b", agent: "Agent b", status: .needsYou),
      ])
      func popRows(_ win: Win) -> [CGRect] {
        win.popoverViews.compactMap { ($0 as? MacSubagentRow)?.button }.filter(\.isEnabled).map {
          $0.frameIn()
        }.sorted { $0.midY > $1.midY }
      }
      func openPop(_ win: Win) throws -> NSView {
        try win.click(win.clickPoint(try req(win.chips.first)))
        _ = settled { win.popoverWindow?.contentView != nil }
        return try req(win.popoverWindow?.contentView)
      }
      let mod = CModel(state: CState(tray: tray))
      try await withComposer(mod, log.actions) { win in
        let (shown, rows) = (try win.shownText(under: openPop(win)), popRows(win))
        try #require(rows.count == 2)
        try win.clickInPopover(at: rows[1].center)
        @MainActor func trayStep(_ edit: @escaping @MainActor (inout ComposerTray) -> Void)
          -> UIStep
        {
          .act { win in
            var next = ComposerTray()
            edit(&next)
            mod.state = CState(tray: next)
            _ = (await win.settleTasks(), try win.click(win.clickPoint(try req(win.chips.first))))
          }
        }
        try await win.drive(
          .exp(
            shown.contains("Agent a") && shown.contains("Survey the docs")
              && settled { win.popoverWindow == nil }), log.got(["subagent:b"]),
          .act { _ = try openPop($0) }, .run { mod.state.tray?.indicators.subagents = [] },
          .evn { $0.popoverWindow == nil }, .exp(win.chips.isEmpty),
          trayStep { $0.indicators = .init(goal: .init(objective: "Ship", status: "active")) },
          log.got(["openGoal"]),
          trayStep {
            $0.indicators = .init(
              backgroundTasks: 1, backgroundTaskList: [.init(id: "1", title: "S", command: "x")])
          }, .evn { $0.popoverWindow != nil },
          .run { mod.state.tray?.indicators.backgroundTasks = 0 }, .evn { $0.popoverWindow == nil },
          trayStep { ($0.pullRequest, $0.pullRequestStatus) = ("#2041", .open) },
          log.got(["pullRequests"]),
          set(
            mod, nil,
            CState(configuration: Samp.codexConfiguration, approvalModes: Samp.codexModes())))
        for (path, id) in [
          (\CState.approvalPickerRequest, "composer-approval-picker-approve-for-me"),
          (\.modelPickerRequest, "composer-model-picker-default"),
          (\.modelPickerRequest, "composer-model-picker-gpt-5.2-codex"),
        ] {
          try await win.drive(
            .run { mod.state[keyPath: path] += 1 }, .evn { $0.sheet != nil },
            .exp(try win.button(id).isEnabled), .btnID(id), .evn { $0.sheet == nil })
        }
        try await win.drive(
          log.got(["mode:approve-for-me", "model:default", "model:gpt-5.2-codex"]), set(mod),
          .run { (mod.state.approvalPickerRequest, mod.state.modelPickerRequest) = (1, 1) }, .wait,
          .exp(win.sheet == nil))
      }
      var noOpen = log.actions
      noOpen.extras.indicators.openSubagent = nil
      try await withComposer(CModel(state: .init(tray: tray)), noOpen) {
        try await $0.drive(.act { _ = try openPop($0) }, .exp(popRows($0).isEmpty))
      }
      try await withSlot(
        ComposerPullRequestPreview(pullRequests: [
          .init(
            id: "1", number: 12, title: "Fix the thing", repo: "omnigent", url: "https://x",
            status: .open, detail: "")
        ]).makeView()
      ) {
        try await $0.drive(
          .has("omnigent #12", "Fix the thing"),
          .show(ExecutionContextDetails(context: Samp.context).makeView(in: .init())),
          .has("Mac Studio · online", "auth-refresh"))
      }
    }
    @Test func reconnectAndHostMoveSheets() async throws {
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
      var expected = HMChoice(hostID: "new", workspace: "/src/app")
      (expected.branch, expected.baseBranch) = ("feature", "main")
      try await withSlot(
        SessionLivenessRow(notice: notice(.stranded), actions: acts).makeView(in: .init()),
        resetSideEffects: false
      ) {
        try await $0.drive(
          .tap(0), .sees("Resume on a Machine…"), .exp(sheets.shown == .reconnect), .tapEnd(3),
          .sees("Start Session"), .exp(sheets.shown == .resume && sSpy.log.entries.isEmpty),
          .endSht, .show(swSheet()), .til(sSpy.homes == ["new"]), .tapEnd(2),
          .til(sSpy.browsed == ["new"]), .tapEnd(0), .til(!sSpy.choices.isEmpty),
          .til(sSpy.closes == 1),
          .exp(sSpy.choices == [HMChoice(hostID: "new", workspace: "/Users/me")]),
          .run { sSpy.homes = [] }, .show(swSheet(mov(.success(Self.hosts + [hst("third")])))),
          .drain, .mnu(0, "Third"), .drain, .exp(sSpy.homes == ["new", "third"]),
          .run { sSpy.choices = [] },
          .show(hostSheet(.resume(preferredHostID: "new", workspace: "/src/app"), mov())), .drain,
          .typ(1, "feature"), .tick, .typ(2, "main"), .tick, .tapEnd(0), .drain,
          .exp(sSpy.choices == [expected]))
      }
    }
    @Test func hostMoveErrorsSandboxGoalAndRewind() async throws {
      let (sSpy, sbxHost) = (sSpy, [HMTarget.sandbox("modal", name: "Modal Sandbox")])
      let sbxActs = mov(.success(sbxHost), home: nil) {
        $0.isEmpty && !$1.isEmpty
          ? HostMoveRepoProblem(
            isBranch: false, message: "Add the repository this branch belongs to.") : nil
      }
      var expected = HMChoice(hostID: "__sandbox__:modal", workspace: "")
      expected.sandbox = HostMoveSandbox(
        provider: "modal", repository: "https://github.com/org/repo", branch: "main")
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
      try await withSlot(swSheet(mov(out: .failed("Denied")))) { win in
        try await win.drive(
          .drain, .tapEnd(0), .drain, .exp(sSpy.closes == 0), .show(swSheet()), .drain,
          .rep(0, "relative"), .tapEnd(0), .drain, .exp(sSpy.closes == 1), .show(swSheet(sbxActs)),
          .drain, .typ(1, "main"), .tick, .has("Add the repository this branch belongs to."),
          .typ(0, "https://github.com/org/repo"), .tick, .tapEnd(0), .til(!sSpy.choices.isEmpty),
          .exp(sSpy.choices == [expected]),
          .show(
            swSheet(mov(.success(sbxHost), home: nil, out: .unconfirmed("Sandbox quota reached")))),
          .drain, .tapEnd(0), .til(sSpy.choices.count == 2), .tick, .has("Sandbox quota reached"),
          .show(
            hostSheet(
              .resume(preferredHostID: nil, workspace: nil),
              mov(.failure(FolderBrowseError(message: "Server down"))))), .sees("Server down"),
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
