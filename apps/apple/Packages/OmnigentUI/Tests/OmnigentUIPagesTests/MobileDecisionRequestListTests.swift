#if os(iOS)
  import OmnigentViewTesting
  import Observation
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor @Suite(.serialized) struct MobileDecisionRequestListTests {
    @Observable final class Requests {
      var state: ConversationViewState
      var path: [String] = []
      var largeText = false
      var closes = 0
      var opened: [String] = []
      var answers: [String] = []

      init() {
        let cards = (0..<12).map { index in
          DecisionCard(
            id: "request-\(index)", carryingSessionId: "parent",
            targetSessionId: index == 1 ? "child" : nil, title: "Question",
            detail: "Which option for \(index)?",
            kind: .choice(answerKey: "option", options: ["One", "Two"]))
        }
        state = ConversationViewState(
          header: SessionHeader(id: "parent", title: "Chat"), decisions: cards)
      }

      var actions: ConversationActions {
        ConversationActions(
          openSession: { [self] in opened.append($0) },
          respond: { [self] card, response in
            if case .answer(let value) = response { answers.append("\(card.id) \(value)") }
          })
      }
    }

    private struct Screen {
      let requests: Requests
      let sheet: Bool

      func makeView() -> UIView {
        var previousLargeText = requests.largeText
        return DecisionTestSurface {
          (requests.state, requests.largeText)
        } show: { input, root in
          let (state, largeText) = input
          let actions = requests.actions
          var values = NativeViewContext()
          values.layoutWidth = sheet ? .compact : .regular
          values.dynamicTypeSize = largeText ? .init(.accessibilityLarge) : .large
          values.isRightToLeft = largeText
          values.conversationActions = actions
          if sheet {
            if let current = root.content as? DecisionSheetControl, previousLargeText == largeText {
              current.refresh(state: state, actions: actions)
            } else {
              previousLargeText = largeText
              let path = NativeValue(get: { requests.path }, set: { requests.path = $0 })
              root.content = DecisionSheet(
                state: state, actions: actions, path: path,
                close: { requests.closes += 1 }
              ).makeView(in: values)
            }
          } else {
            values.decisionDockStartsExpanded = true
            let dock = DecisionDock(state: state, actions: actions)
            if let view = root.content {
              dock.update(view, in: values)
            } else {
              root.content = dock.makeView(in: values)
            }
          }
        }
      }
    }

    @Test("Selecting a sheet request opens that card, then an answer returns to the remaining list")
    func requestSheet() async throws {
      let requests = Requests()
      let screen = try InProcessWindow(
        view: Screen(requests: requests, sheet: true).makeView(), width: 350, height: 620)
      defer { screen.close() }
      await screen.settle()
      let first = try screen.element("sheet-decision-select-request-0").accessibilityFrame
      #expect(first.width >= 310 && first.height >= 44)
      requests.largeText = true
      await screen.settle()
      let larger = try screen.element("sheet-decision-select-request-0").accessibilityFrame
      #expect(larger.width == first.width && larger.height > first.height)
      try await screen.activate("sheet-decision-select-request-1")
      #expect(requests.path == ["request-1"])
      await screen.settle(.milliseconds(350))
      let answer = try #require(
        screen.views(UIButton.self).first {
          $0.accessibilityIdentifier == "sheet-decision-option-request-1-1"
        })
      answer.sendActions(for: .primaryActionTriggered)
      #expect(requests.answers == ["request-1 Two"])
      requests.state.decisions.removeAll { $0.id == "request-1" }
      await screen.settle()
      #expect(requests.path.isEmpty)
      requests.state.decisions.removeAll()
      await screen.settle()
      #expect(requests.closes == 1)
    }

    @Test(
      "The expanded dock keeps the selected decision and its separate requester link while scrolling"
    )
    func requestDock() async throws {
      let requests = Requests()
      let screen = try InProcessWindow(
        view: Screen(requests: requests, sheet: false).makeView(), width: 730, height: 640)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(MobileDecisionRequestTable.self).first)
      #expect(table.bounds.height == 156)
      try await screen.activate("dock-decision-select-request-1")
      try await screen.activate("dock-decision-requester-request-1")
      #expect(requests.opened == ["child"])
      let selected = try screen.element("dock-decision-select-request-1")
      #expect(selected.accessibilityTraits.contains(.selected))
      let answer = try #require(
        screen.views(UIButton.self).first {
          $0.accessibilityIdentifier == "dock-decision-option-request-1-1"
        })
      answer.sendActions(for: .primaryActionTriggered)
      #expect(requests.answers == ["request-1 Two"])
      table.scrollToRow(at: IndexPath(row: 10, section: 0), at: .middle, animated: false)
      await screen.settle()
      requests.state.decisionPhases["request-10"] = .failed(message: "Choose again")
      await screen.settle()
      let last = try screen.element("dock-decision-select-request-10")
      #expect(last.accessibilityLabel?.contains("Choose again") == true)
      #expect(last.accessibilityActivate())
      await screen.settle()
      #expect(screen.shows("dock-decision-option-request-10-0"))
    }
  }
#endif
