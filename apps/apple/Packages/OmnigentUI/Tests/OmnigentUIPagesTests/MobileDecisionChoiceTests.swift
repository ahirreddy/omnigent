#if os(iOS)
  import OmnigentViewTesting
  import Observation
  import OmnigentPlatform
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

    private struct Question {
      let state: Presentation
      let card = DecisionCard(
        id: "focus", carryingSessionId: "session", title: "Request", detail: "Which focus?",
        kind: .choice(answerKey: "focus", options: ["Speed", "Memory", "Size"]))

      func makeView() -> UIView {
        DecisionTestSurface {
          let destination = state.destination
          let row = DecisionSummaryRow(
            card: card, phase: state.phase, context: "Example agent", canRespond: state.enabled,
            showsActions: true, act: { destination.answers.append($0) },
            open: { destination.opened = true })
          var values = NativeViewContext()
          values.layoutWidth = state.width < 600 ? .compact : .regular
          values.isRightToLeft = state.rightToLeft
          values.dynamicTypeSize = state.rightToLeft ? .init(.accessibilityLarge) : .large
          let choice = MobileDecisionChoiceRow(
            row: row, summary: DecisionSummary(card), options: options)
          return (choice, values)
        } show: { input, root in
          root.mount(input.0, in: input.1)
        }
      }

      private var options: [String] {
        guard case .choice(_, let options) = card.kind else { return [] }
        return options
      }
    }

    @Test("Wrapping preserves the actions and uses the current response destination")
    func wrapsQuestion() async throws {
      let state = Presentation()
      let original = state.destination
      let screen = try InProcessWindow(
        view: Question(state: state).makeView(), width: state.width, height: 520)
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
      screen.window.frame.size.width = state.width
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
