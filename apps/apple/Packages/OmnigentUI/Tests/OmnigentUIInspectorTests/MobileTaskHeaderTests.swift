#if os(iOS)
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @Suite("UIKit Tasks header")
  @MainActor
  struct MobileTaskHeaderTests {
    private var plan: TaskListState {
      TaskListState(
        planName: "Review the release notes", updatedAt: .now, summary: "0 of 1 finished",
        counts: [TaskCountLine(state: .running, text: "1 running")], canStop: true,
        rows: [
          TaskRowState(
            id: "review", number: 1, name: "Review", state: .running, stateLabel: "Running")
        ])
    }

    private func source(
      _ list: TaskListState, reason: String? = nil, record: @escaping (String) -> Void
    ) -> InspectorTaskList {
      var content = TasksPanelContent(
        state: .loaded(list), stop: { record("stop") }, continuePlan: { record("continue") })
      content.saveAsWorkflow = WorkflowSaveSource(
        initialName: "Review", disabledReason: reason, save: { _ in })
      content.graph = WorkflowGraphState(steps: [], edges: [], rows: 0, columns: 0)
      return InspectorTaskList(
        list: list, content: content,
        rows: InspectorTaskRows(list.rows, expanded: [], showsWorkflows: false),
        jump: nil, expanded: [], select: record, toggle: { _ in },
        openGraph: { record("graph") }, saveWorkflow: { record("save") })
    }

    @Test("Retained buttons dispatch current callbacks and honor stopping and disabled save states")
    func actions() throws {
      let cell = MobileTaskHeaderCell(style: .default, reuseIdentifier: "header")
      var list = plan
      var events: [String] = []
      let environment = NativeViewContext()
      cell.show(source(list) { events.append("old " + $0) }, environment: environment)
      let controls = try #require(cell.accessibilityElements as? [UIView])
      let buttons = controls.compactMap { $0 as? UIButton }
      let run = try #require(buttons.first { $0.accessibilityIdentifier == "tasks-plan-stop" })
      let graph = try #require(buttons.first { $0.accessibilityIdentifier == "tasks-plan-graph" })
      let menu = try #require(buttons.first { $0.accessibilityIdentifier == "tasks-plan-menu" })
      let save = try #require(menu.menu?.children.first as? UIAction)
      let progress = try #require(controls.last as? MobileTaskProgressView)
      let segment = try #require(progress.buttons.first)
      #expect(segment.accessibilityIdentifier == "tasks-segment-review")
      #expect(save.accessibilityIdentifier == "tasks-save-workflow")
      cell.show(source(list) { events.append($0) }, environment: environment)
      run.sendActions(for: .primaryActionTriggered)
      graph.sendActions(for: .primaryActionTriggered)
      menu.sendAction(save)
      segment.sendActions(for: .primaryActionTriggered)
      #expect(events == ["stop", "graph", "save", "review"])
      list.isStopping = true
      cell.show(
        source(list, reason: "Already saved") { events.append($0) }, environment: environment)
      let disabled = try #require(menu.menu?.children.first as? UIAction)
      #expect(disabled.attributes.contains(.disabled) && disabled.subtitle == "Already saved")
      #expect(run.isHidden && !run.isEnabled)
      #expect(
        cell.contentView.subviews.contains {
          $0.accessibilityIdentifier == "tasks-plan-stopping" && !$0.isHidden
        })
      menu.sendAction(save)
      list.isStopping = false
      list.canStop = false
      list.canContinue = true
      cell.show(source(list) { events.append($0) }, environment: environment)
      #expect(!run.isHidden && run.accessibilityIdentifier == "tasks-plan-continue")
      run.sendActions(for: .primaryActionTriggered)
      #expect(events == ["stop", "graph", "save", "review", "continue"])
    }

    @Test("Narrow headers wrap and mirror without losing the summary or progress")
    func layout() throws {
      let cell = MobileTaskHeaderCell(style: .default, reuseIdentifier: "header")
      var list = plan
      var environment = NativeViewContext()
      func layout(width: CGFloat) -> CGFloat {
        cell.show(source(list) { _ in }, environment: environment)
        let size = cell.systemLayoutSizeFitting(
          CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
          verticalFittingPriority: .fittingSizeLevel)
        cell.frame.size = size
        cell.layoutIfNeeded()
        return size.height
      }
      let regular = layout(width: 620)
      let elements = try #require(cell.accessibilityElements as? [UIView])
      let title = try #require(elements.first as? UILabel)
      let menu = try #require(elements.first { $0.accessibilityIdentifier == "tasks-plan-menu" })
      let summary = try #require(
        elements.first { $0.accessibilityIdentifier == "tasks-summary" } as? UILabel)
      #expect(title.accessibilityTraits.contains(.header))
      #expect(
        title.frame.minX == Theme.Spacing.medium && menu.frame.maxX == 620 - Theme.Spacing.medium)
      #expect(summary.attributedText?.string == "0 of 1 finished · 1 running")
      let labels = elements.compactMap { ($0 as? UILabel)?.text }
      #expect(labels.contains("Updated just now"))
      environment.layoutDirection = .rightToLeft
      environment.dynamicTypeSize = CatalogTextSize.accessibility2.native
      list.isStopping = true
      let narrow = layout(width: 210)
      #expect(narrow > regular)
      #expect(
        menu.frame.minX == Theme.Spacing.medium && title.frame.maxX == 210 - Theme.Spacing.medium)
      let visible = try #require(cell.accessibilityElements as? [UIView])
      for (index, view) in visible.enumerated() {
        #expect(view.frame.height > 0 && cell.bounds.contains(view.frame))
        #expect(!visible.dropFirst(index + 1).contains { $0.frame.intersects(view.frame) })
      }
      list.planName = nil
      list.updatedAt = nil
      list.rows = []
      list.paused = "Stopped"
      let bare = layout(width: 210)
      #expect(bare < narrow)
      #expect(cell.accessibilityElements?.count == 1)
      #expect(summary.attributedText?.string.hasSuffix(" · Stopped") == true)
    }
  }
#endif
