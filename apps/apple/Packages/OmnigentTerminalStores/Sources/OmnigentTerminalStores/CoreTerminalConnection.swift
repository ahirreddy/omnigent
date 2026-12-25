public import Observation
public import OmnigentCoreFFI
public import OmnigentStores
public import OmnigentTerminalUI

/// A ``TerminalConnection`` backed by the core's terminal attach driver.
@Observable
public final class CoreTerminalConnection: TerminalConnection {
  /// Renderer input stream, in order.
  public let output: AsyncStream<TerminalOutput>
  /// Connection state stream, starting with the current state.
  public let states: AsyncStream<TerminalConnectionState>
  /// The current connection state.
  public private(set) var state: TerminalConnectionState = .idle
  /// Input bytes dropped while detached or read-only.
  public private(set) var droppedInputBytes: UInt64 = 0
  /// Unusable frames and resize failures, newest last.
  public private(set) var notices: [String] = []
  /// Timestamp of the most recent input sent to this shell.
  @ObservationIgnored public private(set) var lastInput: ContinuousClock.Instant?
  /// The session identifier.
  public var sessionID: String { attach.sessionID }
  /// The terminal identifier.
  public var terminalID: String { attach.terminalID }

  @ObservationIgnored private let attach: TerminalAttach
  @ObservationIgnored private let outputContinuation: AsyncStream<TerminalOutput>.Continuation
  @ObservationIgnored private let stateContinuation:
    AsyncStream<TerminalConnectionState>.Continuation
  @ObservationIgnored private var pump: Task<Void, Never>?

  /// Creates a connection consuming `attach`.
  public init(attach: TerminalAttach) {
    self.attach = attach
    (output, outputContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    (states, stateContinuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    stateContinuation.yield(.idle)
    let events = attach.events
    pump = Task { [weak self] in
      for await event in events {
        guard let self else { return }
        self.handle(event)
      }
    }
  }

  isolated deinit {
    pump?.cancel()
    outputContinuation.finish()
    stateContinuation.finish()
  }

  /// Sends encoded input bytes as one binary frame.
  public func send(_ bytes: [UInt8]) {
    if !bytes.isEmpty { lastInput = .now }
    attach.send(bytes)
  }

  /// Reports the renderer's grid size to the server.
  public func resize(_ size: TerminalGridSize) {
    do {
      try attach.resize(
        columns: UInt16(clamping: size.columns), rows: UInt16(clamping: size.rows))
    } catch { note("Could not resize the terminal to \(size): \(error.message)") }
  }

  /// Starts attaching to the terminal.
  public func start() { attach.start() }
  /// Detaches from the terminal.
  public func stop() { attach.stop() }
  /// Notifies the attach driver that the app or window became visible.
  public func foreground() { attach.foreground() }
  /// Clears accumulated ``notices``.
  public func dismissNotices() { notices = [] }

  private func handle(_ event: TerminalAttachEvent) {
    switch event {
    case .state(let core):
      let mapped = Self.state(core)
      guard mapped != state else { return }
      state = mapped
      stateContinuation.yield(mapped)
    case .output(let bytes): outputContinuation.yield(.bytes(bytes))
    case .resetScreen: outputContinuation.yield(.resetScreen)
    case .clipboardWrite(let text): outputContinuation.yield(.clipboardWrite(text))
    case .inputDropped(let byteCount, _): droppedInputBytes += byteCount
    case .notice(let message): note(message)
    }
  }

  private func note(_ message: String) {
    notices.append(message)
    if notices.count > 50 { notices.removeFirst(notices.count - 50) }
  }

  /// Maps a core attach state into the view's connection state.
  nonisolated public static func state(_ state: TerminalAttachState) -> TerminalConnectionState {
    switch state {
    case .idle: .idle
    case .connecting: .connecting
    case .attached(let readOnly): .attached(readOnly: readOnly)
    case .reconnecting(let reason, let failures, let delayMs):
      .reconnecting(
        failures: Int(failures), retryInMilliseconds: Int(clamping: delayMs),
        reason: reason.message)
    case .closed(.terminalEnded(let reason)): .closed(.terminalEnded(reason: reason))
    case .closed(.detached(let reason)): .closed(.detached(reason: reason))
    case .closed(.serverClosed(let code, let reason)):
      .closed(.serverClosed(code: Int(code), reason: reason))
    case .stopped: .closed(.stopped)
    case .failed(.reconnectBudgetExhausted, _, false):
      .failed(
        TerminalFailure(
          message:
            "Can’t reconnect to this terminal. Check the connection to the session’s host and try again."
        ))
    case .failed(.accessDenied(_, false), let message, let requiresSignIn):
      .failed(
        TerminalFailure(message: message, requiresSignIn: requiresSignIn, readOnlyMayWork: true))
    case .failed(_, let message, let requiresSignIn):
      .failed(
        TerminalFailure(message: message, requiresSignIn: requiresSignIn, readOnlyMayWork: false))
    }
  }
}
