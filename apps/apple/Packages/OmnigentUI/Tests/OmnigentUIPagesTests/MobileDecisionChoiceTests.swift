#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @Suite("Native inline question summary", .serialized)
  @MainActor
  struct MobileDecisionChoiceTests {
    @Observable final class Presentation {
      var width: CGFloat = 720
      var destination = Responses()
      var phase = DecisionPhase.pending
      var enabled = true
      var rightToLeft = false
    }

    final class Responses {
      var answers: [DecisionResponse] = []
      var opened = false
    }

    private struct Question: View {
      let state: Presentation
      let card = DecisionCard(
        id: "focus", carryingSessionId: "session", title: "Request", detail: "Which focus?",
        kind: .choice(answerKey: "focus", options: ["Speed", "Memory", "Size"]))

      var body: some View {
        let destination = state.destination
        DecisionSummaryRow(
          card: card, phase: state.phase, context: "Example agent", canRespond: state.enabled,
          showsActions: true, act: { destination.answers.append($0) },
          open: { destination.opened = true }
        )
        .environment(\.layoutWidth, state.width < 600 ? .compact : .regular)
        .environment(\.layoutDirection, state.rightToLeft ? .rightToLeft : .leftToRight)
        .environment(\.dynamicTypeSize, state.rightToLeft ? .accessibility1 : .large)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: state.width)
      }
    }

    @Test("Wrapping preserves the actions and uses the current response destination")
    func wrapsQuestion() async throws {
      let state = Presentation()
      let original = state.destination
      let screen = try InProcessWindow(Question(state: state), width: state.width, height: 520)
      defer { screen.close() }
      await screen.settle()
      let lead = try screen.element("decision-open-focus")
      let answer = try #require(
        screen.views(UIButton.self).first {
          $0.accessibilityIdentifier == "decision-option-focus-1"
        })
      #expect(abs(lead.accessibilityFrame.midY - answer.accessibilityFrame.midY) < 1)
      #expect(lead.accessibilityLabel == "Which focus?, Example agent")

      state.width = 245
      state.rightToLeft = true
      state.destination = Responses()
      await screen.settle()
      #expect(lead === (try screen.element("decision-open-focus")))
      #expect(answer === (try screen.element("decision-option-focus-1")))
      #expect(lead.accessibilityFrame.maxY <= answer.accessibilityFrame.minY)
      #expect(lead.accessibilityActivate())
      answer.sendActions(for: .primaryActionTriggered)
      #expect(!original.opened && original.answers.isEmpty)
      #expect(state.destination.opened)
      #expect(state.destination.answers == [.answer(value: "Memory")])

      state.phase = .failed(message: "Try again")
      state.enabled = false
      await screen.settle()
      #expect(lead.accessibilityLabel == "Which focus?, Try again")
      #expect(!answer.isEnabled)
      answer.sendActions(for: .primaryActionTriggered)
      #expect(state.destination.answers == [.answer(value: "Memory")])
    }
  }
#endif
