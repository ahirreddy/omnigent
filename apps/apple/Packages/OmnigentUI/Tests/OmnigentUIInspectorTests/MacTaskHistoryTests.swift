#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Mac task history", .serialized)
  @MainActor
  struct MacTaskHistoryTests {
    private static func entries(_ count: Int) -> [TaskHistoryLine] {
      (0..<count).map { index in
        TaskHistoryLine(
          id: String(index), label: "Ready", state: .ready,
          text: index.isMultiple(of: 4)
            ? "Check and compare the configuration of each package before continuing."
            : "Step \(index)",
          date: Date(timeIntervalSince1970: 1_800_000_000 + Double(index) * 60),
          restarted: index > 0 && index.isMultiple(of: 7))
      }
    }

    @Test("Wrapped events and restart boundaries match the existing adaptive layout")
    func eventGeometry() throws {
      let entries = Self.entries(25)
      let document = MacTaskHistoryDocument()
      document.show(entries, environment: EnvironmentValues())
      for width: CGFloat in [164, 258, 332, 450] {
        let original = NSHostingView(
          rootView: VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            TaskHistoryEventRows(entries: entries)
          }.font(.caption).frame(width: width).fixedSize(horizontal: false, vertical: true))
        let layout = document.layoutLines(width: width)
        #expect(layout.frames.count == entries.count)
        #expect(layout.height == original.fittingSize.height)
        #expect(layout.frames[7].minY - layout.frames[6].maxY > Theme.Spacing.small)
      }
      document.frame.size = CGSize(width: 332, height: document.layoutLines(width: 332).height)
      let children = try #require(document.accessibilityChildren() as? [NSAccessibilityElement])
      #expect(children.count == entries.count)
      #expect(
        children[0].accessibilityLabel() == entries[0].label + entries[0].detailSuffix + ", "
          + entries[0].timeText)
      #expect(
        children[7].accessibilityLabel() == "Restarted, Ready · Step 7, \(entries[7].timeText)")
    }

    @Test("Adaptive text and right-to-left layouts use the platform history rows")
    func adaptiveHistory() {
      let task = TaskRowState(
        id: "package", number: 1, name: "Verify package", state: .ready,
        stateLabel: "Ready", history: Self.entries(4))
      for (size, direction): (DynamicTypeSize, LayoutDirection) in [
        (.accessibility2, .leftToRight), (.large, .rightToLeft),
      ] {
        let screen = OffscreenWindow(
          TaskHistoryView(row: task)
            .environment(\.dynamicTypeSize, size)
            .environment(\.layoutDirection, direction), width: 310, height: 520)
        defer { screen.close() }
        #expect(!screen.allViews.contains { $0 is MacTaskHistoryDocument })
      }
    }

    @Test(
      "The Tasks disclosure keeps the current history while a plan changes and the pane resizes")
    func mountedHistory() async throws {
      var task = TaskRowState(
        id: "package", number: 1, name: "Verify package", state: .ready, stateLabel: "Ready",
        dependsOn: ["Build"], goal: "Review the **package**.", history: Self.entries(36))
      func page() -> TasksPanel {
        let state = TaskListState(summary: "Plan", fromPlan: true, rows: [task])
        return TasksPanel(
          content: TasksPanelContent(
            state: .loaded(state), perform: { _, _ in }, stop: {}, continuePlan: {},
            showInChat: { _ in }, retry: {}, shown: {}))
      }
      let screen = OffscreenWindow(page(), width: 420, height: 520)
      defer { screen.close() }
      let toggle = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "tasks-row-history-package"
        })
      #expect(screen.window.makeFirstResponder(toggle))
      try screen.press(keyCode: 49, characters: " ")
      await screen.settleTasks()
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let document = try #require(
        screen.allViews.compactMap { $0 as? MacTaskHistoryDocument }.first)
      #expect(table.numberOfRows == 3)
      let initial = document.bounds
      let extra = TaskHistoryLine(
        id: "updated", label: "Done", state: .done, text: "Release available",
        date: Date(timeIntervalSince1970: 1_800_002_200), restarted: true)
      task.history.append(extra)
      screen.host.rootView = page()
      await screen.settleTasks()
      let after = try #require(document.accessibilityChildren() as? [NSAccessibilityElement])
      #expect(
        after.last?.accessibilityLabel() == "Restarted, Done · Release available, \(extra.timeText)"
      )
      #expect(document.bounds.height > initial.height)
      let wide = document.bounds
      let wideRowHeight = table.rect(ofRow: 2).height
      screen.window.setContentSize(CGSize(width: 310, height: 520))
      await screen.settleTasks()
      #expect(document.bounds.width < wide.width && document.bounds.height > wide.height)
      let end = document.convert(document.bounds, to: table).maxY
      #expect(end <= table.bounds.maxY + 1)
      screen.window.setContentSize(CGSize(width: 420, height: 520))
      await screen.settleTasks()
      #expect(table.rect(ofRow: 2).height == wideRowHeight)
      table.scrollRowToVisible(1)
      #expect(toggle.accessibilityPerformPress())
      await screen.settleTasks()
      #expect(table.numberOfRows == 2)
    }
  }
#endif
