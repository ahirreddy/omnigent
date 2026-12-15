#if os(macOS)
  import AppKit
  import CoreGraphics
  import Testing

  @testable import OmnigentViewTesting

  @MainActor
  private func presenter(log: @escaping (String) -> Void) -> NSView {
    let present = EventButton("Sheet")
    present.performAction = { sender in
      let sheet = NSPanel(
        contentRect: CGRect(x: 0, y: 0, width: 160, height: 80), styleMask: [.titled],
        backing: .buffered, defer: false)
      sheet.isReleasedWhenClosed = false
      sheet.contentView = EventButton("Close") { [weak sheet] in
        guard let sheet else { return }
        log("close")
        sheet.sheetParent?.endSheet(sheet)
      }
      unsafe sender.window?.beginSheet(sheet)
    }
    let warning = EventButton("Alert")
    warning.performAction = { sender in
      guard let parent = unsafe sender.window else { return }
      let alert = NSAlert()
      alert.messageText = "Careful"
      alert.addButton(withTitle: "OK")
      alert.beginSheetModal(for: parent) { _ in log("alert") }
    }
    return EventColumn([
      present, confirmationButton("Dialog") { log("dialog") }, warning,
      menuButton("Menu") { log("item") },
    ])
  }

  /// Records the titles of the menu items sent to it.
  @MainActor
  private final class MenuChoiceTarget: NSObject {
    var chosen: [String] = []

    @objc func choose(_ sender: NSMenuItem) { chosen.append(sender.title) }
  }

  /// Windows of this process that a person could see right now.
  @MainActor
  private func visibleWindows() -> [String] {
    let options: CGWindowListOption = [.optionOnScreenOnly]
    let all = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    let ours = all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
    let shown = ours.filter { ($0[kCGWindowAlpha as String] as? Double ?? 0) > 0 }
    return shown.map { "\($0[kCGWindowBounds as String] ?? "unknown bounds")" }
  }

  @MainActor
  @Suite("Product code can't reach the person using this Mac", .serialized)
  struct SystemSideEffectsTests {
    init() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
    }

    @Test("the clipboard stays private to the test")
    func clipboard() {
      let real = NSPasteboard(name: .general)
      let before = real.changeCount
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString("copied", forType: .string)
      #expect(real.changeCount == before)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "copied")
      #expect(NSPasteboard.general.name != real.name)
    }

    @Test("opening and revealing are recorded")
    func workspace() throws {
      let link = try #require(URL(string: "https://example.com/a"))
      let file = URL(filePath: "/tmp/a.txt")
      #expect(NSWorkspace.shared.open(link))
      NSWorkspace.shared.open(link, configuration: .init()) { _, error in
        #expect(error == nil)
      }
      NSWorkspace.shared.activateFileViewerSelecting([file])
      #expect(SystemSideEffects.record.openedURLs == [link, link])
      #expect(SystemSideEffects.record.revealedURLs == [file])
    }

    @Test("opening files with an app records both, and a sheet or background panel answers")
    func openingWithAndPanelSheets() throws {
      let file = URL(filePath: "/tmp/a.txt")
      let app = URL(filePath: "/Applications/Editor.app")
      var opened = false
      NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { _, error in
        #expect(error == nil)
        opened = true
      }
      #expect(opened)
      #expect(SystemSideEffects.record.openedURLs == [file, app])

      SystemSideEffects.answer(panel: .OK)
      var answers: [NSApplication.ModalResponse] = []
      let window = NSWindow(
        contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      NSSavePanel().beginSheetModal(for: window) { answers.append($0) }
      NSOpenPanel().begin { answers.append($0) }
      #expect(answers == [.OK, .OK])
      #expect(SystemSideEffects.record.panelCount == 2)
      #expect(window.attachedSheet == nil)
    }

    /// The call itself is deprecated, and product code on an older path still makes it.
    @Test("the older way of bringing the app forward is recorded too")
    func activatingIgnoringOtherApps() {
      _ = unsafe NSApplication.shared.perform(
        NSSelectorFromString("activateIgnoringOtherApps:"), with: nil)
      #expect(SystemSideEffects.record.activationCount == 1)
    }

    @Test("panels and alerts answer without showing")
    func modals() {
      let alert = NSAlert()
      alert.messageText = "Delete?"
      #expect(alert.runModal() == .alertFirstButtonReturn)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn, panel: .OK)
      #expect(alert.runModal() == .alertSecondButtonReturn)
      #expect(NSOpenPanel().runModal() == .OK)
      #expect(NSSavePanel().runModal() == .OK)
      #expect(SystemSideEffects.record.alertMessages == ["Delete?", "Delete?"])
      #expect(SystemSideEffects.record.suppressibleAlertMessages.isEmpty)
      alert.showsSuppressionButton = true
      _ = alert.runModal()
      #expect(SystemSideEffects.record.suppressibleAlertMessages == ["Delete?"])
      #expect(alert.suppressionButton?.state == .off)
      SystemSideEffects.answer(ticksSuppression: true)
      _ = alert.runModal()
      #expect(alert.suppressionButton?.state == .on, "ticked as the test asked")
      #expect(SystemSideEffects.record.panelCount == 2)
      SystemSideEffects.reset()
      #expect(NSOpenPanel().runModal() == .cancel)
    }

    @Test("a panel can hold a chosen file, and opening can fail")
    func chosenFileAndFailedOpen() async throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      defer { SystemSideEffects.reset() }
      let chosen = URL(fileURLWithPath: "/nonexistent/chosen.html")
      SystemSideEffects.answer(panel: .OK, panelURL: chosen, opensFail: true)
      let openPanel = NSOpenPanel()
      #expect(openPanel.runModal() == .OK)
      #expect(openPanel.url == chosen)
      #expect(openPanel.urls == [chosen])
      #expect(NSSavePanel().url == chosen)
      await #expect(throws: (any Error).self) {
        _ = try await NSWorkspace.shared.open(chosen, configuration: .init())
      }
      SystemSideEffects.reset()
      #expect(NSOpenPanel().url == nil)
      #expect(NSOpenPanel().urls.isEmpty)
    }

    @Test("sheets, dialogs, alerts and menus never become visible", .timeLimit(.minutes(1)))
    func invisibleModals() throws {
      var log: [String] = []
      let screen = OffscreenWindow(presenter { log.append($0) }, width: 200, height: 200)
      defer { screen.close() }
      #expect(visibleWindows().isEmpty)
      #expect(screen.window.alphaValue == 0)

      try screen.clickControl(at: 0)
      screen.settle(0.5)
      #expect(screen.window.attachedSheet != nil)
      #expect(visibleWindows().isEmpty)
      #expect(screen.controlFrames.count == 1)
      try screen.clickControl(at: 0)
      screen.settle(0.5)
      #expect(log == ["close"])
      #expect(screen.window.attachedSheet == nil)

      log = []
      try screen.clickControl(at: 1)
      screen.settle(0.5)
      #expect(visibleWindows().isEmpty)
      #expect(log == ["dialog"])
      #expect(SystemSideEffects.record.alertMessages == ["Sure?"])

      log = []
      try screen.clickControl(at: 2)
      screen.settle(0.5)
      #expect(visibleWindows().isEmpty)
      #expect(log == ["alert"])

      var seenDuringMenu: [String] = []
      let sample = Timer(timeInterval: 0.01, repeats: true) { _ in
        MainActor.assumeIsolated { seenDuringMenu += visibleWindows() }
      }
      RunLoop.main.add(sample, forMode: .common)
      defer { sample.invalidate() }
      let menu = try screen.openMenu(CGPoint(x: 100, y: 140))
      #expect(menu.items.map(\.title).contains("Item"))
      #expect(seenDuringMenu.isEmpty, "\(seenDuringMenu)")
    }

    @Test("an exit from the runner's own loop counts as ending the run early")
    func falsePassDetection() {
      let early = ["exit", "swift_task_asyncMainDrainQueue", "main"]
      let normal = ["exit", "__SwiftPMGeneratedTestRunner", "swift_task_asyncMainDrainQueue"]
      #expect(SystemSideEffects.endsRunEarly(callStack: early))
      #expect(!SystemSideEffects.endsRunEarly(callStack: normal))
      #expect(!SystemSideEffects.endsRunEarly(callStack: ["exit", "main"]))
    }

    @Test("an alert sheet can open for real, unseen, and answers with the button pressed")
    func realAlertSheet() throws {
      let screen = OffscreenWindow(NSTextField(labelWithString: "Page"), width: 300, height: 200)
      defer {
        screen.close()
        SystemSideEffects.reset()
      }
      SystemSideEffects.showAlertSheets()
      let alert = NSAlert()
      alert.messageText = "Delete?"
      alert.addButton(withTitle: "Delete")
      alert.addButton(withTitle: "Keep")
      var answers: [NSApplication.ModalResponse] = []
      alert.beginSheetModal(for: screen.window) { answers.append($0) }
      screen.settle()
      #expect(answers.isEmpty, "the sheet waits for a button")
      #expect(screen.window.attachedSheet === alert.window)
      #expect(visibleWindows().isEmpty)
      #expect(SystemSideEffects.record.alertMessages == ["Delete?"])
      let keep = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Keep" })
      try screen.click(keep)
      #expect(answers == [.alertSecondButtonReturn])
      #expect(screen.window.attachedSheet == nil)

      SystemSideEffects.reset()
      alert.beginSheetModal(for: screen.window) { answers.append($0) }
      #expect(answers == [.alertSecondButtonReturn, .alertFirstButtonReturn], "at once again")
    }

    @Test("a popped-up menu chooses the item a test named, at any depth, and otherwise none")
    func menuChoice() {
      defer { SystemSideEffects.reset() }
      let target = MenuChoiceTarget()
      let menu = NSMenu()
      menu.autoenablesItems = false
      let action = #selector(MenuChoiceTarget.choose(_:))
      menu.addItem(withTitle: "Copy", action: action, keyEquivalent: "").target = target
      let more = menu.addItem(withTitle: "More", action: nil, keyEquivalent: "")
      let submenu = NSMenu()
      submenu.autoenablesItems = false
      submenu.addItem(withTitle: "Deep", action: action, keyEquivalent: "").target = target
      more.submenu = submenu
      #expect(!menu.popUp(positioning: nil, at: .zero, in: nil))
      #expect(target.chosen.isEmpty)
      SystemSideEffects.chooseFromMenus("Copy")
      #expect(menu.popUp(positioning: nil, at: .zero, in: nil))
      #expect(target.chosen == ["Copy"])
      SystemSideEffects.chooseFromMenus("Deep")
      #expect(menu.popUp(positioning: nil, at: .zero, in: nil))
      #expect(target.chosen == ["Copy", "Deep"])
      SystemSideEffects.chooseFromMenus("Absent")
      #expect(!menu.popUp(positioning: nil, at: .zero, in: nil))
      #expect(target.chosen == ["Copy", "Deep"])
      #expect(SystemSideEffects.record.poppedUpMenuCount == 4)
    }

    @Test("an exit that's on time goes on as usual")
    func onTimeExit() {
      SystemSideEffects.endRunIfEarly(callStack: ["exit", "main"])
    }

    @Test("the methods it replaces are there to find")
    func foundMethods() {
      #expect(
        unsafe method_getName(SystemSideEffects.method(NSAlert.self, "runModal")) == #selector(
          NSAlert.runModal))
    }

    @Test("focus, new windows, menus and quitting are recorded")
    func application() {
      let app = NSApplication.shared
      app.activate()
      app.terminate(nil)
      let window = NSWindow(
        contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      window.title = "Logs"
      window.makeKeyAndOrderFront(nil)
      #expect(!window.isVisible)
      let shown = NSMenu().popUp(positioning: nil, at: .zero, in: nil)
      #expect(!shown)
      let record = SystemSideEffects.record
      #expect(record.activationCount == 1)
      #expect(record.terminationCount == 1)
      #expect(record.shownWindowTitles == ["Logs"])
      #expect(record.poppedUpMenuCount == 1)
    }
  }
#endif
