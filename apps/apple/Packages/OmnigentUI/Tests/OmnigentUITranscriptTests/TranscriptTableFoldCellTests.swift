#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Worked folds and an empty header or footer drawn in AppKit cells in the table transcript:
  /// they size as SwiftUI's rows do, a fold opens and closes as SwiftUI's does, and the reader's
  /// choice outlasts the cell.
  @Suite("Transcript table fold cells", .serialized)
  @MainActor
  struct TranscriptTableFoldCellTests {
    static let width: CGFloat = 900

    init() {
      SystemSideEffects.reset()
    }

    struct Host: View {
      let conversation: LiveConversation

      var body: some View {
        TableTranscriptView(
          state: conversation.state, liveRows: nil, actions: ConversationActions(),
          scrollToLatestRequest: conversation.scrollRequest)
      }
    }

    private func environment(labelSize: CGFloat = TypeRamp.defaultBody)
      -> TranscriptTableEnvironment
    {
      let environment = TranscriptTableEnvironment()
      var values = EnvironmentValues()
      values.typeRamp = TypeRamp(body: labelSize)
      environment.values = values
      return environment
    }

    private func style(_ environment: TranscriptTableEnvironment) -> TranscriptTableTextStyle {
      let style = TranscriptTableTextStyle(environment: environment)
      style.refresh()
      return style
    }

    /// Fold `id`'s two steps; the reader's choice is kept by the first one's id.
    private static func steps(_ id: String) -> [TranscriptItem] {
      [
        .activity(TranscriptFixture.activityRow(.error, id: "\(id)-step-1", title: "A step")),
        .activity(
          TranscriptFixture.activityRow(.error, id: "\(id)-step-2", title: "Another step")),
      ]
    }

    private func fold(_ id: String = "f1", isLive: Bool = false) -> TranscriptTableRow {
      TranscriptTableRow(
        .segment(
          SegmentEntry(
            segment: .worked(id: id, responseID: "r1", items: Self.steps(id), isLive: isLive),
            decorations: [:], duration: 12)))
    }

    /// The height SwiftUI's row gives `row` in a hosted cell.
    private func hostedHeight(
      _ row: TranscriptTableRow, _ environment: TranscriptTableEnvironment
    ) -> CGFloat {
      let cell = TranscriptTableHostingCell.make(environment: environment)
      cell.show(row, version: 0, width: Self.width)
      return cell.idealHeight
    }

    @Test("History controls use native cells in both chat styles until a banner needs the header")
    func historyEligibility() {
      let conversation = ConversationViewState(header: TranscriptFixture.header)
      for isCLI in [false, true] {
        for history in [TranscriptTableHeader.History.none, .offersOlder, .loading] {
          var header = TranscriptTableHeader(isCLI: isCLI, history: history)
          let row = TranscriptTableRow(.header(header))
          #expect(TranscriptTableCellStyle.native.drawsNatively(row))
          #expect(!TranscriptTableCellStyle.hosted.drawsNatively(row))
          header.empty = conversation
          #expect(
            !TranscriptTableCellStyle.native.drawsNatively(TranscriptTableRow(.header(header))))
        }
        let section = EventSection(id: "todos", title: "Plan", summary: "")
        let plan = TranscriptTableHeader(isCLI: isCLI, plan: section)
        let superseded = TranscriptTableHeader(isCLI: isCLI, superseded: section)
        #expect(!TranscriptTableCellStyle.native.drawsNatively(TranscriptTableRow(.header(plan))))
        #expect(
          !TranscriptTableCellStyle.native.drawsNatively(TranscriptTableRow(.header(superseded))))
        let header = TranscriptTableRow.header(
          for: conversation, isCLI: isCLI, isEmpty: false, false)
        #expect(header.isCLI == isCLI)
      }
    }

    @Test("The AppKit working footer reuses its views and clears them as the answer starts")
    func workingFooter() throws {
      let style = TranscriptTableTextStyle(environment: environment())
      let view = TranscriptWorkingFooterView(style: style)
      func show(_ start: Date?, _ version: Int) {
        let footer = TranscriptTableFooter(working: .init(isBlocked: false, startedAt: start))
        view.show(TranscriptTableRow(.footer(footer)), version: version, width: 400)
      }
      show(nil, 1)
      let label = try #require(view.subviews.compactMap { $0 as? NSTextField }.first)
      #expect(label.stringValue == "Working")
      #expect(view.accessibilityIdentifier() == "transcript-working")
      #expect(view.idealHeight >= Theme.Control.target)
      show(Date().addingTimeInterval(-15), 2)
      #expect(label.stringValue.hasPrefix("Working · "))
      view.show(TranscriptTableRow(.footer(.init())), version: 3, width: 400)
      #expect(view.subviews.isEmpty && !view.isAccessibilityElement())
      #expect(view.idealHeight == 1)
      show(nil, 4)
      #expect(view.subviews.contains { $0 === label })
      #expect(view.accessibilityLabel() == "Working")
    }

    @Test("The reused history cell dispatches only the visible action and clears the loading state")
    func historyControls() throws {
      var requests = 0
      let textStyle = TranscriptTableTextStyle(environment: TranscriptTableEnvironment())
      let cli = TranscriptTableCLIStyle(environment: textStyle.environment, textStyle: textStyle)
      let cell = TranscriptTableHistoryCell(
        style: textStyle, cli: cli, folds: TranscriptTableFolds()
      ) { requests += 1 }
      var version = 0
      func show(_ history: TranscriptTableHeader.History, _ isCLI: Bool, width: CGFloat) {
        version += 1
        cell.show(
          TranscriptTableRow(.header(.init(isCLI: isCLI, history: history))),
          version: version, width: width)
      }
      for isCLI in [false, true] {
        let top = TranscriptTableHeaderView.topPadding(isCLI: isCLI)
        show(.none, isCLI, width: 320)
        #expect(cell.idealHeight == top)
        show(.offersOlder, isCLI, width: 320)
        let button = try #require(cell.subviews.compactMap { $0 as? NSButton }.first)
        #expect(!button.isHidden && button.accessibilityIdentifier() == "load-older-messages")
        #expect(button.frame.minY == top && abs(button.frame.midX - 160) <= 0.5)
        let initial = requests
        button.performClick(nil)
        #expect(requests == initial + 1)
        show(.loading, isCLI, width: 110)
        #expect(button.isHidden)
        _ = button.sendAction(button.action, to: button.target)
        #expect(requests == initial + 1)
        let spinner = try #require(cell.subviews.compactMap { $0 as? NSProgressIndicator }.first)
        let caption = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(!spinner.isHidden && spinner.accessibilityIdentifier() == "history-loading")
        #expect(spinner.frame.height > 0 && caption.frame.minY > spinner.frame.maxY)
        #expect(caption.frame.width <= 110 && caption.frame.height > 0)
        #expect(cell.idealHeight > caption.frame.maxY)
        show(.none, isCLI, width: 110)
        #expect(button.isHidden && spinner.isHidden && caption.isHidden)
        #expect(cell.idealHeight == top)
        show(.offersOlder, isCLI, width: 320)
        #expect(!button.isHidden && spinner.isHidden)
      }
    }

    @Test("A closed fold is as tall as SwiftUI's at each label size, an open one as well")
    func sizing() {
      for size in [TypeRamp.defaultBody, 20] {
        let environment = environment(labelSize: size)
        let cell = TranscriptTableFoldCell(
          style: style(environment), folds: TranscriptTableFolds(disclosures: .init()))
        cell.show(fold(), version: 0, width: Self.width)
        #expect(!cell.isExpanded)
        #expect(cell.itemsView == nil, "a closed fold hosts nothing")
        #expect(cell.idealHeight == hostedHeight(fold(), environment), "label size \(size)")
        cell.show(fold("f-live", isLive: true), version: 0, width: Self.width)
        #expect(cell.isExpanded, "open while its turn is live")
        #expect(
          cell.idealHeight == hostedHeight(fold("f-live", isLive: true), environment),
          "label size \(size), open")
      }
    }

    @Test("A SwiftUI row fitted without constraints is as tall as one sized by Auto Layout")
    func fitted() {
      let environment = environment()
      let activity = TranscriptTableRow(
        .segment(
          SegmentEntry(
            segment: .item(
              .activity(TranscriptFixture.activityRow(.error, id: "e1", title: "A failure"))),
            decorations: [:], duration: nil)))
      for row in [fold(), fold("f-live", isLive: true), activity] {
        let cell = TranscriptTableFittedCell(environment: environment)
        cell.show(row, version: 0, width: Self.width)
        #expect(cell.idealHeight == hostedHeight(row, environment), "\(row.id)")
      }
    }

    @Test("A press opens and closes the fold, and the reader's choice outlasts the cell")
    func toggles() throws {
      let environment = environment()
      let disclosures = TranscriptDisclosures()
      let folds = TranscriptTableFolds(disclosures: disclosures)
      let cell = TranscriptTableFoldCell(style: style(environment), folds: folds)
      var reports = 0
      cell.idealSizeChanged = { _ in reports += 1 }
      cell.show(fold(), version: 0, width: Self.width)
      let closed = cell.idealHeight
      let button = cell.button
      #expect(button.accessibilityRole() == .button)
      #expect(button.accessibilityLabel() == "2 steps")
      #expect(button.accessibilityIdentifier() == "worked-fold-f1-step-1")
      #expect(button.accessibilityValue() as? String == "Collapsed")
      #expect(button.toolTip == "Worked for 12s")
      #expect(button.accessibilityPerformPress())
      #expect(cell.isExpanded)
      #expect(button.accessibilityValue() as? String == "Expanded")
      // Kept where SwiftUI's fold reads it.
      #expect(disclosures.choice("worked-f1-step-1").isExpanded == true)
      #expect(reports == 1)
      let open = cell.idealHeight
      #expect(open > closed)
      #expect(try #require(cell.itemsView).frame.height > 0)
      // The cell shows another fold, then this one again: still open.
      cell.show(fold("f2"), version: 0, width: Self.width)
      #expect(!cell.isExpanded)
      #expect(cell.idealHeight == closed)
      cell.show(fold(), version: 0, width: Self.width)
      #expect(cell.isExpanded)
      #expect(cell.idealHeight == open)
      #expect(button.accessibilityPerformPress())
      #expect(!cell.isExpanded)
      #expect(cell.itemsView == nil)
      #expect(cell.idealHeight == closed)
    }

    @Test("In the table, folds and an empty footer take AppKit cells at their measured height")
    func cellKinds() async throws {
      let rows = [
        TranscriptFixture.user("u1", "Short?"),
        TranscriptFixture.toolCall("t1"),
        TranscriptFixture.answer("a1", "Yes.", responseID: "resp-1"),
      ]
      let conversation = LiveConversation(
        ConversationViewState(header: TranscriptFixture.header, rows: rows))
      let window = transcriptScreen(
        Host(conversation: conversation), width: Self.width, height: 900)
      defer { window.close() }
      try await letTasksRun(window, milliseconds: 200)
      let driver = TranscriptScrollDriver(screen: window)
      let table = try #require(driver.scrollView?.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      let foldIndex = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let footer = try #require(controller.model.index(of: TranscriptTableRow.footerID))
      for index in [foldIndex, footer] {
        let kind = controller.cellKind(at: index)
        guard case .native = kind else {
          Issue.record("row \(index) is \(kind)")
          continue
        }
        let cell = try #require(controller.realizedCell(at: index), "row \(index) is on screen")
        #expect(cell.kind == kind)
        #expect(controller.model.height(at: index) == cell.idealHeight)
      }
      let cell = try #require(
        controller.realizedCell(at: foldIndex) as? TranscriptTableFoldCell)
      let closed = table.rect(ofRow: foldIndex).height
      #expect(cell.button.accessibilityPerformPress())
      window.settle()
      #expect(table.rect(ofRow: foldIndex).height > closed, "the table took the open height")
      #expect(controller.model.height(at: foldIndex) == cell.idealHeight)
    }
  }
  extension TranscriptTableFoldCellTests {
    @Test(
      "The working footer uses an AppKit cell and the transcript’s resolved callout font",
      arguments: [DynamicTypeSize.small, .large, .accessibility3])
    func workingFooterFont(size: DynamicTypeSize) async throws {
      let conversation = LiveConversation(
        ConversationViewState(
          header: TranscriptFixture.header, rows: [TranscriptFixture.user("prompt", "Continue")]))
      conversation.state.header.status = .running
      let window = transcriptScreen(
        Host(conversation: conversation).dynamicTypeSize(size), width: 360)
      defer { window.close() }
      try await letTasksRun(window)
      let controller = try #require(TranscriptScrollDriver(screen: window).tableController)
      let index = try #require(controller.model.index(of: TranscriptTableRow.footerID))
      let view = try #require(controller.realizedCell(at: index) as? TranscriptWorkingFooterView)
      let caption = try #require(view.subviews.compactMap { $0 as? NSTextField }.first)
      let values = try #require(controller.textStyle.environment.values)
      #expect(values.dynamicTypeSize == size)
      let expected = Font.callout.monospacedDigit().resolve(in: values.fontResolutionContext)
      #expect(caption.font?.pointSize == expected.pointSize)
      #expect(caption.frame.height >= ceil(caption.font?.ascender ?? 0))
      #expect(view.accessibilityLabel()?.hasPrefix("Working") == true)
      #expect(controller.model.height(at: index) == view.idealHeight)
    }

    @Test("A historical Worked fold retains its native tool group, disclosure and output height")
    func nestedToolGroup() async throws {
      let window = transcriptScreen(
        Host(conversation: conversationWithToolGroup()), width: 540, height: 760)
      defer { window.close() }
      try await letTasksRun(window)
      let table = try #require(
        TranscriptScrollDriver(screen: window).scrollView?.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let cell = try #require(controller.realizedCell(at: index) as? TranscriptTableFoldCell)
      #expect(cell.button.accessibilityPerformPress())
      let tool = try #require(cell.itemsView as? TranscriptTableFoldToolGroup)
      let toggle = tool.group.header.toggle
      #expect(toggle.accessibilityIdentifier() == "tool-group-toggle-first")
      #expect(toggle.accessibilityValue() as? String == "Collapsed")
      #expect(tool.group.frame.minX == Theme.Spacing.medium)
      let closed = cell.idealHeight
      #expect(window.window.makeFirstResponder(toggle))
      try window.click(toggle)
      window.settle()
      #expect(toggle.accessibilityValue() as? String == "Expanded")
      let sizing = TranscriptTableFoldCell(style: cell.style, folds: cell.folds)
      let row = controller.model.rows[index]
      sizing.show(row, version: 0, width: 540)
      #expect(sizing.idealHeight == cell.idealHeight)
      let children = try #require(
        tool.group.subviews.compactMap { $0 as? TranscriptToolGroupChildren }.first)
      let first = try #require(children.cards.first as? TranscriptToolChildCard)
      #expect(first.header.toggle.accessibilityIdentifier() == "tool-toggle-first")
      let opened = cell.idealHeight
      #expect(opened > closed && table.rect(ofRow: index).height == opened)
      first.header.toggle.performClick(nil)
      window.settle()
      #expect(cell.idealHeight > opened && table.rect(ofRow: index).height == cell.idealHeight)
      sizing.show(row, version: 0, width: 540)
      #expect(
        sizing.idealHeight == cell.idealHeight, "a cached fitting cell follows the reader's choice")
      let menu = try #require(first.menu)
      try window.choose("Copy Output", in: menu)
      #expect(copiedText() == "Example output")
      #expect(controller.disclosures.madeChoice("tool-first") == true)
      #expect(cell.button.accessibilityPerformPress())
      #expect(cell.itemsView == nil)
      #expect(cell.button.accessibilityPerformPress())
      window.settle()
      let again = try #require(cell.itemsView as? TranscriptTableFoldToolGroup)
      #expect(again.group.header.toggle.accessibilityValue() as? String == "Expanded")
      #expect(table.rect(ofRow: index).height == cell.idealHeight && cell.idealHeight > opened)
      checkAdaptiveFold(row, folds: cell.folds)
    }

    private func conversationWithToolGroup() -> LiveConversation {
      let rows = [
        TranscriptFixture.user("question"), TranscriptFixture.toolCall("first", title: "Read"),
        TranscriptFixture.toolResult("first-output", callID: "first", output: "Example output"),
        TranscriptFixture.toolCall("second", title: "Grep"),
        TranscriptFixture.toolResult("second-output", callID: "second"),
        TranscriptFixture.answer("answer", "Done."),
      ]
      return LiveConversation(.init(header: TranscriptFixture.header, rows: rows))
    }

    private func checkAdaptiveFold(_ row: TranscriptTableRow, folds: TranscriptTableFolds) {
      let environment = self.environment()
      environment.values?.layoutDirection = .rightToLeft
      environment.values?.dynamicTypeSize = .accessibility2
      let adaptive = TranscriptTableFoldCell(style: style(environment), folds: folds)
      adaptive.show(row, version: 0, width: 320)
      #expect(adaptive.itemsView is TranscriptTableFoldItemsView && adaptive.idealHeight > 0)
    }
  }
#endif
