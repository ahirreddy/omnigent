#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// The collection transcript as what is around it changes size: the keyboard and composer
  /// below it, the window's width (rotation, split view, the iPad's sidebar) and the text size.
  @Suite("Transcript collection sizes", .serialized)
  @MainActor
  struct TranscriptCollectionSizesTests {
    private func pointSize(of label: UILabel) throws -> CGFloat {
      let font =
        unsafe label.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
      return try #require(font).pointSize
    }

    @Test(
      "Native CLI footers follow the transcript width, font size and VoiceOver settings",
      arguments: [LayoutWidth.compact, .regular])
    func cliTurnFooter(layout: LayoutWidth) async throws {
      let conversation = collectionSession(turns: 3)
      conversation.state.rows[1].createdAt = Date(timeIntervalSince1970: 86_400)
      let width: CGFloat = layout == .compact ? 393 : 1024
      let screen = try await collectionScreen(
        conversation, size: CGSize(width: width, height: 852), layoutWidth: layout)
      defer { screen.window.close() }
      screen.surroundings.appearance.style = .cli
      await screen.settle()
      #expect(screen.window.views(UICollectionView.self).contains { $0 === screen.list })
      let controller = screen.controller
      let index = try #require(controller.model.rows.firstIndex { $0.kind == .cliFooter })
      let row = controller.model.rows[index]
      guard case .block(let entry) = row.content, case .footer(_, let text) = entry.block else {
        Issue.record("Expected a settled turn footer")
        return
      }
      controller.show(row.id, at: .top)
      await screen.settle()
      #expect(controller.cellKind(at: index) == .native(.cliFooter))
      let view = try #require(controller.realizedHost(at: index) as? TranscriptCollectionCLIFooter)
      let label = try #require(view.subviews.compactMap { $0 as? UILabel }.first)
      #expect(label.text == text && label.isAccessibilityElement)
      let size = try pointSize(of: label)
      let height = view.idealHeight(at: width)
      let column = TranscriptTableCLIColumn(
        rowWidth: width, points: size, layoutWidth: layout,
        maxWidth: screen.surroundings.appearance.contentWidth.maxWidth,
        scale: controller.textStyle.scale)
      #expect(abs(label.frame.minX - column.leading) <= 1)
      #expect(abs(label.frame.width - column.width) <= 1)
      screen.surroundings.appearance.fontSize = 22
      await screen.settle()
      let larger = try pointSize(of: label)
      #expect(larger > size)
      #expect(view.idealHeight(at: width) > height)
      screen.surroundings.typeSize = .init(.accessibilityExtraLarge)
      await screen.settle()
      let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
      let expected = UIFontMetrics(forTextStyle: .body).scaledValue(for: 22, compatibleWith: traits)
      #expect(abs(try pointSize(of: label) - expected) < 1)
      screen.surroundings.voiceOver = true
      await screen.settle()
      #expect(controller.cellKind(at: index) == .native(.cliFooter))
      screen.surroundings.appearance.style = .chat
      await screen.settle()
      #expect(screen.window.views(UICollectionView.self).contains { $0 === screen.list })
      #expect(!screen.list.visibleCells.isEmpty)
    }

    @Test(
      "A pending measurement follows its message when a page arrives before the next layout pass")
    func pendingMeasurementAfterPrepend() async throws {
      let conversation = collectionSession(turns: 40)
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      let controller = screen.controller
      let oldIndex = try #require(controller.model.index(of: "a10"))
      let id = controller.model.rows[oldIndex].id
      let height = controller.offsets.height(of: oldIndex) + 39
      let needsLayout = controller.model.record(height, at: oldIndex)
      #expect(needsLayout)
      controller.noteNextPass(oldIndex)
      var paged = conversation.state
      paged.rows.insert(contentsOf: TranscriptFixture.turns(3, startingAt: 0), at: 0)
      paged.revision += 1
      let memo = TranscriptLayoutMemo()
      let rows = memo.tableRows(for: paged, isCLI: false, offersOlder: false)
      conversation.state = paged
      controller.update(
        rows: rows, state: paged, actions: ConversationActions(), isCLI: false,
        environment: NativeViewContext())
      let index = try #require(controller.model.index(of: id))
      #expect(index > oldIndex)
      await screen.settle()
      #expect(controller.offsets.height(of: index) == height)
    }

    @Test("A spent scroll budget still measures visible cells and leaves offscreen work for later")
    func expiredLookahead() async throws {
      let screen = try await collectionScreen(collectionSession(turns: 32))
      defer { screen.window.close() }
      let controller = screen.controller
      let top = controller.offsets.contentHeight / 2
      let height = screen.list.bounds.height
      for upward in [true, false] {
        controller.model.invalidateHeights()
        let shown = controller.rowsNeedingMeasure(from: top, to: top + height)
        let reach = height * TranscriptCollectionController.lookahead
        let nearby =
          upward
          ? controller.rowsNeedingMeasure(from: top - reach, to: top)
          : controller.rowsNeedingMeasure(from: top + height, to: top + height + reach)
        let outside = Set(nearby).subtracting(shown)
        try #require(!shown.isEmpty && !outside.isEmpty)
        _ = controller.measureRows(at: top, height: height, upward: upward, deadline: 0)
        #expect(shown.allSatisfy { !controller.model.needsMeasure(at: $0) })
        #expect(outside.allSatisfy { controller.model.needsMeasure(at: $0) })
      }
    }

    @Test("The first populated layout and rotation put the latest row above the decision dock")
    func firstLayoutClearsDock() async throws {
      let state = ConversationViewState(
        header: TranscriptFixture.header, rows: TranscriptFixture.turns(3, startingAt: 10),
        decisions: [PreviewData.codexCommand])
      let chat = ConversationScreen(
        state: state, composer: ComposerViewState(), draft: ComposerDraft(.constant("")),
        showsInspector: .constant(false), mode: .constant(.chat), actions: ConversationActions(),
        composerActions: ComposerActions(send: {})
      ) { _ in UIView() }.makeView(in: NativeViewContext().setting(\.layoutWidth, .compact))
      let window = try InProcessWindow(view: chat, width: 320, height: 740)
      defer { window.close() }
      let list = try #require(
        window.views(UICollectionView.self).first { $0.delegate is TranscriptCollectionController })
      let controller = try #require(list.delegate as? TranscriptCollectionController)
      for size in [
        CGSize(width: 320, height: 740), CGSize(width: 740, height: 320),
        CGSize(width: 375, height: 812),
      ] {
        window.window.frame.size = size
        window.window.layoutIfNeeded()
        for _ in 0..<2 {
          #expect(!list.visibleCells.isEmpty)
          #expect(abs(list.contentOffset.y - controller.maximumOffset) < 1)
          let bottom = list.convert(
            CGPoint(x: 0, y: controller.offsets.contentHeight), to: window.window
          ).y
          let dock = try window.element("decision-dock").accessibilityFrame
          #expect(
            dock.height > 0 && bottom <= dock.minY + 1, "Latest row ends at \(bottom), dock \(dock)"
          )
          await window.settle(.milliseconds(16))
        }
      }
    }

    @Test("The keyboard and a taller composer keep a follower at the end and a reader in place")
    func keyboardInsets() async throws {
      let conversation = collectionSession()
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      #expect(screen.isAtEnd)
      let resting = screen.controller.insets.bottom
      screen.surroundings.dock = 420
      await screen.settle()
      #expect(screen.controller.insets.bottom - resting > 300)
      #expect(screen.isAtEnd, "\(screen.offset) of \(screen.controller.maximumOffset)")
      screen.surroundings.dock = 80
      await screen.settle()
      #expect(screen.isAtEnd)
      await screen.drag(to: screen.offset - 500)
      let anchor = try #require(screen.controller.readingAnchor())
      screen.surroundings.dock = 420
      await screen.settle()
      #expect(screen.isReading(anchor))
      #expect(!screen.controller.follow.follows)
    }

    @Test("Turning the window keeps the row read and measures the rows on screen at the width")
    func rotationKeepsPlace() async throws {
      let conversation = collectionSession(turns: 16)
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      await screen.drag(to: screen.offset - 1400)
      let anchor = try #require(screen.controller.readingAnchor())
      let narrow = screen.controller.model.width
      let before =
        "\(screen.controller.insets) \(screen.controller.offsets.height(of: try #require(screen.controller.model.index(of: anchor.id))))"
      screen.window.window.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
      await screen.settle()
      let controller = screen.controller
      #expect(controller.model.width > narrow + 300)
      let now = try #require(controller.readingAnchor())
      #expect(now.id == anchor.id)
      let after =
        "\(controller.insets) \(controller.offsets.height(of: try #require(controller.model.index(of: anchor.id))))"
      #expect(
        abs(now.fraction - anchor.fraction) < 0.05,
        "\(now) vs \(anchor); before \(before), after \(after); \(controller.remeasured)")
      for index in controller.visibleRange {
        #expect(!controller.model.needsMeasure(at: index), "row \(index)")
      }
      screen.window.window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
      await screen.settle()
      #expect(controller.readingAnchor()?.id == anchor.id)
    }

    @Test("A larger text size measures the rows again, and the reader keeps their row")
    func dynamicType() async throws {
      let conversation = collectionSession(turns: 16)
      let screen = try await collectionScreen(conversation)
      defer { screen.window.close() }
      await screen.drag(to: screen.offset - 1400)
      let anchor = try #require(screen.controller.readingAnchor())
      let controller = screen.controller
      let row = try #require(controller.model.index(of: anchor.id))
      let before = controller.model.height(at: row)
      screen.surroundings.typeSize = .init(.accessibilityLarge)
      await screen.settle(.milliseconds(300))
      #expect(controller.model.height(at: row) > before * 1.2)
      #expect(controller.readingAnchor()?.id == anchor.id)
      for index in controller.visibleRange {
        #expect(!controller.model.needsMeasure(at: index), "row \(index)")
      }
    }

    @Test(
      "An iPad's long transcript with its turn rail opens, follows and takes a sidebar's width",
      .timeLimit(.minutes(1)))
    func padWidths() async throws {
      let conversation = collectionSession(turns: 150)
      let screen = try await collectionScreen(
        conversation, size: CGSize(width: 820, height: 1180), layoutWidth: .regular)
      defer { screen.window.close() }
      await screen.rest()
      let controller = screen.controller
      #expect(screen.isAtEnd, "\(screen.offset) of \(controller.maximumOffset)")
      await screen.drag(to: screen.offset - 2500)
      let anchor = try #require(controller.readingAnchor())
      // The sidebar shows, then hides: the detail narrows and widens.
      screen.window.window.frame = CGRect(x: 0, y: 0, width: 500, height: 1180)
      await screen.settle()
      #expect(controller.readingAnchor()?.id == anchor.id)
      screen.window.window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
      await screen.rest()
      #expect(controller.readingAnchor()?.id == anchor.id)
      for index in controller.visibleRange {
        #expect(!controller.model.needsMeasure(at: index), "row \(index)")
      }
    }
  }

  extension TranscriptCollectionSizesTests {
    @Test(
      "A plan only takes its own height above a retained collection",
      arguments: [
        LayoutWidth.compact, .regular,
      ])
    func planBarViewport(layoutWidth: LayoutWidth) async throws {
      let conversation = collectionSession(turns: 0)
      let screen = try await collectionScreen(
        conversation, size: CGSize(width: layoutWidth == .compact ? 393 : 1024, height: 852),
        layoutWidth: layoutWidth)
      defer { screen.window.close() }
      let list = screen.list
      let controller = screen.controller
      let plainHeight = controller.visibleHeight
      #expect(plainHeight > list.bounds.height / 2)
      conversation.append(TranscriptFixture.user("another-turn"))
      await screen.settle()
      #expect(controller.model.index(of: "another-turn") != nil)
      #expect(abs(controller.visibleHeight - plainHeight) < 1)
      conversation.state.sections = [
        EventSection(
          id: "todos", title: "Plan", summary: "",
          details: [.init(id: "step", title: "Review", text: "Check the changes")])
      ]
      await screen.settle()
      let card = try #require(screen.window.views(MobilePlanCardView.self).first)
      let viewport = try #require(list.superview)
      let frame = card.convert(card.bounds, to: viewport)
      #expect(frame.minY >= viewport.safeAreaInsets.top)
      #expect(abs(frame.maxY - list.frame.minY) < 1)
      #expect(plainHeight - controller.visibleHeight >= frame.height)
      #expect(controller.visibleHeight > plainHeight / 2)
      conversation.state.sections.removeAll()
      await screen.settle()
      #expect(abs(controller.visibleHeight - plainHeight) < 1)
      #expect(screen.window.views(UICollectionView.self).contains { $0 === list })
    }
  }
  extension TranscriptCollectionSizesTests {
    @Test(
      "Historical CLI messages preserve text selections, links and VoiceOver actions",
      arguments: [LayoutWidth.compact, .regular])
    func cliMessageCells(layout: LayoutWidth) async throws {
      let conversation = collectionSession(turns: 8)
      conversation.state.rows[1].text = "Read **this** [note](https://example.com/note)."
      conversation.state.rows[3].text = "Before\n\n```swift\nlet count = 3\n```"
      conversation.state.rows[4].awaitingAgentSince = Date()
      conversation.state.rows[5].isStreaming = true
      let width: CGFloat = layout == .compact ? 393 : 1024
      var replies = [String]()
      var actions = ConversationActions()
      actions.replyWithSelection = { replies.append($0) }
      let screen = try await collectionScreen(
        conversation, actions: actions,
        size: CGSize(width: width, height: 852), layoutWidth: layout)
      defer { screen.window.close() }
      screen.surroundings.appearance = TranscriptAppearance(style: .cli, outputRendering: .styled)
      await screen.settle()
      let controller = screen.controller
      let prompt = try #require(controller.model.index(of: "u10"))
      let answer = try #require(controller.model.index(of: "a10"))
      controller.show("a10", at: .top)
      await screen.settle()
      #expect(controller.cellKind(at: prompt) == .cliText(.userMessage))
      #expect(controller.cellKind(at: answer) == .cliText(.answer))
      for id in ["a11", "u12", "a12", "a-last"] {
        let index = try #require(controller.model.index(of: id))
        #expect(controller.cellKind(at: index) == .hosted(controller.model.rows[index].kind))
      }
      try checkSelectionAndReply(controller, answer: answer, width: width)
      #expect(replies == ["note", conversation.state.rows[1].text])
      screen.surroundings.appearance.outputRendering = .rich
      await screen.settle()
      #expect(controller.cellKind(at: answer) == .hosted(.answer))
      #expect(controller.cellKind(at: prompt) == .cliText(.userMessage))
      screen.surroundings.voiceOver = true
      await screen.settle()
      #expect(controller.cellKind(at: prompt) == .hosted(.userMessage))
    }

    private func checkSelectionAndReply(
      _ controller: TranscriptCollectionController, answer: Int, width: CGFloat
    ) throws {
      let cell = try #require(
        controller.realizedHost(at: answer) as? TranscriptCollectionCLIMessage)
      var pool = controller.pool
      pool.keep { _ in false }
      pool.spareLimit += 1
      pool.park(cell)
      #expect(pool.take(id: "another-answer", kind: .cliText(.answer)) === cell)
      let measurements = controller.measurements
      _ = controller.measureAway(answer)
      #expect(controller.measurements == measurements + 1)
      #expect(controller.measuringHosts[.cliText(.answer)] == nil)
      let stored = try #require(controller.model.heights.measurement(of: "a10"))
      #expect(stored.height == cell.idealHeight(at: width))
      let text = try #require(cell.textView.attributedText)
      #expect(text.string == "Read this note (https://example.com/note).")
      let word = try #require(text.string.range(of: "note"))
      let note = NSRange(word, in: text.string)
      let url = unsafe text.attribute(.link, at: note.location, effectiveRange: nil) as? URL
      #expect(url?.absoluteString == "https://example.com/note")
      cell.textView.selectedRange = note
      let row = controller.model.rows[answer]
      cell.show(row, version: controller.model.version(at: answer), width: width - 30)
      #expect(cell.textView.copiedText == "note")
      #expect(cell.textView.accessibilityIdentifier == "message-text-a10")
      let menu = try #require(
        cell.textView(cell.textView, editMenuForTextIn: note, suggestedActions: []))
      let group = try #require(menu.children.first as? UIMenu)
      let reply = try #require(
        group.children.compactMap { $0 as? UIAction }.first { $0.title == "Reply" })
      UIButton().sendAction(reply)
      let accessible = try #require(
        cell.textView.accessibilityCustomActions?.first { $0.name == "Reply" })
      #expect(accessible.actionHandler?(accessible) == true)
      let interaction = try #require(
        cell.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
      #expect(
        cell.contextMenuInteraction(interaction, configurationForMenuAtLocation: .zero) != nil)
      #expect(
        cell.contextMenuInteraction(
          interaction,
          configurationForMenuAtLocation:
            CGPoint(x: cell.textView.frame.midX, y: cell.textView.frame.midY)) == nil)
    }
  }
  extension TranscriptCollectionSizesTests {
    @Test("The hinged transcript uses the pane width once and keeps the composer inset")
    func hingedViewport() async throws {
      let surroundings = CollectionSurroundings()
      let host = CollectionHost(
        conversation: collectionSession(turns: 2), surroundings: surroundings, actions: .init(),
        context: NativeViewContext().setting(\.hingePosture, .fullyOpen), trailing: 80)
      let window = try InProcessWindow(controller: host, width: 760, height: 550)
      defer { window.close() }
      await window.settle(.milliseconds(300))
      let list = try #require(
        window.views(UICollectionView.self).first { $0.delegate is TranscriptCollectionController })
      let controller = try #require(list.delegate as? TranscriptCollectionController)
      #expect(controller.insets.left == 0 && controller.insets.right == 0)
      #expect(controller.model.width == list.bounds.width)
      #expect(controller.insets.bottom >= surroundings.dock)
    }
  }
#endif
