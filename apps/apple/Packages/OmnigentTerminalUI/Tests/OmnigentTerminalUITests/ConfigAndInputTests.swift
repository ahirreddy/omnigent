import CoreGraphics
import Foundation
import OmnigentGhosttyKit
import Testing

@testable import OmnigentTerminalUI

@Suite("Configuration, preferences, momentum, and output pacing")
struct ConfigAndInputTests {
  @Test("Ghostty configuration encodes appearance, presets, custom colors, and overrides")
  func configGenerationAndOverrides() throws {
    let appearance = TerminalAppearance(
      fontFamily: "Menlo", fontSize: 14.5, colorScheme: .light, scrollback: .small,
      optionAsAlt: false, cursorBlink: false)
    let lines = Set(
      GhosttyConfigText.make(appearance, systemFontFamily: "SF Mono")
        .split(separator: "\n").map(String.init))
    #expect(lines.contains("font-family = \"Menlo\""))
    #expect(lines.contains("font-size = 14.5"))
    #expect(lines.contains("background = #fafafa"))
    #expect(lines.contains("minimum-contrast = 4.5"))
    #expect(lines.contains("scrollback-limit = 2000000"))
    #expect(lines.contains("macos-option-as-alt = false"))
    #expect(lines.contains("cursor-style-blink = false"))
    #expect(lines.contains("clipboard-read = deny") && lines.contains("clipboard-write = deny"))
    #expect(lines.contains("shell-integration = none"))

    for preset in TerminalPreset.allCases {
      for scheme in TerminalColorScheme.allCases {
        let candidate = TerminalAppearance(colorScheme: scheme, preset: preset)
        #expect(candidate.palette.ansi.count == 16)
        try GhosttyRuntime.validate(candidate)
      }
    }

    var presetTest = TerminalAppearance(fontFamily: "Menlo", fontSize: 17, colorScheme: .light)
    presetTest.applyPreset(.nord)
    #expect(presetTest.fontFamily == "Menlo" && presetTest.effectiveColorScheme == .dark)
    presetTest.applyPreset(.ghostty)
    #expect(presetTest.fontFamily == "Monaco" && presetTest.fontSize == 12 && !presetTest.cursorBlink)
    presetTest.applyPreset(.omnigent)
    #expect(presetTest.effectiveColorScheme == .light && presetTest.palette.background == "#ffffff")

    var colored = TerminalAppearance(
      customConfig: "# Local\npalette = 10=#abcdef\npalette=1=#010203\npalette=1=#fffaaa")
    #expect(colored.colorHex(.ansi(1)) == "#fffaaa")
    colored.setColorHex("#AABBCC", for: .ansi(1))
    #expect(colored.colorHex(.ansi(1)) == "#aabbcc" && colored.colorHex(.ansi(10)) == "#abcdef")
    try GhosttyRuntime.validate(colored)
    colored.setColorHex(nil, for: .ansi(1))
    #expect(colored.colorHex(.ansi(1)) == "#b43c2a")
  }

  @Test("libghostty config applies text overrides and contrast rules over preset defaults")
  func finalizedLibghosttyConfig() throws {
    let appearance = TerminalAppearance(
      preset: .nord,
      customConfig: "font-size = 18\nbackground = #112233\npalette = 2=#001122\ncursor-style = bar")
    let config = unsafe try GhosttyRuntime.makeConfig(appearance)
    defer { unsafe ghostty_config_free(config) }
    var fontSize: Float = 0
    var contrast: Double = 0
    var background = ghostty_config_color_s()
    var palette = ghostty_config_palette_s()
    #expect(unsafe ghostty_config_get(config, &fontSize, "font-size", 9) && fontSize == 18)
    #expect(unsafe ghostty_config_get(config, &contrast, "minimum-contrast", 16) && contrast == 4.5)
    #expect(
      unsafe ghostty_config_get(config, &background, "background", 10)
        && background.r == 0x11 && background.b == 0x33)
    #expect(unsafe ghostty_config_get(config, &palette, "palette", 7) && palette.colors.2.g == 0x11)

    for (overrideText, expected) in [("", 1.0), ("minimum-contrast = 3.5", 3.5)] {
      let ghostty = unsafe try GhosttyRuntime.makeConfig(
        TerminalAppearance(preset: .ghostty, customConfig: overrideText))
      defer { unsafe ghostty_config_free(ghostty) }
      var actual: Double = 0
      #expect(unsafe ghostty_config_get(ghostty, &actual, "minimum-contrast", 16) && actual == expected)
    }
  }

  @Test("HID usages map to macOS keycodes and surface pixel sizes handle edge values safely")
  @MainActor
  func keyCodesAndPixelSizes() {
    #expect(HIDKeyCodes.macKeyCode[0x04] == 0x00 && HIDKeyCodes.macKeyCode[0x29] == 0x35)
    #expect(HIDKeyCodes.macKeyCode[0x52] == 0x7E)
    for key in TerminalKey.allCases where key != .character {
      #expect(HIDKeyCodes.macKeyCode.values.contains(key.macKeyCode), "\(key)")
    }
    #expect(TerminalSurfaceController.pixels(100.4, 2) == 201)
    #expect(TerminalSurfaceController.pixels(0, 2) == nil)
    #expect(TerminalSurfaceController.pixels(.nan, 2) == nil)
    #expect(TerminalSurfaceController.pixels(.infinity, 2) == nil)
    #expect(TerminalSurfaceController.pixels(1e12, 2) == UInt32.max)
  }

  @Test("TerminalPreferences round-trip settings, presets, theme mode, and merge behavior")
  func preferencesRoundTrip() throws {
    let name = "TerminalPreferencesTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    defer { defaults.removePersistentDomain(forName: name) }

    let base = TerminalAppearance(fontSize: 13, colorScheme: .light)
    var edited = TerminalPreferences.load(over: base, defaults: defaults)
    #expect(edited == base && edited.preset == .iTerm2)

    edited.applyPreset(.ghostty)
    edited.fontFamily = "Menlo"
    edited.fontSize = 17
    edited.scrollback = .large
    edited.optionAsAlt = false
    edited.cursorBlink = false
    edited.customConfig = "foreground = #c0c0c0"
    TerminalPreferences.save(edited, defaults: defaults)
    #expect(TerminalPreferences.load(over: base, defaults: defaults) == edited)

    edited.fontFamily = nil
    TerminalPreferences.save(edited, defaults: defaults)
    #expect(defaults.object(forKey: TerminalPreferences.fontFamilyKey) == nil)

    defaults.set("dark", forKey: TerminalThemeMode.key)
    #expect(TerminalPreferences.load(over: base, defaults: defaults).colorScheme == .dark)
    defaults.set("sepia", forKey: TerminalThemeMode.key)
    #expect(TerminalPreferences.load(over: base, defaults: defaults).colorScheme == .light)

    let merged = TerminalPreferences.merge(
      TerminalAppearance(fontSize: 20, colorScheme: .light),
      into: TerminalAppearance(fontSize: 13, colorScheme: .dark))
    #expect(merged.fontSize == 20 && merged.colorScheme == .dark)
  }

  @Test("TerminalMomentum travels the same distance across refresh rates and stops cleanly")
  func momentum() {
    let frame = 1.0 / 120
    for speed: CGFloat in [900, -900] {
      for steps in [[2], [1], [1, 2, 4, 1]] {
        var motion = TerminalMomentum(velocity: speed)
        var distance: CGFloat = 0
        var time = 0.0
        for index in 0..<180 where !motion.isFinished {
          time += Double(steps[index % steps.count]) * frame
          distance += motion.step(timestamp: index == 0 ? 0 : time - frame, target: time)
        }
        #expect(motion.isFinished && distance.sign == speed.sign)
        let expected = (abs(speed) - 20) * 0.94 / (60 * 0.06)
        #expect(abs(abs(distance) - expected) < 1e-8)
      }
    }
    #expect(TerminalMomentum(velocity: 60).isFinished)
    var motion = TerminalMomentum(velocity: 800)
    #expect(motion.step(timestamp: 0, target: 0.01) > 0)
    #expect(motion.step(timestamp: 0, target: 0.01) == 0)
    #expect(motion.step(timestamp: 5, target: 5.01) == 0 && motion.isFinished)
  }
}

@MainActor
private final class FakeFrames {
  var updated = 0
  var shown = 0
  var isInWindow = true
  var fed: [String] = []
  var events: [String] = []

  func pacer() -> TerminalOutputPacer {
    let probe = TerminalFrameProbe(
      updatedFrames: { self.updated }, shownFrames: { self.shown },
      isInWindow: { self.isInWindow })
    return TerminalOutputPacer(
      probe: probe,
      feed: { bytes in
        self.fed.append(String(bytes: bytes, encoding: .utf8) ?? "<not UTF-8>")
        self.events.append("feed")
      },
      commit: { self.events.append("commit") })
  }
}

private let escape = "\u{1B}"

@MainActor
@Suite("Terminal output pacing")
struct TerminalOutputPacerTests {
  @Test("chunks large replays while preserving resets and byte order")
  func orderedReplay() async {
    let (output, continuation) = AsyncStream.makeStream(of: TerminalOutput.self)
    let full = [UInt8](repeating: 0x61, count: TerminalOutput.deliveryLimit)
    let suffix = Array("end".utf8)
    continuation.yield(.bytes([1]))
    continuation.yield(.bytes(full + suffix))
    continuation.yield(.resetScreen)
    continuation.yield(.bytes([2]))
    continuation.finish()

    var delivered: [TerminalOutput] = []
    var pauses: [Int] = []
    await TerminalOutput.deliver(output) { pauses.append(delivered.count) } render: {
      delivered.append($0)
    }
    #expect(pauses == [1, 2])
    #expect(delivered == [.bytes([1]), .bytes(full), .bytes(suffix), .resetScreen, .bytes([2])])
  }

  @Test("holds output while a frame is in flight, commits when shown, and caps hold duration")
  func pacingAndSynchronizedUpdates() async throws {
    let frames = FakeFrames()
    let pacer = frames.pacer()
    pacer.submit(Array("a".utf8))
    frames.updated += 1
    pacer.submit(Array("b".utf8))
    pacer.submit(Array("c".utf8))
    #expect(frames.fed == ["a"] && pacer.pending == Array("bc".utf8))
    let pendingFrame = try #require(pacer.pendingFrame)
    frames.shown += 1
    await pendingFrame.value
    #expect(frames.fed == ["a", "bc"] && frames.events == ["feed", "commit", "feed"])

    // Synchronized updates are not held mid-update, then hold once complete.
    let syncFrames = FakeFrames()
    let syncPacer = syncFrames.pacer()
    syncPacer.submit(Array("\(escape)[?2026hfirst".utf8))
    syncFrames.updated += 1
    syncPacer.submit(Array(" second\(escape)[?2026l".utf8))
    #expect(syncFrames.fed.count == 2)
    syncFrames.updated += 1
    syncPacer.submit(Array("after".utf8))
    #expect(syncFrames.fed.count == 2)

    #expect(TerminalOutputPacer.leavesSynchronizedOutputOn(Array("\(escape)[?2026h".utf8), from: false))
    #expect(!TerminalOutputPacer.leavesSynchronizedOutputOn(Array("\(escape)c".utf8), from: true))

    // Leaving window flushes; deinit stops waiting; unshown frames time out after longestHold.
    let detached = FakeFrames()
    let detachedPacer = detached.pacer()
    detachedPacer.submit(Array("a".utf8))
    detached.updated += 1
    detachedPacer.submit(Array("b".utf8))
    detached.isInWindow = false
    try await Task.sleep(for: .milliseconds(10))
    #expect(detached.fed == ["a", "b"])

    let stuck = FakeFrames()
    let stuckPacer = stuck.pacer()
    stuckPacer.submit(Array("a".utf8))
    stuck.updated += 1
    let start = ContinuousClock.now
    stuckPacer.submit(Array("b".utf8))
    #expect(await eventually { stuck.fed == ["a", "b"] })
    #expect(ContinuousClock.now - start >= TerminalOutputPacer.longestHold)
  }
}
