#if os(iOS)
  import OmnigentViewTesting
  import Observation
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor @Suite("Mobile task activity", .serialized)
  struct MobileTaskActivityTests {
    @Observable final class Plan {
      var task = TaskRowState(
        id: "plan", number: 1, name: "Build", state: .running,
        stateLabel: "Running", dependsOn: ["Review"])
    }

    private func toggleHistory(in screen: InProcessWindow) async throws {
      let toggle = try #require(
        screen.views(UIButton.self).first { $0.accessibilityIdentifier == "tasks-row-history-plan" }
      )
      toggle.sendActions(for: .touchUpInside)
      await screen.settle()
    }

    @Test(
      "Expanded events draw the viewport and keep the reader on the same entry during a live update",
      arguments: [393, 930], ["Read **this goal**", "```swift\nprint(1)\n```"])
    func history(width: Int, goal: String) async throws {
      let plan = Plan()
      plan.task.goal = goal
      plan.task.history = (0..<140).map { index in
        TaskHistoryLine(
          id: String(index), label: "Event \(index)", state: .done,
          text: "Finished step \(index)", date: Date(timeIntervalSince1970: 120 * Double(index)),
          restarted: index.isMultiple(of: 7))
      }
      var context = NativeViewContext()
      context.layoutWidth = width < 600 ? .compact : .regular
      let host = reader(plan).makeView(in: context)
      let screen = try InProcessWindow(
        view: host, width: CGFloat(width), height: 600,
        horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      try await toggleHistory(in: screen)
      #expect(table.numberOfRows(inSection: 0) == 3)
      let document = try #require(screen.views(MobileTaskHistoryDocument.self).first)
      let card = try #require(document.superview as? TaskHistoryCard)
      #expect(card.subviews.contains { $0.accessibilityIdentifier == "tasks-step-description" })
      let item = try #require(document.accessibilityElement(at: 70) as? UIAccessibilityElement)
      #expect(document.accessibilityElementCount() == 140)
      #expect(item.accessibilityLabel?.hasPrefix("Restarted, Event 70 · Finished step 70") == true)
      #expect(item.accessibilityTraits.contains(.staticText))
      item.accessibilityElementDidBecomeFocused()
      await screen.settle()
      let before = document.convert(item.accessibilityFrameInContainerSpace, to: screen.window)
      #expect(screen.window.bounds.intersects(before))
      try checkPageReuse(document, in: table)
      plan.task.history[70].text = "Updated on stream"
      plan.task.history.append(
        TaskHistoryLine(
          id: "140", label: "Next", state: .running,
          text: nil, date: .now, restarted: false))
      reader(plan).update(host, in: context)
      await screen.settle()
      #expect(document.accessibilityElementCount() == 141)
      #expect(document.accessibilityElement(at: 70) as? UIAccessibilityElement === item)
      #expect(item.accessibilityLabel?.contains("Updated on stream") == true)
      let after = document.convert(item.accessibilityFrameInContainerSpace, to: screen.window)
      #expect(abs(before.minY - after.minY) <= 1)
      table.setContentOffset(.zero, animated: false)
      await screen.settle()
      try await toggleHistory(in: screen)
      #expect(table.numberOfRows(inSection: 0) == 2)
    }

    @Test("A reused history cell resizes its Markdown goal and keeps the native events in order")
    func reuseHistory() throws {
      let cell = MobileTaskHistoryCell(style: .default, reuseIdentifier: "history")
      let screen = try InProcessWindow(view: cell, width: 393, height: 640)
      defer { screen.close() }
      var task = Plan().task
      task.history = [
        TaskHistoryLine(
          id: "run", label: "Started", state: .running, text: nil, date: .now, restarted: false)
      ]
      func present(_ goal: String, formatted: Bool) throws -> [UIView] {
        task.goal = goal
        cell.show(task, formatted: formatted, environment: NativeViewContext())
        cell.card.place(width: 393)
        return try #require(cell.card.accessibilityElements as? [UIView])
      }
      let code = "```swift\nprint(1)\n```"
      let rich = try present(code, formatted: true)
      #expect(rich.count == 3)
      let goal = try #require(rich.first { $0.accessibilityIdentifier == "tasks-step-description" })
      let events = try #require(rich.last as? MobileTaskHistoryDocument)
      #expect(goal is any UIContentView)
      #expect(goal.frame.height > 0 && events.frame.minY > goal.frame.maxY)
      let initial = events.frame.minY
      let longer = try present(
        code + "\n\n" + String(repeating: "Install the package. ", count: 30), formatted: true)
      #expect(longer.contains { $0 === goal })
      #expect(events.frame.minY > initial && events.frame.minY > goal.frame.maxY)
      task.id = "review"
      let plain = try present("Check the package.", formatted: false)
      #expect(plain.last === events)
      #expect(!cell.card.subviews.contains(goal))
      #expect(plain.contains { $0.accessibilityIdentifier == "tasks-step-description" })
    }

    private func checkPageReuse(_ document: MobileTaskHistoryDocument, in table: UITableView) throws
    {
      let origin = table.contentOffset
      let visible = document.convert(table.bounds, from: table)
      let page = try #require(
        document.subviews.first { $0.frame.contains(CGPoint(x: 2, y: visible.midY)) })
      let pageHeight = page.bounds.height
      #expect(pageHeight > 0 && pageHeight < table.bounds.height)
      #expect(document.bounds.height > pageHeight * 6)
      let limit = Int(ceil(table.bounds.height / max(1, pageHeight))) + 3
      for (index, delta) in [pageHeight, 0, 3 * pageHeight, 6 * pageHeight, 0].enumerated() {
        let offset = min(origin.y + delta, table.contentSize.height - table.bounds.height)
        table.setContentOffset(CGPoint(x: origin.x, y: offset), animated: false)
        table.layoutIfNeeded()
        #expect(document.subviews.count <= limit)
        if index < 2 { #expect(document.subviews.contains(page)) }
      }
    }

    private func reader(_ plan: Plan) -> TasksPanel {
      TasksPanel(
        content: TasksPanelContent(
          state: .loaded(
            TaskListState(
              summary: "Progress", fromPlan: true, rows: [plan.task])),
          perform: { _, _ in }, stop: {}, continuePlan: {}, showInChat: { _ in }, retry: {},
          shown: {}))
    }

    @Test("Activating a segment reveals its task in the inspector table")
    func jumpToTask() async throws {
      let rows = (1...48).map {
        TaskRowState(
          id: "task-\($0)", number: $0, name: "Check \($0)",
          state: .ready, stateLabel: "Ready")
      }
      let screen = try InProcessWindow(
        view: TasksPanel(
          content: TasksPanelContent(
            state: .loaded(
              TaskListState(summary: "Progress", fromPlan: true, rows: rows)),
            perform: { _, _ in }, stop: {}, continuePlan: {}, showInChat: { _ in },
            retry: {}, shown: {})
        ).makeView())
      defer { screen.close() }
      await screen.settle()
      let target = try #require(
        screen.views(UIButton.self).first { $0.accessibilityIdentifier == "tasks-segment-task-45" })
      #expect(target.accessibilityActivate())
      await screen.settle(.milliseconds(550))
      let table = try #require(screen.views(UITableView.self).first)
      #expect(table.indexPathsForVisibleRows?.contains(IndexPath(row: 45, section: 0)) == true)
    }

    @Test(
      "History grows for accessibility text and preserves a focused event when earlier events arrive"
    )
    func accessibleHistory() throws {
      let doc = MobileTaskHistoryDocument()
      let screen = try InProcessWindow(controller: UIViewController(), width: 360, height: 480)
      defer { screen.close() }
      screen.controller.view.addSubview(doc)
      doc.frame = screen.controller.view.bounds
      var environment = NativeViewContext()
      environment.dynamicTypeSize = .large
      let started = TaskHistoryLine(
        id: "start", label: "Started", state: .running,
        text: "A long description of the current step.", date: .now, restarted: true)
      doc.show([started], environment: environment)
      let element = try #require(doc.accessibilityElement(at: 0) as? UIAccessibilityElement)
      let normal = element.accessibilityFrameInContainerSpace.height
      environment.dynamicTypeSize = CatalogTextSize.accessibility3.native
      environment.layoutDirection = .rightToLeft
      var earlier = started
      earlier.id = "earlier"
      earlier.restarted = false
      doc.show([earlier, started], environment: environment)
      #expect(doc.index(ofAccessibilityElement: element) == 1)
      #expect(element.accessibilityFrameInContainerSpace.height > normal)
      #expect(element.accessibilityLabel?.hasPrefix("Restarted, Started · A long") == true)
    }

    @Test("A retained segment routes primary activation to the latest run in either direction")
    func segments() throws {
      var run = WorkflowRunRowState(
        id: "first", sessionID: "chat", title: "Release", startedAt: .now,
        glyph: .running, stateLabel: "Running")
      run.steps = [
        WorkflowStepState(id: "build", number: 1, name: "Build"),
        WorkflowStepState(id: "test", number: 2, name: "Test"),
      ]
      var calls: [String] = []
      let view = MobileTaskProgressView()
      let screen = try InProcessWindow(controller: UIViewController())
      defer { screen.close() }
      screen.controller.view.addSubview(view)
      view.frame = CGRect(x: 0, y: 0, width: 220, height: 14)
      func apply(_ direction: InterfaceDirection) {
        var environment = NativeViewContext()
        environment.layoutDirection = direction
        let destination = run.sessionID
        view.show(
          TaskProgressStrip(
            segments: run.steps.map(TaskProgressSegment.init),
            prefix: "steps-\(run.id)", open: { calls.append("\(destination) \($0)") },
            perform: { _, _ in }), environment: environment)
        view.layoutIfNeeded()
      }
      apply(.leftToRight)
      let button = try #require(view.buttons.first)
      #expect(button.frame.minX < view.buttons[1].frame.minX)
      #expect(button.accessibilityLabel == "Task 1, Build")
      button.sendActions(for: .primaryActionTriggered)
      run.steps.reverse()
      run.id = "second"
      run.sessionID = "other"
      run.steps[1].action = TaskMenuItem(kind: .retry, title: "Retry")
      apply(.rightToLeft)
      #expect(view.buttons[1] === button)
      #expect(button.frame.minX < view.buttons[0].frame.minX)
      #expect(button.accessibilityIdentifier == "steps-second-build")
      #expect(button.menu?.children.map(\.title) == ["Retry"])
      button.sendActions(for: .primaryActionTriggered)
      #expect(calls == ["chat build", "other build"])
    }
  }
#endif
