import Foundation
import Testing

@testable import OmnigentTerminalUI

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentGhosttyKit
  import OmnigentPlatform
  import OmnigentViewTesting

  @MainActor
  @Observable
  private final class FocusPage {
    var surface: TerminalSurfaceController?
    var isShown = true
    var isActive = true
    var showsSheet = false
  }

  private final class FocusHost: NSView {
    let page: FocusPage
    private let focus = PageFocusView(frame: .zero)
    private let watch = NativeObservation()
    private var terminal: SessionTerminalView?
    init(page: FocusPage) {
      self.page = page
      super.init(frame: .zero)
      addSubview(focus)
      watch.observe { [weak self] in self?.refresh() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    private func refresh() {
      if let surf = page.surface {
        if let terminal {
          terminal.show(surf)
        } else {
          let view = SessionTerminalView(controller: surf)
          view.frame = bounds
          view.autoresizingMask = [.width, .height]
          terminal = view
          addSubview(view)
        }
      } else {
        terminal?.removeFromSuperview()
        terminal = nil
      }
      focus.update(
        target: page.surface?.keyboardTarget, isShown: page.isShown, isActive: page.isActive)
      if page.showsSheet, let owner = unsafe window, owner.attachedSheet == nil {
        let sheet = NSWindow(
          contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
          backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        owner.beginSheet(sheet)
      }
    }
  }
#endif

@Suite("Terminal surface round-trip, input, windowing, security, and focus", .serialized)
struct TerminalSurfaceAndInputTests {
  @Test func echoRoundTripInputModesTUIsAndLocalLaunch() async throws {
    let conn = EchoTerminalConnection()
    let ctl = try TerminalSurfaceController(connection: conn)
    _ = try SurfaceHost(controller: ctl, width: 640, height: 360)
    #expect(await wait { ctl.visibleText().contains("Omnigent echo shell") })
    #expect(
      ctl.state == .attached(readOnly: false) && ctl.gridSize != nil
        && conn.sizes.last == ctl.gridSize)
    ctl.type("echo round-trip")
    ctl.press(.enter)
    let echoed = await wait { ctl.visibleText().contains("round-trip\n") }
    #expect(echoed && lossyUTF8(conn.received) == "echo round-trip\r")
    conn.emit(Array("\r\n\u{1b}[0;2mqueued hint\u{1b}[0m typed".utf8))
    let styled = await wait {
      ctl.styledScreenTail()?.contains("\u{1b}[2mqueued hint\u{1b}[0m typed") == true
    }
    #expect(styled)
    ctl.press(.arrowUp)
    #expect(await wait { conn.received.suffix(3) == Array("\u{1b}[A".utf8) })
    func modeCheck(_ seq: String, _ suffix: String, _ action: () -> Void) async throws {
      conn.emit(Array(seq.utf8))
      try await Task.sleep(for: .milliseconds(100))
      action()
      let exp = Array(suffix.utf8)
      #expect(await wait { conn.received.suffix(exp.count) == exp })
    }
    try await modeCheck("\u{1b}[?1h", "\u{1b}OA") { ctl.press(.arrowUp) }
    try await modeCheck("\u{1b}[>1u", "\u{1b}[27u") { ctl.press(.escape) }
    try await modeCheck("\u{1b}[<u\u{1b}[?2004h", "\u{1b}[200~pasted\u{1b}[201~") {
      ctl.paste("pasted")
    }
    let (cols, rows) = (ctl.gridSize?.columns ?? 80, ctl.gridSize?.rows ?? 24)
    conn.emit(Array(TerminalDemoContent.harnessTUI(columns: cols, rows: rows).utf8))
    #expect(await wait { ctl.visibleText().contains("Harness TUI demo") })
    conn.emit(Array(TerminalDemoContent.leaveHarnessTUI.utf8))
    #expect(await wait { ctl.visibleText().contains("echo shell") })
    ctl.render(.resetScreen)
    conn.emit(Array("seed after reconnect".utf8))
    let seeded = await wait { ctl.visibleText().contains("seed after reconnect") }
    #expect(seeded && !ctl.visibleText().contains("echo shell"))
    let replay = try TerminalSurfaceController(
      connection: ReplayTerminalConnection.recordedReplTUI())
    _ = try SurfaceHost(controller: replay, width: 900, height: 560)
    #expect(await wait { replay.visibleText().contains("Choose your theme") })
    #if os(macOS)
      var exitCode: UInt32?
      var title: String?
      let script =
        "test -t 0 && test -t 1 && test -r /dev/tty || exit 1\necho 'Select region'\n"
        + "read -r r </dev/tty\necho \"Selected: $r\"\nprintf '\\033]2;remote-machine\\007'\nexit 7"
      let local = try TerminalSurfaceController(localScript: script) { evt in
        switch evt {
        case .title(let val): title = val
        case .exited(let code): exitCode = code
        }
      }
      let host = try SurfaceHost(controller: local, width: 640, height: 360)
      defer { host.window.close() }
      try #require(await wait { local.visibleText().contains("Select region") })
      local.type("west")
      local.press(.enter)
      #expect(await wait { local.visibleText().contains("Selected: west") })
      _ = await wait { exitCode != nil }
      #expect(title == "remote-machine" && exitCode == 7)
    #endif
  }

  #if os(macOS)
    @Test func preSizeBufferingStateTransitionsResizesAndConfigUpdates() async throws {
      let held = try TerminalSurfaceController(connection: EchoTerminalConnection())
      held.render(.resetScreen)
      held.render(.bytes(Array("\u{1b}[H\u{1b}[2Jseeded screen\r\n".utf8)))
      #expect(held.gridSize == nil && !held.visibleText().contains("seeded screen"))
      held.resize(points: CGSize(width: 640, height: 360), scale: 2)
      #expect(await wait { held.visibleText().contains("seeded screen") })
      let qConn = EchoTerminalConnection(prompt: "ready")
      let queued = try TerminalSurfaceController(connection: qConn)
      queued.render(.resetScreen)
      queued.render(.bytes(Array("\u{1b}[18;1H❯ queued input\r\nctrl+x ctrl+s to send now".utf8)))
      let screen = try #require(queued.styledScreenTailForQueue())
      #expect(
        queued.styledScreenTail() == nil && screen.contains("queued input") && qConn.sizes.isEmpty)
      queued.resize(points: CGSize(width: 960, height: 640), scale: 2)
      #expect(queued.styledScreenTailForQueue() == queued.styledScreenTail())
      qConn.simulateDrop()
      #expect(queued.styledScreenTailForQueue() == nil)
      let bounded = try TerminalSurfaceController(connection: EchoTerminalConnection())
      bounded.heldOutputLimit = 16
      bounded.render(.bytes(Array("held".utf8)))
      #expect(bounded.visibleText().isEmpty)
      bounded.render(.bytes(Array(" then parsed past the limit".utf8)))
      #expect(bounded.visibleText().contains("held then parsed past the limit"))
      let surface = try NeverShownSurface()
      let (ctl, conn) = (surface.controller, surface.connection)
      #expect(await surface.ready())
      conn.simulateDrop()
      #expect(await wait { !ctl.state.acceptsInput })
      conn.simulateFailure(TerminalFailure(message: "nope"))
      #expect(await wait { ctl.state == .failed(TerminalFailure(message: "nope")) })
      conn.simulateExit()
      #expect(await wait { ctl.visibleText().contains("process exited") })
      conn.start()
      #expect(await wait { ctl.state == .attached(readOnly: false) })
      let before = ctl.gridSize
      for (pts, scale): (CGSize, CGFloat) in [
        (.zero, 2), (CGSize(width: CGFloat.nan, height: 10), 2),
        (CGSize(width: -480, height: -240), -2),
      ] {
        ctl.resize(points: pts, scale: scale)
        #expect(ctl.gridSize == before)
      }
      ctl.resize(points: CGSize(width: 1, height: 1), scale: 1)
      #expect(await surface.survives(Array("wrap".utf8), marker: "x"))
    }

    @Test func offscreenKeyboardChordsIMEAndMouse() async throws {
      let surface = try NeverShownSurface()
      let (ctl, conn, view) = (surface.controller, surface.connection, surface.view)
      #expect(await surface.ready())
      view.keyDown(with: try TermEvents.key())
      #expect(await wait { conn.received == [0x61] })
      view.keyUp(with: try TermEvents.key(.keyUp))
      view.keyDown(with: try TermEvents.key(chars: "\u{F700}", code: 0x7E))
      #expect(await wait { conn.received.suffix(3) == Array("\u{1b}[A".utf8) })
      view.keyDown(with: try TermEvents.key(chars: "\u{3}", code: 8, flags: .control))
      #expect(await wait { conn.received.last == 0x03 })
      let allMods: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
      let gKey = unsafe try TermEvents.key(flags: allMods).ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
      let puaChars = try TermEvents.key(chars: "\u{F8FF}").ghosttyCharacters
      let modsOK = unsafe gKey.mods.rawValue != 0
      #expect(ghosttyMods([]).rawValue == GHOSTTY_MODS_NONE.rawValue && modsOK && puaChars == nil)
      let selAll = try TermEvents.key(chars: "a", code: 0, flags: .command)
      #expect(!view.performKeyEquivalent(with: selAll))
      let focused = surface.window.makeFirstResponder(view)
      #expect(focused && view.performKeyEquivalent(with: selAll))
      #expect(await wait { ctl.hasSelection })
      func notEquiv(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = .command)
        throws
      {
        #expect(
          !view.performKeyEquivalent(
            with: try TermEvents.key(chars: chars, code: code, flags: flags)))
      }
      try notEquiv("q", 12)
      try notEquiv("t", 17)
      try notEquiv("f", 3, [.command, .shift])
      for (chars, code): (String, UInt16) in [("c", 8), ("v", 9), ("f", 3), ("=", 24), ("0", 29)] {
        #expect(view.isBinding(try TermEvents.key(chars: chars, code: code, flags: .command)))
      }
      let none = NSRange(location: NSNotFound, length: 0)
      let range = NSRange(location: 0, length: 1)
      view.insertText("a", replacementRange: none)
      view.insertText(NSAttributedString(string: "b"), replacementRange: none)
      view.insertText(7, replacementRange: none)
      #expect(await wait { conn.received.suffix(2) == Array("ab".utf8) })
      view.setMarkedText("かな", selectedRange: range, replacementRange: none)
      let rect = unsafe view.firstRect(forCharacterRange: range, actualRange: nil)
      #expect(view.hasMarkedText() && view.markedText.string == "かな" && rect.height >= 1)
      view.unmarkText()
      #expect(!view.hasMarkedText() && view.selectedRange().location == NSNotFound)
      ctl.feed(Array("\u{1b}[?1000h\u{1b}[?1003h\u{1b}[?1006h".utf8))
      try await Task.sleep(for: .milliseconds(100))
      view.mouseDown(with: try TermEvents.mouse(.leftMouseDown))
      view.mouseUp(with: try TermEvents.mouse(.leftMouseUp))
      view.rightMouseDown(with: try TermEvents.mouse(.rightMouseDown))
      view.rightMouseUp(with: try TermEvents.mouse(.rightMouseUp))
      #expect(await wait { lossyUTF8(conn.received).contains("[<0;") })
      #expect(await wait { lossyUTF8(conn.received).contains("[<2;") })
      view.mouseMoved(
        with: try TermEvents.mouse(.mouseMoved, at: CGPoint(x: CGFloat.nan, y: CGFloat.nan)))
      for delta: Int32 in [1, -1, .max, .min] {
        view.scrollWheel(with: try TermEvents.scroll(delta, delta))
      }
      #expect(await surface.survives([], marker: "after-mouse"))
    }

    @Test func windowedSelectionResizeScrollChordsAndSearch() async throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let conn = EchoTerminalConnection(prompt: "$ ", banner: "ready")
      let ctl = try TerminalSurfaceController(connection: conn)
      let screen = OffscreenWindow(SessionTerminalView(controller: ctl), width: 480, height: 240)
      screen.window.makeFirstResponder(nil)
      defer { screen.close() }
      func ghosttyGrid() -> TerminalGridSize? {
        guard let surf = unsafe ctl.surface else { return nil }
        let size = unsafe ghostty_surface_size(surf)
        return TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows))
      }
      func chord(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) throws
        -> Bool
      {
        let evt = try TermEvents.key(chars: chars, code: code, flags: flags, win: screen.window)
        let ok = screen.window.performKeyEquivalent(with: evt)
        screen.settle(0.02)
        return ok
      }
      let ready = await settleWait(screen) { ctl.visibleText().contains("ready") }
      #expect(ready && !ctl.perform("nonsense"))
      screen.window.makeKey()
      for (type, pos): (NSEvent.EventType, CGPoint) in [
        (.leftMouseDown, CGPoint(x: 3, y: 8)), (.leftMouseDragged, CGPoint(x: 240, y: 8)),
        (.leftMouseUp, CGPoint(x: 240, y: 8)),
      ] {
        let winPt = screen.host.convert(pos, to: nil)
        screen.window.sendEvent(try TermEvents.mouse(type, at: winPt, win: screen.window))
      }
      #expect(await settleWait(screen) { ctl.hasSelection })
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: 100, y: 100)))
      let copyItem = try #require(menu.items.first { $0.title == "Copy" })
      let copied = ctl.view.tryToPerform(try #require(copyItem.action), with: copyItem)
      screen.settle()
      let clip = SystemSideEffects.pasteboard.string(forType: .string)?.trimmingCharacters(
        in: .whitespacesAndNewlines)
      #expect(copied && clip == "ready")
      let inside = CGPoint(x: 100, y: 100)
      try screen.click(inside)
      let before = try #require(conn.sizes.last)
      screen.window.setContentSize(NSSize(width: 800, height: 480))
      #expect(await settleWait(screen) { conn.sizes.last != before })
      let resized = try #require(conn.sizes.last)
      let focused = screen.window.firstResponder === ctl.view
      #expect(focused && resized.columns > before.columns && resized == ghosttyGrid())
      ctl.feed(Array((1...200).map { "line-\($0)\r\n" }.joined().utf8))
      #expect(await settleWait(screen) { ctl.visibleText().contains("line-200") })
      func firstNum() -> Int? {
        ctl.visibleText().split(separator: "\n").first { $0.hasPrefix("line-") }.flatMap {
          Int($0.dropFirst(5))
        }
      }
      let newest = try #require(firstNum())
      let winPt = screen.host.convert(inside, to: nil)
      screen.window.sendEvent(try TermEvents.scroll(300, at: winPt))
      #expect(await settleWait(screen) { (firstNum() ?? newest) < newest })
      screen.window.sendEvent(try TermEvents.scroll(-100_000, at: winPt))
      #expect(await settleWait(screen) { ctl.visibleText().contains("line-200") })
      let zoomIn = try chord("=", 24)
      let zoomed = await settleWait(screen) {
        guard let grid = ghosttyGrid() else { return false }
        return grid != resized && grid.columns <= resized.columns && grid.rows <= resized.rows
      }
      let zoomReset = try chord("0", 29)
      let restored = await settleWait(screen) { ghosttyGrid() == resized }
      #expect(zoomIn && zoomed && zoomReset && restored)
      let openFind = try chord("f", 3)
      let foundBar = await settleWait(screen) { ctl.search != nil }
      ctl.updateSearch("line-19")
      let hasMatches = await settleWait(screen) { (ctl.search?.total ?? 0) >= 2 }
      let next1 = try chord("g", 5)
      let hasSel = await settleWait(screen) { ctl.search?.selected != nil }
      #expect(openFind && foundBar && hasMatches && next1 && hasSel)
    }

    @Test func clipboardLinksOsc52BellAndSecurityCallbacks() async throws {
      let surface = try NeverShownSurface()
      let (ctl, conn, view) = (surface.controller, surface.connection, surface.view)
      #expect(await surface.ready())
      SystemSideEffects.reset()
      SystemSideEffects.pasteboard.setString("first\nsecond", forType: .string)
      view.paste(nil)
      #expect(await wait { conn.received == Array("first\rsecond".utf8) })
      ctl.render(.clipboardWrite("\u{0}\n👩‍👩‍👧‍👦"))
      #expect(ctl.pendingClipboard?.text == "\u{0}\n👩‍👩‍👧‍👦")
      ctl.declinePendingClipboard()
      #expect(ctl.pendingClipboard == nil)
      var routed: [URL] = []
      let opener = TerminalLinkOpener { url in
        routed.append(url)
        return false
      }
      ctl.remoteCopied("secret", policy: .ask)
      let screen = OffscreenWindow(
        SessionTerminalView(controller: ctl, opener: opener), width: 460, height: 160)
      defer { screen.close() }
      screen.settle()
      let copyBtn = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first { $0.title == "Copy" })
      try screen.click(copyBtn)
      let pasted = SystemSideEffects.pasteboard.string(forType: .string)
      #expect(ctl.pendingClipboard == nil && pasted == "secret")
      ctl.remoteCopied("blocked", policy: .block)
      #expect(ctl.lastError?.contains("blocked") == true)
      ctl.clearError()
      SystemSideEffects.reset()
      #expect(
        !openLinkAction([0xFF, 0xFE], on: ctl)
          && !openLinkAction(Array("file:///tmp/e".utf8), on: ctl))
      #expect(openLinkAction(Array("https://example.com/page".utf8), on: ctl))
      let hadErr = await wait { ctl.lastError?.contains("could not be opened") == true }
      #expect(hadErr && routed.map(\.absoluteString) == ["https://example.com/page"])
      let plain = try NeverShownSurface()
      let plainReady = await plain.ready()
      let printed = await plain.survives([], marker: "https://example.com/printed")
      #expect(plainReady && printed)
      SystemSideEffects.reset()
      let pos = CGPoint(x: 80, y: 224)
      plain.view.flagsChanged(with: try TermEvents.flags(code: 0x37, flags: .maskCommand))
      plain.view.mouseDown(with: try TermEvents.mouse(.leftMouseDown, at: pos, flags: .command))
      plain.view.mouseUp(with: try TermEvents.mouse(.leftMouseUp, at: pos, flags: .command))
      let clicked = await wait {
        SystemSideEffects.record.openedURLs.map(\.absoluteString) == ["https://example.com/printed"]
      }
      #expect(clicked)
      SystemSideEffects.pasteboard.setString("secret", forType: .string)
      let cfg = unsafe try #require(ghostty_config_new())
      defer { unsafe ghostty_config_free(cfg) }
      "clipboard-read = ask\n".withCString {
        unsafe ghostty_config_load_string(cfg, $0, 21, "test")
      }
      unsafe ghostty_config_finalize(cfg)
      unsafe plain.controller.apply(config: cfg, colorScheme: .dark)
      plain.connection.emit(Array("\u{1b}]52;c;?\u{07}".utf8))
      let refused = await wait { plain.controller.lastError?.contains("refused") == true }
      #expect(refused && !lossyUTF8(plain.connection.received).contains("c2VjcmV0"))
      var rings = 0
      plain.view.ringBell = { rings += 1 }
      plain.connection.emit([0x07])
      let rang = await wait { rings == 1 }
      let offMain = await Task.detached {
        ghosttyReadClipboard(nil, GHOSTTY_CLIPBOARD_STANDARD, nil)
      }.value
      #expect(rang && !offMain)
    }

    @Test func keyboardFocusLifecycleMovedTargetAndListKeys() async throws {
      SystemSideEffects.install()
      let page = FocusPage()
      let ctl = try TerminalSurfaceController(
        connection: EchoTerminalConnection(prompt: "$ ", banner: "ready"))
      page.surface = ctl
      let screen = OffscreenWindow(FocusHost(page: page), width: 600, height: 400)
      screen.window.makeFirstResponder(nil)
      defer { screen.close() }
      #expect(await settleWait(screen) { screen.window.firstResponder === ctl.view })
      page.isShown = false
      _ = await settleWait(screen, timeout: .milliseconds(100))
      #expect(screen.window.firstResponder === screen.window)
      page.isShown = true
      #expect(await settleWait(screen) { screen.window.firstResponder === ctl.view })
      let sheetPage = FocusPage()
      let sheetWin = OffscreenWindow(FocusHost(page: sheetPage), width: 600, height: 400)
      sheetWin.window.makeFirstResponder(nil)
      defer { sheetWin.close() }
      sheetPage.showsSheet = true
      #expect(await settleWait(sheetWin) { sheetWin.window.attachedSheet != nil })
      sheetPage.surface = try TerminalSurfaceController(connection: EchoTerminalConnection())
      _ = await settleWait(sheetWin, timeout: .milliseconds(250))
      #expect(sheetWin.window.firstResponder === sheetWin.window)
      final class TypingView: NSView { override var acceptsFirstResponder: Bool { true } }
      let orig = OffscreenWindow(NSView(), width: 300, height: 200)
      let other = OffscreenWindow(NSView(), width: 300, height: 200)
      defer {
        orig.close()
        other.close()
      }
      let owner = PageFocusView()
      let target = TypingView()
      orig.host.addSubview(owner)
      orig.host.addSubview(target)
      owner.update(target: target, isShown: true, isActive: true)
      target.removeFromSuperview()
      other.host.addSubview(target)
      _ = await settleWait(other, timeout: .milliseconds(200))
      #expect(other.window.firstResponder !== target && other.window.makeFirstResponder(target))
      owner.update(target: target, isShown: false, isActive: false)
      #expect(other.window.firstResponder === target)
      let arrow = try TermEvents.key(chars: "\u{F701}", code: 0x7D)
      let ctrlTab = try TermEvents.key(chars: "\t", code: 0x30, flags: .control)
      #expect(
        TerminalFocusRequest.movesThroughList(arrow)
          && !TerminalFocusRequest.movesThroughList(ctrlTab))
      let req = TerminalFocusRequest()
      req.begin(after: ctrlTab)
      #expect(req.isPending && !req.complete(NSView()))
      req.cancel()
      #expect(!req.isPending)
    }
  #endif
}
