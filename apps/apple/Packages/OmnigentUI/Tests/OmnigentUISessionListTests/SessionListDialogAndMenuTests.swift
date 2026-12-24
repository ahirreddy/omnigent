#if os(macOS)
  import enum OmnigentCoreFFI.AttentionState
  import enum OmnigentCoreFFI.SessionFilter
  import enum OmnigentCoreFFI.SessionListStatus
  import struct OmnigentCoreFFI.SessionFamily
  import AppKit
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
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

    private func promptWindow(
      spy: SidebarSpy, request: ArchiveWorktreeRequest
    ) -> OffscreenWindow<NSView> {
      let screen = OffscreenWindow(NSView(), width: 300, height: 200)
      let pending = NativeValue<ArchiveWorktreeRequest?>.local(request)
      let context = NativeViewContext(view: screen.host)
      #expect(
        context.archiveWorktreePrompt(pending) { request, delete, remember in
          spy.calls.append("choose \(request.sessionIDs) \(delete) \(remember)")
        })
      screen.settle()
      return screen
    }

    @Test("Delete sheet handles plain sessions, single branches, and All branches toggle")
    func deleteSheetBranches() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let plain = OffscreenWindow(sheet([beta], branches: [:], spy: spy), width: 480, height: 300)
      defer { plain.close() }
      #expect(plain.controlFrames.count == 2)
      try plain.clickControl(at: 0)
      try plain.press(keyCode: 36, characters: "\r")
      #expect(spy.calls == ["cancel", "delete "])

      spy.calls = []
      let all = OffscreenWindow(
        sheet([beta, gamma], branches: ["beta": "b", "gamma": "g"], spy: spy), width: 480,
        height: 500)
      defer { all.close() }
      #expect(all.controlFrames.count == 5)
      try all.clickControl(at: 0)
      try all.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.last == "delete beta,gamma")
      try all.clickControl(at: 1)
      try all.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.last == "delete gamma")
      try all.clickControl(at: 0)
      try all.clickControl(at: 0)
      try all.press(keyCode: 36, characters: "\r")
      #expect(spy.calls.last == "delete ")
    }

    @Test("Delete on a worktree session opens the branch sheet; non-worktree uses a confirmation dialog")
    func deleteFlows() throws {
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
      #expect(screen.window.attachedSheet != nil && spy.calls.isEmpty)
      try screen.clickControl(at: 1)
      #expect(spy.calls.isEmpty && screen.window.attachedSheet == nil)

      try screen.choose("Delete\u{2026}", in: menu)
      try screen.clickControl(at: 0)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(spy.calls == ["delete beta branch true"])

      let plainSpy = SidebarSpy(SidebarFixture.state)
      var plainActions = plainSpy.actions
      plainActions.sessions.deleteWithBranch = { plainSpy.calls.append("delete \($0.id) branch \($1)") }
      let plainScreen = OffscreenWindow(
        SidebarHarness(spy: plainSpy, actions: plainActions), width: 300, height: 800)
      defer { plainScreen.close() }
      try plainScreen.choose(
        "Delete\u{2026}", in: try #require(try plainScreen.menu(ofRow: SidebarFixture.betaRow)))
      #expect(plainScreen.window.attachedSheet == nil && plainSpy.calls == ["delete beta"])
    }

    @Test("Archive worktree decision and prompt respect preferences, cleanup support and Remember choice")
    func archiveWorktreeDecisionAndPrompt() throws {
      let ids: Set<String> = ["a"]
      #expect(
        ArchiveWorktreeDecision.resolve(
          worktreeSessionIDs: ids, cleanupSupported: false, preference: "true")
          == .archive(deletingWorktrees: []))
      #expect(
        ArchiveWorktreeDecision.resolve(
          worktreeSessionIDs: ids, cleanupSupported: true, preference: "true")
          == .archive(deletingWorktrees: ids))
      #expect(
        ArchiveWorktreeDecision.resolve(
          worktreeSessionIDs: ids, cleanupSupported: true, preference: "false")
          == .archive(deletingWorktrees: []))
      #expect(
        ArchiveWorktreeDecision.resolve(
          worktreeSessionIDs: ids, cleanupSupported: true, preference: nil)
          == .ask(worktreeSessionIDs: ids))

      let spy = SidebarSpy(SidebarFixture.state)
      let one = ArchiveWorktreeRequest(sessionIDs: ["a"], worktreeSessionIDs: ["a"])
      SystemSideEffects.answer(alert: .alertFirstButtonReturn, ticksSuppression: true)
      let deleted = promptWindow(spy: spy, request: one)
      defer { deleted.close() }
      #expect(spy.calls == [#"choose ["a"] true true"#])
      #expect(
        SystemSideEffects.record.suppressibleAlertMessages.contains("Also delete the worktree?"))

      spy.calls = []
      SystemSideEffects.answer(alert: .alertThirdButtonReturn, ticksSuppression: true)
      let cancelled = promptWindow(spy: spy, request: one)
      defer { cancelled.close() }
      #expect(spy.calls.isEmpty)
    }

    @Test("Rename Session prompt focuses its field and disabled Fork surfaces its reason")
    func renameFocusAndDisabledFork() async throws {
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
      func editingField() -> NSTextField? {
        guard let editor = screen.window.attachedSheet?.firstResponder as? NSTextView,
          editor.isFieldEditor
        else { return nil }
        return editor.delegate as? NSTextField
      }
      #expect(await screen.waitUntil { editingField() != nil })
      try screen.type("Gamma")
      #expect(editingField()?.stringValue == "Gamma")

      let spy = SidebarSpy(SidebarFixture.state)
      var actions = spy.sessionActions
      actions.forkUnavailableReason = { _ in "Busy" }
      let menu = SessionRowMenu(
        session: beta, isUnread: false, isShared: false, pinLimitReached: false,
        projects: [], actions: actions, rename: {}, confirmDelete: {}, confirmLeave: {},
        confirmStop: {}
      ).nativeMenu(in: .init())
      let disabled = try #require(menu.item(named: "Fork"))
      #expect(!disabled.isEnabled && disabled.subtitle == "Busy")
    }
  }

  @Suite("Sidebar: a session row's context menu", .serialized)
  @MainActor
  struct SessionListMenuTests {
    private func sidebar(_ state: SidebarViewState = SidebarFixture.state) -> (
      SidebarSpy, OffscreenWindow<NSView>
    ) {
      let spy = SidebarSpy(state)
      return (spy, OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 700))
    }

    private func choose(
      _ title: String, row: Int, _ screen: OffscreenWindow<NSView>
    ) throws {
      try screen.choose(title, in: try #require(try screen.menu(ofRow: row)))
    }

    @Test("Row menu lists items in order and dispatches Pin, Unpin, Archive, Fork, Share, Read/Unread and Copy")
    func directActionsAndCopies() throws {
      var state = SidebarFixture.state
      state.list.unreadIds = ["gamma"]
      let (spy, screen) = sidebar(state)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: SidebarFixture.betaRow))
      #expect(
        menu.titles == [
          "Pin", "Share", "Fork", "Rename\u{2026}", "Mark as unread", "Add to project", "Archive",
          "Delete\u{2026}", "Open in New Window", "Open in Split View", "Copy Link",
          "Copy Session ID",
        ])
      try choose("Pin", row: SidebarFixture.betaRow, screen)
      try choose("Unpin", row: SidebarFixture.pinnedRow, screen)
      try choose("Archive", row: SidebarFixture.betaRow, screen)
      try choose("Fork", row: SidebarFixture.betaRow, screen)
      try choose("Share", row: SidebarFixture.betaRow, screen)
      try choose("Mark as unread", row: SidebarFixture.betaRow, screen)
      try choose("Mark as read", row: SidebarFixture.gammaRow, screen)
      try choose("Open in New Window", row: SidebarFixture.betaRow, screen)
      try choose("Open in Split View", row: SidebarFixture.betaRow, screen)
      #expect(
        spy.calls == [
          "pin beta true", "pin pinned false", "archive beta true", "fork beta", "share beta",
          "unread beta true", "unread gamma false", "window beta", "split beta",
        ])
      try choose("Copy Session ID", row: SidebarFixture.betaRow, screen)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "beta")
      try choose("Copy Link", row: SidebarFixture.betaRow, screen)
      #expect(
        SystemSideEffects.pasteboard.string(forType: .string) == "https://example.test/s/beta")
    }

    @Test("Mute, inherited mute and unseen muted rows follow server per-viewer mute rules")
    func muteVariants() throws {
      var state = SidebarFixture.state
      state.list.sessions[1].isMuted = true
      let spy = SidebarSpy(state)
      spy.offersMute = true
      spy.mutedUnseen = ["beta"]
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 700)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: SidebarFixture.betaRow))
      #expect(menu.item(named: "Unmute") != nil && menu.item(named: "Mark as unread") == nil)
      try screen.choose("Mark as read", in: menu)
      try screen.choose("Unmute", in: menu)
      try choose("Mute", row: SidebarFixture.gammaRow, screen)
      #expect(spy.calls == ["unread beta false", "mute beta false", "mute gamma true"])

      var inherited = SidebarFixture.state
      inherited.list.sessions[1].isMutedByProject = true
      let inheritedSpy = SidebarSpy(inherited)
      inheritedSpy.offersMute = true
      let inheritedScreen = OffscreenWindow(
        SidebarHarness(spy: inheritedSpy), width: 300, height: 700)
      defer { inheritedScreen.close() }
      let inheritedMenu = try #require(try inheritedScreen.menu(ofRow: SidebarFixture.betaRow))
      #expect(inheritedMenu.item(named: "Muted with project")?.isEnabled == false)
    }

    @Test("Pin limit disables Pin dynamically while allowing Unpin")
    func pinLimit() async throws {
      var state = SidebarFixture.state
      state.pinLimit = 1
      let (spy, screen) = sidebar(state)
      defer { screen.close() }
      let menu = try #require(try screen.menu(ofRow: SidebarFixture.betaRow))
      #expect(menu.item(named: "Pin")?.isEnabled == false)
      let pinnedMenu = try #require(try screen.menu(ofRow: SidebarFixture.pinnedRow))
      try screen.choose("Unpin", in: pinnedMenu)
      #expect(spy.calls == ["pin pinned false"])

      let table = try #require(screen.list as? MacSidebarListView)
      let cell = try #require(
        table.view(atColumn: 0, row: SidebarFixture.betaRow, makeIfNecessary: true)
          as? MacSidebarSessionCell)
      spy.state.pinLimit = 2
      #expect(
        await screen.waitUntil {
          cell.face.accessibilityCustomActions()?.contains { $0.name == "Pin" } == true
        })
    }

    @Test("Delete, automation deletion, Rename, Stop and Leave confirm or cancel before acting")
    func confirmationsAndSharedSessions() throws {
      var state = SidebarFixture.state
      state.list.sessions[1].canStop = true
      state.list.sessions[1].automationSourceID = "task_1"
      state.rowInfo["gamma"] = SessionRowInfo(isShared: true)
      let spy = SidebarSpy(state)
      spy.deletesSourceAutomations = true
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 700)
      defer { screen.close() }

      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      let betaRow = 12
      try choose("Delete\u{2026}", row: betaRow, screen)
      try choose("Rename\u{2026}", row: betaRow, screen)
      try choose("Stop session", row: betaRow, screen)
      try choose("Leave session\u{2026}", row: 10, screen)
      #expect(
        SystemSideEffects.record.alertMessages == [
          "Delete session and automation?", "Rename Session", "Stop session?",
          "Leave this session?",
        ])
      #expect(spy.calls.isEmpty)

      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try choose("Delete\u{2026}", row: betaRow, screen)
      try choose("Rename\u{2026}", row: betaRow, screen)
      try choose("Stop session", row: betaRow, screen)
      try choose("Leave session\u{2026}", row: 10, screen)
      #expect(spy.calls == ["delete beta", "rename beta Beta", "stop beta", "leave gamma"])

      let sharedMenu = try #require(try screen.menu(ofRow: 10))
      #expect(
        sharedMenu.item(named: "Delete\u{2026}") == nil && sharedMenu.item(named: "Share") == nil
          && sharedMenu.item(named: "Add to project") == nil)
    }

    @Test("Archived rows offer Unarchive alone; Move to project files and opens target folder")
    func archivedAndMoveToProject() async throws {
      var archivedState = SidebarViewState(
        list: SessionListViewState(sessions: [
          SessionSummary(id: "old", title: "Old", isArchived: true)
        ]))
      archivedState.display.show = .archived
      let (archivedSpy, archivedScreen) = sidebar(archivedState)
      defer { archivedScreen.close() }
      let archivedMenu = try #require(try archivedScreen.menu(ofRow: 8))
      #expect(
        archivedMenu.item(named: "Pin") == nil
          && archivedMenu.item(named: "Open in Split View") == nil)
      try archivedScreen.choose("Unarchive", in: archivedMenu)
      #expect(archivedSpy.calls == ["archive old false"])

      var moveState = SidebarFixture.state
      moveState.projects = [
        SessionProject(id: "p1", name: "Alpha", sessionIds: ["gamma"]),
        SessionProject(id: "p2", name: "Delta", sessionIds: []),
      ]
      moveState.list.sessions = [SidebarFixture.beta, SidebarFixture.gamma]
      let (moveSpy, moveScreen) = sidebar(moveState)
      defer { moveScreen.close() }
      let loose = try #require(try moveScreen.menu(ofRow: 9))
      try moveScreen.choose("Delta", in: loose)
      #expect(await moveScreen.waitUntil { moveSpy.calls == ["move beta p2", "load project p2"] })
      #expect(
        UserDefaults.standard.string(forKey: SidebarNavigationOrder.expandedProjectsKey) == "p2")
    }

    @Test("Row menus evaluate dynamic grid destinations at open time and bind to the clicked session")
    func dynamicGridTargets() async throws {
      var state = SidebarFixture.state
      state.projects = [SessionProject(id: "work", name: "Work folder", sessionIds: [])]
      let spy = SidebarSpy(state)
      var actions = spy.actions
      var destination = SidebarGrid(id: "first", title: "First grid")
      actions.sessions.gridTargetsForMenu = { [weak spy] in
        spy?.calls.append("grid targets")
        return [destination]
      }
      actions.sessions.openInGrid = { row, target, _ in spy.calls.append("open \(row) \(target)") }
      let screen = OffscreenWindow(
        SidebarHarness(spy: spy, actions: actions), width: 350, height: 820)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.list as? MacSidebarListView)
      let coordinator = try #require(table.delegate as? MacSidebarTable.Coordinator)
      func menu(for id: String) throws -> NSMenu {
        let row = try #require(coordinator.outline.ids.firstIndex(of: .session(id)))
        return try #require(try screen.menu(ofRow: row))
      }
      #expect(!spy.calls.contains("grid targets"))
      let beta = try menu(for: "beta")
      let first = try #require(beta.item(named: "First grid")?.submenu)
      destination = SidebarGrid(id: "second", title: "Second grid")
      let gamma = try menu(for: "gamma")
      #expect(gamma.item(named: "First grid") == nil && gamma.item(named: "Second grid") != nil)
      try screen.choose("Work folder", in: beta)
      first.performActionForItem(at: 0)
      #expect(spy.calls.contains("move beta work") && spy.calls.contains("open beta first"))
    }
  }
#endif
