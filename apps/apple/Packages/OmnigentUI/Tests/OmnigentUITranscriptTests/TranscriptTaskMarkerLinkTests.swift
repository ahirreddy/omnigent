#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Task markers open the Tasks tab, as the web's `TaskActivityMessage` links them.
  @Suite("Task markers link to the Tasks tab", .serialized)
  @MainActor
  struct TranscriptTaskMarkerLinkTests {
    private typealias Fixture = TranscriptFixture
    @Observable final class Listing { var tasks = ListedTasks.shown(["test"]) }

    init() {
      SystemSideEffects.reset()
    }

    private func marker(task: String, list: String = "The plan") -> Row {
      Fixture.activityRow(
        .taskMarker, id: "m1", title: "Completed", summary: "Run the tests", status: "done",
        details: [
          DetailSection(id: "task", title: "Task", text: task, isCode: true),
          DetailSection(id: "text", title: "Note", text: "All green"),
          DetailSection(id: "list", title: "List", text: list),
          DetailSection(id: "marker", title: "Marker", text: "journal-e1", isCode: true),
        ])
    }

    private func screen(_ row: Row, links: TaskMarkerLinks?) -> OffscreenWindow<NSView> {
      transcriptScreen({ context in
        ActivityRowView(row: row).makeView(in: context.setting(\.taskMarkerLinks, links))
      })
    }

    @Test("A task the tab lists opens it at that task")
    func currentTaskOpens() throws {
      let log = HostLog()
      let links = TaskMarkerLinks(taskIDs: ["test"]) { log.add("tasks \($0 ?? "-")") }
      let shown = screen(marker(task: "test"), links: links)
      defer { shown.close() }
      #expect(try shown.shows("Completed"))
      #expect(try shown.shows("Run the tests"))
      // By identifier, as a UI test finds it.
      try shown.clickElement("task-marker-open-m1")
      #expect(log.entries == ["tasks test"])
    }

    @Test("A task its plan dropped stays plain, and says why on hover")
    func droppedTaskStaysPlain() throws {
      let links = TaskMarkerLinks(taskIDs: ["other"]) { _ in Issue.record("it linked") }
      let shown = screen(marker(task: "test"), links: links)
      defer { shown.close() }
      #expect(try shown.shows("Run the tests"))
      #expect(shown.controlFrames.isEmpty)
      let row = marker(task: "test", list: "The agent's tasks")
      let activity = try #require(row.activity)
      #expect(
        TranscriptMarker.droppedNote(activity) == "All green \u{00B7} No longer in the task list")
      #expect(TranscriptMarker.task(activity) == "test")
    }

    @Test("A plan line opens the Tasks tab; without links it is plain text")
    func planLineOpens() throws {
      let log = HostLog()
      let plan = Fixture.activityRow(
        .taskMarker, id: "p1", title: "Made a plan: Ship it \u{00B7} 2 tasks", status: "plan")
      let linked = screen(
        plan, links: TaskMarkerLinks(taskIDs: []) { log.add("tasks \($0 ?? "-")") })
      defer { linked.close() }
      try linked.clickElement("task-marker-open-p1")
      #expect(log.entries == ["tasks -"])
      let plain = screen(plan, links: nil)
      defer { plain.close() }
      #expect(plain.controlFrames.isEmpty)
      let activity = try #require(plan.activity)
      #expect(TranscriptMarker.isPlanLine(activity))
      #expect(TranscriptMarker.task(activity) == nil)
    }

    @Test("The CLI style offers Show in Tasks for what links")
    func cliAction() throws {
      let log = HostLog()
      let links = TaskMarkerLinks(taskIDs: ["test"]) { log.add("tasks \($0 ?? "-")") }
      let current = try #require(marker(task: "test").activity)
      let action = try #require(TranscriptMarker.tasksAction(current, rowID: "m1", links: links))
      #expect(action.title == "Show in Tasks")
      action.perform()
      #expect(log.entries == ["tasks test"])
      let dropped = try #require(marker(task: "gone").activity)
      #expect(TranscriptMarker.tasksAction(dropped, rowID: "m1", links: links) == nil)
      #expect(TranscriptMarker.tasksAction(current, rowID: "m1", links: nil) == nil)
    }

    @Test("The native task and plan links follow the live Tasks list while the rows stay put")
    func nativeTaskLinks() async throws {
      let log = HostLog()
      let listing = Listing()
      let links = TaskMarkerLinks(listed: { listing.tasks }, open: { log.add($0 ?? "plan") })
      let plan = Fixture.activityRow(.taskMarker, id: "plan", title: "Made a plan", status: "plan")
      let task = marker(task: "test")
      let screen = try await textTableScreen([plan, task]) { $0.taskMarkerLinks = links }
      defer { screen.close() }
      // The first assistive client read remounts the visible table cells.
      _ = try screen.withAccessibilityTree {
        try screen.accessibilityElement("task-marker-open-m1")
      }
      let controller = try tableController(of: screen)
      func markerCell(_ id: String) throws -> MacActivityMarkerCell {
        let index = try #require(controller.model.index(of: id))
        return try #require(controller.realizedCell(at: index) as? MacActivityMarkerCell)
      }
      let cell = try markerCell(task.id)
      let button = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      let planCell = try markerCell(plan.id)
      let planLink = try #require(planCell.subviews.compactMap { $0 as? NSButton }.first)
      #expect(cell.accessibilityIdentifier() == "task-marker-m1")
      #expect(button.accessibilityLabel() == "Run the tests")
      #expect(planLink.accessibilityLabel() == "Made a plan")
      try screen.click(button)
      listing.tasks = .shown([])
      _ = button.accessibilityPerformPress()
      try await letTasksRun(screen)
      #expect(button.isHidden && !button.isEnabled)
      #expect(cell.accessibilityHelp() == "All green \u{00B7} No longer in the plan")
      #expect(planLink.accessibilityPerformPress())
      listing.tasks = .hidden
      try await letTasksRun(screen)
      #expect(planLink.isHidden && !planLink.accessibilityPerformPress())
      #expect(cell.accessibilityHelp() == nil)
      #expect(try screen.shows("Completed Run the tests"))
      listing.tasks = .shown(["test"])
      try await letTasksRun(screen)
      #expect(try markerCell(task.id) === cell)
      #expect(screen.window.makeFirstResponder(button))
      try screen.press(keyCode: 49, characters: " ")
      #expect(log.entries == ["test", "plan", "test"])
    }

    @Test("A recycled marker wraps, mirrors its link and clears the previous task destination")
    func nativeTaskReuse() throws {
      let log = HostLog()
      let environment = textCellEnvironment {
        $0.layoutDirection = .rightToLeft
        $0.taskMarkerLinks = TaskMarkerLinks(taskIDs: ["test"]) { log.add($0 ?? "plan") }
      }
      let style = textCellStyle(environment)
      let cell = MacActivityMarkerCell(style: style)
      func show(_ row: Row, version: Int, width: CGFloat) {
        let entry = SegmentEntry(segment: .item(.activity(row)), decorations: [:], duration: nil)
        cell.show(TranscriptTableRow(.segment(entry)), version: version, width: width)
      }
      let current = marker(task: "test")
      show(current, version: 0, width: 605)
      let labels = cell.subviews.compactMap { $0 as? NSTextField }
      #expect(labels.count == 2)
      for label in labels {
        #expect(label.frame.height == ceil(label.intrinsicContentSize.height))
      }
      let button = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
      let image = try #require(cell.subviews.compactMap { $0 as? NSImageView }.first)
      let wideHeight = cell.idealHeight
      show(current, version: 0, width: 180)
      #expect(cell.idealHeight > wideHeight)
      #expect(button.frame.maxX < image.frame.minX)
      #expect(cell.flashFrame.contains(button.frame))
      #expect(button.accessibilityPerformPress())
      show(current, version: 0, width: 1100)
      #expect(cell.idealHeight == wideHeight)
      for label in labels {
        #expect(label.frame.height == RoutingText.height(label, width: 600))
      }
      show(marker(task: "removed"), version: 1, width: 180)
      #expect(!button.accessibilityPerformPress())
      #expect(log.entries == ["test"])
    }
  }
#endif
