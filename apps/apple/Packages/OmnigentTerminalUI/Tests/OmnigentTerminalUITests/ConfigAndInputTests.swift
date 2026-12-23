import CoreGraphics
import OmnigentGhosttyKit
import Testing

@testable import OmnigentTerminalUI

@Suite("Configuration and input mapping")
struct ConfigAndInputTests {
  @Test("the Ghostty configuration carries the appearance and the remote-terminal policy")
  func configText() {
    let appearance = TerminalAppearance(
      fontFamily: "Menlo", fontSize: 14.5, colorScheme: .light, scrollback: .small,
      optionAsAlt: false, cursorBlink: false)
    let text = GhosttyConfigText.make(appearance, systemFontFamily: "SF Mono")
    let lines = Set(text.split(separator: "\n").map(String.init))
    #expect(lines.contains("font-family = \"Menlo\""))
    #expect(lines.contains("font-size = 14.5"))
    #expect(lines.contains("background = #fafafa"))
    #expect(lines.contains("minimum-contrast = 4.5"))
    #expect(lines.contains("palette = 15=#ffffff"))
    #expect(lines.contains("scrollback-limit = 2000000"))
    #expect(lines.contains("macos-option-as-alt = false"))
    #expect(lines.contains("cursor-style-blink = false"))
    #expect(lines.contains("clipboard-read = deny"))
    #expect(lines.contains("clipboard-write = deny"))
    #expect(lines.contains("shell-integration = none"))
    let system = GhosttyConfigText.make(TerminalAppearance(), systemFontFamily: "SF Mono")
    #expect(system.contains("font-family = \"SF Mono\""))
    #expect(system.contains("font-size = 13\n"))
    #expect(system.contains("minimum-contrast = 4.5\n"))
    #expect(system.contains("background = #15191f\n"))
    #expect(system.contains("palette = 4=#2744c7\n"))
    #expect(
      GhosttyConfigText.make(TerminalAppearance(), systemFontFamily: nil).contains("font-family")
        == false)
  }

  @Test("every generated configuration is accepted by libghostty")
  func configParses() throws {
    for preset in TerminalPreset.allCases {
      for scheme in TerminalColorScheme.allCases {
        for scrollback in TerminalScrollback.allCases {
          let appearance = TerminalAppearance(
            colorScheme: scheme, scrollback: scrollback, preset: preset)
          #expect(appearance.palette.ansi.count == 16)
          try GhosttyRuntime.validate(appearance)
        }
      }
    }
  }

  @Test("Nord uses the reference colors and only the full profile also applies typography")
  func presetTypography() throws {
    var appearance = TerminalAppearance(fontFamily: "Menlo", fontSize: 17, colorScheme: .light)
    appearance.applyPreset(.nord)
    #expect(appearance.fontFamily == "Menlo" && appearance.fontSize == 17)
    #expect(appearance.effectiveColorScheme == .dark)
    #expect(appearance.palette.background == "#002b36")
    #expect(appearance.palette.foreground == "#829496")
    #expect(appearance.palette.ansi[13] == "#696fc3")
    let colors = appearance.palette
    appearance.applyPreset(.ghostty)
    #expect(appearance.palette == colors)
    #expect(appearance.fontFamily == "Monaco" && appearance.fontSize == 12)
    #expect(!appearance.cursorBlink)
    let text = GhosttyConfigText.make(appearance, systemFontFamily: nil)
    #expect(text.contains("window-padding-y = 7,1\n"))
    #expect(text.contains("font-feature = -liga\n"))
    #expect(text.contains("adjust-cell-height = 1\n"))
    #expect(text.contains("window-colorspace = display-p3\n"))
    #expect(text.contains("minimum-contrast = 1\n"))
    appearance.applyPreset(.omnigent)
    #expect(appearance.effectiveColorScheme == .light)
    #expect(appearance.palette.background == "#ffffff")
  }

  @Test("the Ghostty profile preserves faint text and honors explicit contrast overrides")
  func ghosttyContrast() throws {
    for (overrideText, expected) in [("", 1.0), ("minimum-contrast = 3.5", 3.5)] {
      let appearance = TerminalAppearance(preset: .ghostty, customConfig: overrideText)
      let config = unsafe try GhosttyRuntime.makeConfig(appearance)
      defer { unsafe ghostty_config_free(config) }
      var contrast: Double = 0
      let found = unsafe ghostty_config_get(config, &contrast, "minimum-contrast", 16)
      #expect(found && contrast == expected)
    }
  }

  @Test("color wells replace only the selected Ghostty line, including indexed ANSI entries")
  func customColors() throws {
    let other = "# Local\npalette = 10=#abcdef\nfont-feature = -liga\n"
    var appearance = TerminalAppearance(
      customConfig: other + "palette=1=#010203\npalette=1=#fffaaa")
    #expect(appearance.colorHex(.ansi(1)) == "#fffaaa")
    appearance.setColorHex("#AABBCC", for: .ansi(1))
    #expect(appearance.customConfig == other + "palette = 1=#aabbcc")
    #expect(appearance.colorHex(.ansi(10)) == "#abcdef")
    try GhosttyRuntime.validate(appearance)
    appearance.setColorHex(nil, for: .ansi(1))
    #expect(appearance.colorHex(.ansi(1)) == "#b43c2a")
    appearance = TerminalAppearance()
    for slot in TerminalColorSlot.allCases {
      let original = appearance.colorHex(slot)
      appearance.setColorHex("#123456", for: slot)
      #expect(appearance.colorHex(slot) == "#123456")
      appearance.setColorHex(nil, for: slot)
      #expect(appearance.colorHex(slot) == original)
    }
    #expect(appearance.customConfig.isEmpty)
  }

  @Test("the finalized libghostty config applies text overrides after preset defaults")
  func customSettings() throws {
    let appearance = TerminalAppearance(
      preset: .nord,
      customConfig: "font-size = 18\nbackground = #112233\npalette = 2=#001122\ncursor-style = bar")
    let config = unsafe try GhosttyRuntime.makeConfig(appearance)
    defer { unsafe ghostty_config_free(config) }
    var fontSize: Float = 0
    var contrast: Double = 0
    var background = ghostty_config_color_s()
    var palette = ghostty_config_palette_s()
    let hasSize = unsafe ghostty_config_get(config, &fontSize, "font-size", 9)
    let hasContrast = unsafe ghostty_config_get(config, &contrast, "minimum-contrast", 16)
    let hasBackground = unsafe ghostty_config_get(config, &background, "background", 10)
    let hasPalette = unsafe ghostty_config_get(config, &palette, "palette", 7)
    #expect(hasSize && fontSize == 18)
    #expect(hasContrast && contrast == 4.5)
    #expect(hasBackground && background.r == 0x11 && background.b == 0x33)
    #expect(hasPalette && palette.colors.2.g == 0x11)
  }

  @Test("the system font resolves to an installed family")
  func systemFont() throws {
    let family = try #require(TerminalFonts.systemFamily)
    #expect(TerminalFonts.isInstalled(family))
    #expect(!TerminalFonts.isInstalled(".AppleSystemUIFontMonospaced"))
  }

  @Test("HID usages map to the macOS keycodes libghostty expects")
  func hidKeyCodes() {
    #expect(HIDKeyCodes.macKeyCode[0x04] == 0x00)  // KeyA
    #expect(HIDKeyCodes.macKeyCode[0x06] == 0x08)  // KeyC
    #expect(HIDKeyCodes.macKeyCode[0x29] == 0x35)  // Escape
    #expect(HIDKeyCodes.macKeyCode[0x52] == 0x7E)  // ArrowUp
    for key in TerminalKey.allCases where key != .character {
      #expect(HIDKeyCodes.macKeyCode.values.contains(key.macKeyCode), "\(key)")
    }
  }

  @Test("grid sizes reject empty grids")
  func gridSize() {
    #expect(TerminalGridSize(columns: 0, rows: 10) == nil)
    #expect(TerminalGridSize(columns: 80, rows: 24)?.description == "80x24")
  }
}

@Suite("Fake connections")
struct FakeConnectionTests {
  @Test("the echo shell edits a line, runs it and drops input when read-only")
  func echoShell() async {
    let connection = EchoTerminalConnection(prompt: "$ ", banner: "hi")
    var output = connection.output.makeAsyncIterator()
    connection.start()
    #expect(connection.state == .attached(readOnly: false))
    #expect(await output.next() == .bytes(Array("\u{1b}[1;36mhi\u{1b}[0m\r\n$ ".utf8)))
    connection.send(Array("ab\u{7f}c\r".utf8))
    var echoed: [UInt8] = []
    for _ in 0..<7 {
      if case .bytes(let bytes) = await output.next() { echoed += bytes }
    }
    #expect(lossyUTF8(echoed) == "ab\u{8} \u{8}c\r\necho: ac\r\n$ ")

    let viewer = EchoTerminalConnection(readOnly: true)
    viewer.start()
    viewer.send(Array("x".utf8))
    #expect(viewer.state == .attached(readOnly: true))
    #expect(viewer.received == Array("x".utf8))
  }

  @Test("a malformed recording is reported with its line")
  func malformedRecording() {
    #expect(throws: ReplayTerminalConnection.RecordingError.self) {
      try ReplayTerminalConnection(
        jsonl: "{\"direction\":\"recv\",\"kind\":\"binary\",\"base64\":\"!\"}")
    }
  }

  @Test("the bundled REPL recording loads")
  func bundledRecording() throws {
    let replay = try ReplayTerminalConnection.recordedReplTUI()
    replay.start()
    #expect(replay.state == .attached(readOnly: true))
  }
}

@MainActor
@Suite("Surface pixel sizes")
struct SurfacePixelSizeTests {
  @Test("sizes round to whole pixels; empty, non-finite and huge sizes never trap")
  func pixelSizes() {
    #expect(TerminalSurfaceController.pixels(100.4, 2) == 201)
    #expect(TerminalSurfaceController.pixels(0, 2) == nil)
    #expect(TerminalSurfaceController.pixels(100, 0) == nil)
    #expect(TerminalSurfaceController.pixels(.infinity, 2) == nil)
    #expect(TerminalSurfaceController.pixels(.nan, 2) == nil)
    #expect(TerminalSurfaceController.pixels(1e12, 2) == UInt32.max)
  }
}
