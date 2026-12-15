#if os(macOS) || os(iOS)
  import OmnigentPlatform
  import Foundation

  struct TranscriptTableInputs {
    let state: ConversationViewState
    let liveRows: LiveTranscriptRows?
    let pacer: TranscriptRowsPacer
    let layout: TranscriptLayoutMemo
    let controller: TranscriptListController
    let actions: ConversationActions
    let rail: TurnRailModel
    let keys: TranscriptTableKeys
    let isCLI: Bool

    func setShown(_ isShown: Bool) {
      pacer.setShown(isShown)
      if isShown { pacer.nativeList?.flushPendingRows() }
      controller.setShown(isShown)
    }

    func rows(for state: ConversationViewState) -> TranscriptTableRows {
      layout.tableRows(for: state, isCLI: isCLI, offersOlder: actions.loadOlder != nil)
    }

    func locator(for state: ConversationViewState, rows: TranscriptTableRows) -> (String) -> String?
    {
      { [weak controller, layout] messageID in
        controller?.model.directMessageID(messageID, in: rows)
          ?? TranscriptFocus.entryID(forMessage: messageID, in: layout.entries(for: state))
      }
    }
  }

  /// Delivers paced history and streaming updates directly to the mounted native list.
  @MainActor
  final class TranscriptTableUpdates: TranscriptRowsSubscriber {
    let controller: TranscriptListController
    private var content: TranscriptTableInputs?
    private var environment: NativeViewContext?
    private var awaitsRows = false
    private var awaitsNavigation = false
    private struct Navigation: Equatable {
      let turns: [TranscriptTurn]
      let hasUserMessages: Bool
    }

    private var navigation: Navigation?

    init(controller: TranscriptListController) { self.controller = controller }

    func update(_ content: TranscriptTableInputs, environment: NativeViewContext) {
      if self.content?.pacer !== content.pacer { detach() }
      let previous = self.content?.state
      self.content = content
      self.environment = environment
      content.pacer.nativeList = self
      awaitsRows = true
      guard !environment.isTabContentHidden else { return }
      if let previous, previous.header.id == content.state.header.id,
        content.state.historyReads > previous.historyReads, let reader = content.liveRows
      {
        content.pacer.showCompletedPage(from: reader)
      }
      flushPendingRows()
    }

    func detach() {
      if let pacer = content?.pacer, pacer.nativeList === self { pacer.nativeList = nil }
      content = nil
      environment = nil
      awaitsRows = false
      navigation = nil
    }

    func rowsDidChange() {
      guard !awaitsRows else { return }
      awaitsRows = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated {
          self?.flushPendingRows()
        }
      }
    }

    func flushPendingRows() {
      guard awaitsRows, let content, content.pacer.isShown, let environment else { return }
      awaitsRows = false
      let state = content.pacer.state(
        content.state, reading: content.liveRows, trackingPublications: false)
      content.pacer.warmup.warm(state.rows)
      let rows = content.rows(for: state)
      controller.locateMessage = content.locator(for: state, rows: rows)
      controller.update(
        rows: rows, state: state, actions: content.actions,
        isCLI: content.isCLI, environment: environment)
      content.rail.surface?.refreshPreview()
      let turns = content.layout.turns(for: state)
      let several = state.rows.lazy.filter { $0.role == .user }.prefix(2).count == 2
      let hasPendingLink = controller.linkedMessageID() != nil
      let next = Navigation(turns: turns, hasUserMessages: several)
      guard navigation != next || hasPendingLink else { return }
      navigation = next
      guard !awaitsNavigation else { return }
      awaitsNavigation = true
      MainRunLoop.perform { [weak self] in
        MainActor.assumeIsolated { self?.publishNavigation() }
      }
    }

    private func publishNavigation() {
      awaitsNavigation = false
      guard let content, let navigation else { return }
      let turns = navigation.turns
      let hasUserMessages = navigation.hasUserMessages
      if controller.linkedMessageID() != nil, let state = controller.state {
        let displayed = TranscriptTableKeys.Displayed(
          session: state.header.id, revision: state.revision)
        if content.keys.focusedRevision != displayed { content.keys.focusedRevision = displayed }
      }
      if content.rail.turns != turns {
        content.rail.setTurns(turns)
        controller.reportVisibleRows(force: true)
      }
      if content.keys.hasUserMessages != hasUserMessages {
        content.keys.hasUserMessages = hasUserMessages
      }
    }
  }
#endif
