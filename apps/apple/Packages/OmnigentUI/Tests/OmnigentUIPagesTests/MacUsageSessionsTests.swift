#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Native usage sessions", .serialized)
  @MainActor
  struct MacUsageSessionsTests {
    private var sessions: [UsageSessionRow] {
      (0..<140).map { index in
        UsageSessionRow(
          id: "\(index)", title: "Session \(index)", model: "Model", harness: "Harness",
          updatedAt: Date(timeIntervalSince1970: 1_700_000_000 - Double(index)),
          costUSD: Double(index), costText: "\(index)")
      }
    }

    @Test("Session buttons keep their identity, current command and accessibility after a refresh")
    func refreshAndActivate() async throws {
      var rows = sessions
      var opened: [String] = []
      func list(_ prefix: String?) -> MacUsageSessionsTable {
        let order = [KeyPathComparator(\UsageSessionRow.updatedAt, order: .reverse)]
        var open: (@MainActor (String) -> Void)?
        if let prefix { open = { opened.append(prefix + $0) } }
        return MacUsageSessionsTable(sessions: rows, order: .constant(order), open: open)
      }
      let root = list("initial ").makeView()
      let screen = OffscreenWindow(root, width: 780, height: 280)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      table.scrollRowToVisible(110)
      screen.settle()
      let button = try #require(
        table.view(atColumn: 0, row: 110, makeIfNecessary: false) as? NSButton)
      #expect(button.title == rows[110].title)
      #expect(screen.window.makeFirstResponder(button))
      rows[110].title = "Renamed session"
      root.apply(list("current "), in: .init())
      screen.settle()
      #expect(screen.window.firstResponder === button)
      #expect(button.title == "Renamed session")
      try screen.press(keyCode: 49, characters: " ")
      #expect(button.accessibilityPerformPress())
      #expect(opened == ["current 110", "current 110"])
      var newer = rows[0]
      newer.id = "new"
      newer.updatedAt = rows[0].updatedAt.addingTimeInterval(60)
      rows.insert(newer, at: 0)
      root.apply(list("reordered "), in: .init())
      await screen.settleTasks()
      let focused = try #require(screen.window.firstResponder as? NSButton)
      #expect(focused.title == "Renamed session")
      #expect(focused.accessibilityPerformPress())
      #expect(opened.last == "reordered 110")
      root.apply(list(nil), in: .init())
      await screen.settleTasks()
      #expect(!focused.isEnabled && !focused.accessibilityPerformPress())
      let mounted = screen.allViews.filter { $0 is MacPressButton }.count
      #expect(mounted > 0 && mounted < rows.count)
    }

    @Test("Custom text sizes and right-to-left reading retain the adaptive sessions table")
    func adaptiveSessions() throws {
      let state = UsageViewState(sessions: Array(sessions.prefix(3)))
      let actions = UsageActions(formatCost: { String(describing: $0) })
      let page = UsageView(state: state, actions: actions)
      let root = page.makeView()
      let screen = OffscreenWindow(root, width: 900, height: 1_100)
      defer { screen.close() }
      let normal = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      let initialHeight = normal.rowHeight
      for (direction, size) in [
        (InterfaceDirection.rightToLeft, InterfaceTextSize.large),
        (.leftToRight, .init(scale: 2)),
      ] {
        var environment = NativeViewContext()
        environment.layoutDirection = direction
        environment.dynamicTypeSize = size
        page.update(root, in: environment)
        screen.settle()
        let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
        #expect(table.userInterfaceLayoutDirection == direction)
        let button = try #require(screen.allViews.compactMap { $0 as? MacPressButton }.first)
        #expect(button.alignment == (direction == .rightToLeft ? .right : .left))
        if size.isAccessibilitySize { #expect(table.rowHeight > initialHeight) }
      }
    }

    @Test("The regular table follows all five column sort descriptors")
    func sortedColumns() throws {
      let rows = Array(sessions.prefix(4))
      let sort = EditedValue([KeyPathComparator(\UsageSessionRow.updatedAt, order: .reverse)])
      let screen = OffscreenWindow(
        MacUsageSessionsTable(
          sessions: rows, order: sort.binding, open: nil
        ).makeView(), width: 780, height: 280)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      for (field, column) in zip(MacUsageSessionsTable.Column.allCases, table.tableColumns) {
        let descriptor = try #require(column.sortDescriptorPrototype)
        table.sortDescriptors = [descriptor]
        #expect(sort.value == [field.comparator])
        let reversed = try #require(descriptor.reversedSortDescriptor as? NSSortDescriptor)
        table.sortDescriptors = [reversed]
        var expected = field.comparator
        expected.order = .reverse
        #expect(sort.value == [expected])
      }
    }
  }
#endif
