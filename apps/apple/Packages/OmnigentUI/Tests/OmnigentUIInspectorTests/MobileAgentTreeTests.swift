#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Agents inspector on iPhone and iPad", .serialized)
  struct MobileAgentTreeTests {
    private var state: AgentTreeState {
      var parent = AgentTreeNode(
        id: "p", parentID: "root", depth: 1, name: "Reviewer",
        harness: "codex-native", role: .review, activity: .working, statusLabel: "Working",
        preview: "Reading the changes", routedModel: "review-model", childCount: 1)
      parent.costLabel = "~$0.02"
      return AgentTreeState(
        nodes: [
          AgentTreeNode(id: "root", name: "Main", childCount: 1), parent,
          AgentTreeNode(id: "nested", parentID: "p", depth: 2, name: "Reader"),
        ], currentID: "root")
    }

    @Test(
      "The Agents panel folds descendants and opens the chosen chat at either width",
      arguments: [false, true])
    func mobileList(regular: Bool) async throws {
      var opened: [String] = []
      let window = try InProcessWindow(
        view: AgentTreePanel(state: state, actions: AgentTreeActions(open: { opened.append($0) }))
          .makeView(),
        width: regular ? 810 : 320, height: 750, horizontalSizeClass: regular ? .regular : .compact)
      defer { window.close() }
      await window.settle()
      let table = try #require(
        window.views(UITableView.self).first { $0.delegate is MobileAgentTreeController })
      #expect(table.numberOfRows(inSection: 0) == 3)
      let fold = try #require(
        window.views(UIButton.self).first { $0.accessibilityIdentifier == "agents.fold-p" })
      fold.sendActions(for: .touchUpInside)
      await window.settle()
      #expect(table.numberOfRows(inSection: 0) == 2)
      let parent = try #require(table.cellForRow(at: IndexPath(row: 1, section: 0)))
      #expect(parent.accessibilityLabel == "Reviewer, Codex, Working")
      #expect(parent.accessibilityValue?.contains("Estimated cost ~$0.02") == true)
      #expect(parent.accessibilityCustomActions?.first?.name == "Expand sub-agents")
      #expect(parent.accessibilityActivate())
      fold.sendActions(for: .touchUpInside)
      await window.settle()
      table.delegate?.tableView?(table, didSelectRowAt: IndexPath(row: 2, section: 0))
      #expect(opened == ["p", "nested"])
    }

    @Test("Status, selection, notices and accessible text size update on the reused row")
    func mobileLiveUpdates() async throws {
      let controller = MobileAgentTreeController(style: .plain)
      let window = try InProcessWindow(controller: controller, width: 320, height: 750)
      defer { window.close() }
      var folded: [String] = []
      let style = AgentTreeCellStyle(environment: NativeViewContext())
      func update(_ state: AgentTreeState) {
        controller.update(
          MobileAgentTreeList(
            state: state, collapsed: ["p"], open: nil, toggle: { folded.append($0) }),
          style: style)
      }
      var live = state
      update(live)
      await window.settle()
      let table = try #require(controller.tableView)
      let row = try #require(table.cellForRow(at: IndexPath(row: 1, section: 0)))
      let initialHeight = row.bounds.height
      live.currentID = "p"
      live.nodes[1].statusLabel = "Needs you"
      live.nodes[1].activity = .needsYou
      live.nodes[1].statusDetail = "Waiting for review"
      live.errorMessage = "Offline"
      update(live)
      await window.settle()
      #expect(table.numberOfRows(inSection: 0) == 3)
      #expect(table.cellForRow(at: IndexPath(row: 2, section: 0)) === row)
      #expect(row.accessibilityTraits.contains(.selected))
      #expect(row.accessibilityValue?.contains("Waiting for review") == true)
      #expect(row.accessibilityActivate())
      #expect(folded == ["p"])
      window.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
      table.performBatchUpdates(nil)
      await window.settle()
      #expect(row.bounds.height > initialHeight)
      live.nodes = [live.nodes[0]]
      live.errorMessage = nil
      update(live)
      await window.settle()
      let message =
        table.cellForRow(at: IndexPath(row: 1, section: 0))?.contentConfiguration
        as? UIListContentConfiguration
      #expect(message?.text == "Sub-agents this session starts appear here.")
    }
  }
#endif
