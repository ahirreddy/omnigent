#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor struct MobileAgentGraphTests {
    @Test(arguments: [false, true])
    func graphZoomsAndRetainsDistantAgent(regular: Bool) async throws {
      var state = tree()
      var opened: [String] = []
      func graph() -> AgentTreeGraph { AgentTreeGraph(state: state, open: { opened.append($0) }) }
      let host = graph().makeView()
      let window = try InProcessWindow(
        view: host, width: regular ? 800 : 340, height: 400,
        horizontalSizeClass: regular ? .regular : .compact)
      defer { window.close() }
      await window.settle()
      let view = try #require(window.views(MobileAgentGraphView.self).first)
      let root = try button("root", window: window)
      root.sendActions(for: .primaryActionTriggered)
      #expect(root.isSelected && opened.isEmpty)
      #expect(view.scroll.pinchGestureRecognizer?.isEnabled == true)
      #expect(view.scroll.delegate?.viewForZooming?(in: view.scroll) != nil)
      let last = try button("worker-39", window: window)
      last.accessibilityElementDidBecomeFocused()
      await window.settle()
      #expect(view.scroll.contentOffset.x > 1000)
      #expect(last.accessibilityActivate())
      #expect(opened == ["worker-39"])
      #expect(window.views(MobileGraphFace.self).count < 10)
      try await zoom(view, window: window)
      last.accessibilityElementDidBecomeFocused()
      await window.settle()
      let offset = view.scroll.contentOffset
      state.currentID = "worker-39"
      state.nodes[state.nodes.count - 1].activity = .failed
      state.nodes[state.nodes.count - 1].statusLabel = "Failed"
      state.nodes[state.nodes.count - 1].statusDetail = "Check failed"
      graph().update(host, in: .init())
      await window.settle()
      #expect(try button("worker-39", window: window) === last)
      #expect(last.accessibilityLabel == "Worker 39, Failed")
      #expect(last.accessibilityHint == "Failed: Check failed")
      #expect(last.accessibilityTraits.contains(.selected))
      #expect(view.scroll.contentOffset == offset)
      last.sendActions(for: .primaryActionTriggered)
      #expect(opened == ["worker-39"])
    }

    @Test func disabledGraphStillAllowsNavigation() async throws {
      let window = try InProcessWindow(
        view: AgentTreeGraph(state: tree(), open: nil).makeView(), width: 400, height: 480)
      defer { window.close() }
      await window.settle()
      let card = try button("worker-4", window: window)
      #expect(!card.isEnabled && !card.accessibilityActivate())
      #expect(card.accessibilityTraits.contains(.notEnabled))
      #expect(
        window.views(UIButton.self).first { $0.accessibilityLabel == "Zoom in" }?.isEnabled == true)
    }

    private func zoom(_ view: MobileAgentGraphView, window: InProcessWindow) async throws {
      func press(_ label: String) throws {
        let button = try #require(
          window.views(UIButton.self).first { $0.accessibilityLabel == label })
        button.sendActions(for: .primaryActionTriggered)
      }
      for _ in 0..<7 { try press("Zoom in") }
      #expect(view.scroll.zoomScale == AgentGraphGeometry.Zoom.maximum)
      for _ in 0..<12 { try press("Zoom out") }
      #expect(view.scroll.zoomScale == AgentGraphGeometry.Zoom.minimum)
      try press("Actual size")
      await window.settle()
      #expect(view.scroll.zoomScale == 1)
    }

    private func button(_ id: String, window: InProcessWindow) throws -> MobileGraphButton {
      try #require(
        window.views(MobileGraphButton.self).first {
          $0.accessibilityIdentifier == "agent-graph.\(id)"
        })
    }

    private func tree() -> AgentTreeState {
      let root = AgentTreeNode(id: "root", name: "Main", childCount: 40)
      let jobs = (0..<40).map {
        AgentTreeNode(
          id: "worker-\($0)", parentID: root.id, depth: 1, name: "Worker \($0)",
          role: .test, activity: .working, statusLabel: "Working", preview: "Validating results")
      }
      return AgentTreeState(nodes: [root] + jobs, currentID: root.id)
    }
  }
#endif
