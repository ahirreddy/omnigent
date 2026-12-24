import Foundation
import OmnigentGhosttyKit
import Testing

@testable import OmnigentTerminalUI

@Suite("Hostile terminal configuration and security boundaries", .serialized)
struct HostileConfigTests {
  private func configLines(_ appearance: TerminalAppearance) -> Set<String> {
    Set(
      GhosttyConfigText.make(appearance, systemFontFamily: nil)
        .split(separator: "\n").map(String.init))
  }

  @Test("sanitizes font family quotes/newlines and formats extreme font sizes safely")
  func fontSanitizationAndSizes() {
    #expect(configLines(TerminalAppearance(fontFamily: "Me\"nlo\"\"")).contains("font-family = \"Menlo\""))
    let injected = configLines(TerminalAppearance(fontFamily: "Menlo\nclipboard-write = allow\nx"))
    #expect(!injected.contains("clipboard-write = allow"))
    #expect(!configLines(TerminalAppearance(fontSize: .nan)).contains { $0.hasPrefix("font-size") })
    #expect(configLines(TerminalAppearance(fontSize: 13.04)).contains("font-size = 13.0"))
    #expect(!GhosttyConfigText.make(TerminalAppearance(fontSize: .infinity), systemFontFamily: nil).isEmpty)
    #expect(!GhosttyConfigText.make(TerminalAppearance(fontSize: 1e300), systemFontFamily: nil).isEmpty)
  }

  @Test("blocks command execution, external configs, clipboard relaxation, NUL/BOM, and invalid hex")
  func protectedConfigDirectives() {
    for directive in [
      "command = test", "initial-command = test", "input = raw:test",
      "config-file = file", "theme = other", "clipboard-read = allow",
      "clipboard-write = allow", "clipboard-paste-protection = false",
      "\u{feff}command = test", "font-size = 12\u{0}ignored",
      "#" + String(repeating: "a", count: 4094),
    ] {
      #expect(throws: GhosttyError.self) {
        try GhosttyRuntime.validate(TerminalAppearance(customConfig: directive))
      }
    }
    var appearance = TerminalAppearance()
    appearance.setColorHex("#112233\ncommand = test", for: .background)
    appearance.setColorHex("#112233", for: .ansi(16))
    #expect(appearance.customConfig.isEmpty)

    do {
      try GhosttyRuntime.validate(TerminalAppearance(customConfig: "# Local\nno-such-setting = 1"))
      Issue.record("Expected a diagnostic")
    } catch {
      #expect(error.description.contains("no-such-setting"))
      #expect(error.description.contains("terminal-settings:2"))
    }
  }

  @Test("ignores corrupt or out-of-range stored preferences and keeps valid range edges")
  func hostilePreferences() throws {
    let name = "HostilePreferencesTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defaults.removePersistentDomain(forName: name)
    defer { defaults.removePersistentDomain(forName: name) }

    let base = TerminalAppearance()
    for size: Any in ["13", Double.nan, Double.infinity, -1.0, 7.99, 32.01, Data()] {
      defaults.set(size, forKey: TerminalPreferences.fontSizeKey)
      #expect(TerminalPreferences.load(over: base, defaults: defaults) == base)
    }
    defaults.removeObject(forKey: TerminalPreferences.fontSizeKey)
    for scrollback: Any in ["2000000", -1, Int.max, 2_000_001] {
      defaults.set(scrollback, forKey: TerminalPreferences.scrollbackKey)
      #expect(TerminalPreferences.load(over: base, defaults: defaults) == base)
    }
    for size in [8.0, 32.0, 8.5] {
      defaults.set(size, forKey: TerminalPreferences.fontSizeKey)
      #expect(TerminalPreferences.load(over: base, defaults: defaults).fontSize == size)
    }
    #expect(TerminalThemeMode(stored: "DARK") == .auto && TerminalThemeMode(stored: "dark") == .dark)
  }

  @Test("refuses non-web/mail link schemes and replaces invalid UTF-8 bytes lossily")
  func refusedLinksAndLossyUTF8() {
    for link in [
      "", "not a url", "file:///etc/passwd", "FILE:///etc/passwd", "javascript:alert(1)",
      "omnigent://session/1", "ssh://host", "x-apple.systempreferences:", "data:text/html,hi",
      "\u{0}",
    ] {
      #expect(!TerminalLinks.open(link), "\(link)")
    }
    #expect(TerminalLinks.allowedSchemes == ["http", "https", "mailto"])
    #expect(lossyUTF8([0xFF]) == "\u{FFFD}")
    #expect(lossyUTF8([0x61, 0xC3]) == "a\u{FFFD}")
    #expect(lossyUTF8([0xED, 0xA0, 0x80]).allSatisfy { $0 == "\u{FFFD}" })
  }
}

@Suite("Hostile connections and recordings")
struct HostileConnectionAndRecordingTests {
  private func shellOutput(for input: [UInt8]) async -> String {
    let shell = EchoTerminalConnection(prompt: "$ ", banner: "hi")
    var output = shell.output.makeAsyncIterator()
    shell.start()
    _ = await output.next()
    shell.send(input)
    var text: [UInt8] = []
    while !lossyUTF8(text).hasSuffix("$ ") {
      guard case .bytes(let bytes) = await output.next() else { break }
      text += bytes
    }
    return lossyUTF8(text)
  }

  @Test("echo shell handles commands, escape stripping, line editing, invalid UTF-8, and states")
  func echoShellAndStates() async {
    #expect(await shellOutput(for: Array("help\r".utf8)).contains("commands:"))
    #expect(await shellOutput(for: Array("\u{1b}[1;5Aa\u{1b}OPb\r".utf8)) == "ab\r\necho: ab\r\n$ ")
    #expect(await shellOutput(for: Array("ab\u{15}c\r".utf8)).contains("echo: c"))
    #expect(await shellOutput(for: Array("ab\u{3}".utf8)) == "ab^C\r\n$ ")
    #expect(await shellOutput(for: [0xFF, 0xC0, 0x80, 0x0D]).contains("echo: \u{FFFD}"))

    let shell = EchoTerminalConnection(prompt: "$ ", banner: "hi")
    shell.start()
    shell.simulateDrop()
    #expect(!shell.state.acceptsInput)
    shell.stop()
    #expect(shell.state == .closed(.stopped))
    shell.start()
    #expect(shell.state == .attached(readOnly: false))
    shell.simulateExit()
    #expect(shell.state == .closed(.terminalEnded(reason: "terminal session ended")))
  }

  @Test("ReplayTerminalConnection reports malformed line numbers and plays valid frames once")
  func recordings() async throws {
    let good = #"{"direction":"recv","kind":"binary","base64":"YQ=="}"#
    for (jsonl, expectedLine) in [
      ("not json", 1), ("{}", 1), (good + "\n{", 2),
      (#"{"direction":"recv","kind":"binary","base64":"%%"}"#, 1),
      (#"{"direction":"recv","kind":"video"}"#, 1),
    ] {
      do {
        _ = try ReplayTerminalConnection(jsonl: jsonl)
        Issue.record("expected malformed line")
      } catch let error as ReplayTerminalConnection.RecordingError {
        guard case .malformedLine(let number, _) = error else {
          Issue.record("unexpected error \(error)")
          continue
        }
        #expect(number == expectedLine)
      }
    }

    let replay = try ReplayTerminalConnection(
      jsonl: """
        {"direction":"send","kind":"nonsense"}
        {"direction":"recv","kind":"binary","base64":"YQ=="}
        {"direction":"recv","kind":"binary","base64":""}
        {"direction":"recv","kind":"binary","base64":"Yg=="}
        """)
    var output = replay.output.makeAsyncIterator()
    replay.start()
    replay.start()
    #expect(await output.next() == .bytes([0x61]))
    #expect(await output.next() == .bytes([]))
    #expect(await output.next() == .bytes([0x62]))
    replay.stop()
    replay.start()
    #expect(replay.state == .closed(.stopped))
  }
}

#if os(macOS)
  private let escape = "\u{1b}"
  private let terminator = "\u{1b}\\"

  private let hostileSequences: [String] = [
    "\(escape)[99999999999999999999;99999999999999999999H\(escape)[-1;-1H\(escape)[99;1r",
    "\(escape)[999999999L\(escape)[999999999M\(escape)[999999999S\(escape)[999999999T",
    "\(escape)[" + String(repeating: "1;", count: 20_000) + "m",
    "\(escape)[?1049h\(escape)[?1049h\(escape)[?47h\(escape)[?1047h\(escape)[?1049l\(escape)[?1049l",
    String(repeating: "\(escape)[>1u", count: 500) + String(repeating: "\(escape)[<u", count: 1_000),
    "\(escape)]2;" + String(repeating: "T", count: 50_000) + terminator,
    "\(escape)]2;unterminated",
    terminator,
    "\(escape)]8;id=;file:///etc/passwd\(terminator)x\(escape)]8;;\(terminator)",
    "\(escape)_Ga=T,f=100,s=99999,v=99999;!!!!\(terminator)\(escape)_Ga=d,d=Z\(terminator)",
    "e" + String(repeating: "\u{0301}", count: 10_000) + String(repeating: "👩‍👩‍👧‍👦", count: 500),
    "\u{202E}abc\u{202C}\u{FEFF}\u{FFFF}" + String(repeating: "\u{0}", count: 20_000),
    "\(escape)c\(escape)[!p\(escape)[3J\(escape)[2J\(escape)[>c\(escape)[6n\(escape)[18t",
  ]

  @Suite("Hostile remote output and parser mailbox", .serialized)
  struct HostileBytesTests {
    @Test("hostile escape sequences, byte-split sequences, and invalid UTF-8 titles leave surface alive")
    func hostileSequencesAndTitles() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      for (index, sequence) in hostileSequences.enumerated() {
        #expect(
          await surface.survives(Array(sequence.utf8), marker: "alive-\(index)"),
          "\(sequence.prefix(40))")
      }

      let invalidStart = Array("\(escape)]2;".utf8)
      surface.controller.feed(invalidStart + [0x61, 0xFF, 0xC0, 0x62] + Array(terminator.utf8))
      #expect(await surface.survives([], marker: "after-invalid-title"))
      #expect(surface.controller.title == nil)

      let splitBytes = Array("\(escape)[38;2;1;2;3m界e\u{0301}\(escape)]2;title\(terminator)👩‍👩‍👧‍👦".utf8)
      for byte in splitBytes {
        surface.controller.feed([byte])
        await Task.yield()
      }
      #expect(await eventually { surface.controller.title == "title" })
    }

    @Test("GhosttyParserMailbox coalesces wakeups and preserves ticks arriving during or after drain")
    func parserMailbox() {
      let mailbox = GhosttyParserMailbox()
      #expect(mailbox.requestTick() && !mailbox.requestTick())
      var passes = 0
      mailbox.waitForParser {
        passes += 1
        if passes == 1 { #expect(!mailbox.requestTick()) } else { mailbox.finish() }
      }
      #expect(passes == 2 && !mailbox.takeScheduledTick())
      #expect(mailbox.requestTick() && mailbox.takeScheduledTick())

      let done = GhosttyParserMailbox()
      #expect(done.requestTick())
      done.finish()
      done.waitForParser { Issue.record("parser already returned") }
      #expect(!done.requestTick() && done.takeScheduledTick() && !done.takeScheduledTick())
    }

    @Test("surfaces creation/config failures and TerminalControllerHolder failure propagation")
    @MainActor
    func creationFailures() {
      do {
        let config = try unsafe GhosttyRuntime.makeConfig(text: "no-such-setting = 1\n")
        unsafe ghostty_config_free(config)
        Issue.record("libghostty accepted an unknown setting")
      } catch {
        guard case .invalidConfiguration(let messages) = error else {
          Issue.record("wrong failure: \(error)")
          return
        }
        #expect(messages.contains { $0.contains("no-such-setting") })
      }

      #expect(throws: GhosttyError.appCreationFailed) {
        _ = unsafe try GhosttyRuntime(appearance: .system()) { _, _ in nil }
      }
      let connection = EchoTerminalConnection()
      #expect(throws: GhosttyError.surfaceCreationFailed) {
        _ = unsafe try TerminalSurfaceController(connection: connection, runtime: nil) { _, _ in nil }
      }
      #expect(connection.state == .idle)

      let holder = TerminalControllerHolder()
      holder.load(EchoTerminalConnection()) { _ throws(GhosttyError) in throw .surfaceCreationFailed }
      guard case .failure(.surfaceCreationFailed) = holder.result else {
        Issue.record("expected surfaceCreationFailed, got \(String(describing: holder.result))")
        return
      }
    }
  }
#endif
