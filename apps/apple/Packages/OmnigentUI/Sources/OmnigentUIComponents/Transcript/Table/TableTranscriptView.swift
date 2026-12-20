import OmnigentPlatform

#if os(macOS) || os(iOS)
  import Observation

  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  #if os(macOS)
    /// The list's AppKit side.
    typealias TranscriptListController = TranscriptTableController
  #else
    /// The list's UIKit side.
    typealias TranscriptListController = TranscriptCollectionController
  #endif

  /// The reusable AppKit and UIKit transcript, including navigation, paging and scroll overlays.
  final class TableTranscriptView: NativeLayoutView {
    private let controller = TranscriptListController()
    private lazy var updates = TranscriptTableUpdates(controller: controller)
    private let rowsLayout = TranscriptLayoutMemo()
    private let environmentRelay = TranscriptEnvironmentRelay()
    private let pacer = TranscriptRowsPacer()
    private let pill = TranscriptTablePill()
    private let rail = TurnRailModel()
    private let keys = TranscriptTableKeys()
    private let topTracker = ScrollTopTracker()
    private let navigationWatch = NativeObservation()
    private let historyWatch = NativeObservation()
    private let focusWatch = NativeObservation()
    private let plan = NativeSlot(frame: .zero)
    private var focusRequest: TranscriptMessageFocus?
    private var previous: ConversationViewState?
    private var latestRequest: Int?
    private var inputs: TranscriptTableInputs?
    private var context = NativeViewContext()
    private var wrapsObserver: NativeDefaultsObservation?
    private var wrapsCode = true

    #if os(macOS)
      private let navigation = MacTranscriptNavigation.Buttons(frame: .zero)
      private let selection = TranscriptSelectionPopup(frame: .zero)
      private var list: NativeView { controller.scrollView }
    #else
      private let navigation = MobileTranscriptNavigation.Buttons(frame: .zero)
      private let cornerShade = StatusCornerShade()
      private var list: NativeView { controller.collectionView }
    #endif

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(list)
      addSubview(plan)
      addSubview(navigation)
      plan.sizeDidChange = { [weak self] in self?.requestLayout() }
      #if os(macOS)
        addSubview(selection)
        let action = NSAccessibilityCustomAction(name: "Jump to the first message") { [weak self] in
          self?.controller.jumpToTop()
          return true
        }
        setAccessibilityCustomActions([action])
      #else
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: "Jump to the first message") { [weak self] _ in
            self?.controller.jumpToTop()
            return true
          }
        ]
      #endif
      attachmentDidChange = { [weak self] attached in
        guard let self else { return }
        if !attached { self.controller.saveReadingPlace() }
        self.setShown(attached && !self.context.isTabContentHidden)
      }
    }

    isolated deinit {
      #if os(iOS)
        controller.dismissQuote()
      #endif
      controller.saveReadingPlace()
      updates.detach()
    }

    func show(
      state: ConversationViewState, liveRows: LiveTranscriptRows?, actions: ConversationActions,
      scrollToLatestRequest: Int, in context: NativeViewContext
    ) {
      let actions = environmentRelay.publish(actions)
      var values = environmentRelay.context(in: context)
      values.transcriptDisclosures = controller.disclosures
      values.applyReadingStyle(context.transcriptAppearance, hasHinge: context.hasDeviceHinge)
      #if os(macOS)
        values.transcriptTableViewport = controller.tableViewport
        selection.apply(values, feed: controller.scrollFeed)
        controller.setReadByAssistiveClient(
          values.accessibilityVoiceOverEnabled || values.accessibilitySwitchControlEnabled)
        wantsLayer = true
        layer?.backgroundColor =
          values.transcriptAppearance.isCLI ? values.cliPalette.canvas.platformColor.cgColor : nil
      #else
        backgroundColor =
          values.transcriptAppearance.isCLI ? values.cliPalette.canvas.platformColor : .clear
      #endif
      identify("transcript-\(state.header.id)")
      observeLineWrapping(in: values.settingsDefaults)
      self.context = values
      publishAppearance()
      historyWatch.bind {
        let current = liveRows?.applyingHistory(to: state) ?? state
        return Page(
          isLoading: current.isLoadingHistory, reads: current.historyReads,
          hasMore: current.hasMoreHistory)
      } update: { [weak self] page in
        var current = state
        current.isLoadingHistory = page.isLoading
        current.historyReads = page.reads
        current.hasMoreHistory = page.hasMore
        self?.display(current, liveRows: liveRows, actions: actions, request: scrollToLatestRequest)
      }
    }

    private struct Page: Equatable {
      var isLoading: Bool
      var reads: Int
      var hasMore: Bool
    }

    private func observeLineWrapping(in defaults: UserDefaults) {
      guard wrapsObserver == nil || defaults !== context.settingsDefaults else { return }
      wrapsCode = defaults.object(forKey: codeBlockWordWrapKey) as? Bool ?? true
      let save = { (wraps: Bool) in defaults.set(wraps, forKey: codeBlockWordWrapKey) }
      #if os(macOS)
        controller.environment.saveToolCodeWrap = save
      #else
        controller.textStyle.setCodeWrap = save
      #endif
      wrapsObserver = NativeDefaultsObservation(defaults) { [weak self] in
        self?.preferenceChanged()
      }
    }

    private func preferenceChanged() {
      let wraps = context.settingsDefaults.object(forKey: codeBlockWordWrapKey) as? Bool ?? true
      guard wraps != wrapsCode else { return }
      wrapsCode = wraps
      publishAppearance()
    }

    private func publishAppearance() {
      #if os(macOS)
        if controller.environment.toolCodeWraps != wrapsCode {
          controller.environment.toolCodeWraps = wrapsCode
        }
        if !context.isTabContentHidden { controller.environment.values = context }
      #else
        controller.environmentChanged(context, wrapsCode: wrapsCode)
      #endif
    }

    private func setShown(_ visible: Bool) {
      guard let inputs, previous == nil || visible != controller.isShown else { return }
      inputs.setShown(visible)
    }

    private func display(
      _ state: ConversationViewState, liveRows: LiveTranscriptRows?, actions: ConversationActions,
      request: Int
    ) {
      let sessionChanged = previous?.header.id != state.header.id
      if sessionChanged {
        focusRequest = nil
        pacer.release()
      }
      let cli = context.transcriptAppearance.isCLI
      let inputs = TranscriptTableInputs(
        state: state, liveRows: liveRows, pacer: pacer, layout: rowsLayout,
        controller: controller, actions: actions, rail: rail, keys: keys, isCLI: cli)
      self.inputs = inputs
      wireController(state, liveRows: liveRows)
      updates.update(inputs, environment: context)
      setShown(!context.isTabContentHidden)
      if !cli, let section = state.section("todos"), !section.details.isEmpty {
        let current = PlanCard(section: section)
        if let view = plan.content, !sessionChanged {
          current.update(view, in: context)
        } else {
          plan.content = current.makeView(in: context)
        }
      } else {
        plan.content = nil
      }
      if let previous, !sessionChanged {
        if latestRequest != request
          || TranscriptSends(state).hasNewSend(since: TranscriptSends(previous))
        {
          jumpToLatest()
        }
        if !state.isLoadingHistory,
          previous.isLoadingHistory || previous.historyReads != state.historyReads
        {
          controller.olderHistoryEnded()
        }
      }
      previous = state
      latestRequest = request
      navigationWatch.observe { [weak self] in self?.updateNavigation() }
      focusWatch.observe { [weak self] in self?.updateFocus() }
      requestLayout()
    }

    #if os(iOS)
      @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        let active = gesture.state == .began || gesture.state == .changed
        topTracker.hover(active && gesture.location(in: self).y < ScrollTopReveal.band)
      }

      override var keyCommands: [UIKeyCommand] {
        guard keys.hasUserMessages, !context.isTabContentHidden else { return [] }
        return [
          UIKeyCommand(
            input: UIKeyCommand.inputUpArrow, modifierFlags: [.command, .alternate],
            action: #selector(previousMessage)),
          UIKeyCommand(
            input: UIKeyCommand.inputDownArrow, modifierFlags: [.command, .alternate],
            action: #selector(nextMessage)),
        ]
      }
      @objc private func previousMessage() { controller.step(.previous) }
      @objc private func nextMessage() { controller.step(.next) }
    #endif

    override func arrange(in rect: CGRect) {
      let metrics = TranscriptTableTextMetrics(
        width: rect.width, layoutWidth: context.layoutWidth,
        maxWidth: context.transcriptAppearance.contentWidth.maxWidth,
        hasHinge: context.hasDeviceHinge, isRightToLeft: context.isRightToLeft)
      let height = plan.contentSizeThatFits(width: metrics.columnWidth).height
      #if os(iOS)
        var edges = safeAreaInsets
        let corner = context.hasDeviceHinge ? topCornerOcclusions.max { $0.maxY < $1.maxY } : nil
        cornerShade.show(corner, above: list, in: context)
        if let corner { edges.top = max(edges.top, corner.maxY) }
      #else
        let edges = safeAreaInsets
      #endif
      let top = height > 0 ? edges.top + Theme.Spacing.small : 0
      plan.place(in: CGRect(x: metrics.columnX, y: top, width: metrics.columnWidth, height: height))
      let area = rect.insetBy(dx: 0, dy: 0)
      let remaining = CGRect(
        x: area.minX, y: top + height, width: area.width,
        height: max(0, area.height - top - height))
      list.place(in: remaining)
      navigation.place(in: remaining)
      #if os(macOS)
        selection.place(in: remaining)
      #endif
      let rtl = context.isRightToLeft
      let left = context.hasDeviceHinge ? 0 : edges.left
      let right = context.hasDeviceHinge ? 0 : edges.right
      controller.setInsets(
        ContentInsets(
          top: max(0, edges.top - remaining.minY), leading: rtl ? right : left,
          bottom: edges.bottom,
          trailing: rtl ? left : right))
    }

  }

  extension TableTranscriptView {
    private func updateFocus() {
      guard let content = inputs, let focus = context.transcriptFocus,
        focus.messageID(in: content.state.header.id) != nil
      else {
        focusRequest = nil
        return
      }
      _ = content.keys.focusedRevision
      var state = content.state
      if let displayed = controller.state, displayed.header.id == state.header.id {
        state.rows = displayed.rows
        state.revision = displayed.revision
      } else {
        state.rows = []
        state.revision = 0
      }
      let rows = content.rows(for: state)
      let request = TranscriptMessageFocus(
        state: state, pages: content.actions.loadOlder != nil,
        locate: content.locator(for: state, rows: rows),
        readRows: { [liveRows = content.liveRows, state = content.state] in
          liveRows?.read() ?? (rows: state.rows, revision: state.revision)
        },
        loadOlder: { [actions = content.actions] in actions.loadOlder?() },
        show: { [weak controller] in controller?.show($0, at: .center) })
      if focusRequest == nil { focusRequest = request }
      focusRequest?.update(request, focus: focus)
    }

    private func updateNavigation() {
      guard let inputs else { return }
      let state = inputs.state
      let hasMore = state.hasMoreHistory && inputs.actions.loadOlder != nil
      let rail = TurnRail(
        model: rail,
        jump: { [weak controller, focus = context.transcriptFocus] id in
          focus?.flash(id)
          #if os(macOS)
            controller?.show(id, at: .top, animated: true)
          #else
            controller?.show(id, at: .top)
          #endif
        },
        preview: { [weak controller] id in controller?.model.responsePreview(after: id) ?? "" },
        loadOlder: { [weak controller] in controller?.requestOlder() })
      #if os(macOS)
        MacTranscriptNavigation(
          rail: rail, model: pill, feed: controller.scrollFeed, keys: keys,
          step: { [weak controller] in controller?.step($0) }, hasMoreHistory: hasMore,
          isLoading: state.isLoadingHistory,
          first: { [weak controller] in controller?.jumpToTop() },
          latest: { [weak self] in self?.jumpToLatest() }, tracker: topTracker
        ).apply(navigation, in: context)
      #else
        MobileTranscriptNavigation(
          rail: rail, tracker: topTracker, hasMoreHistory: hasMore,
          isLoading: state.isLoadingHistory,
          first: { [weak controller] in controller?.jumpToTop() }, pill: pill, keys: keys,
          previous: { [weak controller] in controller?.step(.previous) },
          next: { [weak controller] in controller?.step(.next) },
          latest: { [weak self] in self?.jumpToLatest() }
        ).apply(navigation, in: context)
      #endif
    }

    private func jumpToLatest() {
      #if os(macOS)
        controller.jumpToLatest(animated: true)
      #else
        controller.jumpToLatest()
      #endif
    }

    /// Hands the controller the callbacks that reach this view's state.
    private func wireController(_ state: ConversationViewState, liveRows: LiveTranscriptRows?) {
      let focus = context.transcriptFocus
      let readingPlace = context.transcriptReadingPlace
      let reduceMotion = context.accessibilityReduceMotion
      controller.readingPlace = readingPlace
      controller.linkedMessageID = { [focus, session = state.header.id] in
        focus?.messageID(in: session)
      }
      #if os(macOS)
        controller.animatesJumps = Theme.Motion.isEnabled && !reduceMotion
      #else
        controller.scrollFeed.offsetChanged = topTracker.scrolled
        controller.scrollFeed.scrollPhaseChanged = topTracker.phaseChanged
      #endif
      controller.sourceTopRow = { [liveRows, state] in
        (liveRows?.read().rows ?? state.rows).first?.id
      }
      controller.holdRows = { [pacer] in pacer.hold() }
      controller.releaseRows = { [pacer] in pacer.release() }
      controller.showPill = { [pill] in if pill.pill != $0 { pill.pill = $0 } }
      controller.visibleRowsChanged = { [rail] rows, visible in
        guard rail.turns.count >= 2 else { return }
        rail.setActive(in: rows, visible: visible)
      }
    }
  }

  @MainActor
  @Observable
  final class TranscriptTablePill {
    var pill = TranscriptFollow.Pill()
  }

  /// Whether the transcript has a second user message to move between, read by the message
  /// keys alone.
  @MainActor
  @Observable
  final class TranscriptTableKeys {
    var hasUserMessages = false
    struct Displayed: Equatable {
      let session: String
      let revision: UInt64
    }
    var focusedRevision: Displayed?
  }
#endif
