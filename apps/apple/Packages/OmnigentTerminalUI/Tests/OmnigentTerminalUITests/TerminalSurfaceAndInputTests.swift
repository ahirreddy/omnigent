import CoreGraphics
import Foundation
import OmnigentGhosttyKit
import Testing

@testable import OmnigentTerminalUI

#if os(macOS)
  import AppKit
  import Observation
  import OmnigentPlatform
  import OmnigentViewTesting

  @MainActor @Observable private final class FocusPage {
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
          (view.frame, view.autoresizingMask, terminal) = (bounds, [.width, .height], view)
          addSubview(view)
        }
      } else {
        terminal?.removeFromSuperview()
        terminal = nil
      }
      focus.update(
        target: page.surface?.keyboardTarget, isShown: page.isShown, isActive: page.isActive)
      if page.showsSheet, let owner = unsafe window, owner.attachedSheet == nil {
        owner.beginSheet(makeTerminalWindow(NSView(), 200, 100, style: [.titled]))
      }
    }
  }
#endif

@MainActor private final class FakeFrames {
  var updated = 0
  var shown = 0
  var isInWindow = true
  var fed: [String] = []
  var events: [String] = []
  func pacer() -> TerminalOutputPacer {
    let probe = TerminalFrameProbe(
      updatedFrames: { self.updated }, shownFrames: { self.shown }, isInWindow: { self.isInWindow })
    return TerminalOutputPacer(
      probe: probe,
      feed: {
        self.fed.append(String(bytes: $0, encoding: .utf8) ?? "<bad>")
        self.events.append("feed")
      },
      commit: { self.events.append("commit") })
  }
}

private let esc = "\u{1B}"

@Suite(.serialized) struct TerminalConfigAndHostileTests {
  private func configLines(_ app: TerminalAppearance, sysFont: String? = nil) -> Set<String> {
    Set(
      GhosttyConfigText.make(app, systemFontFamily: sysFont).split(separator: "\n").map(String.init)
    )
  }

  @Test func configGenerationPresetsLibghosttyAndSecurity() throws {
    let app = TerminalAppearance(
      fontFamily: "Menlo", fontSize: 14.5, colorScheme: .light, scrollback: .small,
      optionAsAlt: false, cursorBlink: false)
    let required: Set<String> = [
      "font-family = \"Menlo\"", "font-size = 14.5", "background = #fafafa",
      "minimum-contrast = 4.5", "scrollback-limit = 2000000", "macos-option-as-alt = false",
      "cursor-style-blink = false", "clipboard-read = deny", "clipboard-write = deny",
      "shell-integration = none",
    ]
    #expect(required.isSubset(of: configLines(app, sysFont: "SF Mono")))
    for preset in TerminalPreset.allCases {
      for scheme in TerminalColorScheme.allCases {
        let cand = TerminalAppearance(colorScheme: scheme, preset: preset)
        #expect(cand.palette.ansi.count == 16)
        try GhosttyRuntime.validate(cand)
      }
    }
    var presetApp = TerminalAppearance(fontFamily: "Menlo", fontSize: 17, colorScheme: .light)
    presetApp.applyPreset(.nord)
    let nordOK = presetApp.fontFamily == "Menlo" && presetApp.effectiveColorScheme == .dark
    presetApp.applyPreset(.ghostty)
    var col = TerminalAppearance(customConfig: "palette = 10=#abcdef\npalette=1=#fffaaa")
    col.setColorHex("#AABBCC", for: .ansi(1))
    let setCol = col.colorHex(.ansi(1)) == "#aabbcc" && col.colorHex(.ansi(10)) == "#abcdef"
    try GhosttyRuntime.validate(col)
    col.setColorHex(nil, for: .ansi(1))
    #expect(nordOK && presetApp.fontFamily == "Monaco" && presetApp.fontSize == 12)
    #expect(!presetApp.cursorBlink && setCol && col.colorHex(.ansi(1)) == "#b43c2a")
    let custom = "font-size = 18\nbackground = #112233\npalette = 2=#001122\ncursor-style = bar"
    let cfg = unsafe try GhosttyRuntime.makeConfig(.init(preset: .nord, customConfig: custom))
    defer { unsafe ghostty_config_free(cfg) }
    var (fontSize, contrast): (Float, Double) = (0, 0)
    var (bgColor, pal) = (ghostty_config_color_s(), ghostty_config_palette_s())
    let gotSize = unsafe ghostty_config_get(cfg, &fontSize, "font-size", 9)
    let gotContrast = unsafe ghostty_config_get(cfg, &contrast, "minimum-contrast", 16)
    let gotBG = unsafe ghostty_config_get(cfg, &bgColor, "background", 10)
    let gotPal = unsafe ghostty_config_get(cfg, &pal, "palette", 7)
    #expect(gotSize && fontSize == 18 && gotContrast && contrast == 4.5)
    #expect(gotBG && bgColor.r == 0x11 && bgColor.b == 0x33 && gotPal && pal.colors.2.g == 0x11)
    #expect(configLines(.init(fontFamily: "Me\"nlo\"\"")).contains("font-family = \"Menlo\""))
    let inj = configLines(.init(fontFamily: "Menlo\nclipboard-write = allow"))
    #expect(!inj.contains("clipboard-write = allow"))
    #expect(!configLines(.init(fontSize: .nan)).contains { $0.hasPrefix("font-size") })
    for dir in [
      "command = t", "initial-command = t", "input = raw:t", "config-file = f", "theme = o",
      "clipboard-read = allow", "clipboard-write = allow", "\u{feff}command = t",
      "font-size = 12\u{0}x", "#" + String(repeating: "a", count: 4_094),
    ] {
      #expect(throws: GhosttyError.self) { try GhosttyRuntime.validate(.init(customConfig: dir)) }
    }
    var badHex = TerminalAppearance()
    badHex.setColorHex("#112233\ncommand = test", for: .background)
    badHex.setColorHex("#112233", for: .ansi(16))
    #expect(badHex.customConfig.isEmpty)
  }

  @Test func keyCodesPixelsPreferencesAndMomentum() throws {
    #expect(HIDKeyCodes.macKeyCode[0x04] == 0x00 && HIDKeyCodes.macKeyCode[0x29] == 0x35)
    for key in TerminalKey.allCases where key != .character {
      #expect(HIDKeyCodes.macKeyCode.values.contains(key.macKeyCode))
    }
    let pix = TerminalSurfaceController.pixels
    #expect(pix(100.4, 2) == 201 && pix(1e12, 2) == UInt32.max)
    for pts: CGFloat in [0, .nan, .infinity] { #expect(pix(pts, 2) == nil) }
    let suite = "TerminalPrefs.\(UUID())"
    let defs = try #require(UserDefaults(suiteName: suite))
    defs.removePersistentDomain(forName: suite)
    defer { defs.removePersistentDomain(forName: suite) }
    let base = TerminalAppearance(fontSize: 13, colorScheme: .light)
    var edited = TerminalPreferences.load(over: base, defaults: defs)
    edited.applyPreset(.ghostty)
    (edited.fontFamily, edited.fontSize) = ("Menlo", 17)
    (edited.scrollback, edited.customConfig) = (.large, "foreground = #c0c0c0")
    TerminalPreferences.save(edited, defaults: defs)
    #expect(TerminalPreferences.load(over: base, defaults: defs) == edited)
    edited.fontFamily = nil
    TerminalPreferences.save(edited, defaults: defs)
    #expect(defs.object(forKey: TerminalPreferences.fontFamilyKey) == nil)
    for (stored, exp): (String, TerminalColorScheme) in [("dark", .dark), ("sepia", .light)] {
      defs.set(stored, forKey: TerminalThemeMode.key)
      #expect(TerminalPreferences.load(over: base, defaults: defs).colorScheme == exp)
    }
    let merged = TerminalPreferences.merge(
      .init(fontSize: 20, colorScheme: .light), into: .init(fontSize: 13, colorScheme: .dark))
    #expect(TerminalThemeMode(stored: "DARK") == .auto && merged.fontSize == 20)
    #expect(merged.colorScheme == .dark)
    defs.removePersistentDomain(forName: suite)
    let clean = TerminalAppearance()
    for (key, bads): (String, [Any]) in [
      (TerminalPreferences.fontSizeKey, ["13", Double.nan, 7.99, 32.01]),
      (TerminalPreferences.scrollbackKey, ["2000000", -1, 2_000_001]),
    ] {
      for bad in bads {
        defs.set(bad, forKey: key)
        #expect(TerminalPreferences.load(over: clean, defaults: defs) == clean)
      }
      defs.removeObject(forKey: key)
    }
    let step = 1.0 / 120
    for speed: CGFloat in [900, -900] {
      var (mom, dist, time) = (TerminalMomentum(velocity: speed), CGFloat(0), 0.0)
      for idx in 0..<180 where !mom.isFinished {
        time += Double(idx.isMultiple(of: 2) ? 1 : 2) * step
        dist += mom.step(timestamp: idx == 0 ? 0 : time - step, target: time)
      }
      let exp = (abs(speed) - 20) * 0.94 / (60 * 0.06)
      #expect(mom.isFinished && dist.sign == speed.sign && abs(abs(dist) - exp) < 1e-8)
    }
    var mom = TerminalMomentum(velocity: 800)
    let first = mom.step(timestamp: 0, target: 0.01)
    let stale = mom.step(timestamp: 5, target: 5.01)
    #expect(TerminalMomentum(velocity: 60).isFinished && first > 0 && stale == 0 && mom.isFinished)
  }

  @Test func outputPacerLinksEchoShellAndRecordings() async throws {
    let (output, cont) = AsyncStream.makeStream(of: TerminalOutput.self)
    let full = [UInt8](repeating: 0x61, count: TerminalOutput.deliveryLimit)
    let suffix = utf8("end")
    for chunk: TerminalOutput in [.bytes([1]), .bytes(full + suffix), .resetScreen] {
      cont.yield(chunk)
    }
    cont.finish()
    var (delivered, pauses): ([TerminalOutput], [Int]) = ([], [])
    await TerminalOutput.deliver(output) {
      pauses.append(delivered.count)
    } render: {
      delivered.append($0)
    }
    #expect(
      pauses == [1, 2] && delivered == [.bytes([1]), .bytes(full), .bytes(suffix), .resetScreen])
    func heldPacer() -> (FakeFrames, TerminalOutputPacer) {
      let box = FakeFrames()
      let pacer = box.pacer()
      pacer.submit(utf8("a"))
      box.updated += 1
      return (box, pacer)
    }
    let (frames, pacer) = heldPacer()
    pacer.submit(utf8("b"))
    pacer.submit(utf8("c"))
    let heldOK = frames.fed == ["a"] && pacer.pending == utf8("bc")
    let pending = try #require(pacer.pendingFrame)
    frames.shown += 1
    await pending.value
    #expect(heldOK && frames.fed == ["a", "bc"] && frames.events == ["feed", "commit", "feed"])
    #expect(TerminalOutputPacer.leavesSynchronizedOutputOn(utf8("\(esc)[?2026h"), from: false))
    #expect(!TerminalOutputPacer.leavesSynchronizedOutputOn(utf8("\(esc)c"), from: true))
    let (det, detPacer) = heldPacer()
    detPacer.submit(utf8("b"))
    det.isInWindow = false
    try await Task.sleep(for: .milliseconds(10))
    let (stuck, stuckPacer) = heldPacer()
    let started = ContinuousClock.now
    stuckPacer.submit(utf8("b"))
    let flushed = await wait { stuck.fed == ["a", "b"] }
    #expect(det.fed == ["a", "b"] && flushed)
    #expect(ContinuousClock.now - started >= TerminalOutputPacer.longestHold)
    #expect(TerminalLinks.allowedSchemes == ["http", "https", "mailto"])
    for link in ["", "file:///etc/passwd", "javascript:alert(1)", "omnigent://s/1", "\u{0}"] {
      #expect(!TerminalLinks.open(link))
    }
    #expect(lossyUTF8([0xFF]) == "\u{FFFD}" && lossyUTF8([0x61, 0xC3]) == "a\u{FFFD}")
    func shellOut(_ input: [UInt8]) async -> String {
      let shell = EchoTerminalConnection(prompt: "$ ", banner: "hi")
      var out = shell.output.makeAsyncIterator()
      shell.start()
      _ = await out.next()
      shell.send(input)
      var text: [UInt8] = []
      while !lossyUTF8(text).hasSuffix("$ "), case .bytes(let bytes) = await out.next() {
        text += bytes
      }
      return lossyUTF8(text)
    }
    for (raw, needle): ([UInt8], String) in [
      (utf8("help\r"), "commands:"), (utf8("\(esc)[1;5Aa\(esc)OPb\r"), "echo: ab"),
      (utf8("ab\u{15}c\r"), "echo: c"), (utf8("ab\u{3}"), "ab^C"),
      ([0xFF, 0xC0, 0x80, 0x0D], "echo: \u{FFFD}"),
    ] { #expect(await shellOut(raw).contains(needle)) }
    let good = #"{"direction":"recv","kind":"binary","base64":"YQ=="}"#
    for jsonl in ["not json", good + "\n{", #"{"direction":"recv","kind":"binary","base64":"%%"}"#]
    {
      #expect(throws: ReplayTerminalConnection.RecordingError.self) {
        _ = try ReplayTerminalConnection(jsonl: jsonl)
      }
    }
    let replay = try ReplayTerminalConnection(
      jsonl:
        #"{"direction":"send","kind":"x"}\#("\n")\#(good)\#("\n"){"direction":"recv","kind":"binary","base64":"Yg=="}"#
    )
    var iter = replay.output.makeAsyncIterator()
    replay.start()
    let got = [await iter.next(), await iter.next()]
    replay.stop()
    #expect(got == [.bytes([0x61]), .bytes([0x62])] && replay.state == .closed(.stopped))
  }

  #if os(macOS)
    @Test func hostileSequencesParserMailboxAndCreationFailures() async throws {
      let term = "\(esc)\\"
      let sequences = [
        "\(esc)[99999999999999999999;99999999999999999999H\(esc)[-1;-1H\(esc)[99;1r",
        "\(esc)[999999999L" + "\(esc)[" + String(repeating: "1;", count: 5_000) + "m",
        "\(esc)[?1049h\(esc)[?1049l" + String(repeating: "\(esc)[>1u", count: 200),
        "\(esc)]2;" + String(repeating: "T", count: 20_000) + term, "\(esc)]2;unterminated", term,
        "\(esc)]8;id=;file:///etc/passwd\(term)x\(esc)]8;;\(term)\(esc)_Ga=T,f=100;!!!!\(term)",
        "e" + String(repeating: "\u{0301}", count: 2_000) + "\u{202E}abc\u{202C}"
          + String(repeating: "\u{0}", count: 4_000),
        "\(esc)c\(esc)[!p\(esc)[3J\(esc)[2J\(esc)[>c\(esc)[6n",
      ]
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      for (idx, seq) in sequences.enumerated() {
        #expect(await surface.survives(utf8(seq), marker: "alive-\(idx)"))
      }
      surface.controller.feed(utf8("\(esc)]2;") + [0x61, 0xFF, 0xC0, 0x62] + utf8(term))
      let survived = await surface.survives([], marker: "after-invalid-title")
      #expect(survived && surface.controller.title == nil)
      for byte in utf8("\(esc)[38;2;1;2;3m界\(esc)]2;title\(term)") {
        surface.controller.feed([byte])
        await Task.yield()
      }
      #expect(await wait { surface.controller.title == "title" })
      let box = GhosttyParserMailbox()
      let reqOK = box.requestTick() && !box.requestTick()
      var passes = 0
      box.waitForParser {
        passes += 1
        if passes == 1 { #expect(!box.requestTick()) } else { box.finish() }
      }
      #expect(reqOK && passes == 2 && !box.takeScheduledTick())
      #expect(box.requestTick() && box.takeScheduledTick())
      #expect(throws: GhosttyError.self) {
        let cfg = try unsafe GhosttyRuntime.makeConfig(text: "no-such-setting = 1\n")
        unsafe ghostty_config_free(cfg)
      }
      #expect(throws: GhosttyError.appCreationFailed) {
        _ = unsafe try GhosttyRuntime(appearance: .system()) { _, _ in nil }
      }
      let conn = EchoTerminalConnection()
      #expect(throws: GhosttyError.surfaceCreationFailed) {
        _ = unsafe try TerminalSurfaceController(connection: conn, runtime: nil) { _, _ in nil }
      }
      let holder = TerminalControllerHolder()
      holder.load(EchoTerminalConnection()) { _ throws(GhosttyError) in throw .surfaceCreationFailed
      }
      let failed = if case .failure(.surfaceCreationFailed) = holder.result { true } else { false }
      #expect(conn.state == .idle && failed)
    }
  #endif
}

@Suite(.serialized) struct TerminalSurfaceAndInputTests {
  @Test func echoRoundTripInputModesTUIsAndLocalLaunch() async throws {
    let conn = EchoTerminalConnection()
    let ctl = try TerminalSurfaceController(connection: conn)
    _ = mountSurface(ctl)
    #expect(await wait { ctl.visibleText().contains("Omnigent echo shell") })
    #expect(ctl.state == .attached(readOnly: false) && ctl.gridSize != nil)
    #expect(conn.sizes.last == ctl.gridSize)
    ctl.type("echo round-trip")
    ctl.press(.enter)
    let echoed = await wait { ctl.visibleText().contains("round-trip\n") }
    #expect(echoed && lossyUTF8(conn.received) == "echo round-trip\r")
    conn.emit(utf8("\r\n\u{1b}[0;2mqueued hint\u{1b}[0m typed"))
    #expect(
      await wait { ctl.styledScreenTail()?.contains("\u{1b}[2mqueued hint\u{1b}[0m typed") == true }
    )
    ctl.press(.arrowUp)
    #expect(await wait { conn.received.suffix(3) == utf8("\u{1b}[A") })
    for (seq, suffix, act) in [
      ("\u{1b}[?1h", "\u{1b}OA", { ctl.press(.arrowUp) } as () -> Void),
      ("\u{1b}[>1u", "\u{1b}[27u", { ctl.press(.escape) }),
      ("\u{1b}[<u\u{1b}[?2004h", "\u{1b}[200~pasted\u{1b}[201~", { ctl.paste("pasted") }),
    ] {
      conn.emit(utf8(seq))
      try await Task.sleep(for: .milliseconds(100))
      act()
      let exp = utf8(suffix)
      #expect(await wait { conn.received.suffix(exp.count) == exp })
    }
    let (cols, rows) = (ctl.gridSize?.columns ?? 80, ctl.gridSize?.rows ?? 24)
    conn.emit(utf8(TerminalDemoContent.harnessTUI(columns: cols, rows: rows)))
    #expect(await wait { ctl.visibleText().contains("Harness TUI demo") })
    conn.emit(utf8(TerminalDemoContent.leaveHarnessTUI))
    #expect(await wait { ctl.visibleText().contains("echo shell") })
    ctl.render(.resetScreen)
    conn.emit(utf8("seed after reconnect"))
    let seeded = await wait { ctl.visibleText().contains("seed after reconnect") }
    #expect(seeded && !ctl.visibleText().contains("echo shell"))
    let replay = try TerminalSurfaceController(
      connection: ReplayTerminalConnection.recordedReplTUI())
    _ = mountSurface(replay, 900, 560)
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
      let win = mountSurface(local)
      defer { win.close() }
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
      held.render(.bytes(utf8("\u{1b}[H\u{1b}[2Jseeded screen\r\n")))
      #expect(held.gridSize == nil && !held.visibleText().contains("seeded screen"))
      held.resize(points: CGSize(width: 640, height: 360), scale: 2)
      #expect(await wait { held.visibleText().contains("seeded screen") })
      let qConn = EchoTerminalConnection(prompt: "ready")
      let queued = try TerminalSurfaceController(connection: qConn)
      queued.render(.resetScreen)
      queued.render(.bytes(utf8("\u{1b}[18;1H❯ queued input\r\nctrl+x ctrl+s to send now")))
      let screen = try #require(queued.styledScreenTailForQueue())
      let preResize = queued.styledScreenTail() == nil && screen.contains("queued input")
      let noSizes = qConn.sizes.isEmpty
      queued.resize(points: CGSize(width: 960, height: 640), scale: 2)
      let matchTail = queued.styledScreenTailForQueue() == queued.styledScreenTail()
      qConn.simulateDrop()
      let bounded = try TerminalSurfaceController(connection: EchoTerminalConnection())
      bounded.heldOutputLimit = 16
      bounded.render(.bytes(utf8("held")))
      let heldEmpty = bounded.visibleText().isEmpty
      bounded.render(.bytes(utf8(" then parsed past the limit")))
      #expect(preResize && noSizes && matchTail && queued.styledScreenTailForQueue() == nil)
      #expect(heldEmpty && bounded.visibleText().contains("held then parsed past the limit"))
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
      #expect(await surface.survives(utf8("wrap"), marker: "x"))
    }

    @Test func offscreenKeyboardChordsIMEAndMouse() async throws {
      let surface = try NeverShownSurface()
      let (ctl, conn, view) = (surface.controller, surface.connection, surface.view)
      #expect(await surface.ready())
      view.keyDown(with: try TermEvents.key())
      #expect(await wait { conn.received == [0x61] })
      view.keyUp(with: try TermEvents.key(.keyUp))
      view.keyDown(with: try TermEvents.key(chars: "\u{F700}", code: 0x7E))
      #expect(await wait { conn.received.suffix(3) == utf8("\u{1b}[A") })
      view.keyDown(with: try TermEvents.key(chars: "\u{3}", code: 8, flags: .control))
      #expect(await wait { conn.received.last == 0x03 })
      let allMods: NSEvent.ModifierFlags = [.shift, .control, .option, .command]
      let gKey = unsafe try TermEvents.key(flags: allMods).ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
      let puaChars = try TermEvents.key(chars: "\u{F8FF}").ghosttyCharacters
      let selAll = try TermEvents.key(chars: "a", code: 0, flags: .command)
      let preFocus = view.performKeyEquivalent(with: selAll)
      #expect(
        unsafe ghosttyMods([]).rawValue == GHOSTTY_MODS_NONE.rawValue && gKey.mods.rawValue != 0)
      #expect(puaChars == nil && !preFocus && surface.window.makeFirstResponder(view))
      #expect(view.performKeyEquivalent(with: selAll))
      #expect(await wait { ctl.hasSelection })
      for (chr, code, flg) in [
        ("q", UInt16(12), NSEvent.ModifierFlags.command), ("t", 17, .command),
        ("f", 3, [.command, .shift]),
      ] {
        #expect(
          !view.performKeyEquivalent(with: try TermEvents.key(chars: chr, code: code, flags: flg)))
      }
      for (chr, code): (String, UInt16) in [("c", 8), ("v", 9), ("f", 3), ("=", 24), ("0", 29)] {
        #expect(view.isBinding(try TermEvents.key(chars: chr, code: code, flags: .command)))
      }
      let (none, range) = (
        NSRange(location: NSNotFound, length: 0), NSRange(location: 0, length: 1)
      )
      for item: Any in ["a", NSAttributedString(string: "b"), 7] {
        view.insertText(item, replacementRange: none)
      }
      #expect(await wait { conn.received.suffix(2) == utf8("ab") })
      view.setMarkedText("かな", selectedRange: range, replacementRange: none)
      let rect = unsafe view.firstRect(forCharacterRange: range, actualRange: nil)
      let markedOK = view.hasMarkedText() && view.markedText.string == "かな" && rect.height >= 1
      view.unmarkText()
      #expect(markedOK && !view.hasMarkedText() && view.selectedRange().location == NSNotFound)
      ctl.feed(utf8("\u{1b}[?1000h\u{1b}[?1003h\u{1b}[?1006h"))
      try await Task.sleep(for: .milliseconds(100))
      view.mouseDown(with: try TermEvents.mouse(.leftMouseDown))
      view.mouseUp(with: try TermEvents.mouse(.leftMouseUp))
      view.rightMouseDown(with: try TermEvents.mouse(.rightMouseDown))
      view.rightMouseUp(with: try TermEvents.mouse(.rightMouseUp))
      #expect(
        await wait {
          lossyUTF8(conn.received).contains("[<0;") && lossyUTF8(conn.received).contains("[<2;")
        })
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
      let screen = offscreen(SessionTerminalView(controller: ctl), 480, 240, settle: nil)
      screen.window.makeFirstResponder(nil)
      defer { screen.close() }
      func ghosttyGrid() -> TerminalGridSize? {
        guard let surf = unsafe ctl.surface else { return nil }
        let size = unsafe ghostty_surface_size(surf)
        return TerminalGridSize(columns: Int(size.columns), rows: Int(size.rows))
      }
      func chord(_ chars: String, _ code: UInt16) throws -> Bool {
        let evt = try TermEvents.key(chars: chars, code: code, flags: .command, win: screen.window)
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
      #expect(screen.window.firstResponder === ctl.view && resized.columns > before.columns)
      #expect(resized == ghosttyGrid())
      ctl.feed(utf8((1...200).map { "line-\($0)\r\n" }.joined()))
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
      let openFind = try chord("f", 3)
      let foundBar = await settleWait(screen) { ctl.search != nil }
      ctl.updateSearch("line-19")
      let hasMatches = await settleWait(screen) { (ctl.search?.total ?? 0) >= 2 }
      let next1 = try chord("g", 5)
      let hasSel = await settleWait(screen) { ctl.search?.selected != nil }
      #expect(zoomIn && zoomed && zoomReset && restored && openFind && foundBar)
      #expect(hasMatches && next1 && hasSel)
    }

    @Test func clipboardLinksOsc52BellAndSecurityCallbacks() async throws {
      let surface = try NeverShownSurface()
      let (ctl, conn, view) = (surface.controller, surface.connection, surface.view)
      #expect(await surface.ready())
      SystemSideEffects.reset()
      SystemSideEffects.pasteboard.setString("first\nsecond", forType: .string)
      view.paste(nil)
      #expect(await wait { conn.received == utf8("first\rsecond") })
      ctl.render(.clipboardWrite("\u{0}\n👩‍👩‍👧‍👦"))
      let hadClip = ctl.pendingClipboard?.text == "\u{0}\n👩‍👩‍👧‍👦"
      ctl.declinePendingClipboard()
      var routed: [URL] = []
      let opener = TerminalLinkOpener {
        routed.append($0)
        return false
      }
      ctl.remoteCopied("secret", policy: .ask)
      let screen = offscreen(SessionTerminalView(controller: ctl, opener: opener), 460, 160)
      defer { screen.close() }
      try screen.click(try screen.button("Copy"))
      let pasted = SystemSideEffects.pasteboard.string(forType: .string)
      let clearedClip = ctl.pendingClipboard == nil && pasted == "secret"
      ctl.remoteCopied("blocked", policy: .block)
      let blockedErr = ctl.lastError?.contains("blocked") == true
      ctl.clearError()
      SystemSideEffects.reset()
      let badLinks =
        !openLinkAction([0xFF, 0xFE], on: ctl) && !openLinkAction(utf8("file:///tmp/e"), on: ctl)
      let goodLink = openLinkAction(utf8("https://example.com/page"), on: ctl)
      let hadErr = await wait { ctl.lastError?.contains("could not be opened") == true }
      #expect(hadClip && clearedClip && blockedErr && badLinks && goodLink && hadErr)
      #expect(routed.map(\.absoluteString) == ["https://example.com/page"])
      let plain = try NeverShownSurface()
      let plainReady = await plain.ready()
      let printed = await plain.survives([], marker: "https://example.com/printed")
      SystemSideEffects.reset()
      let pos = CGPoint(x: 80, y: 224)
      plain.view.flagsChanged(with: try TermEvents.flags(code: 0x37, flags: .maskCommand))
      plain.view.mouseDown(with: try TermEvents.mouse(.leftMouseDown, at: pos, flags: .command))
      plain.view.mouseUp(with: try TermEvents.mouse(.leftMouseUp, at: pos, flags: .command))
      let clicked = await wait {
        SystemSideEffects.record.openedURLs.map(\.absoluteString) == ["https://example.com/printed"]
      }
      SystemSideEffects.pasteboard.setString("secret", forType: .string)
      let cfg = unsafe try #require(ghostty_config_new())
      defer { unsafe ghostty_config_free(cfg) }
      "clipboard-read = ask\n".withCString {
        unsafe ghostty_config_load_string(cfg, $0, 21, "test")
      }
      unsafe ghostty_config_finalize(cfg)
      unsafe plain.controller.apply(config: cfg, colorScheme: .dark)
      plain.connection.emit(utf8("\u{1b}]52;c;?\u{07}"))
      let refused = await wait { plain.controller.lastError?.contains("refused") == true }
      var rings = 0
      plain.view.ringBell = { rings += 1 }
      plain.connection.emit([0x07])
      let rang = await wait { rings == 1 }
      let offMain = await Task.detached {
        ghosttyReadClipboard(nil, GHOSTTY_CLIPBOARD_STANDARD, nil)
      }.value
      #expect(plainReady && printed && clicked && refused && rang && !offMain)
      #expect(!lossyUTF8(plain.connection.received).contains("c2VjcmV0"))
    }

    @Test func keyboardFocusLifecycleMovedTargetAndListKeys() async throws {
      SystemSideEffects.install()
      let page = FocusPage()
      let ctl = try TerminalSurfaceController(
        connection: EchoTerminalConnection(prompt: "$ ", banner: "ready"))
      page.surface = ctl
      let screen = offscreen(FocusHost(page: page), settle: nil)
      screen.window.makeFirstResponder(nil)
      defer { screen.close() }
      let gotFocus = await settleWait(screen) { screen.window.firstResponder === ctl.view }
      page.isShown = false
      _ = await settleWait(screen, timeout: .milliseconds(100))
      let lostFocus = screen.window.firstResponder === screen.window
      page.isShown = true
      let restored = await settleWait(screen) { screen.window.firstResponder === ctl.view }
      let sheetPage = FocusPage()
      let sheetWin = offscreen(FocusHost(page: sheetPage), settle: nil)
      sheetWin.window.makeFirstResponder(nil)
      defer { sheetWin.close() }
      sheetPage.showsSheet = true
      let hasSheet = await settleWait(sheetWin) { sheetWin.window.attachedSheet != nil }
      sheetPage.surface = try TerminalSurfaceController(connection: EchoTerminalConnection())
      _ = await settleWait(sheetWin, timeout: .milliseconds(250))
      #expect(gotFocus && lostFocus && restored && hasSheet)
      #expect(sheetWin.window.firstResponder === sheetWin.window)
      final class TypingView: NSView { override var acceptsFirstResponder: Bool { true } }
      let orig = offscreen(NSView(), 300, 200, settle: nil)
      let other = offscreen(NSView(), 300, 200, settle: nil)
      defer { for win in [orig, other] { win.close() } }
      let (owner, target) = (PageFocusView(), TypingView())
      orig.host.addSubview(owner)
      orig.host.addSubview(target)
      owner.update(target: target, isShown: true, isActive: true)
      target.removeFromSuperview()
      other.host.addSubview(target)
      _ = await settleWait(other, timeout: .milliseconds(200))
      let movedOK =
        other.window.firstResponder !== target && other.window.makeFirstResponder(target)
      owner.update(target: target, isShown: false, isActive: false)
      let arrow = try TermEvents.key(chars: "\u{F701}", code: 0x7D)
      let ctrlTab = try TermEvents.key(chars: "\t", code: 0x30, flags: .control)
      let req = TerminalFocusRequest()
      req.begin(after: ctrlTab)
      let pending = req.isPending && !req.complete(NSView())
      req.cancel()
      #expect(movedOK && other.window.firstResponder === target && pending && !req.isPending)
      #expect(TerminalFocusRequest.movesThroughList(arrow))
      #expect(!TerminalFocusRequest.movesThroughList(ctrlTab))
    }
  #endif
}
