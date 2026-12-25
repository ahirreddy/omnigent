public import Observation
import OmnigentCoreFFI
public import OmnigentStores
public import OmnigentTerminalUI

/// Keeps one ``TerminalSurfaceController`` per terminal alive for a session.
@Observable
public final class TerminalStore {
  /// The session's terminal list and harness state.
  public let terminals: SessionTerminalsStore
  /// Active surface controllers keyed by terminal ID.
  public private(set) var controllers: [String: TerminalSurfaceController] = [:]
  /// The most recent surface creation failure.
  public internal(set) var lastError: GhosttyError?
  @ObservationIgnored private let makeController:
    (CoreTerminalConnection) throws(GhosttyError) -> TerminalSurfaceController

  /// Creates a store backed by `terminals` and an optional libghostty runtime.
  public convenience init(terminals: SessionTerminalsStore, runtime: GhosttyRuntime? = nil) {
    self.init(terminals: terminals) { connection throws(GhosttyError) in
      try TerminalSurfaceController(
        connection: connection, runtime: runtime,
        adaptCodexColors: connection.terminalID == "terminal_codex_main")
    }
  }

  init(
    terminals: SessionTerminalsStore,
    makeController:
      @escaping (CoreTerminalConnection) throws(GhosttyError) -> TerminalSurfaceController
  ) {
    self.terminals = terminals
    self.makeController = makeController
  }

  /// The session identifier.
  public var sessionID: String { terminals.sessionID }

  /// Returns or creates the surface controller for `terminalID`.
  public func controller(for terminalID: String, permissionLevel: Int64?, hostID: String?)
    -> TerminalSurfaceController?
  {
    if let existing = controllers[terminalID] { return existing }
    let connection = CoreTerminalConnection(
      attach: terminals.attach(
        terminalID: terminalID, permissionLevel: permissionLevel, hostID: hostID))
    do {
      let controller = try makeController(connection)
      controllers[terminalID] = controller
      lastError = nil
      return controller
    } catch {
      lastError = error
      return nil
    }
  }

  /// Returns the surface controller for the session's harness TUI when ready.
  public func harnessController(permissionLevel: Int64?, hostID: String?)
    -> TerminalSurfaceController?
  {
    guard case .ready(let terminal) = terminals.harness else { return nil }
    return controller(for: terminal.id, permissionLevel: permissionLevel, hostID: hostID)
  }

  /// Detaches `terminalID` and releases its surface controller.
  public func close(_ terminalID: String) {
    controllers.removeValue(forKey: terminalID)?.connection?.stop()
  }

  /// Resumes pending reconnects when the app or window becomes visible.
  public func foreground() {
    for controller in controllers.values { controller.connection?.foreground() }
  }
}
