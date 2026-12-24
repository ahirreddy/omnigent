#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentViewTesting

  @MainActor
  private final class MenuChoiceTarget: NSObject {
    var chosen: [String] = []
    @objc func choose(_ sender: NSMenuItem) { chosen.append(sender.title) }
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
    }

    @Test("opening, revealing, and failing workspace opens are recorded")
    func workspace() async throws {
      let link = try #require(URL(string: "https://example.com/a"))
      let file = URL(filePath: "/tmp/a.txt")
      #expect(NSWorkspace.shared.open(link))
      NSWorkspace.shared.activateFileViewerSelecting([file])
      #expect(SystemSideEffects.record.openedURLs == [link])
      #expect(SystemSideEffects.record.revealedURLs == [file])

      let chosen = URL(fileURLWithPath: "/nonexistent/chosen.html")
      SystemSideEffects.answer(panel: .OK, panelURL: chosen, opensFail: true)
      let openPanel = NSOpenPanel()
      #expect(openPanel.runModal() == .OK)
      #expect(openPanel.url == chosen)
      await #expect(throws: (any Error).self) {
        _ = try await NSWorkspace.shared.open(chosen, configuration: .init())
      }
      SystemSideEffects.reset()
      #expect(NSOpenPanel().url == nil)
    }

    @Test("panels, alerts, and per-window answers resolve without showing")
    func modalsAndWindowAnswers() {
      let alert = NSAlert()
      alert.messageText = "Delete?"
      alert.showsSuppressionButton = true
      SystemSideEffects.answer(
        alert: .alertSecondButtonReturn, panel: .OK, ticksSuppression: true)
      #expect(alert.runModal() == .alertSecondButtonReturn)
      #expect(alert.suppressionButton?.state == .on)
      #expect(NSOpenPanel().runModal() == .OK)
      #expect(SystemSideEffects.record.suppressibleAlertMessages == ["Delete?"])

      let window = NSWindow(
        contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      SystemSideEffects.answer(alert: .alertThirdButtonReturn, panel: .OK, for: window)
      var answers: [NSApplication.ModalResponse] = []
      NSAlert().beginSheetModal(for: window) { answers.append($0) }
      NSSavePanel().beginSheetModal(for: window) { answers.append($0) }
      #expect(answers == [.alertThirdButtonReturn, .OK])
    }

    @Test("false-pass exit detection distinguishes runner loop exits from normal exits")
    func falsePassDetection() {
      let early = ["exit", "swift_task_asyncMainDrainQueue", "main"]
      let normal = ["exit", "__SwiftPMGeneratedTestRunner", "swift_task_asyncMainDrainQueue"]
      #expect(SystemSideEffects.endsRunEarly(callStack: early))
      #expect(!SystemSideEffects.endsRunEarly(callStack: normal))
    }

    @Test("popped-up menu choice and application side effects are recorded")
    func menuChoiceAndApplication() {
      let target = MenuChoiceTarget()
      let menu = NSMenu()
      menu.autoenablesItems = false
      menu.addItem(
        withTitle: "Copy", action: #selector(MenuChoiceTarget.choose(_:)), keyEquivalent: ""
      ).target = target
      SystemSideEffects.chooseFromMenus("Copy")
      #expect(menu.popUp(positioning: nil, at: .zero, in: nil))
      #expect(target.chosen == ["Copy"])

      NSApplication.shared.activate()
      NSApplication.shared.terminate(nil)
      let record = SystemSideEffects.record
      #expect(record.activationCount == 1)
      #expect(record.terminationCount == 1)
      #expect(record.poppedUpMenuCount == 1)
    }
  }
#endif
