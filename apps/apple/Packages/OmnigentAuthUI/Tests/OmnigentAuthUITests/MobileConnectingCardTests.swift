#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentAuthUI

  @MainActor
  @Suite("UIKit connection progress", .serialized)
  struct MobileConnectingCardTests {
    @Observable final class Connection {
      var phase = SignInPhase.discovering(serverUrl: "https://first.example.com/private")
      var compact = true
      var cancellations: [String] = []
    }

    private struct Flow: View {
      let connection: Connection

      var body: some View {
        var actions = AuthActions.inert
        let request = connection.compact ? "first" : "second"
        actions.cancel = { connection.cancellations.append(request) }
        return AuthFlowView(
          state: AuthViewState(phase: connection.phase), actions: actions, validator: .preview
        )
        .environment(\.horizontalSizeClass, connection.compact ? .compact : .regular)
        .environment(\.layoutDirection, connection.compact ? .leftToRight : .rightToLeft)
      }
    }

    @Test(
      "Connecting and confirming retain the same native controls and Cancel follows the active request"
    )
    func progressAndCancel() async throws {
      let connection = Connection()
      let window = try InProcessWindow(Flow(connection: connection), width: 500, height: 600)
      defer { window.close() }
      await window.settle()
      let card = try #require(window.views(MobileConnectingCard.Card.self).first)
      let button = try #require(
        window.views(UIButton.self).first {
          $0.accessibilityIdentifier == "auth.cancel"
        })
      let progress = try #require(window.views(UIActivityIndicatorView.self).first)
      #expect(progress.isAnimating && progress.accessibilityLabel == "Connecting…")
      #expect(window.views(UILabel.self).contains { $0.text == "first.example.com" })
      #expect(abs(button.frame.width - card.bounds.width) < 1)
      connection.compact = false
      connection.phase = .connecting(baseUrl: "https://second.example.com/private")
      await window.settle()
      #expect(window.views(MobileConnectingCard.Card.self).first === card)
      #expect(window.views(UIActivityIndicatorView.self).first === progress)
      #expect(progress.accessibilityLabel == "Confirming your account…")
      #expect(window.views(UILabel.self).contains { $0.text == "second.example.com" })
      #expect(button.frame.width < card.bounds.width)
      #expect(abs(button.convert(button.bounds, to: card).minX) < 1)
      button.sendActions(for: .primaryActionTriggered)
      #expect(connection.cancellations == ["second"])
    }
  }
#endif
