#if os(macOS)
  import AppKit
  import Darwin
  import Foundation
  import Testing

  @testable import OmnigentViewTesting

  private final class EventButton: NSButton {
    var performAction: (EventButton) -> Void = { _ in }
    init(_ label: String, bordered: Bool = true, perform: @escaping () -> Void = {}) {
      super.init(frame: .zero)
      (title, bezelStyle, isBordered, target, action) = (
        label, .rounded, bordered, self, #selector(pressed)
      )
      performAction = { _ in perform() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    @objc private func pressed() { performAction(self) }
  }

  private final class EventField: NSTextField, NSTextFieldDelegate {
    private let changed: (String) -> Void
    init(_ title: String, changed: @escaping (String) -> Void) {
      self.changed = changed
      super.init(frame: .zero)
      placeholderString = title
      delegate = self
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func controlTextDidChange(_ notification: Notification) { changed(stringValue) }
  }

  @MainActor
  private final class MenuTarget: NSObject {
    let pick: (String) -> Void
    init(_ pick: @escaping (String) -> Void) { self.pick = pick }
    @objc func choose(_ item: NSMenuItem) { pick(item.title) }
  }

  @MainActor
  private func makeMenu(_ title: String = "", item: String, target: MenuTarget) -> NSMenu {
    let menu = NSMenu(title: title)
    menu.autoenablesItems = false
    let entry = menu.addItem(
      withTitle: item, action: #selector(MenuTarget.choose(_:)), keyEquivalent: "")
    entry.target = target
    return menu
  }

  private final class EventColumn: NSView {
    override var isFlipped: Bool { true }
    init(_ views: [NSView], width: CGFloat = 200) {
      super.init(frame: CGRect(x: 0, y: 0, width: width, height: CGFloat(views.count) * 40))
      for view in views {
        let wide =
          view is NSButton ? min(width - 16, max(40, view.intrinsicContentSize.width)) : width - 16
        view.frame = CGRect(
          x: (width - wide) / 2, y: CGFloat(subviews.count) * 40 + 6, width: wide, height: 28)
        view.autoresizingMask = view is NSButton ? [.minXMargin, .maxXMargin] : [.width]
        addSubview(view)
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }

  private final class ProbeView: NSView {
    var stack: [String] = []
    var clicks = 0
    var popStuck = false
    init(doubleTap: Bool = false, stuck: Bool = false) {
      popStuck = stuck
      super.init(frame: .zero)
      if doubleTap {
        let rec = NSClickGestureRecognizer(target: self, action: #selector(tapped))
        rec.numberOfClicksRequired = 2
        addGestureRecognizer(rec)
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
      stack = Thread.callStackSymbols
      if popStuck {
        let menu = NSMenu(title: "Stuck")
        menu.addItem(withTitle: "Item", action: nil, keyEquivalent: "")
        NSMenu.popUpContextMenu(menu, with: event, for: self)
      }
    }
    @objc private func tapped() { clicks += 1 }
  }

  @MainActor private final class FlagBox { var isSet = false }

  @Suite("Mac view testing infrastructure", .serialized)
  struct MacViewTestingTests {
    @Test func runnerSettingsAndLoopShield() {
      for (proc, exp): (String, String?) in [
        ("Omnigent", nil), ("swiftpm-testing-helper", "swiftpm-testing-helper"),
        ("xctest", "xctest"),
      ] { #expect(TestRunnerSettings.domainToClear(processName: proc) == exp) }
      let parsed = TestRunnerSettings.environmentDefaults("a=1; other = x=y;novalue;=o;empty=")
      #expect(
        parsed == ["a": "1", "other": "x=y", "empty": ""]
          && TestRunnerSettings.environmentDefaults("").isEmpty)
      let drain = "libswift_Concurrency swift_task_asyncMainDrainQueue + 40"
      let job = "CoreFoundation __CFRUNLOOP_IS_SERVICING_THE_MAIN_DISPATCH_QUEUE__ + 16"
      #expect(RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", drain]))
      #expect(!RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", job, drain]))
    }

    @MainActor
    @Test func mainLoopAndMenuTrackingLock() async throws {
      let poll = Timer(timeInterval: 0.02, repeats: true) { _ in }
      RunLoop.main.add(poll, forMode: .common)
      defer { poll.invalidate() }
      let start = CFAbsoluteTimeGetCurrent()
      MainLoop.settle(limit: 0.5)
      #expect(CFAbsoluteTimeGetCurrent() - start < 0.4)
      let (done, fired) = (FlagBox(), FlagBox())
      Task { @MainActor in
        await Task.yield()
        done.isSet = true
      }
      await MainLoop.settleTasks(limit: .seconds(1))
      var count = 0
      let held = await MainLoop.waitUntil(timeout: .seconds(5)) {
        count += 1
        return count == 3
      }
      let timedOut = await MainLoop.waitUntil(timeout: .milliseconds(50)) { false }
      let oneshot = Timer(timeInterval: 0.02, repeats: false) { _ in
        MainActor.assumeIsolated { fired.isSet = true }
      }
      RunLoop.main.add(oneshot, forMode: .common)
      #expect(
        done.isSet && held && !timedOut && MainLoop.settle(until: { fired.isSet }, timeout: 5))
      let file = FileManager.default.temporaryDirectory.appending(path: "menu-lock-\(UUID())").path
      #expect(try MenuTrackingLock.holding(at: file) { "ran" } == "ran")
      #expect(throws: OffscreenWindowError.eventUnavailable) {
        try MenuTrackingLock.holding(at: file) { throw OffscreenWindowError.eventUnavailable }
      }
      let desc = unsafe open(file, O_RDWR)
      defer { close(desc) }
      #expect(flock(desc, LOCK_EX | LOCK_NB) == 0)
      flock(desc, LOCK_UN)
      let (holder, out) = (Process(), Pipe())
      holder.executableURL = URL(filePath: "/usr/bin/perl")
      holder.arguments = [
        "-e",
        "use Fcntl ':flock'; $|=1; open(my $f,'>>','\(file)') or die; flock($f,LOCK_EX) or die; print \"h\\n\"; select(undef,undef,undef,0.4);",
      ]
      holder.standardOutput = out
      try holder.run()
      _ = out.fileHandleForReading.availableData
      let started = Date()
      try MenuTrackingLock.holding(at: file) {}
      holder.waitUntilExit()
      #expect(Date().timeIntervalSince(started) > 0.25 && holder.terminationStatus == 0)
      #expect(throws: MenuTrackingLockError.unavailable(ENOENT)) {
        try MenuTrackingLock.holding(at: "/nonexistent-folder/lock") {}
      }
    }

    @MainActor
    @Test func offscreenWindowControlsAndEvents() throws {
      var log: [String] = []
      let target = MenuTarget { log.append($0.lowercased()) }
      let toggle = EventButton("Switch")
      toggle.setButtonType(.switch)
      toggle.performAction = { log.append("toggle \($0.state == .on)") }
      let ctxView = NSView()
      ctxView.menu = makeMenu(item: "Rename", target: target)
      let popMenu = makeMenu(item: "Archive", target: target)
      let popBtn = EventButton("Actions", bordered: false)
      popBtn.performAction = { popMenu.popUp(positioning: nil, at: .zero, in: $0) }
      let root = EventColumn([
        EventButton("Default") { log.append("default") },
        EventButton("Plain", bordered: false) { log.append("plain") },
        toggle, EventField("Field") { log.append("text \($0)") }, ctxView, popBtn,
      ])
      let screen = OffscreenWindow(root, width: 200, height: 240)
      defer { screen.close() }
      #expect(!screen.window.occlusionState.contains(.visible) || screen.window.frame.minX < 0)
      for posY in [20.0, 60, 100, 140] { try screen.click(CGPoint(x: 100, y: posY)) }
      try screen.type("hi")
      #expect(log == ["default", "plain", "toggle true", "text h", "text hi"])
      #expect(throws: OffscreenWindowError.self) { try screen.clickControl(at: 99) }
      log.removeAll()
      let ctx = try #require(try screen.contextMenu(at: CGPoint(x: 100, y: 180)))
      try screen.choose("Rename", in: ctx)
      let opened = try screen.openMenu(CGPoint(x: 100, y: 220))
      try screen.choose("Archive", in: opened)
      let outer = NSMenu(title: "Outer")
      outer.addItem(withTitle: "Sub", action: nil, keyEquivalent: "").submenu = makeMenu(
        item: "Deep", target: target)
      try screen.choose("Deep", in: outer)
      #expect(opened === popMenu && log == ["rename", "archive", "deep"])
      #expect(throws: OffscreenWindowError.notFound("Nowhere")) {
        try screen.choose("Nowhere", in: outer)
      }
      let hidden = NSScrollView()
      hidden.alphaValue = 0
      let alphaWin = OffscreenWindow(
        EventColumn([NSScrollView(), hidden]), width: 200, height: 100)
      defer { alphaWin.close() }
      let allCnt = alphaWin.allViews.count { $0 is NSScrollView }
      let drawnCnt = alphaWin.drawnViews.count { $0 is NSScrollView }
      #expect(allCnt == 2 && drawnCnt == 1)
      let probe = ProbeView(doubleTap: true)
      let probeWin = OffscreenWindow(probe, width: 120, height: 80)
      defer { probeWin.close() }
      try probeWin.click(CGPoint(x: 60, y: 40))
      #expect(probe.stack.contains { $0.contains("__CFRunLoopRun") } && probe.clicks == 0)
      probeWin.settle(NSEvent.doubleClickInterval + 0.1)
      try probeWin.doubleClick(CGPoint(x: 60, y: 40))
      #expect(probe.clicks == 1)
      let stuckWin = OffscreenWindow(ProbeView(stuck: true), width: 200, height: 100)
      defer { stuckWin.close() }
      var thrown: OffscreenWindowError?
      let deadline = Date(timeIntervalSinceNow: 30)
      while thrown == nil, Date() < deadline {
        do {
          try stuckWin.click(CGPoint(x: 100, y: 50))
          stuckWin.settle(0.5)
        } catch let err as OffscreenWindowError { thrown = err }
      }
      #expect(thrown == .unexpectedMenu("Stuck"))
    }

    @MainActor
    @Test func systemSideEffectsIsolation() async throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let real = NSPasteboard(name: .general)
      let before = real.changeCount
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString("copied", forType: .string)
      let clip = SystemSideEffects.pasteboard.string(forType: .string)
      #expect(real.changeCount == before && clip == "copied")
      let link = try #require(URL(string: "https://example.com/a"))
      #expect(NSWorkspace.shared.open(link))
      NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: "/tmp/a.txt")])
      #expect(SystemSideEffects.record.openedURLs == [link])
      let chosen = URL(fileURLWithPath: "/nonexistent/chosen.html")
      SystemSideEffects.answer(panel: .OK, panelURL: chosen, opensFail: true)
      let openPanel = NSOpenPanel()
      #expect(openPanel.runModal() == .OK && openPanel.url == chosen)
      await #expect(throws: (any Error).self) {
        _ = try await NSWorkspace.shared.open(chosen, configuration: .init())
      }
      SystemSideEffects.reset()
      #expect(NSOpenPanel().url == nil)
      let alert = NSAlert()
      alert.messageText = "Delete?"
      alert.showsSuppressionButton = true
      SystemSideEffects.answer(alert: .alertSecondButtonReturn, panel: .OK, ticksSuppression: true)
      #expect(alert.runModal() == .alertSecondButtonReturn && alert.suppressionButton?.state == .on)
      #expect(
        NSOpenPanel().runModal() == .OK
          && SystemSideEffects.record.suppressibleAlertMessages == ["Delete?"])
      let win = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
      win.isReleasedWhenClosed = false
      SystemSideEffects.answer(alert: .alertThirdButtonReturn, panel: .OK, for: win)
      var answers: [NSApplication.ModalResponse] = []
      NSAlert().beginSheetModal(for: win) { answers.append($0) }
      NSSavePanel().beginSheetModal(for: win) { answers.append($0) }
      let early = SystemSideEffects.endsRunEarly(callStack: [
        "exit", "swift_task_asyncMainDrainQueue", "main",
      ])
      let normal = SystemSideEffects.endsRunEarly(callStack: [
        "exit", "__SwiftPMGeneratedTestRunner", "swift_task_asyncMainDrainQueue",
      ])
      #expect(answers == [.alertThirdButtonReturn, .OK] && early && !normal)
      var chosenItems: [String] = []
      let copyTarget = MenuTarget { chosenItems.append($0) }
      let menu = makeMenu(item: "Copy", target: copyTarget)
      SystemSideEffects.chooseFromMenus("Copy")
      withExtendedLifetime(copyTarget) {
        #expect(menu.popUp(positioning: nil, at: .zero, in: nil) && chosenItems == ["Copy"])
      }
      NSApplication.shared.activate()
      NSApplication.shared.terminate(nil)
    }

    @Test func untrustedRunsExitWithCode70() async throws {
      let missing = await #expect(
        processExitsWith: .exitCode(70), observing: [\.standardErrorContent]
      ) {
        _ = unsafe SystemSideEffects.method(NSObject.self, "noSuchSelector")
      }
      let missingErr = String(bytes: try #require(missing).standardErrorContent, encoding: .utf8)
      #expect(missingErr?.contains("has no noSuchSelector") == true)
      SystemSideEffects.requireShield(isRequested: true)
      await #expect(processExitsWith: .exitCode(70)) {
        SystemSideEffects.requireShield(isRequested: false)
      }
      let early = await #expect(
        processExitsWith: .exitCode(70), observing: [\.standardErrorContent]
      ) {
        SystemSideEffects.endRunIfEarly(callStack: ["exit", "swift_task_asyncMainDrainQueue"])
      }
      let earlyErr = String(bytes: try #require(early).standardErrorContent, encoding: .utf8)
      #expect(earlyErr?.contains("FALSE PASS") == true)
    }
  }
#endif
