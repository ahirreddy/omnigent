import OmnigentPlatform
import SwiftUI

/// Connection status over the surface: a spinner while connecting, a banner while
/// reconnecting, and a dead-end card with the reason (and Retry where it can help) after a
/// close or failure. The surface stays visible underneath so the last screen remains readable.
struct TerminalStatusOverlay: View {
  let state: TerminalConnectionState
  var wasAttached = false
  let retry: () -> Void

  var body: some View {
    #if os(macOS)
      MacTerminalStatusOverlay(state: state, wasAttached: wasAttached, retry: retry)
    #else
      switch state {
      case .idle, .attached:
        EmptyView()
      case .connecting:
        // Its own text under the spinner: SwiftUI can leave a ProgressView's label out.
        VStack(spacing: 8) {
          ProgressView()
          Text("Connecting…")
        }
        .accessibilityElement(children: .combine)
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
      case .reconnecting:
        HostReconnectNotice(wasAttached: wasAttached, retry: retry)
          .padding(.bottom, 12)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
      case .closed, .failed:
        if let card = TerminalStatusCard(state) {
          self.card(
            title: card.title, detail: card.detail, systemImage: card.symbol,
            canRetry: card.canRetry)
        }
      }
    #endif
  }

  /// The server reached the host, which had no process to attach to.
  static func shellIsGone(_ message: String) -> Bool {
    message.contains("runner attach factory failed")
  }

  #if !os(macOS)
    private func card(title: String, detail: String, systemImage: String, canRetry: Bool)
      -> some View
    {
      VStack(spacing: 10) {
        Image(systemName: systemImage)
          .font(.title2)
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        Text(title).font(.headline)
        Text(detail)
          .font(.callout)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
        if canRetry {
          Button("Reattach", action: retry)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("terminal-reattach")
        }
      }
      .padding(20)
      .frame(maxWidth: 360)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("terminal-status-card")
    }
  #endif
}

#if os(macOS)
  private struct MacTerminalStatusOverlay: NSViewRepresentable {
    let state: TerminalConnectionState
    let wasAttached: Bool
    let retry: () -> Void

    func makeNSView(context: Context) -> MacTerminalStatusView {
      MacTerminalStatusView(frame: .zero)
    }

    func updateNSView(_ view: MacTerminalStatusView, context: Context) {
      view.isRetryEnabled = context.environment.isEnabled
      view.show(state, wasAttached: wasAttached, retry: retry)
    }
  }
#endif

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
    case .failed(let failure) where TerminalStatusOverlay.shellIsGone(failure.message):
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
