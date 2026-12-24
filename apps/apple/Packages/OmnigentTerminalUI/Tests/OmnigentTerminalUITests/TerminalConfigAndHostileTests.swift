import CoreGraphics
import Foundation
import OmnigentGhosttyKit
import Testing

@testable import OmnigentTerminalUI

@MainActor
private final class FakeFrames {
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

@Suite("Terminal config, preferences, pacing, and hostile inputs", .serialized)
struct TerminalConfigAndHostileTests {
  private func configLines(_ app: TerminalAppearance, sysFont: String? = nil) -> Set<String> {
    Set(
      GhosttyConfigText.make(app, systemFontFamily: sysFont).split(separator: "\n").map(String.init)
    )
  }

  @Test func configGenerationPresetsLibghosttyAndSecurity() throws {
    let app = TerminalAppearance(
      fontFamily: "Menlo", fontSize: 14.5, colorScheme: .light, scrollback: .small,
      optionAsAlt: false, cursorBlink: false)
    let lines = configLines(app, sysFont: "SF Mono")
    let required = [
      "font-family = \"Menlo\"", "font-size = 14.5", "background = #fafafa",
      "minimum-contrast = 4.5", "scrollback-limit = 2000000", "macos-option-as-alt = false",
      "cursor-style-blink = false", "clipboard-read = deny", "clipboard-write = deny",
      "shell-integration = none",
    ]
    #expect(Set(required).isSubset(of: lines))
    for preset in TerminalPreset.allCases {
      for scheme in TerminalColorScheme.allCases {
        let cand = TerminalAppearance(colorScheme: scheme, preset: preset)
        #expect(cand.palette.ansi.count == 16)
        try GhosttyRuntime.validate(cand)
      }
    }
    var presetApp = TerminalAppearance(fontFamily: "Menlo", fontSize: 17, colorScheme: .light)
    presetApp.applyPreset(.nord)
    #expect(presetApp.fontFamily == "Menlo" && presetApp.effectiveColorScheme == .dark)
    presetApp.applyPreset(.ghostty)
    #expect(presetApp.fontFamily == "Monaco" && presetApp.fontSize == 12 && !presetApp.cursorBlink)
    var col = TerminalAppearance(customConfig: "palette = 10=#abcdef\npalette=1=#fffaaa")
    col.setColorHex("#AABBCC", for: .ansi(1))
    #expect(col.colorHex(.ansi(1)) == "#aabbcc" && col.colorHex(.ansi(10)) == "#abcdef")
    try GhosttyRuntime.validate(col)
    col.setColorHex(nil, for: .ansi(1))
    #expect(col.colorHex(.ansi(1)) == "#b43c2a")
    let custom = "font-size = 18\nbackground = #112233\npalette = 2=#001122\ncursor-style = bar"
    let cfg = unsafe try GhosttyRuntime.makeConfig(
      TerminalAppearance(preset: .nord, customConfig: custom))
    defer { unsafe ghostty_config_free(cfg) }
    var fontSize: Float = 0
    var contrast: Double = 0
    var bgColor = ghostty_config_color_s()
    var pal = ghostty_config_palette_s()
    let gotSize = unsafe ghostty_config_get(cfg, &fontSize, "font-size", 9)
    let gotContrast = unsafe ghostty_config_get(cfg, &contrast, "minimum-contrast", 16)
    let gotBG = unsafe ghostty_config_get(cfg, &bgColor, "background", 10)
    let gotPal = unsafe ghostty_config_get(cfg, &pal, "palette", 7)
    #expect(gotSize && fontSize == 18 && gotContrast && contrast == 4.5)
    #expect(gotBG && bgColor.r == 0x11 && bgColor.b == 0x33 && gotPal && pal.colors.2.g == 0x11)
    #expect(
      configLines(TerminalAppearance(fontFamily: "Me\"nlo\"\"")).contains("font-family = \"Menlo\"")
    )
    let inj = configLines(TerminalAppearance(fontFamily: "Menlo\nclipboard-write = allow"))
    #expect(!inj.contains("clipboard-write = allow"))
    #expect(!configLines(TerminalAppearance(fontSize: .nan)).contains { $0.hasPrefix("font-size") })
    for dir in [
      "command = t", "initial-command = t", "input = raw:t", "config-file = f", "theme = o",
      "clipboard-read = allow", "clipboard-write = allow", "\u{feff}command = t",
      "font-size = 12\u{0}x", "#" + String(repeating: "a", count: 4094),
    ] {
      #expect(throws: GhosttyError.self) {
        try GhosttyRuntime.validate(TerminalAppearance(customConfig: dir))
      }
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
    #expect(
      TerminalSurfaceController.pixels(100.4, 2) == 201
        && TerminalSurfaceController.pixels(1e12, 2) == UInt32.max)
    for pts: CGFloat in [0, .nan, .infinity] {
      #expect(TerminalSurfaceController.pixels(pts, 2) == nil)
    }
    let suite = "TerminalPrefs.\(UUID())"
    let defs = try #require(UserDefaults(suiteName: suite))
    defs.removePersistentDomain(forName: suite)
    defer { defs.removePersistentDomain(forName: suite) }
    let base = TerminalAppearance(fontSize: 13, colorScheme: .light)
    var edited = TerminalPreferences.load(over: base, defaults: defs)
    edited.applyPreset(.ghostty)
    (edited.fontFamily, edited.fontSize, edited.scrollback, edited.customConfig) = (
      "Menlo", 17, .large, "foreground = #c0c0c0"
    )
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
      TerminalAppearance(fontSize: 20, colorScheme: .light),
      into: TerminalAppearance(fontSize: 13, colorScheme: .dark))
    #expect(
      TerminalThemeMode(stored: "DARK") == .auto && merged.fontSize == 20
        && merged.colorScheme == .dark)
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
      var mom = TerminalMomentum(velocity: speed)
      var dist: CGFloat = 0
      var time = 0.0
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
    let suffix = Array("end".utf8)
    for chunk: TerminalOutput in [.bytes([1]), .bytes(full + suffix), .resetScreen] {
      cont.yield(chunk)
    }
    cont.finish()
    var delivered: [TerminalOutput] = []
    var pauses: [Int] = []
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
      pacer.submit(Array("a".utf8))
      box.updated += 1
      return (box, pacer)
    }
    let (frames, pacer) = heldPacer()
    pacer.submit(Array("b".utf8))
    pacer.submit(Array("c".utf8))
    #expect(frames.fed == ["a"] && pacer.pending == Array("bc".utf8))
    let pending = try #require(pacer.pendingFrame)
    frames.shown += 1
    await pending.value
    #expect(frames.fed == ["a", "bc"] && frames.events == ["feed", "commit", "feed"])
    #expect(
      TerminalOutputPacer.leavesSynchronizedOutputOn(Array("\(esc)[?2026h".utf8), from: false))
    #expect(!TerminalOutputPacer.leavesSynchronizedOutputOn(Array("\(esc)c".utf8), from: true))
    let (det, detPacer) = heldPacer()
    detPacer.submit(Array("b".utf8))
    det.isInWindow = false
    try await Task.sleep(for: .milliseconds(10))
    #expect(det.fed == ["a", "b"])
    let (stuck, stuckPacer) = heldPacer()
    let started = ContinuousClock.now
    stuckPacer.submit(Array("b".utf8))
    let flushed = await wait { stuck.fed == ["a", "b"] }
    #expect(flushed && ContinuousClock.now - started >= TerminalOutputPacer.longestHold)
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
      (Array("help\r".utf8), "commands:"),
      (Array("\(esc)[1;5Aa\(esc)OPb\r".utf8), "echo: ab"),
      (Array("ab\u{15}c\r".utf8), "echo: c"), (Array("ab\u{3}".utf8), "ab^C"),
      ([0xFF, 0xC0, 0x80, 0x0D], "echo: \u{FFFD}"),
    ] {
      let res = await shellOut(raw)
      #expect(res.contains(needle))
    }
    let good = #"{"direction":"recv","kind":"binary","base64":"YQ=="}"#
    for jsonl in ["not json", good + "\n{", #"{"direction":"recv","kind":"binary","base64":"%%"}"#]
    {
      #expect(throws: ReplayTerminalConnection.RecordingError.self) {
        _ = try ReplayTerminalConnection(jsonl: jsonl)
      }
    }
    let replay = try ReplayTerminalConnection(
      jsonl:
        #"{"direction":"send","kind":"x"}\#( "\n" )\#(good)\#( "\n" ){"direction":"recv","kind":"binary","base64":"Yg=="}"#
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
      let sequences: [String] = [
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
        #expect(await surface.survives(Array(seq.utf8), marker: "alive-\(idx)"))
      }
      surface.controller.feed(
        Array("\(esc)]2;".utf8) + [0x61, 0xFF, 0xC0, 0x62] + Array(term.utf8))
      let survived = await surface.survives([], marker: "after-invalid-title")
      #expect(survived && surface.controller.title == nil)
      for byte in Array("\(esc)[38;2;1;2;3m界\(esc)]2;title\(term)".utf8) {
        surface.controller.feed([byte])
        await Task.yield()
      }
      #expect(await wait { surface.controller.title == "title" })
      let box = GhosttyParserMailbox()
      #expect(box.requestTick() && !box.requestTick())
      var passes = 0
      box.waitForParser {
        passes += 1
        if passes == 1 { #expect(!box.requestTick()) } else { box.finish() }
      }
      #expect(
        passes == 2 && !box.takeScheduledTick() && box.requestTick() && box.takeScheduledTick())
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
