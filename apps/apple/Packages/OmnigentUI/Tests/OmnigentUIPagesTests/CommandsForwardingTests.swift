#if os(macOS)
  import AppKit
  import Testing
  @testable import OmnigentUIComponents

  @Suite("Commands: forwarding keeps menus current")
  @MainActor
  struct CommandsForwardingTests {
    @Test("server commands forward to the newest actions, and report which are enabled")
    func serverCommands() {
      var log: [String] = []
      func actions(_ tag: String) -> ServerCommandActions {
        var actions = ServerCommandActions(
          reconnect: { log.append("\(tag) reconnect") },
          changeServer: { log.append("\(tag) change") }, signOut: { log.append("\(tag) out") })
        actions.newSession = { log.append("\(tag) new") }
        actions.newWindow = { log.append("\(tag) window") }
        return actions
      }
      #expect(ServerCommandActions().menuSignature == [false, false, false, false, false])
      let latest = actions("new")
      #expect(latest.menuSignature == [true, true, true, true, true])
      let forwarded = actions("old").forwarding { latest }
      forwarded.reconnect?()
      forwarded.changeServer?()
      forwarded.signOut?()
      forwarded.newSession?()
      forwarded.newWindow?()
      #expect(log == ["new reconnect", "new change", "new out", "new new", "new window"])
      log = []
      let gone = actions("old").forwarding { nil }
      gone.reconnect?()
      #expect(log.isEmpty)
      #expect(ServerCommandActions().forwarding { latest }.reconnect == nil)
    }

    @Test("palette commands forward to the newest actions")
    func paletteCommands() {
      var log: [String] = []
      let latest = PaletteCommandActions(
        openPalette: { log.append("palette") }, openShortcuts: { log.append("shortcuts") },
        findSession: { log.append("find") })
      #expect(latest.menuSignature)
      let forwarded = PaletteCommandActions(
        openPalette: {}, openShortcuts: {}, findSession: {}
      ).forwarding { latest }
      forwarded.openPalette()
      forwarded.openShortcuts()
      forwarded.findSession()
      #expect(log == ["palette", "shortcuts", "find"])
      log = []
      let gone = latest.forwarding { nil }
      gone.openPalette()
      gone.openShortcuts()
      gone.findSession()
      #expect(log.isEmpty)
    }

    @Test("A session's commands reach the newest ones, and nil stays nil")
    func sessionCommands() {
      var log: [String] = []
      func make(_ tag: String) -> SessionCommandActions {
        func entry(_ name: String) -> @MainActor () -> Void { { log.append("\(tag) \(name)") } }
        var actions = SessionCommandActions(
          send: entry("send"), interrupt: entry("stop"), jumpToLatest: entry("latest"),
          focusComposer: entry("composer"), toggleInspector: entry("inspector"),
          previousSession: entry("previous"), nextSession: entry("next"),
          toggleViewMode: entry("mode"), openChanges: entry("changes"))
        actions.rename = entry("rename")
        actions.chooseModel = entry("choose")
        actions.cycleModel = entry("model")
        actions.cycleEffort = entry("effort")
        actions.addNestedAgent = entry("nested")
        actions.approveOwnsCommandReturn = true
        return actions
      }
      let latest = make("latest")
      let forwarded = make("old").forwarding { latest }
      #expect(forwarded.menuSignature == latest.menuSignature)
      #expect(forwarded.approveOwnsCommandReturn)
      let items = [
        forwarded.send, forwarded.interrupt, forwarded.jumpToLatest, forwarded.focusComposer,
        forwarded.toggleInspector, forwarded.previousSession, forwarded.nextSession,
        forwarded.toggleViewMode, forwarded.openChanges, forwarded.rename, forwarded.chooseModel,
        forwarded.cycleModel, forwarded.cycleEffort, forwarded.addNestedAgent,
      ]
      for item in items { item?() }
      #expect(log.count == 14)
      let fromLatest = log.filter { $0.hasPrefix("latest ") }
      #expect(fromLatest.count == 14)
      #expect(SessionCommandActions().forwarding { latest }.send == nil)
      #expect(SessionCommandActions().menuSignature.allSatisfy { !$0 })
    }

    @Test("A window's tab commands reach the newest ones, and keep the menu's state")
    func tabCommands() {
      var log: [String] = []
      func make(_ tag: String, count: Int) -> TabCommandActions {
        func entry(_ name: String) -> @MainActor () -> Void { { log.append("\(tag) \(name)") } }
        var actions = TabCommandActions(
          newTab: entry("new"), closeTab: entry("close"), reopenClosedTab: entry("reopen"),
          selectTab: { log.append("\(tag) select \($0)") }, selectNextTab: entry("next"),
          selectPreviousTab: entry("previous"), togglePinned: entry("pin"),
          duplicateTab: entry("duplicate"), moveTabToNewWindow: entry("tear"),
          showAllTabs: entry("all"), openBrowser: entry("browser"),
          toggleTerminal: entry("terminal"), count: count)
        actions.supportsSplit = true
        actions.isSplit = true
        actions.hasNumberedLayout = true
        actions.splitPane = { log.append("\(tag) split \($0)") }
        actions.toggleSplit = entry("split")
        actions.focusPane = { log.append("\(tag) focus \($0.rawValue)") }
        actions.moveTabToOtherPane = entry("other pane")
        actions.newShell = entry("shell")
        return actions
      }
      let latest = make("latest", count: 3)
      let forwarded = make("old", count: 3).forwarding { latest }
      #expect(forwarded.menuSignature == latest.menuSignature)
      #expect(forwarded.count == 3)
      #expect(forwarded.supportsSplit && forwarded.isSplit)
      #expect(forwarded.hasNumberedLayout)
      forwarded.newTab()
      forwarded.selectTab(2)
      forwarded.focusPane?(.trailing)
      forwarded.splitPane?(.rows)
      let items = [
        forwarded.closeTab, forwarded.reopenClosedTab, forwarded.selectNextTab,
        forwarded.selectPreviousTab, forwarded.togglePinned, forwarded.duplicateTab,
        forwarded.moveTabToNewWindow, forwarded.showAllTabs, forwarded.openBrowser,
        forwarded.toggleTerminal, forwarded.toggleSplit, forwarded.moveTabToOtherPane,
        forwarded.newShell,
      ]
      for item in items { item?() }
      #expect(log.count == 17)
      let fromLatest = log.filter { $0.hasPrefix("latest ") }
      #expect(fromLatest.count == 17)
      #expect(log.contains("latest split rows"))
      #expect(log.contains("latest select 2"))
      #expect(log.contains("latest focus trailing"))
      let none = TabCommandActions().forwarding { latest }
      #expect(none.closeTab == nil)
      #expect(none.focusPane == nil)
      #expect(none.splitPane == nil)
      #expect(make("a", count: 1).menuSignature != make("a", count: 2).menuSignature)
    }

    @Test("every tab and right panel key is well formed across the indexes the app asks for")
    func indexedShortcuts() {
      for index in 0..<9 {
        _ = AppShortcuts.selectTab(index)
      }
      for index in 0..<6 {
        _ = AppShortcuts.rightPanelTab(index)
      }
    }
  }
#endif
