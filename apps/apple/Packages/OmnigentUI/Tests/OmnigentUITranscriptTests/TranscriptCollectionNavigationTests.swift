#if os(iOS)
  import Observation
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptCollectionScrollingTests {
    @Test("Native message navigation keeps the arrow order and steps through user messages")
    func mobileMessageControls() async throws {
      let screen = try await collectionScreen(collectionSession(turns: 40))
      defer { screen.window.close() }
      await screen.drag(to: screen.controller.maximumOffset / 2)
      let stepper = try #require(
        screen.window.views(UIView.self).first {
          $0.accessibilityIdentifier == "transcript-message-stepper"
        })
      let buttons = try #require(stepper.accessibilityElements as? [UIButton])
      #expect(buttons.map(\.accessibilityLabel) == ["Previous user message", "Next user message"])
      let earlier = try #require(buttons.first)
      let later = try #require(buttons.last)
      let navigation = try #require(stepper.superview)
      let ordered = try #require(navigation.accessibilityElements as? [UIButton])
      #expect(
        ordered.map(\.accessibilityLabel) == [
          "Jump to the first message", "Previous user message", "Next user message",
          "Jump to latest message",
        ])
      let first = try #require(ordered.first)
      #expect(first.accessibilityIdentifier == "transcript-jump-top")
      #expect(first.frame.midX == navigation.bounds.midX)
      let space = CGPoint(x: stepper.frame.midX, y: stepper.frame.minY + earlier.frame.maxY + 1)
      #expect(navigation.hitTest(space, with: nil) == nil)
      await screen.drag(to: screen.offset + 50)
      #expect(navigation.hitTest(first.center, with: nil) == nil)
      await screen.drag(to: screen.offset - 50)
      #expect(first.isEnabled && !first.isHidden && first.isUserInteractionEnabled)
      let before = screen.offset
      earlier.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(screen.offset < before - 10)
      let previous = screen.offset
      later.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(screen.offset > previous + 10)
    }

    @Test("Mounting a measured row preserves its content until the environment changes")
    func mountMeasuredRow() {
      let source = TranscriptTableEnvironment()
      source.values = NativeViewContext()
      let row = TranscriptCollectionRowEnvironment(source)
      let events = HostLog()
      withObservationTracking {
        _ = row.values
      } onChange: {
        MainActor.assumeIsolated { events.add("refresh") }
      }
      row.setMounted(true)
      row.setMounted(false)
      row.setMounted(true)
      #expect(events.entries.isEmpty)
      source.values?.locale = Locale(identifier: "ja")
      #expect(events.entries == ["refresh"])
    }

    @Test("A cached hosted row refreshes its environment on measurement and scrollback")
    func cachedRowEnvironment() throws {
      let source = TranscriptTableEnvironment()
      var values = NativeViewContext()
      source.values = values
      let row = TranscriptCollectionRowEnvironment(source)
      let events = HostLog()
      func observe(_ name: String) {
        withObservationTracking {
          _ = row.values
        } onChange: {
          MainActor.assumeIsolated { events.add(name) }
        }
      }

      row.setMounted(true)
      observe("visible")
      row.setMounted(false)
      row.setMounted(true)
      #expect(events.entries.isEmpty)
      row.setMounted(false)
      values.layoutWidth = .regular
      source.values = values
      #expect(events.entries == ["visible"])

      observe("cached")
      let opened = HostLog()
      values.openURL = { url in
        opened.add(url.absoluteString)
      }
      source.values = values
      #expect(events.entries == ["visible"])
      row.prepare()
      #expect(events.entries == ["visible", "cached"])
      #expect(row.values?.layoutWidth == .regular)

      observe("measured")
      values.locale = Locale(identifier: "ja")
      source.values = values
      row.setMounted(true)
      #expect(events.entries == ["visible", "cached", "measured"])
      let current = try #require(row.values)
      #expect(current.locale == values.locale)
      let url = try #require(URL(string: "sample-link:selection"))
      current.openURL(url)
      #expect(opened.entries == [url.absoluteString])
      observe("returned")
      values.dynamicTypeSize = .init(.accessibilityExtraExtraLarge)
      source.values = values
      #expect(events.entries == ["visible", "cached", "measured", "returned"])
    }

    @Test("An isolated locale change reaches the already mounted transcript cells")
    func cellLocale() async throws {
      let screen = try await collectionScreen(collectionSession())
      defer { screen.window.close() }
      let controller = screen.controller
      let current = screen.surroundings.locale
      let locale = Locale(identifier: current.identifier == "fr" ? "ja" : "fr")
      screen.surroundings.locale = locale
      await screen.settle()
      #expect(controller.environment.values?.locale == locale)
    }

    @Test("The kept collection reveals held rows immediately and updates its message navigation")
    func keptCollectionNavigation() async throws {
      let source = collectionSession(turns: 0)
      let live = LiveTranscriptRows { (rows: source.state.rows, revision: source.state.revision) }
      let controller = TranscriptCollectionController()
      let pacer = TranscriptRowsPacer(interval: .zero)
      let content = TranscriptTableInputs(
        state: LiveConversation.rowless(hasMore: false).state, liveRows: live,
        pacer: pacer, layout: TranscriptLayoutMemo(), controller: controller,
        actions: ConversationActions(), rail: TurnRailModel(), keys: TranscriptTableKeys(),
        isCLI: false)
      let updates = TranscriptTableUpdates(controller: controller)
      let window = try InProcessWindow(view: controller.collectionView)
      defer { window.close() }
      updates.update(content, environment: NativeViewContext())
      pacer.hold()
      source.append(TranscriptFixture.user("second"))
      await window.settle()
      #expect(controller.model.index(of: "second") == nil)
      #expect(content.rail.turns.map(\.id) == ["u-last"])
      #expect(!content.keys.hasUserMessages)

      pacer.release()
      content.setShown(false)
      await window.settle()
      #expect(controller.model.index(of: "second") == nil)
      content.setShown(true)
      #expect(controller.model.index(of: "second") != nil)
      #expect(controller.collectionView.numberOfItems(inSection: 0) == controller.model.rows.count)
      await window.settle()
      #expect(content.rail.turns.map(\.id) == ["u-last", "second"])
      #expect(content.keys.hasUserMessages)

      source.state.rows.removeLast()
      source.state.revision += 1
      await window.settle()
      #expect(controller.model.index(of: "second") == nil)
      #expect(content.rail.turns.map(\.id) == ["u-last"])
      #expect(!content.keys.hasUserMessages)

      pacer.hold()
      source.append(TranscriptFixture.user("detached"))
      pacer.release()
      updates.detach()
      await window.settle()
      #expect(controller.model.index(of: "detached") == nil)
      #expect(!content.keys.hasUserMessages)
    }

    @Test(
      "The UIKit working footer clears its status and height when streaming begins",
      arguments: [false, true])
    func workingFooter(regular: Bool) async throws {
      let conversation = collectionSession(turns: 1)
      conversation.state.header.status = .running
      let screen = try await collectionScreen(
        conversation, actions: pagingActions, size: CGSize(width: regular ? 834 : 320, height: 840),
        layoutWidth: regular ? .regular : .compact)
      defer { screen.window.close() }
      let controller = screen.controller
      let index = try #require(controller.model.index(of: TranscriptTableRow.footerID))
      let footer = try #require(controller.realizedHost(at: index) as? TranscriptWorkingFooterView)
      #expect(footer.isAccessibilityElement)
      #expect(footer.accessibilityLabel?.hasPrefix("Working") == true)
      #expect(footer.accessibilityIdentifier == "transcript-working")
      #expect(footer.idealHeight >= Theme.Control.target)
      conversation.state.rows[conversation.state.rows.count - 1].isStreaming = true
      conversation.state.revision += 1
      await screen.settle()
      let spacer = try #require(controller.realizedHost(at: index) as? TranscriptWorkingFooterView)
      #expect(!spacer.isAccessibilityElement && spacer.accessibilityIdentifier == nil)
      #expect(spacer.idealHeight == 1)
    }

    @Test(
      "History switches between an accessible action, progress and a spacer on phone and pad",
      arguments: [false, true])
    func nativeHistoryControls(regular: Bool) async throws {
      let conversation = collectionSession(turns: 0, hasMore: true)
      let screen = try await collectionScreen(
        conversation, actions: pagingActions,
        size: CGSize(width: regular ? 834 : 320, height: 840),
        layoutWidth: regular ? .regular : .compact)
      defer { screen.window.close() }
      let controller = screen.controller
      let view = try #require(controller.realizedHost(at: 0) as? TranscriptCollectionHistoryView)
      let button = try #require(try screen.window.element("load-older-messages") as? UIButton)
      #expect(button.isAccessibilityElement && button.accessibilityTraits.contains(.button))
      #expect(button.accessibilityLabel == "Load earlier messages")
      #expect(button.bounds.height >= 44)
      let before = log.entries.count
      button.sendActions(for: .primaryActionTriggered)
      #expect(log.entries.count == before + 1)
      conversation.state.isLoadingHistory = true
      await screen.settle()
      let progress = try #require(try screen.window.element("history-loading") as? UIStackView)
      #expect(
        progress.isAccessibilityElement
          && progress.accessibilityLabel == "Loading earlier messages…")
      #expect(button.superview == nil)
      button.sendActions(for: .primaryActionTriggered)
      #expect(log.entries.count == before + 1)
      let size = view.idealHeight(at: controller.model.width)
      screen.surroundings.typeSize = .init(.accessibilityExtraExtraExtraLarge)
      await screen.settle()
      #expect(view.idealHeight(at: controller.model.width) > size)
      conversation.state.hasMoreHistory = false
      conversation.state.isLoadingHistory = false
      await screen.settle()
      #expect(progress.superview == nil && view.subviews.isEmpty)
      #expect(
        view.idealHeight(at: controller.model.width)
          == TranscriptTableHeaderView.topPadding(isCLI: false))
      conversation.state.hasMoreHistory = true
      await screen.settle()
      #expect(button.superview === view && progress.superview == nil)
      #expect(button.bounds.width <= view.bounds.width)
      #expect(button.bounds.height > 44)
      screen.list.traitOverrides.layoutDirection = .rightToLeft
      screen.list.layoutIfNeeded()
      #expect(button.effectiveUserInterfaceLayoutDirection == .rightToLeft)
      conversation.state.rows = []
      conversation.state.revision += 1
      await screen.settle()
      #expect(controller.cellKind(at: 0) == .hosted(.header))
    }

    @Test(
      "The initial read hands its native progress header to populated history",
      arguments: [false, true])
    func restoringHeader(regular: Bool) async throws {
      let conversation = collectionSession(turns: 0)
      let messages = conversation.state.rows
      conversation.state.rows = []
      conversation.state.isHydrating = true
      #expect(
        !TranscriptTableHeader(isCLI: true, empty: conversation.state).usesNativeHistoryCell)
      #expect(
        !TranscriptTableHeader(history: .offersOlder, empty: conversation.state)
          .usesNativeHistoryCell)
      let screen = try await collectionScreen(
        conversation, actions: pagingActions,
        size: CGSize(width: regular ? 834 : 320, height: 840),
        layoutWidth: regular ? .regular : .compact)
      defer { screen.window.close() }
      let controller = screen.controller
      let view = try #require(controller.realizedHost(at: 0) as? TranscriptCollectionHistoryView)
      let indicator = try #require(
        try screen.window.element("transcript-loading") as? UIActivityIndicatorView)
      #expect(
        indicator.isAccessibilityElement
          && indicator.accessibilityLabel == EmptyTranscriptView.loadingTitle)
      #expect(indicator.isAnimating)
      for typeSize in [InterfaceTextSize.large, .init(.accessibilityExtraExtraExtraLarge)] {
        screen.surroundings.typeSize = typeSize
        await screen.settle()
        let width = controller.model.width
        let reference = controller.makeHost()
        reference.show(
          controller.model.rows[0], version: controller.model.version(at: 0), width: width)
        #expect(abs(reference.idealHeight(at: width) - view.idealHeight(at: width)) <= 1)
        #expect(indicator.frame.width <= width)
      }
      conversation.state.isHydrating = false
      conversation.state.rows = messages
      conversation.state.hasMoreHistory = true
      conversation.state.revision += 1
      await screen.settle()
      #expect(try screen.window.element("load-older-messages") is UIButton)
      #expect(indicator.window == nil && !indicator.isAnimating)
      #expect(controller.realizedHost(at: 0) === view)
    }

    @Test("Scrolling up reveals Jump to first message and two older pages land together")
    func jumpToFirst() async throws {
      let conversation = collectionSession(turns: 35)
      let screen = try await collectionScreen(conversation, actions: pagingActions)
      defer { screen.window.close() }
      conversation.state.hasMoreHistory = true
      await screen.settle()
      await screen.drag(to: screen.offset - 240)
      let before = try #require(screen.controller.readingAnchor())
      try await screen.window.activate("transcript-jump-top")
      #expect(log.entries == ["older"], "\(log.entries)")
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(2, startingAt: 5), at: 0)
      conversation.state.revision += 1
      conversation.state.historyReads += 1
      await screen.settle()
      #expect(screen.isReading(before))
      #expect(log.entries == ["older", "older"], "\(log.entries)")
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(2, startingAt: 1), at: 0)
      conversation.state.revision += 1
      conversation.state.historyReads += 1
      conversation.state.hasMoreHistory = false
      await screen.settle()
      #expect(abs(screen.offset - screen.controller.minimumOffset) <= 1)
      #expect(!screen.controller.follow.follows)
      #expect(!screen.controller.position.seeksTop)
    }

    @Test("A gesture takes over a pending jump, and a page without progress ends a later retry")
    func takeOverJumpToFirst() async throws {
      let conversation = collectionSession(turns: 35)
      let screen = try await collectionScreen(conversation, actions: pagingActions)
      defer { screen.window.close() }
      conversation.state.hasMoreHistory = true
      await screen.settle()
      let controller = screen.controller
      controller.jumpToTop()
      await screen.drag(to: screen.offset - 300)
      let before = try #require(controller.readingAnchor())
      conversation.state.rows.insert(contentsOf: TranscriptFixture.turns(2, startingAt: 5), at: 0)
      conversation.state.revision += 1
      conversation.state.historyReads += 1
      await screen.settle()
      #expect(screen.isReading(before))
      #expect(!controller.position.seeksTop)
      #expect(log.entries == ["older"], "\(log.entries)")
      controller.jumpToTop()
      conversation.state.historyReads += 1
      await screen.settle()
      #expect(abs(screen.offset - controller.minimumOffset) <= 1)
      #expect(!controller.position.seeksTop)
      #expect(log.entries == ["older", "older"], "\(log.entries)")
    }

    @Test("Jump to first joins a pending read that finishes without adding an older page")
    func joinPendingTopPage() async throws {
      let conversation = collectionSession(turns: 35)
      let screen = try await collectionScreen(conversation, actions: pagingActions)
      defer { screen.window.close() }
      conversation.state.hasMoreHistory = true
      conversation.state.isLoadingHistory = true
      await screen.settle()
      screen.controller.jumpToTop()
      screen.controller.jumpToTop()
      #expect(log.entries.isEmpty)
      conversation.state.isLoadingHistory = false
      conversation.state.historyReads += 1
      await screen.settle()
      #expect(log.entries.isEmpty)
      #expect(!screen.controller.position.seeksTop)
      #expect(abs(screen.offset - screen.controller.minimumOffset) <= 1)
    }
  }
  extension TranscriptCollectionScrollingTests {
    @Test("Foldable transcripts put messages close to the toolbar and composer")
    func hingedVerticalSpacing() {
      for posture in [HingePosture.closed, .fullyOpen] {
        let style = textRowStyle { $0.hingePosture = posture }
        let history = TranscriptCollectionHistoryView(style: style, loadOlder: {})
        for (version, isCLI) in [false, true].enumerated() {
          history.show(
            TranscriptTableRow(.header(.init(isCLI: isCLI))), version: version, width: 500)
          #expect(history.idealHeight(at: 500) == 8)
        }
        let footer = TranscriptWorkingFooterView(style: style)
        footer.show(
          TranscriptTableRow(.footer(.init(working: .init(isBlocked: false)))), version: 0,
          width: 500)
        #expect(footer.idealHeight == footer.lineHeight + 8)
        footer.show(TranscriptTableRow(.footer(.init())), version: 1, width: 500)
        #expect(footer.idealHeight == 1)
      }
    }
  }
#endif
