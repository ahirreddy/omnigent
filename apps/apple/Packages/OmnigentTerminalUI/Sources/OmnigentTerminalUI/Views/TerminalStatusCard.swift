/// The failure text and retry choice for a closed terminal on either platform.
struct TerminalStatusCard: Equatable {
  let title: String
  let detail: String
  let symbol: String
  let canRetry: Bool

  init?(_ state: TerminalConnectionState) {
    switch state {
    case .closed(let reason):
      title = Self.closedTitle(reason)
      detail = Self.closedDetail(reason)
      symbol = "terminal"
      canRetry = true
    case .failed(let failure) where Self.shellIsGone(failure.message):
      title = "This terminal isn't running"
      detail =
        "Its shell may have ended when the host restarted. Reattach if it comes back, or "
        + "close this tab and open a new terminal."
      symbol = "terminal"
      canRetry = true
    case .failed(let failure):
      title = failure.requiresSignIn ? "Sign in again" : "Terminal connection failed"
      detail = failure.message
      symbol = "exclamationmark.triangle"
      canRetry = !failure.requiresSignIn
    default: return nil
    }
  }

  /// The host had no shell to attach to.
  static func shellIsGone(_ message: String) -> Bool {
    message.contains("runner attach factory failed")
  }

  private static func closedTitle(_ reason: TerminalCloseReason) -> String {
    switch reason {
    case .terminalEnded: "Terminal ended"
    case .detached: "Terminal detached"
    case .serverClosed: "Connection closed"
    case .stopped: "Disconnected"
    }
  }

  private static func closedDetail(_ reason: TerminalCloseReason) -> String {
    switch reason {
    case .terminalEnded(let reason):
      reason.isEmpty ? "The terminal's program exited." : reason
    case .detached(let reason):
      reason.isEmpty ? "The terminal is still running. Reattach to continue." : reason
    case .serverClosed(let code, let reason):
      reason.isEmpty ? "The server closed the terminal (code \(code))." : "\(reason) (code \(code))"
    case .stopped:
      "You detached from this terminal."
    }
  }
}
