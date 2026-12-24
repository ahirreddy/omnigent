import Foundation

/// A terminal grid size in character cells.
public struct TerminalGridSize: Hashable, Sendable, CustomStringConvertible {
  /// Columns.
  public let columns: Int
  /// Rows.
  public let rows: Int

  /// A grid size. Both dimensions must be at least 1.
  public init?(columns: Int, rows: Int) {
    guard columns > 0, rows > 0 else { return nil }
    self.columns = columns
    self.rows = rows
  }

  /// A readable description.
  public var description: String { "\(columns)x\(rows)" }
}

/// Why an attach closed without an error. Mirrors the core's `ClosedReason`.
public enum TerminalCloseReason: Hashable, Sendable {
  /// The terminal's process exited or the terminal was deleted (close code 4404).
  case terminalEnded(reason: String)
  /// This attach was detached; the terminal still runs (4405).
  case detached(reason: String)
  /// The server closed the attach on purpose with another code.
  case serverClosed(code: Int, reason: String)
  /// The user detached.
  case stopped
}

/// A failure that stops the attach until it is started again. Mirrors the core's
/// `AttachFailure` with its user-facing message.
public struct TerminalFailure: Hashable, Sendable, Error, CustomStringConvertible {
  /// What went wrong, for the user.
  public let message: String
  /// The user must sign in again.
  public let requiresSignIn: Bool
  /// An interactive attach was denied; a read-only attach may still work.
  public let readOnlyMayWork: Bool

  /// A failure.
  public init(message: String, requiresSignIn: Bool = false, readOnlyMayWork: Bool = false) {
    self.message = message
    self.requiresSignIn = requiresSignIn
    self.readOnlyMayWork = readOnlyMayWork
  }

  /// A readable description.
  public var description: String { message }
}

/// The attach state the terminal view shows. Mirrors the core's `AttachState`.
public enum TerminalConnectionState: Hashable, Sendable {
  /// Not started.
  case idle
  /// The first attempt is in flight.
  case connecting
  /// Streaming.
  case attached(readOnly: Bool)
  /// The connection dropped; another attempt is pending or in flight.
  case reconnecting(failures: Int, retryInMilliseconds: Int, reason: String)
  /// The attach ended without an error.
  case closed(TerminalCloseReason)
  /// The attach failed.
  case failed(TerminalFailure)

  /// Whether keystrokes reach the terminal in this state.
  public var acceptsInput: Bool {
    if case .attached(let readOnly) = self { return !readOnly }
    return false
  }
}

/// One item for the renderer, in order.
public enum TerminalOutput: Hashable, Sendable {
  /// Pane output bytes, exactly as received.
  case bytes([UInt8])
  /// A reattach is starting: clear the screen and scrollback before the next bytes, which are
  /// the server's seed of the current screen.
  case resetScreen
  /// The remote program copied text (tmux copy mode). Offer it to the local clipboard; never
  /// write it without the user's consent.
  case clipboardWrite(String)

  static let deliveryLimit = 512 * 1024

  /// Give input and display callbacks a turn during large replays. Keep one consumer
  /// for the entire stream so later output and resets cannot overtake a split frame.
  @MainActor static func deliver(
    _ output: AsyncStream<Self>, pause: () async -> Void, render: (Self) -> Void
  ) async {
    var remaining = deliveryLimit
    for await item in output {
      guard !Task.isCancelled else { return }
      guard case .bytes(let bytes) = item else {
        render(item)
        continue
      }
      var unread = bytes[...]
      repeat {
        let count = min(deliveryLimit, unread.count)
        if count > remaining {
          await pause()
          guard !Task.isCancelled else { return }
          remaining = deliveryLimit
        }
        render(count == bytes.count ? item : .bytes(Array(unread.prefix(count))))
        remaining -= count
        unread = unread.dropFirst(count)
      } while !unread.isEmpty
    }
  }
}

/// The I/O surface of one attached terminal: either a session shell or the session's harness TUI.
///
/// The app implements this with the core's `TerminalAttach` state machine driving the URLSession
/// WebSocket transport. Previews and tests use ``EchoTerminalConnection`` and
/// ``ReplayTerminalConnection``.
///
/// Contract:
/// - ``output`` and ``states`` are each iterated by exactly one consumer, the
///   ``TerminalSurfaceController`` that renders this connection, for the connection's lifetime.
///   A connection is attached to at most one controller.
/// - ``send(_:)`` takes bytes already encoded by the renderer (keys, IME commits, paste, mouse
///   reports). The connection forwards them as one binary frame each, or reports them dropped
///   through its state (never buffering them for a later attach).
/// - ``resize(_:)`` reports the renderer's grid. The connection sends it when it changes and
///   again on every new attach, before any input.
/// - ``start()`` attaches (or reattaches after a close or failure); ``stop()`` detaches.
///   ``foreground()`` is called when the app or window becomes visible, so a pending
///   reconnect can run at once.
@MainActor
public protocol TerminalConnection: AnyObject {
  /// Renderer input, in order.
  var output: AsyncStream<TerminalOutput> { get }
  /// State changes, starting with the current state.
  var states: AsyncStream<TerminalConnectionState> { get }
  /// The current state.
  var state: TerminalConnectionState { get }
  /// Sends encoded input bytes.
  func send(_ bytes: [UInt8])
  /// Reports the renderer's grid size.
  func resize(_ size: TerminalGridSize)
  /// Attaches.
  func start()
  /// Detaches.
  func stop()
  /// The app or window became visible.
  func foreground()
}

// MARK: - EchoTerminalConnection

/// A fake remote shell for previews, the gallery and tests.
///
/// It behaves like a tiny line-editing shell on the far side of a socket: it echoes printable
/// input, handles backspace, Ctrl-C and Enter, and answers a few commands (`echo`, `clear`,
/// `colors`, `tui`, `help`). Escape sequences (arrows, function keys, mouse reports) are recorded
/// but not echoed, as a real shell's line editor would consume them.
public final class EchoTerminalConnection: TerminalConnection {
  /// Renderer input, in order.
  public let output: AsyncStream<TerminalOutput>
  /// State changes, starting with the current state.
  public let states: AsyncStream<TerminalConnectionState>
  /// The current state.
  public private(set) var state: TerminalConnectionState = .idle

  /// Every byte sent by the renderer, in order.
  public private(set) var received: [UInt8] = []
  /// Every grid size reported by the renderer, in order.
  public private(set) var sizes: [TerminalGridSize] = []
  /// The prompt printed after each command.
  public let prompt: String

  private let outputContinuation: AsyncStream<TerminalOutput>.Continuation
  private let stateContinuation: AsyncStream<TerminalConnectionState>.Continuation
  private let readOnly: Bool
  private let banner: String
  private var line: [UInt8] = []
  private var escape: EscapeState = .none

  private enum EscapeState {
    case none
    case escape
    case csi
    case ss3
  }

  /// An echo shell. `readOnly` makes it behave like a viewer attach: input is dropped.
  public init(
    prompt: String = "omnigent:~$ ",
    banner: String = "Omnigent echo shell. Type help for commands.",
    readOnly: Bool = false
  ) {
    self.prompt = prompt
    self.banner = banner
    self.readOnly = readOnly
    (output, outputContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    (states, stateContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    stateContinuation.yield(.idle)
  }

  /// Attaches.
  public func start() {
    switch state {
    case .connecting, .attached, .reconnecting: return
    case .idle, .closed, .failed: break
    }
    set(.connecting)
    set(.attached(readOnly: readOnly))
    write("\u{1b}[1;36m\(banner)\u{1b}[0m\r\n\(prompt)")
  }

  /// Detaches.
  public func stop() {
    set(.closed(.stopped))
  }

  /// The app or window became visible.
  public func foreground() {}

  /// Records the renderer's grid size.
  public func resize(_ size: TerminalGridSize) {
    if sizes.last != size { sizes.append(size) }
  }

  /// Receives encoded input bytes.
  public func send(_ bytes: [UInt8]) {
    received += bytes
    guard state.acceptsInput else { return }
    for byte in bytes { feed(byte) }
  }

  /// Ends the fake session as if the remote program exited.
  public func simulateExit() {
    write("\r\n\u{1b}[2m[process exited]\u{1b}[0m\r\n")
    set(.closed(.terminalEnded(reason: "terminal session ended")))
  }

  /// Simulates a dropped connection that is being retried.
  public func simulateDrop() {
    set(.reconnecting(failures: 1, retryInMilliseconds: 500, reason: "connection lost"))
  }

  /// Simulates a failed attach.
  public func simulateFailure(_ failure: TerminalFailure) {
    set(.failed(failure))
  }

  /// Writes raw bytes to the renderer, as remote output.
  public func emit(_ bytes: [UInt8]) {
    outputContinuation.yield(.bytes(bytes))
  }

  private func set(_ newState: TerminalConnectionState) {
    guard state != newState else { return }
    state = newState
    stateContinuation.yield(newState)
  }

  private func write(_ text: String) {
    emit(Array(text.utf8))
  }

  private func feed(_ byte: UInt8) {
    if consumeEscape(byte) { return }
    switch byte {
    case 0x1B:
      escape = .escape
    case 0x0D:
      let command = lossyUTF8(line)
      line.removeAll()
      write("\r\n")
      run(command)
      write(prompt)
    case 0x7F, 0x08:
      guard !line.isEmpty else { return }
      line.removeLast()
      write("\u{8} \u{8}")
    case 0x03:
      line.removeAll()
      write("^C\r\n\(prompt)")
    case 0x15:
      write(String(repeating: "\u{8} \u{8}", count: line.count))
      line.removeAll()
    case 0x20...0x7E, 0x80...0xFF:
      line.append(byte)
      emit([byte])
    default:
      break
    }
  }

  /// Swallows the rest of an escape sequence, as a line editor consumes arrows and mouse
  /// reports. Returns whether `byte` belonged to one.
  private func consumeEscape(_ byte: UInt8) -> Bool {
    switch escape {
    case .none:
      return false
    case .escape:
      escape = byte == UInt8(ascii: "[") ? .csi : (byte == UInt8(ascii: "O") ? .ss3 : .none)
    case .csi:
      // A CSI sequence ends with a final byte in 0x40...0x7E.
      if (0x40...0x7E).contains(byte) { escape = .none }
    case .ss3:
      escape = .none
    }
    return true
  }

  private func run(_ command: String) {
    let trimmed = command.trimmingCharacters(in: .whitespaces)
    switch trimmed {
    case "":
      return
    case "help":
      write("commands: echo <text>, clear, colors, tui, help\r\n")
    case "clear":
      write("\u{1b}[H\u{1b}[2J")
    case "colors":
      write(TerminalDemoContent.colorSwatches)
    case "tui":
      write(TerminalDemoContent.harnessTUI(columns: sizes.last?.columns ?? 80))
    default:
      if trimmed.hasPrefix("echo ") {
        write(String(trimmed.dropFirst(5)) + "\r\n")
      } else {
        write("echo: \(trimmed)\r\n")
      }
    }
  }
}

// MARK: - ReplayTerminalConnection

/// Plays back a recorded attach (the `client-core/fixtures/terminal/*.jsonl` format) as if the
/// server were sending it. Input is recorded and otherwise ignored.
public final class ReplayTerminalConnection: TerminalConnection {
  /// Why a recording could not be read.
  public enum RecordingError: Error, Equatable, CustomStringConvertible {
    /// The bundled recording is missing from the package resources.
    case missingResource(String)
    /// A line is not a recorded frame.
    case malformedLine(number: Int, detail: String)

    /// A readable description.
    public var description: String {
      switch self {
      case .missingResource(let name): "The recording \(name) is missing from the bundle."
      case .malformedLine(let number, let detail): "Recording line \(number): \(detail)"
      }
    }
  }

  /// Renderer input, in order.
  public let output: AsyncStream<TerminalOutput>
  /// State changes, starting with the current state.
  public let states: AsyncStream<TerminalConnectionState>
  /// The current state.
  public private(set) var state: TerminalConnectionState = .idle
  /// Every byte the renderer sent.
  public private(set) var received: [UInt8] = []
  /// Every grid size the renderer reported.
  public private(set) var sizes: [TerminalGridSize] = []

  private let frames: [TerminalOutput]
  private let outputContinuation: AsyncStream<TerminalOutput>.Continuation
  private let stateContinuation: AsyncStream<TerminalConnectionState>.Continuation

  /// A replay of the server → client frames in `jsonl`.
  ///
  /// - Throws: ``RecordingError/malformedLine(number:detail:)``.
  public init(jsonl: String) throws {
    var frames: [TerminalOutput] = []
    for (index, line) in jsonl.split(separator: "\n").enumerated() {
      let data = Data(line.utf8)
      let decoded: Recorded
      do {
        decoded = try JSONDecoder().decode(Recorded.self, from: data)
      } catch {
        throw RecordingError.malformedLine(number: index + 1, detail: "\(error)")
      }
      guard decoded.direction == "recv" else { continue }
      switch decoded.kind {
      case "binary":
        guard let base64 = decoded.base64, let bytes = Data(base64Encoded: base64) else {
          throw RecordingError.malformedLine(number: index + 1, detail: "bad base64 payload")
        }
        frames.append(.bytes(Array(bytes)))
      case "text":
        continue
      default:
        throw RecordingError.malformedLine(
          number: index + 1, detail: "unknown kind \(decoded.kind ?? "nil")")
      }
    }
    self.frames = frames
    (output, outputContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    (states, stateContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    stateContinuation.yield(.idle)
  }

  /// The recorded embedded Omnigent REPL TUI (`recorded-attach-repl-tui.jsonl`).
  ///
  /// - Throws: ``RecordingError``.
  public static func recordedReplTUI() throws -> ReplayTerminalConnection {
    try recordedReplTUI(resources: .module)
  }

  static func recordedReplTUI(resources: Bundle) throws -> ReplayTerminalConnection {
    guard let url = resources.url(forResource: "repl-tui", withExtension: "jsonl") else {
      throw RecordingError.missingResource("repl-tui.jsonl")
    }
    return try ReplayTerminalConnection(jsonl: try String(contentsOf: url, encoding: .utf8))
  }

  /// Attaches.
  public func start() {
    guard state == .idle else { return }
    state = .attached(readOnly: true)
    stateContinuation.yield(state)
    for frame in frames { outputContinuation.yield(frame) }
  }

  /// Detaches.
  public func stop() {
    state = .closed(.stopped)
    stateContinuation.yield(state)
  }

  /// The app or window became visible.
  public func foreground() {}

  /// Receives encoded input bytes.
  public func send(_ bytes: [UInt8]) {
    received += bytes
  }

  /// Records the renderer's grid size.
  public func resize(_ size: TerminalGridSize) {
    if sizes.last != size { sizes.append(size) }
  }

  private struct Recorded: Decodable {
    let direction: String
    let kind: String?
    let base64: String?
  }
}

// MARK: - TerminalDemoContent

/// Synthesized terminal byte streams for previews, the gallery and tests. Each exercises the
/// features harness TUIs (Claude Code, Codex, Pi) rely on. None of it is a recording; recorded
/// streams come from ``ReplayTerminalConnection``.
public enum TerminalDemoContent {
  private static let esc = "\u{1b}"

  /// The 16 ANSI colors, the 256-color cube and a truecolor ramp.
  public static var colorSwatches: String {
    var text = ""
    for row in 0..<2 {
      for index in 0..<8 {
        text += "\(esc)[48;5;\(row * 8 + index)m   "
      }
      text += "\(esc)[0m\r\n"
    }
    for block in 0..<6 {
      for index in 0..<36 {
        text += "\(esc)[48;5;\(16 + block * 36 + index)m "
      }
      text += "\(esc)[0m\r\n"
    }
    for step in 0..<72 {
      let red = 255 - step * 255 / 71
      let blue = step * 255 / 71
      text += "\(esc)[48;2;\(red);96;\(blue)m "
    }
    text += "\(esc)[0m\r\n"
    text += "\(esc)[1mbold\(esc)[0m \(esc)[3mitalic\(esc)[0m \(esc)[4munderline\(esc)[0m "
    text += "\(esc)[4:3mcurly\(esc)[0m \(esc)[9mstrike\(esc)[0m \(esc)[7minverse\(esc)[0m\r\n"
    return text
  }

  /// A full-screen harness-style TUI: alternate screen, mouse reporting (SGR), bracketed paste,
  /// the kitty keyboard protocol, truecolor, box drawing and an absolutely positioned prompt.
  /// The caller's renderer must leave the alternate screen to return to the shell; this demo
  /// leaves it on the next `q` the echo shell receives as a regular line.
  public static func harnessTUI(columns: Int = 80, rows: Int = 24) -> String {
    let width = max(40, min(columns, 120))
    let inner = width - 2
    let rows = max(rows, 0)
    func line(_ text: String, visible: Int) -> String {
      "\(esc)[38;2;204;120;92m│\(esc)[0m\(text)\(String(repeating: " ", count: max(0, inner - visible)))"
        + "\(esc)[38;2;204;120;92m│\(esc)[0m\r\n"
    }
    var text = ""
    // Alternate screen, hide cursor, SGR mouse, bracketed paste, kitty keyboard flags 1.
    text += "\(esc)[?1049h\(esc)[?25l\(esc)[?1000h\(esc)[?1006h\(esc)[?2004h\(esc)[>1u"
    text += "\(esc)[H\(esc)[2J"
    let rule = String(repeating: "─", count: inner)
    text += "\(esc)[38;2;204;120;92m╭\(rule)╮\(esc)[0m\r\n"
    let title = " ✻ Harness TUI demo (synthesized fixture)"
    text += line("\(esc)[1;38;2;204;120;92m\(title)\(esc)[0m", visible: title.count)
    let cwd = "   cwd: ~/src/omnigent  model: example-model"
    text += line("\(esc)[2m\(cwd)\(esc)[0m", visible: cwd.count)
    text += "\(esc)[38;2;204;120;92m╰\(rule)╯\(esc)[0m\r\n\r\n"
    text += "\(esc)[38;2;120;180;255m>\(esc)[0m Refactor the attach reconnect policy\r\n\r\n"
    text += "\(esc)[38;2;80;200;120m●\(esc)[0m I'll read the state machine first.\r\n\r\n"
    text += "\(esc)[38;2;80;200;120m●\(esc)[0m \(esc)[1mRead\(esc)[0m(terminal/attach.rs)\r\n"
    text += "  ⎿  Read \(esc)[1m412\(esc)[0m lines\r\n\r\n"
    text += "\(esc)[38;2;80;200;120m●\(esc)[0m \(esc)[1mUpdate\(esc)[0m(terminal/attach.rs)\r\n"
    text += "  ⎿  \(esc)[48;2;64;24;24m\(esc)[38;2;255;160;160m-   max_reconnects: 10,"
    text += "\(esc)[0m\r\n"
    text += "     \(esc)[48;2;20;56;32m\(esc)[38;2;160;255;180m+   max_reconnects: 15,"
    text += "\(esc)[0m\r\n\r\n"
    text += "\(esc)[\(rows - 4);1H"
    text += "\(esc)[38;2;110;110;110m╭\(rule)╮\(esc)[0m\r\n"
    text += "\(esc)[38;2;110;110;110m│\(esc)[0m > \(String(repeating: " ", count: inner - 3))"
    text += "\(esc)[38;2;110;110;110m│\(esc)[0m\r\n"
    text += "\(esc)[38;2;110;110;110m╰\(rule)╯\(esc)[0m\r\n"
    text += "\(esc)[2m  ? for shortcuts · esc to interrupt · mouse and paste enabled\(esc)[0m"
    text += "\(esc)[\(rows - 3);5H\(esc)[?25h"
    return text
  }

  /// Leaves ``harnessTUI(columns:rows:)``'s modes and screen.
  public static var leaveHarnessTUI: String {
    "\(esc)[<u\(esc)[?2004l\(esc)[?1006l\(esc)[?1000l\(esc)[?1049l\(esc)[?25h"
  }
}
