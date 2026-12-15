import OmnigentPlatform

final class ConversationMemory {
  let draftPresence = DraftPresence()
  let drafts = DecisionDrafts()
  let surfaces = DecisionSurfaces()
  let find = TranscriptFind()
  let commandRelay = FocusedActionsRelay<SessionCommandActions>()
  @NativeValue var localInspectorTab: InspectorTab
  @NativeValue var renaming: SessionSummary?
  @NativeValue var renameText: String
  @NativeValue var scrollRequest: Int
  @NativeValue var focusRequest: Int
  @NativeValue var modelPickerRequest: Int
  @NativeValue var approveCandidate: DecisionShortcutTarget?

  init() {
    _localInspectorTab = .local(.files)
    _renaming = .local(nil)
    _renameText = .local("")
    _scrollRequest = .local(0)
    _focusRequest = .local(0)
    _modelPickerRequest = .local(0)
    _approveCandidate = .local(nil)
  }
}

struct ConversationRender {
  let screen: ConversationScreen
  let memory: ConversationMemory
  let context: NativeViewContext
  var state: ConversationViewState { screen.state }
  var draft: ComposerDraft { screen.draft }
  var composer: ComposerViewState { screen.composer }
  var extras: ConversationExtras { screen.extras }
  var actions: ConversationActions { screen.actions }
  var composerActions: ComposerActions { screen.composerActions }
  var offersTerminal: Bool { state.terminalAvailable && context.offersTerminalView }
  var showsTerminal: Bool { screen.mode == .terminal && offersTerminal }

  struct Signals: Equatable {
    let mode: SessionViewMode
    let scroll: Int
    let focus: Int
    let picker: Int
    let find: Bool
    let target: DecisionShortcutTarget?
    let owner: CommandReturnOwner
  }

  var signals: Signals {
    Signals(
      mode: screen.mode, scroll: memory.scrollRequest, focus: memory.focusRequest,
      picker: memory.modelPickerRequest, find: memory.find.isPresented,
      target: memory.approveCandidate,
      owner: commandReturn.owner)
  }

  var originBar: SessionOriginBar? {
    guard let open = actions.openSession else { return nil }
    if let source = state.sideChatSourceID ?? state.parentSessionID {
      let parent = extras.menuContext.parent
      return SessionOriginBar(
        relation: state.sideChatSourceID != nil ? .sideChatOf : .subagentOf,
        origin: CreatingSession(id: source, title: parent?.id == source ? parent?.title : nil),
        open: open)
    }
    return extras.menuContext.createdBy.map {
      SessionOriginBar(relation: .createdBy, origin: $0, open: open)
    }
  }

  /// The toolbar controls and the right panel, over this conversation.
  var chrome: SessionChrome {
    let chrome = SessionChrome(
      state: state, extras: extras, actions: actions, mode: screen.$mode,
      showsInspector: screen.$showsInspector,
      inspectorTab: screen.externalInspectorTab ?? memory.$localInspectorTab, fork: screen.$fork)
    #if os(iOS)
      if context.hasDeviceHinge {
        var phoneChrome = chrome
        phoneChrome.harnessMenus = SessionHarnessMenus(state: composer, actions: composerActions)
        return phoneChrome
      }
    #endif
    return chrome
  }
  /// Who answers Command-Return, resolved where it is used: the draft gaining or losing its
  /// text reaches Send and Approve without running this screen's body.
  var commandReturn: CommandReturnArbitration {
    CommandReturnArbitration(
      presence: memory.draftPresence,
      sendIsOpen: !showsTerminal && composer.availability == .available
        && composer.delivery.acceptsSend(canQueue: composerActions.extras.queueDraft != nil),
      hasAttachedContent: !composer.attachments.isEmpty || !composer.mentions.isEmpty,
      approvableCardID: memory.approveCandidate?.cardID)
  }

  /// A reply to selected text lands in the composer, focused for typing, as does a key typed
  /// in the transcript (the web's `useTypeToComposer`).
  var transcriptActions: ConversationActions {
    var actions = actions
    if !showsTerminal, composerState.availability == .available {
      actions.typeIntoComposer = { [draft] characters in
        draft.set(draft.get() + characters)
        memory.focusRequest += 1
      }
    }
    if let reply = actions.replyWithSelection {
      actions.replyWithSelection = { text in
        reply(text)
        memory.focusRequest += 1
      }
    }
    return actions
  }

  var commands: SessionCommandActions {
    let chat = !showsTerminal
    var jump: (@MainActor () -> Void)?
    var focus: (@MainActor () -> Void)?
    if chat {
      jump = { memory.scrollRequest += 1 }
      focus = { memory.focusRequest += 1 }
    }
    var toggleMode: (@MainActor () -> Void)?
    if offersTerminal {
      let binding = screen.$mode
      toggleMode = { binding.wrappedValue = binding.wrappedValue == .chat ? .terminal : .chat }
    }
    var openChanges: (@MainActor () -> Void)?
    if extras.slots.showsWorkspaceFiles { openChanges = { chrome.showPanel(.changes) } }
    var actions = SessionCommandActions(
      send: screen.sendCommand,
      interrupt: composer.isRunning ? composerActions.interrupt : nil,
      jumpToLatest: jump, focusComposer: focus,
      toggleInspector: extras.togglePanel ?? { screen.$showsInspector.value.toggle() },
      previousSession: extras.navigation.previousSession,
      nextSession: extras.navigation.nextSession,
      toggleViewMode: toggleMode,
      openChanges: openChanges)
    if chat, let configuration = composer.configuration, configuration.acceptsChanges {
      addModelCommands(to: &actions, configuration: configuration)
    }
    if let summary = state.summary, summary.canRename, extras.sessionActions.rename != nil {
      actions.rename = {
        memory.renameText = summary.title
        memory.renaming = summary
        context.sessionRenamePrompt(
          memory.$renaming, text: memory.$renameText, rename: extras.sessionActions.rename)
      }
    }
    // As the web's Option-Command-U: an unread session reads again, any other is marked unread.
    if let summary = state.summary, let setUnread = extras.sessionActions.setUnread {
      let isUnread = extras.sessionActions.isUnread
      actions.toggleUnread = { setUnread(summary, !(isUnread?(summary.id) ?? false)) }
    }
    actions.addNestedAgent = chrome.addNestedAgentCommand
    if offersTerminal {
      extras.terminalSplit?.addCommands(to: &actions, isShown: showsTerminal)
    }
    if let summary = state.summary { addRowCommands(to: &actions, summary: summary) }
    return actions
  }

  /// Pin, Archive and Fork, as the session's menus offer them (the web's desktop commands).
  private func addRowCommands(to actions: inout SessionCommandActions, summary: SessionSummary) {
    let sessionActions = extras.sessionActions
    if let setPinned = sessionActions.setPinned, summary.canPin, !summary.isArchived {
      actions.togglePin = { setPinned(summary, !summary.isPinned) }
    }
    if let setArchived = sessionActions.setArchived, summary.canArchive, !summary.isArchived {
      actions.archive = { setArchived(summary, true) }
    }
    if let fork = sessionActions.fork, sessionActions.forkUnavailableReason?(summary) == nil {
      actions.fork = { fork(summary) }
    }
  }

  /// The composer with this screen's picker requests.
  var composerState: ComposerViewState {
    var state = composer
    state.modelPickerRequest = memory.modelPickerRequest
    return state
  }

  /// Choose Model, Next Model and Next Reasoning Effort, where the session offers them.
  private func addModelCommands(
    to actions: inout SessionCommandActions, configuration: ComposerConfiguration
  ) {
    if let selectModel = composerActions.selectModel, !configuration.visibleModels.isEmpty {
      actions.chooseModel = { memory.modelPickerRequest += 1 }
      if let next = configuration.nextModelID { actions.cycleModel = { selectModel(next) } }
    }
    if let selectEffort = composerActions.selectEffort, let next = configuration.nextEffort {
      actions.cycleEffort = { selectEffort(next) }
    }
  }
}
