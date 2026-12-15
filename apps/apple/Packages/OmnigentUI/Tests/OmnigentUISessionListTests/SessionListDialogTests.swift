#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Sidebar: delete and archive dialogs", .serialized)
  @MainActor
  struct SessionListDialogTests {
    private let beta = SidebarFixture.beta
    private let gamma = SidebarFixture.gamma

    private func sheet(
      _ sessions: [SessionSummary], branches: [String: String], spy: SidebarSpy
    ) -> NSView {
      DeleteSessionsSheet(
        sessions: sessions, branches: branches,
        delete: { spy.calls.append("delete \($0.sorted().joined(separator: ","))") },
        cancel: { spy.calls.append("cancel") }
      ).makeView(in: .init())
    }

    @Test("deleting one session without a branch has just Cancel and Delete")
    func plain() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        sheet([beta], branches: [:], spy: spy), width: 480, height: 300)
      defer { screen.close() }
      #expect(screen.controlFrames.count == 2)
      try screen.clickControl(at: 0)
      #expect(spy.calls == ["cancel"])
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls == ["cancel", "delete "])

    }

    @Test("a branch stays unless its box is checked")
    func oneBranch() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        sheet([beta, gamma], branches: ["beta": "feature/b"], spy: spy), width: 480, height: 400)
      defer { screen.close() }
      // One branch: no All box. Its checkbox, Cancel, Delete.
      #expect(screen.controlFrames.count == 3)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls == ["delete "])
      try screen.clickControl(at: 0)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.last == "delete beta")
      try screen.clickControl(at: 0)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.last == "delete ")
    }

    @Test("All branches checks and clears them all, and follows the boxes")
    func allBranches() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(
        sheet([beta, gamma], branches: ["beta": "b", "gamma": "g"], spy: spy), width: 480,
        height: 500)
      defer { screen.close() }
      // All, two checkboxes, Cancel, Delete.
      #expect(screen.controlFrames.count == 5)
      try screen.clickControl(at: 0)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.last == "delete beta,gamma")
      try screen.clickControl(at: 1)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.last == "delete gamma")
      try screen.clickControl(at: 0)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.last == "delete beta,gamma")
      try screen.clickControl(at: 0)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.last == "delete ")
    }

    @Test("Delete on a worktree session opens the branch sheet, and only its answer deletes")
    func branchFlow() throws {
      var state = SidebarFixture.state
      state.rowInfo = ["beta": SessionRowInfo(branch: "feature/b")]
      let spy = SidebarSpy(state)
      var actions = spy.actions
      actions.sessions.deleteWithBranch = { spy.calls.append("delete \($0.id) branch \($1)") }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions), width: 300, height: 800)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: SidebarFixture.betaRow))
      try screen.choose("Delete\u{2026}", in: menu)
      #expect(screen.window.attachedSheet != nil)
      #expect(spy.calls.isEmpty)
      // The branch's box, Cancel, Delete.
      try screen.clickControl(at: 1)
      #expect(spy.calls.isEmpty)
      #expect(screen.window.attachedSheet == nil)

      try screen.choose("Delete\u{2026}", in: menu)
      try screen.clickControl(at: 0)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls == ["delete beta branch true"])
    }

    @Test("Delete on a session without a worktree asks in a dialog instead")
    func dialogFlow() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      var actions = spy.actions
      actions.sessions.deleteWithBranch = { spy.calls.append("delete \($0.id) branch \($1)") }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions), width: 300, height: 800)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: SidebarFixture.betaRow))
      try screen.choose("Delete\u{2026}", in: menu)
      #expect(screen.window.attachedSheet == nil)
      #expect(spy.calls == ["delete beta"])
    }

    @Test("the worktree preference decides, unless cleanup can't run")
    func archiveDecision() {
      let ids: Set<String> = ["a"]
      func decide(_ ids: Set<String>, _ supported: Bool, _ preference: String?)
        -> ArchiveWorktreeDecision
      {
        .resolve(worktreeSessionIDs: ids, cleanupSupported: supported, preference: preference)
      }
      #expect(decide(ids, false, "true") == .archive(deletingWorktrees: []))
      #expect(decide([], true, "true") == .archive(deletingWorktrees: []))
      #expect(decide(ids, true, "true") == .archive(deletingWorktrees: ids))
      #expect(decide(ids, true, "false") == .archive(deletingWorktrees: []))
      #expect(decide(ids, true, nil) == .ask(worktreeSessionIDs: ids))
      #expect(decide(ids, true, "junk") == .ask(worktreeSessionIDs: ids))
    }

    private func promptWindow(
      spy: SidebarSpy, request: ArchiveWorktreeRequest
    ) -> OffscreenWindow<NSView> {
      let screen = OffscreenWindow(NSView(), width: 300, height: 200)
      let pending = NativeValue<ArchiveWorktreeRequest?>.local(request)
      let context = NativeViewContext(view: screen.host)
      let presented = context.archiveWorktreePrompt(pending) { request, delete, remember in
        spy.calls.append("choose \(request.sessionIDs) \(delete) \(remember)")
      }
      #expect(presented)
      screen.settle()
      return screen
    }

    @Test("the worktree prompt reports the choice, and Cancel reports nothing")
    func archivePrompt() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let one = ArchiveWorktreeRequest(sessionIDs: ["a"], worktreeSessionIDs: ["a"])
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      let screen = promptWindow(spy: spy, request: one)
      defer { screen.close() }
      #expect(SystemSideEffects.record.alertMessages.contains("Also delete the worktree?"))
      #expect(spy.calls == [#"choose ["a"] true false"#])

      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      let many = ArchiveWorktreeRequest(sessionIDs: ["a", "b"], worktreeSessionIDs: ["a", "b"])
      let second = promptWindow(spy: spy, request: many)
      defer { second.close() }
      #expect(SystemSideEffects.record.alertMessages.contains("Also delete the worktrees?"))
      #expect(spy.calls.last == #"choose ["a", "b"] false false"#)

      spy.calls = []
      SystemSideEffects.answer(alert: .alertThirdButtonReturn)
      let third = promptWindow(spy: spy, request: one)
      defer { third.close() }
      #expect(spy.calls.isEmpty)
      #expect(one.id == ["a"])
    }

    /// The text field whose editor has the keyboard on the window's sheet, if any.
    private func editingField(on window: NSWindow) -> NSTextField? {
      guard let editor = window.attachedSheet?.firstResponder as? NSTextView, editor.isFieldEditor
      else { return nil }
      return editor.delegate as? NSTextField
    }

    @Test("the Rename Session prompt opens with the keyboard in its title, so typing renames")
    func renamePromptFocusesTheTitle() async throws {
      SystemSideEffects.reset()
      SystemSideEffects.showAlertSheets()
      defer { SystemSideEffects.reset() }
      let screen = OffscreenWindow(NSView(), width: 400, height: 300)
      defer { screen.close() }
      let context = NativeViewContext(view: screen.host)
      #expect(context.sessionRenamePrompt(.local(beta), text: .local("Beta"), rename: nil))
      defer {
        if let sheet = screen.window.attachedSheet { screen.window.endSheet(sheet) }
      }
      let focused = await screen.waitUntil { editingField(on: screen.window) != nil }
      #expect(
        focused,
        "first responder \(String(describing: screen.window.attachedSheet?.firstResponder))")
      try screen.type("Gamma")
      #expect(editingField(on: screen.window)?.stringValue == "Gamma")
    }

    @Test("Remember my choice shows on the worktree prompt, not on the alerts of what it wraps")
    func rememberStaysOnThePrompt() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let one = ArchiveWorktreeRequest(sessionIDs: ["a"], worktreeSessionIDs: ["a"])
      let prompt = promptWindow(spy: spy, request: one)
      defer { prompt.close() }
      #expect(
        SystemSideEffects.record.suppressibleAlertMessages.contains("Also delete the worktree?"))

      let screen = OffscreenWindow(NSView(), width: 300, height: 200)
      defer { screen.close() }
      let context = NativeViewContext(view: screen.host)
      #expect(!context.archiveWorktreePrompt(.constant(nil)) { _, _, _ in })
      #expect(context.sessionRenamePrompt(.local(beta), text: .local("Beta"), rename: nil))
      #expect(SystemSideEffects.record.alertMessages.contains("Rename Session"))
      #expect(!SystemSideEffects.record.suppressibleAlertMessages.contains("Rename Session"))
    }

    @Test("ticking Remember my choice reports it with the answer, and only for that answer")
    func rememberedChoice() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let one = ArchiveWorktreeRequest(sessionIDs: ["a"], worktreeSessionIDs: ["a"])
      SystemSideEffects.answer(alert: .alertSecondButtonReturn, ticksSuppression: true)
      let kept = promptWindow(spy: spy, request: one)
      defer { kept.close() }
      #expect(spy.calls == [#"choose ["a"] false true"#])

      SystemSideEffects.answer(alert: .alertFirstButtonReturn, ticksSuppression: true)
      let deleted = promptWindow(spy: spy, request: one)
      defer { deleted.close() }
      #expect(spy.calls.last == #"choose ["a"] true true"#)

      // Cancel with the box ticked remembers nothing, for this prompt or the next.
      spy.calls = []
      SystemSideEffects.answer(alert: .alertThirdButtonReturn, ticksSuppression: true)
      let cancelled = promptWindow(spy: spy, request: one)
      defer { cancelled.close() }
      #expect(spy.calls.isEmpty)
    }

    @Test("A disabled Fork explains why, and the enabled item dispatches its session")
    func reasoned() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(NSView(), width: 200, height: 50)
      defer { screen.close() }
      func menu(reason: String?) -> NSMenu {
        var actions = spy.sessionActions
        actions.fork = { spy.calls.append("fork \($0.id)") }
        actions.forkUnavailableReason = { _ in reason }
        return SessionRowMenu(
          session: beta, isUnread: false, isShared: false, pinLimitReached: false,
          projects: [], actions: actions, rename: {}, confirmDelete: {}, confirmLeave: {},
          confirmStop: {}
        ).nativeMenu(in: .init())
      }
      let enabled = menu(reason: nil)
      try screen.choose("Fork", in: enabled)
      #expect(spy.calls == ["fork beta"])
      let disabled = try #require(menu(reason: "Busy").item(named: "Fork"))
      #expect(!disabled.isEnabled)
      #expect(disabled.toolTip == "Busy" && disabled.subtitle == "Busy")
      #expect(spy.calls == ["fork beta"])
    }

    @Test("a payload only reads back when it's ours")
    func dragPayload() {
      #expect(SidebarDragItem(payload: SidebarDragItem.session("s").payload) == .session("s"))
      #expect(SidebarDragItem(payload: SidebarDragItem.project("p").payload) == .project("p"))
      #expect(SidebarDragItem(payload: "https://example.test") == nil)
    }
  }
#endif
