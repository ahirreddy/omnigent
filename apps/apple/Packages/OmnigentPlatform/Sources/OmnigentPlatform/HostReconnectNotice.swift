public import SwiftUI

/// A terminal or browser pane keeps its last frame visible during a short reconnect.
public struct HostReconnectNotice: View {
  /// How long a reconnect keeps a previously attached screen unobstructed.
  public static let gracePeriod = Duration.seconds(3)

  let wasAttached: Bool
  let retry: @MainActor () -> Void
  @State private var graceElapsed = false

  /// Retries the existing connection immediately while its automatic reconnect is pending.
  public init(wasAttached: Bool, retry: @escaping @MainActor () -> Void) {
    self.wasAttached = wasAttached
    self.retry = retry
  }

  /// The connection notice and the control to redial the current pane.
  public var body: some View {
    VStack {
      if !wasAttached || graceElapsed {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Reconnecting to the host…")
          Button("Retry", action: retry).buttonStyle(.bordered)
        }
        .font(.callout)
        .padding(8)
        .background(.regularMaterial, in: Capsule())
        .accessibilityElement(children: .contain)
      }
    }
    .task {
      guard wasAttached else { return }
      do {
        try await Task.sleep(for: Self.gracePeriod)
        graceElapsed = true
      } catch { return }
    }
  }
}
