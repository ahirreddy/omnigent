#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Mac task history", .serialized)
  @MainActor
  struct MacTaskHistoryTests {
    @Test("A reused slot ignores height updates from detached content")
    func fittedContent() async {
      let height = NativeValue.local(CGFloat(32))
      let child = ObservedContent { SizedContent(NSView(), height: height.value) }
      let slot = NativeSlot(content: child)
      let screen = OffscreenWindow(NativeStack(views: [slot]), width: 310, height: 240)
      defer { screen.close() }
      #expect(slot.frame.height == 32)
      height.value = 104
      await screen.settleTasks()
      #expect(slot.frame.height == 104)
      let replacement = SizedContent(NSView(), height: 18)
      slot.content = replacement
      await screen.settleTasks()
      #expect(slot.frame.height == 18)
      height.value = 60
      await screen.settleTasks()
      #expect(slot.content === replacement && slot.frame.height == 18)
    }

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

    @Test("A reused history card replaces the rich goal without replacing the event document")
    func reusesHistory() throws {
      let cell = MacTaskHistoryCell()
      var row = TaskRowState(
        id: "package", number: 1, name: "Package", state: .ready, stateLabel: "Ready",
        goal: "```swift\nprint(1)\n```", history: Self.entries(2))
      func children() throws -> [NSView] {
        try #require(cell.card.accessibilityChildren() as? [NSView])
      }
      cell.show(row, formatted: true, environment: NativeViewContext(), width: 310)
      let rich = try children()
      #expect(rich.count == 2)
      let goal = try #require(rich.first)
      #expect(goal.frame.height > 0)
      let document = try #require(rich.last as? MacTaskHistoryDocument)
      #expect(document.frame.minY > goal.frame.maxY)
      row.id = "review"
      row.goal = "Check the package."
      cell.show(row, formatted: false, environment: NativeViewContext(), width: 310)
      let plain = try children()
      #expect(plain.count == 2)
      #expect(plain.last === document)
      #expect(plain.first !== goal)
      #expect(!cell.card.subviews.contains(goal))
      #expect(plain.first?.accessibilityIdentifier() == "tasks-step-description")
    }

    @Test("Wrapped events and restart boundaries match the existing adaptive layout")
    func eventGeometry() throws {
      let entries = Self.entries(25)
      let document = MacTaskHistoryDocument()
      document.show(entries, environment: NativeViewContext())
      var previous: CGFloat?
      for width: CGFloat in [164, 258, 332, 450] {
        let layout = document.layoutLines(width: width)
        try #require(layout.frames.count == entries.count)
        #expect(layout.frames.first?.minY == 0)
        #expect(layout.frames.last?.maxY == layout.height)
        if let previous { #expect(layout.height <= previous) }
        previous = layout.height
        for index in 1..<entries.count {
          let frame = layout.frames[index]
          let gap = frame.minY - layout.frames[index - 1].maxY
          #expect(frame.width == width)
          #expect(frame.height > 0)
          if entries[index].restarted {
            #expect(gap > Theme.Spacing.small)
          } else {
            #expect(gap == Theme.Spacing.small)
          }
        }
      }
      let narrow = document.layoutLines(width: 164)
      #expect(narrow.frames[0].height > narrow.frames[1].height)
      #expect(narrow.height > document.layoutLines(width: 450).height)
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
      for (weight, direction): (InterfaceTextWeight, InterfaceDirection) in [
        (.bold, .leftToRight), (.regular, .rightToLeft),
      ] {
        var environment = NativeViewContext()
        environment.legibilityWeight = weight
        environment.layoutDirection = direction
        let cell = MacTaskHistoryCell(frame: .zero)
        cell.show(task, formatted: false, environment: environment, width: 310)
        let document = cell.card.subviews.compactMap { $0 as? MacTaskHistoryDocument }.first
        #expect(document?.layoutLines(width: 210).frames.count == task.history.count)
        #expect((document?.frame.height ?? 0) > 0)
        let leading = direction == .rightToLeft ? Theme.Spacing.medium : Theme.Spacing.medium + 30
        #expect(cell.card.frame.minX == leading)
      }
    }

    private func checkCard(
      _ document: MacTaskHistoryDocument, in screen: OffscreenWindow<NSView>
    ) throws {
      let card = try #require(screen.allViews.compactMap { $0 as? TaskHistoryCard }.first)
      let parent = unsafe document.superview
      #expect(parent === card)
      #expect(card.subviews.contains { $0.accessibilityIdentifier() == "tasks-step-description" })
      #expect(card.subviews.contains { ($0 as? NSTextField)?.stringValue == "After Build" })
    }

    @Test(
      "The Tasks disclosure keeps the current history while a plan changes and the pane resizes",
      arguments: ["Review the **package**.", "```swift\nprint(1)\n```"])
    func mountedHistory(goal: String) async throws {
      var task = TaskRowState(
        id: "package", number: 1, name: "Verify package", state: .ready, stateLabel: "Ready",
        dependsOn: ["Build"], goal: goal, history: Self.entries(36))
      func page() -> TasksPanel {
        let state = TaskListState(summary: "Plan", fromPlan: true, rows: [task])
        return TasksPanel(content: TasksPanelContent(state: .loaded(state)))
      }
      let view = page().makeView(in: .init())
      let screen = OffscreenWindow(view, width: 420, height: 520)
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
      try checkCard(document, in: screen)
      let initial = document.bounds
      let extra = TaskHistoryLine(
        id: "updated", label: "Done", state: .done, text: "Release available",
        date: Date(timeIntervalSince1970: 1_800_002_200), restarted: true)
      task.history.append(extra)
      page().update(view, in: .init())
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
      #expect(document.convert(document.bounds, to: table).maxY <= table.bounds.maxY + 1)
      screen.window.setContentSize(CGSize(width: 420, height: 520))
      await screen.settleTasks()
      let restored = table.rect(ofRow: 2).height
      #expect(
        restored == wideRowHeight,
        "row \(restored) expected \(wideRowHeight), history \(document.bounds) expected \(wide)")
      table.scrollRowToVisible(1)
      #expect(toggle.accessibilityPerformPress())
      await screen.settleTasks()
      #expect(table.numberOfRows == 2)
    }
  }
#endif
