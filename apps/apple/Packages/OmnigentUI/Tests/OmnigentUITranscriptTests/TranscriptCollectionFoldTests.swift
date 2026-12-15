#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("UIKit work folds", .serialized)
  @MainActor
  struct TranscriptCollectionFoldTests {
    @Test(
      "A history fold reuses its UIKit button and creates detail content only while open",
      arguments: [false, true])
    func workedFold(regular: Bool) async throws {
      let conversation = collectionSession(turns: 0)
      conversation.state.rows = [
        TranscriptFixture.user("u1", "Short?"),
        TranscriptFixture.toolCall("t1"),
        TranscriptFixture.answer("a1", "Yes.", responseID: "resp-1"),
      ]
      let screen = try await collectionScreen(
        conversation,
        size: CGSize(width: regular ? 834 : 320, height: 840),
        layoutWidth: regular ? .regular : .compact)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      #expect(controller.cellKind(at: index) == .native(.worked))
      let cell = try #require(controller.realizedHost(at: index) as? TranscriptCollectionFoldView)
      let button = cell.button
      let closed = controller.model.height(at: index)
      #expect(button.accessibilityLabel == "1 step")
      #expect(button.accessibilityValue == "Collapsed")
      #expect(!cell.subviews.contains { $0 is TranscriptPieceSlot })
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(controller.model.height(at: index) > closed)
      #expect(button.accessibilityValue == "Expanded")
      let reused = TranscriptCollectionFoldView(
        style: controller.textStyle, disclosures: controller.disclosures)
      reused.show(
        controller.model.rows[index], version: controller.model.version(at: index),
        width: controller.model.width)
      #expect(reused.button.accessibilityValue == "Expanded")
      button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(cell.button === button)
      #expect(!cell.subviews.contains { $0 is TranscriptPieceSlot })
      #expect(controller.model.height(at: index) == closed)
    }

    @Test(
      "A reopened tool group uses the same buttons and copy actions inside its Worked fold",
      arguments: [393, 834])
    func nestedToolGroup(width: Int) async throws {
      let session = collectionSession(turns: 0)
      session.state.rows = completedToolRows
      let screen = try await collectionScreen(
        session, size: CGSize(width: CGFloat(width), height: 840),
        layoutWidth: width < 500 ? .compact : .regular)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .worked })
      let fold = try #require(controller.realizedHost(at: index) as? TranscriptCollectionFoldView)
      fold.button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      let wrapper = try #require(
        fold.subviews.compactMap { $0 as? TranscriptTableFoldToolGroup }.first)
      let toggle = wrapper.group.header.toggle
      #expect(toggle.accessibilityIdentifier == "tool-group-toggle-first")
      let collapsed = controller.model.height(at: index)
      toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      let expanded = controller.model.height(at: index)
      #expect(expanded > collapsed)
      let row = controller.model.rows[index]
      let version = controller.model.version(at: index)
      let tableWidth = controller.model.width
      let fitting = TranscriptCollectionFoldView(
        style: controller.textStyle, disclosures: controller.disclosures)
      fitting.show(row, version: version, width: tableWidth)
      #expect(fitting.idealHeight(at: tableWidth) == fold.idealHeight(at: tableWidth))
      let entry = try #require(
        screen.window.views(TranscriptCollectionShellView.self).first {
          $0.header.toggle.accessibilityIdentifier == "tool-toggle-first"
        })
      entry.header.toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(controller.model.height(at: index) > expanded)
      let copy = try #require(
        entry.header.toggle.accessibilityCustomActions?.first { $0.name == "Copy Output" })
      #expect(copy.actionHandler?(copy) == true)
      #expect(UIPasteboard.general.string == "Example output")
      fitting.show(row, version: version, width: tableWidth)
      try await checkRichFit(fitting, width: tableWidth, height: controller.model.height(at: index))
      try await checkReuse(fold, wrapper: wrapper, in: screen)
      try checkMirroredGroup(row, version: version, disclosures: controller.disclosures)
    }

    private var completedToolRows: [Row] {
      [
        TranscriptFixture.user("question"), TranscriptFixture.toolCall("first", title: "Read"),
        TranscriptFixture.toolResult("read-output", callID: "first", output: "Example output"),
        TranscriptFixture.toolCall("second", title: "Grep"),
        TranscriptFixture.toolResult("grep-output", callID: "second"),
        TranscriptFixture.answer("answer", "Done."),
      ]
    }

    @Test(
      "An older expanded tool's output keeps its following answer still while the viewport settles",
      arguments: [393, 834])
    func restoredOutputPosition(width: Int) async throws {
      let session = collectionSession(turns: 0)
      session.state.rows =
        TranscriptFixture.turns(20, startingAt: 100) + completedToolRows
        + TranscriptFixture.turns(20, startingAt: 200)
      let screen = try await collectionScreen(
        session, size: CGSize(width: CGFloat(width), height: 840),
        layoutWidth: width < 500 ? .compact : .regular)
      defer { screen.window.close() }
      let controller = screen.controller
      let answer = try #require(controller.model.rows.firstIndex { $0.id == "answer" })
      let fold = answer - 1
      guard case .segment(let entry) = controller.model.rows[fold].content,
        case .worked(_, _, let items, _) = entry.segment,
        case .tools(_, let entries) = items.first, let first = entries.first
      else {
        Issue.record("Missing completed tools before the answer")
        return
      }
      controller.disclosures.choice(WorkedFold.disclosureKey(items: items)).isExpanded = true
      controller.disclosures.choice(ToolGroupView.disclosureKey(entries)).isExpanded = true
      controller.disclosures.choice(first.disclosureKey).isExpanded = true
      controller.scrollViewWillBeginDragging(screen.list)
      if controller.measureAway(fold) { controller.noteHeights([fold]) }
      let answerY: CGFloat = 96
      screen.list.contentOffset.y = controller.frame(ofRow: answer).minY - answerY
      screen.list.layoutIfNeeded()
      let path = IndexPath(item: answer, section: 0)
      let cell = try #require(screen.list.cellForItem(at: path))
      #expect(abs(cell.convert(.zero, to: screen.window.window).y - answerY) < 1)
      controller.scrollViewDidEndDragging(screen.list, willDecelerate: false)
      await screen.settle()
      let settled = try #require(screen.list.cellForItem(at: path))
      #expect(abs(settled.convert(.zero, to: screen.window.window).y - answerY) < 1)
    }

    private func checkRichFit(
      _ fitting: TranscriptCollectionFoldView, width: CGFloat, height: CGFloat
    ) async throws {
      let window = try InProcessWindow(view: UIView(), width: width, height: 840)
      defer { window.close() }
      fitting.frame = CGRect(x: 0, y: 0, width: width, height: fitting.idealHeight(at: width))
      window.controller.view.addSubview(fitting)
      await window.settle()
      #expect(fitting.idealHeight(at: width) == height)
    }

    private func checkMirroredGroup(
      _ row: TranscriptTableRow, version: Int, disclosures: TranscriptDisclosures
    ) throws {
      let rtlStyle = textRowStyle {
        $0.dynamicTypeSize = .init(.accessibilityLarge)
        $0.layoutDirection = .rightToLeft
      }
      let rtlFold = TranscriptCollectionFoldView(
        style: rtlStyle, disclosures: disclosures)
      rtlFold.show(row, version: version, width: 320)
      let rtlGroup = try #require(
        rtlFold.subviews.compactMap { $0 as? TranscriptTableFoldToolGroup }.first)
      #expect(rtlGroup.group.frame.minX == 0)
      #expect(rtlGroup.group.frame.maxX < rtlGroup.bounds.width)
      #expect(
        rtlGroup.group.header.toggle.accessibilityIdentifier == "tool-group-toggle-first")
    }

    private func checkReuse(
      _ fold: TranscriptCollectionFoldView, wrapper: TranscriptTableFoldToolGroup,
      in screen: CollectionScreen
    ) async throws {
      fold.button.sendActions(for: .primaryActionTriggered)
      #expect(wrapper.superview == nil)
      fold.button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(wrapper.superview === fold)
      #expect(
        screen.window.views(TranscriptCollectionShellView.self).contains {
          $0.header.toggle.accessibilityIdentifier == "tool-toggle-first" && $0.header.expanded
        })
      fold.button.sendActions(for: .primaryActionTriggered)
      fold.didLeaveScreen()
      fold.button.sendActions(for: .primaryActionTriggered)
      #expect(wrapper.superview == nil)
      #expect(fold.subviews.contains { $0 is TranscriptTableFoldToolGroup })
    }

    @Test("A live fold follows its turn until the reader chooses and survives cell reuse")
    func liveFold() throws {
      let style = textRowStyle()
      let disclosures = TranscriptDisclosures()
      let view = TranscriptCollectionFoldView(style: style, disclosures: disclosures)
      func row(_ id: String, live: Bool) -> TranscriptTableRow {
        let step = TranscriptItem.activity(
          TranscriptFixture.activityRow(.error, id: id, title: "Step"))
        return TranscriptTableRow(
          .segment(
            SegmentEntry(
              segment:
                .worked(id: id, responseID: "r", items: [step], isLive: live), decorations: [:],
              duration: nil)))
      }
      view.show(row("first", live: true), version: 0, width: 320)
      #expect(view.button.accessibilityValue == "Expanded")
      view.show(row("first", live: false), version: 1, width: 320)
      #expect(view.button.accessibilityValue == "Collapsed")
      view.button.sendActions(for: .primaryActionTriggered)
      view.show(row("second", live: false), version: 0, width: 834)
      #expect(view.button.accessibilityValue == "Collapsed")
      view.show(row("first", live: false), version: 1, width: 834)
      #expect(view.button.accessibilityValue == "Expanded")
    }
  }

  extension TranscriptCollectionFoldTests {
    @Test("Mixed steps mirror their leading rule and keep rich fallback on rebinding")
    func mixedFallback() throws {
      let style = textRowStyle { $0.layoutDirection = .rightToLeft }
      let fold = TranscriptCollectionFoldView(style: style, disclosures: TranscriptDisclosures())
      let first = TranscriptItem.activity(TranscriptFixture.activityRow(.reasoning, id: "one"))
      func row(with next: ActivityKind) -> TranscriptTableRow {
        let second = TranscriptItem.activity(TranscriptFixture.activityRow(next, id: "two"))
        return TranscriptTableRow(
          .segment(
            .init(
              segment: .worked(
                id: "fold", responseID: "reply", items: [first, second], isLive: true),
              decorations: [:], duration: nil)))
      }
      fold.show(row(with: .reasoning), version: 1, width: 320)
      let content = try #require(fold.subviews.compactMap { $0 as? TranscriptWorkedContent }.first)
      let thought = try #require(content.subviews.compactMap { $0 as? MobileReasoningFold }.first)
      #expect(thought.frame.minX == 0)
      #expect(content.bounds.width - thought.frame.maxX == Theme.Spacing.medium)
      fold.show(row(with: .error), version: 2, width: 834)
      #expect(content.superview == nil)
      #expect(fold.subviews.contains { $0 is TranscriptPieceSlot })
    }

    @Test(
      "A mixed Worked fold keeps its ordered native controls and nested disclosures",
      arguments: [393, 834])
    func mixedWorked(width: Int) async throws {
      let session = collectionSession(turns: 0)
      var rows = completedToolRows
      rows.insert(
        TranscriptFixture.activityRow(
          .reasoning, id: "thought", summary: "Checking the inputs",
          details: [.init(id: "summary", title: "Thought", text: "Read the **example** source.")]),
        at: 1)
      session.state.rows = rows
      let screen = try await collectionScreen(
        session, size: CGSize(width: CGFloat(width), height: 840),
        layoutWidth: width < 500 ? .compact : .regular)
      defer { screen.window.close() }
      let fold = try #require(screen.window.views(TranscriptCollectionFoldView.self).first)
      fold.button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      let content = try #require(fold.subviews.compactMap { $0 as? TranscriptWorkedContent }.first)
      let thought = try #require(screen.window.views(MobileReasoningFold.self).first)
      let group = try #require(screen.window.views(TranscriptToolSummaryCell.self).first)
      let elements = try #require(content.accessibilityElements as? [UIView])
      #expect(elements.count == 2 && elements.first === thought && elements.last === group)
      #expect(thought.toggle.accessibilityIdentifier == "reasoning-toggle-thought")
      #expect(group.header.toggle.accessibilityIdentifier == "tool-group-toggle-first")
      let collapsed = content.height
      try #require(thought.toggle.accessibilityActivate())
      await screen.settle()
      #expect(thought.toggle.accessibilityValue == "Expanded" && content.height > collapsed)
      group.header.toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      let tool = try #require(
        screen.window.views(TranscriptCollectionShellView.self).first {
          $0.header.toggle.accessibilityIdentifier == "tool-toggle-first"
        })
      tool.header.toggle.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(tool.header.expanded)
      #expect(
        tool.header.toggle.accessibilityCustomActions?.contains { $0.name == "Copy Output" } == true
      )
      let height = fold.idealHeight(at: CGFloat(width))
      fold.button.sendActions(for: .primaryActionTriggered)
      #expect(content.window == nil)
      fold.button.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(content.superview === fold && thought.toggle.accessibilityValue == "Expanded")
      #expect(tool.header.expanded && fold.idealHeight(at: CGFloat(width)) == height)
    }
  }
#endif
