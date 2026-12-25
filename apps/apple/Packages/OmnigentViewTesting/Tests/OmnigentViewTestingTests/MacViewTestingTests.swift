#if os(macOS)
  import AppKit
  import Darwin
  import Foundation
  import Testing

  @testable import OmnigentViewTesting

  private typealias Side = SystemSideEffects
  @MainActor private final class ActionBox: NSObject, NSTextFieldDelegate {
    var onMenu: (String) -> Void = { _ in }
    var onText: (String) -> Void = { _ in }
    var btns: [ObjectIdentifier: (NSButton) -> Void] = [:]
    @objc func hit(_ sender: AnyObject) {
      if let btn = sender as? NSButton {
        btns[ObjectIdentifier(btn)]?(btn)
      } else if let item = sender as? NSMenuItem {
        onMenu(item.title)
      }
    }
    func controlTextDidChange(_ note: Notification) {
      if let fld = note.object as? NSTextField { onText(fld.stringValue) }
    }
    func btn(_ label: String, bordered: Bool = true, _ act: @escaping (NSButton) -> Void)
      -> NSButton
    {
      let btn = NSButton(title: label, target: self, action: #selector(hit))
      (btn.bezelStyle, btn.isBordered) = (.rounded, bordered)
      btns[ObjectIdentifier(btn)] = act
      return btn
    }
    func menu(_ item: String, _ title: String = "") -> NSMenu {
      let menu = NSMenu(title: title)
      menu.autoenablesItems = false
      menu.addItem(withTitle: item, action: #selector(hit), keyEquivalent: "").target = self
      return menu
    }
  }
  private final class EventColumn: NSView {
    override var isFlipped: Bool { true }
    init(_ views: [NSView]) {
      super.init(frame: CGRect(x: 0, y: 0, width: 200, height: CGFloat(views.count) * 40))
      for view in views {
        let wid = view is NSButton ? min(184, max(40, view.intrinsicContentSize.width)) : 184
        view.frame = CGRect(
          x: (200 - wid) / 2, y: CGFloat(subviews.count) * 40 + 6, width: wid, height: 28)
        view.autoresizingMask = view is NSButton ? [.minXMargin, .maxXMargin] : [.width]
        addSubview(view)
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }
  private final class ProbeView: NSView {
    var stack: [String] = []
    var clicks = 0
    let popStuck: Bool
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
      guard popStuck else { return }
      let menu = NSMenu(title: "Stuck")
      menu.addItem(withTitle: "Item", action: nil, keyEquivalent: "")
      NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    @objc private func tapped() { clicks += 1 }
  }
  @MainActor private final class FlagBox { var isSet = false }
  @Suite(.serialized) struct MacViewTestingTests {
    @MainActor @Test func runnerMainLoopAndMenuLock() async throws {
      let drain = "libswift_Concurrency swift_task_asyncMainDrainQueue + 40"
      let job = "CoreFoundation __CFRUNLOOP_IS_SERVICING_THE_MAIN_DISPATCH_QUEUE__ + 16"
      let procs: [(String, String?)] = [
        ("Omnigent", nil), ("swiftpm-testing-helper", "swiftpm-testing-helper"),
        ("xctest", "xctest"),
      ]
      let poll = Timer(timeInterval: 0.02, repeats: true) { _ in }
      RunLoop.main.add(poll, forMode: .common)
      defer { poll.invalidate() }
      let start = CFAbsoluteTimeGetCurrent()
      MainLoop.settle(limit: 0.5)
      let settledFast = CFAbsoluteTimeGetCurrent() - start < 0.4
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
      let file = FileManager.default.temporaryDirectory.appending(path: "menu-lock-\(UUID())").path
      #expect(try MenuTrackingLock.holding(at: file) { "ran" } == "ran")
      #expect(throws: OffscreenWindowError.eventUnavailable) {
        try MenuTrackingLock.holding(at: file) { throw OffscreenWindowError.eventUnavailable }
      }
      let desc = unsafe open(file, O_RDWR)
      defer { close(desc) }
      let unlocked = flock(desc, LOCK_EX | LOCK_NB) == 0
      flock(desc, LOCK_UN)
      let (holder, out) = (Process(), Pipe())
      (holder.executableURL, holder.standardOutput) = (URL(filePath: "/usr/bin/perl"), out)
      holder.arguments = [
        "-e",
        "use Fcntl ':flock'; $|=1; open(my $f,'>>','\(file)') or die; flock($f,LOCK_EX) or die; print \"h\\n\"; select(undef,undef,undef,0.4);",
      ]
      try holder.run()
      _ = out.fileHandleForReading.availableData
      let started = Date()
      try MenuTrackingLock.holding(at: file) {}
      holder.waitUntilExit()
      #expect(throws: MenuTrackingLockError.unavailable(ENOENT)) {
        try MenuTrackingLock.holding(at: "/nonexistent-folder/lock") {}
      }
      #expect(
        procs.allSatisfy { TestRunnerSettings.domainToClear(processName: $0.0) == $0.1 }
          && TestRunnerSettings.environmentDefaults("a=1; other = x=y;novalue;=o;empty=")
            == ["a": "1", "other": "x=y", "empty": ""]
          && TestRunnerSettings.environmentDefaults("").isEmpty
          && RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", drain])
          && !RunnerLoopShield.isDirectlyOnRunnerLoop(callStack: ["timer", job, drain])
          && settledFast && done.isSet && held && !timedOut
          && MainLoop.settle(until: { fired.isSet }, timeout: 5) && unlocked
          && Date().timeIntervalSince(started) > 0.25 && holder.terminationStatus == 0)
    }
    @MainActor @Test func offscreenWindowControlsAndEvents() throws {
      var log: [String] = []
      let box = ActionBox()
      (box.onMenu, box.onText) = ({ log.append($0.lowercased()) }, { log.append("text \($0)") })
      let toggle = box.btn("Switch") { log.append("toggle \($0.state == .on)") }
      toggle.setButtonType(.switch)
      let (field, ctxView, popMenu) = (NSTextField(frame: .zero), NSView(), box.menu("Archive"))
      (field.placeholderString, field.delegate, ctxView.menu) = ("Field", box, box.menu("Rename"))
      let popBtn = box.btn("Actions", bordered: false) {
        popMenu.popUp(positioning: nil, at: .zero, in: $0)
      }
      let root = EventColumn([
        box.btn("Default") { _ in log.append("default") },
        box.btn("Plain", bordered: false) { _ in log.append("plain") },
        toggle, field, ctxView, popBtn,
      ])
      let screen = OffscreenWindow(root, width: 200, height: 240)
      defer { screen.close() }
      let offscreenOK =
        !screen.window.occlusionState.contains(.visible) || screen.window.frame.minX < 0
      for posY in [20.0, 60, 100, 140] { try screen.click(CGPoint(x: 100, y: posY)) }
      try screen.type("hi")
      let clickLog = log
      #expect(throws: OffscreenWindowError.self) { try screen.clickControl(at: 99) }
      log.removeAll()
      try screen.choose(
        "Rename", in: try #require(try screen.contextMenu(at: CGPoint(x: 100, y: 180))))
      let opened = try screen.openMenu(CGPoint(x: 100, y: 220))
      try screen.choose("Archive", in: opened)
      let outer = NSMenu(title: "Outer")
      outer.addItem(withTitle: "Sub", action: nil, keyEquivalent: "").submenu = box.menu("Deep")
      try screen.choose("Deep", in: outer)
      #expect(throws: OffscreenWindowError.notFound("Nowhere")) {
        try screen.choose("Nowhere", in: outer)
      }
      let hidden = NSScrollView()
      hidden.alphaValue = 0
      let alphaWin = OffscreenWindow(
        EventColumn([NSScrollView(), hidden]), width: 200, height: 100)
      let probe = ProbeView(doubleTap: true)
      let probeWin = OffscreenWindow(probe, width: 120, height: 80)
      let stuckWin = OffscreenWindow(ProbeView(stuck: true), width: 200, height: 100)
      defer { for win in [alphaWin, probeWin, stuckWin] { win.close() } }
      try probeWin.click(CGPoint(x: 60, y: 40))
      let firstOK = probe.stack.contains { $0.contains("__CFRunLoopRun") } && probe.clicks == 0
      probeWin.settle(NSEvent.doubleClickInterval + 0.1)
      try probeWin.doubleClick(CGPoint(x: 60, y: 40))
      var thrown: OffscreenWindowError?
      let end = Date(timeIntervalSinceNow: 30)
      while thrown == nil, Date() < end {
        do {
          try stuckWin.click(CGPoint(x: 100, y: 50))
          stuckWin.settle(0.5)
        } catch let err as OffscreenWindowError { thrown = err }
      }
      #expect(
        offscreenOK && clickLog == ["default", "plain", "toggle true", "text h", "text hi"]
          && opened === popMenu && log == ["rename", "archive", "deep"]
          && alphaWin.allViews.count { $0 is NSScrollView } == 2
          && alphaWin.drawnViews.count { $0 is NSScrollView } == 1 && firstOK && probe.clicks == 1
          && thrown == .unexpectedMenu("Stuck"))
    }
    @MainActor @Test func systemSideEffectsIsolation() async throws {
      Side.install()
      Side.reset()
      let real = NSPasteboard(name: .general)
      let before = real.changeCount
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString("copied", forType: .string)
      let link = try #require(URL(string: "https://example.com/a"))
      #expect(
        real.changeCount == before && NSWorkspace.shared.open(link)
          && Side.pasteboard.string(forType: .string) == "copied")
      NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: "/tmp/a.txt")])
      let chosen = URL(fileURLWithPath: "/nonexistent/chosen.html")
      Side.answer(panel: .OK, panelURL: chosen, opensFail: true)
      let openPanel = NSOpenPanel()
      #expect(
        Side.record.openedURLs == [link] && openPanel.runModal() == .OK && openPanel.url == chosen)
      await #expect(throws: (any Error).self) {
        _ = try await NSWorkspace.shared.open(chosen, configuration: .init())
      }
      Side.reset()
      let alert = NSAlert()
      (alert.messageText, alert.showsSuppressionButton) = ("Delete?", true)
      Side.answer(alert: .alertSecondButtonReturn, panel: .OK, ticksSuppression: true)
      #expect(
        NSOpenPanel().url == nil && alert.runModal() == .alertSecondButtonReturn
          && alert.suppressionButton?.state == .on && NSOpenPanel().runModal() == .OK
          && Side.record.suppressibleAlertMessages == ["Delete?"])
      let win = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
      win.isReleasedWhenClosed = false
      Side.answer(alert: .alertThirdButtonReturn, panel: .OK, for: win)
      var (answers, chosenItems): ([NSApplication.ModalResponse], [String]) = ([], [])
      NSAlert().beginSheetModal(for: win) { answers.append($0) }
      NSSavePanel().beginSheetModal(for: win) { answers.append($0) }
      let box = ActionBox()
      box.onMenu = { chosenItems.append($0) }
      let menu = box.menu("Copy")
      Side.chooseFromMenus("Copy")
      let popped = withExtendedLifetime(box) { menu.popUp(positioning: nil, at: .zero, in: nil) }
      NSApplication.shared.activate()
      NSApplication.shared.terminate(nil)
      #expect(
        answers == [.alertThirdButtonReturn, .OK] && popped && chosenItems == ["Copy"]
          && Side.endsRunEarly(callStack: ["exit", "swift_task_asyncMainDrainQueue", "main"])
          && !Side.endsRunEarly(callStack: [
            "exit", "__SwiftPMGeneratedTestRunner", "swift_task_asyncMainDrainQueue",
          ]))
    }
    @Test func untrustedRunsExitWithCode70() async throws {
      let missing = await #expect(
        processExitsWith: .exitCode(70), observing: [\.standardErrorContent]
      ) { _ = unsafe Side.method(NSObject.self, "noSuchSelector") }
      Side.requireShield(isRequested: true)
      await #expect(processExitsWith: .exitCode(70)) { Side.requireShield(isRequested: false) }
      let early = await #expect(
        processExitsWith: .exitCode(70), observing: [\.standardErrorContent]
      ) { Side.endRunIfEarly(callStack: ["exit", "swift_task_asyncMainDrainQueue"]) }
      let missErr = String(bytes: try #require(missing).standardErrorContent, encoding: .utf8)
      let earlyErr = String(bytes: try #require(early).standardErrorContent, encoding: .utf8)
      #expect(
        missErr?.contains("has no noSuchSelector") == true
          && earlyErr?.contains("FALSE PASS") == true)
    }
  }
#elseif os(iOS)
  import Testing
  import UIKit

  @testable import OmnigentViewTesting

  @MainActor private final class Controls: UIStackView {
    var presses = 0
    var isOn = false
    init(canPress: Bool = true) {
      super.init(frame: .zero)
      (axis, distribution) = (.vertical, .fillEqually)
      let (count, press, toggle) = (UILabel(), UIButton(type: .system), UISwitch())
      (count.text, press.isEnabled, press.accessibilityIdentifier, toggle.accessibilityLabel) = (
        "Pressed 0", canPress, "controls.press", "Loud"
      )
      press.setTitle("Press", for: .normal)
      press.addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          presses += 1
          count.text = "Pressed \(presses)"
        }, for: .touchUpInside)
      toggle.addAction(
        UIAction { [weak self, weak toggle] _ in self?.isOn = toggle?.isOn == true },
        for: .valueChanged)
      for view in [count, press, toggle] as [UIView] { addArrangedSubview(view) }
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("unused") }
  }
  @MainActor private final class PanReader: NSObject {
    var states: [UIGestureRecognizer.State] = []
    var travelled = CGPoint.zero
    var lastSpeed = CGPoint.zero
    var fingers = 0
    @objc func panned(_ rec: UIPanGestureRecognizer) {
      states.append(rec.state)
      let step = rec.translation(in: nil)
      travelled = CGPoint(x: travelled.x + step.x, y: travelled.y + step.y)
      rec.setTranslation(.zero, in: nil)
      (lastSpeed, fingers) = (rec.velocity(in: nil), rec.numberOfTouches)
    }
  }
  @MainActor @Suite(.serialized) struct IOSViewTestingTests {
    @Test func activationHiddenCellsErrorsAndScriptedInput() async throws {
      let controls = Controls()
      let (screen, cell, btn) = (
        try InProcessWindow(view: controls), UICollectionViewCell(), UIButton()
      )
      btn.accessibilityIdentifier = "cell-action"
      cell.contentView.addSubview(btn)
      let cellWin = try InProcessWindow(view: cell)
      let disabled = try InProcessWindow(view: Controls(canPress: false))
      defer { for win in [screen, cellWin, disabled] { win.close() } }
      await screen.settle()
      try await screen.activate("controls.press")
      try await screen.activate("Press")
      #expect(try screen.value(of: "Loud") == "0")
      try await screen.activate("Loud")
      #expect(try screen.value(of: "Loud") == "1")
      let shown0 = cellWin.shows("cell-action")
      cell.isHidden = true
      let shown1 = cellWin.shows("cell-action")
      (cell.isHidden, cell.accessibilityElementsHidden) = (false, true)
      await disabled.settle()
      #expect(try !disabled.isEnabled("controls.press"))
      await #expect(throws: InProcessWindowError.notActivated("controls.press")) {
        try await disabled.activate("controls.press")
      }
      #expect(throws: InProcessWindowError.notFound("controls.absent")) {
        try disabled.element("controls.absent")
      }
      await #expect(throws: InProcessWindowError.notFound("controls.absent")) {
        try await disabled.activate("controls.absent")
      }
      let missing = "/usr/lib/no-such-accessibility.dylib"
      for (lib, reason) in [
        (missing, "the accessibility library at \(missing)"),
        ("/usr/lib/libSystem.B.dylib", "the accessibility automation switch"),
      ] {
        #expect(throws: InProcessWindowError.unavailable(reason)) {
          try AccessibilityAutomation.enable(library: lib)
        }
      }
      let (reader, pan) = (PanReader(), ScriptedPan())
      (pan.phase, pan.moved) = (.began, CGPoint(x: 0, y: 10))
      reader.panned(pan)
      let zeroed = pan.moved == .zero
      (pan.phase, pan.moved, pan.speed, pan.fingers) = (
        .changed, CGPoint(x: 3, y: 20), CGPoint(x: 0, y: 400), 2
      )
      reader.panned(pan)
      pan.state = .ended
      let key = ScriptedKey("A", .keyboardA, [.shift, .command])
      #expect(
        controls.presses == 2 && screen.shows("Pressed 2") && controls.isOn && shown0 && !shown1
          && !cellWin.shows("cell-action") && zeroed && reader.states == [.began, .changed]
          && pan.phase == .ended && reader.travelled == CGPoint(x: 3, y: 30)
          && reader.lastSpeed == CGPoint(x: 0, y: 400) && reader.fingers == 2
          && key.keyCode == .keyboardA && key.characters == "A"
          && key.pressed.first?.key === key && ScriptedPress(key: nil).key == nil)
    }
  }
#endif
