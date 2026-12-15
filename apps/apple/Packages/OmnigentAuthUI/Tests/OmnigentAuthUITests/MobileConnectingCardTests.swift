#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentAuthUI

  @MainActor
  @Suite("UIKit connection progress", .serialized)
  struct MobileConnectingCardTests {
    final class Connection {
      var phase = SignInPhase.discovering(serverUrl: "https://first.example.com/private")
      var compact = true
      var cancellations: [String] = []
    }

    private func update(_ view: AuthView, connection: Connection) {
      var actions = AuthActions.inert
      let request = connection.compact ? "first" : "second"
      actions.cancel = { connection.cancellations.append(request) }
      view.options.width = connection.compact ? .compact : .regular
      view.options.direction = connection.compact ? .leftToRight : .rightToLeft
      AuthFlowView(
        state: AuthViewState(phase: connection.phase), actions: actions, validator: .preview
      )
      .update(view)
    }

    @Test(
      "Connecting and confirming retain the same native controls and Cancel follows the active request"
    )
    func progressAndCancel() async throws {
      let connection = Connection()
      let view = AuthView()
      update(view, connection: connection)
      let window = try InProcessWindow(view: view, width: 500, height: 600)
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
      update(view, connection: connection)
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
