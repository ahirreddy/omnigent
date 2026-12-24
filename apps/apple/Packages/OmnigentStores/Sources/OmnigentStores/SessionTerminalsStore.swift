import Foundation
public import Observation
public import OmnigentCoreFFI

/// One session's terminals.
@Observable
public final class SessionTerminalsStore {
  /// The session.
  public let sessionID: String
  /// Every terminal with its badge, oldest first.
  public private(set) var rows: [TerminalRow] = []
  /// What the session's Terminal view can show. `notTerminalFirst` until the core reports it.
  public private(set) var harness: HarnessTerminal = .notTerminalFirst
  /// The last failure of a call made here.
  public private(set) var lastError: CoreError?
  /// A create or delete is in flight.
  public private(set) var isBusy = false
  /// The terminal names the session's agent declares, in order.
  public private(set) var declaredTerminalNames: [String] = []
  /// ``loadDeclaredTerminalNames()`` finished and the server reported the names.
  public private(set) var knowsDeclaredTerminalNames = false

  private let core: ClientCore

  init(sessionID: String, core: ClientCore) {
    self.sessionID = sessionID
    self.core = core
  }

  /// The user's shells: every terminal except the agent's own.
  public var userShells: [TerminalRow] { rows.filter { !$0.terminal.isAgentTerminal } }

  /// The newest of ``userShells`` the runner does not report exited, ahead of older leftovers.
  public var newestLiveShell: TerminalRow? { userShells.last { $0.status != .exited } }

  /// Re-reads the terminals; the result arrives through the core's events.
  public func refresh() { core.refreshTerminals(sessionId: sessionID) }

  /// Reads every terminal now, an authoritative list (the events may still be refilling it).
  public func list() async -> Result<[TerminalResource], CoreError> {
    let result = await coreResult { try await core.listTerminals(sessionId: sessionID) }
    lastError = if case .failure(let failure) = result { failure } else { nil }
    return result
  }

  /// Reads ``declaredTerminalNames`` from the session's agent.
  public func loadDeclaredTerminalNames() async {
    do {
      let names = try await core.declaredTerminalNames(sessionId: sessionID)
      declaredTerminalNames = names ?? []
      knowsDeclaredTerminalNames = names != nil
    } catch {
      lastError = coreError(error)
    }
  }

  /// Launches a terminal (for example a host shell such as `zsh`).
  @discardableResult
  public func create(_ name: String) async -> TerminalResource? {
    await performSaving(on: self, busy: \.isBusy, error: \.lastError) {
      try await core.createTerminal(sessionId: sessionID, terminalName: name)
    }
  }

  /// Reads current jobs before closing. Older runners and failed reads require confirmation.
  public func shellActivity(_ terminalID: String) async -> ShellActivity {
    (try? await core.terminalShellActivity(sessionId: sessionID, terminalId: terminalID))
      ?? .unknown
  }

  /// Closes a terminal.
  public func delete(_ terminalID: String) async {
    await performSaving(on: self, busy: \.isBusy, error: \.lastError) {
      _ = try await core.deleteTerminal(sessionId: sessionID, terminalId: terminalID)
    }
  }

  /// An attach to `terminalID`, idle until started.
  public func attach(terminalID: String, permissionLevel: Int64?, hostID: String?)
    -> TerminalAttach
  {
    TerminalAttach(
      core: core, sessionID: sessionID, terminalID: terminalID,
      permissionLevel: permissionLevel, hostID: hostID)
  }

  /// Clears ``lastError`` after the user has seen it.
  public func dismissError() { lastError = nil }

  func apply(terminals: [TerminalRow], harness: HarnessTerminal) {
    rows = terminals
    self.harness = harness
  }
}

/// One event from a terminal attach, in order.
public enum TerminalAttachEvent: Equatable, Sendable {
  case state(TerminalAttachState)
  case output([UInt8])
  case resetScreen
  case clipboardWrite(String)
  case inputDropped(byteCount: UInt64, reason: TerminalInputDropReason)
  case notice(String)
}

nonisolated final class TerminalAttachRelay: TerminalAttachListener, Sendable {
  let events: AsyncStream<TerminalAttachEvent>
  private let continuation: AsyncStream<TerminalAttachEvent>.Continuation

  init() { (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded) }

  func onState(state: TerminalAttachState) { continuation.yield(.state(state)) }
  func onOutput(bytes: Data) { continuation.yield(.output(Array(bytes))) }
  func onResetScreen() { continuation.yield(.resetScreen) }
  func onClipboardWrite(text: String) { continuation.yield(.clipboardWrite(text)) }
  func onInputDropped(byteCount: UInt64, reason: TerminalInputDropReason) {
    continuation.yield(.inputDropped(byteCount: byteCount, reason: reason))
  }
  func onNotice(message: String) { continuation.yield(.notice(message)) }

  func finish() { continuation.finish() }
}

/// One terminal attach driven by the core's `TerminalAttach` machine.
public final class TerminalAttach {
  /// The session.
  public let sessionID: String
  /// The terminal.
  public let terminalID: String
  /// Every event, in order. Exactly one consumer.
  public let events: AsyncStream<TerminalAttachEvent>

  private let driver: TerminalAttachDriver
  private let relay: TerminalAttachRelay

  init(
    core: ClientCore, sessionID: String, terminalID: String, permissionLevel: Int64?,
    hostID: String?
  ) {
    let relay = TerminalAttachRelay()
    self.relay = relay
    self.sessionID = sessionID
    self.terminalID = terminalID
    events = relay.events
    driver = core.terminalAttach(
      sessionId: sessionID, terminalId: terminalID, permissionLevel: permissionLevel,
      hostId: hostID, listener: relay)
  }

  isolated deinit {
    driver.stop()
    relay.finish()
  }

  /// Attaches (or reattaches after a close or failure).
  public func start() { driver.start() }

  /// Detaches.
  public func stop() { driver.stop() }

  /// The app or window became visible: a pending reconnect runs now.
  public func foreground() { driver.foreground() }

  /// Sends encoded input bytes as one binary frame.
  public func send(_ bytes: [UInt8]) { driver.sendInput(bytes: Data(bytes)) }

  /// Reports the renderer's grid size.
  public func resize(columns: UInt16, rows: UInt16) throws(CoreError) {
    do { try driver.resize(cols: columns, rows: rows) } catch { throw coreError(error) }
  }
}
