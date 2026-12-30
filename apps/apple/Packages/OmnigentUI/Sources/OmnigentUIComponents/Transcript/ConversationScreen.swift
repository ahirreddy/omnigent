import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Active display mode for a conversation view.
nonisolated public enum SessionViewMode: String, Hashable, Sendable, CaseIterable {
  case chat, terminal
  var title: String { self == .chat ? "Chat" : "Terminal" }
  var systemImage: String { self == .chat ? "bubble.left.and.text.bubble.right" : "apple.terminal" }
}
/// Full conversation screen with toolbar header, transcript or terminal, composer, and right panel.
public struct ConversationScreen {
  let state: ConvState
  let composer: ComposerViewState
  let draft: ComposerDraft
  @NativeValue var showsInspector: Bool
  @NativeValue var mode: SessionViewMode
  @NativeValue var fork: ForkViewState?
  let actions: ConversationActions
  let composerActions: ComposerActions
  let extras: ConversationExtras
  fileprivate let liveRows: LiveTranscriptRows?
  fileprivate let terminal: @MainActor (NativeViewContext) -> NativeView
  fileprivate let updateTerminal: @MainActor (NativeView, NativeViewContext) -> Void
  /// Creates the conversation screen.
  public init(
    state: ConversationViewState, composer: ComposerViewState, draft: ComposerDraft,
    showsInspector: NativeValue<Bool>,
    mode: NativeValue<SessionViewMode>, fork: NativeValue<ForkViewState?> = .constant(nil),
    actions: ConversationActions, composerActions: ComposerActions,
    extras: ConversationExtras = ConversationExtras(), liveRows: LiveTranscriptRows? = nil,
    updateTerminal: @escaping @MainActor (NativeView, NativeViewContext) -> Void = { _, _ in },
    terminal: @escaping @MainActor (NativeViewContext) -> NativeView
  ) {
    (self.state, self.composer, self.draft, _showsInspector) = (state, composer, draft, showsInspector)
    (_mode, _fork, self.actions, self.composerActions, self.extras) = (mode, fork, actions, composerActions, extras)
    (self.liveRows, self.terminal, self.updateTerminal) = (liveRows, terminal, updateTerminal)
  }
  /// Creates the conversation screen backed by a draft value binding.
  public init(
    state: ConversationViewState, composer: ComposerViewState, draft: NativeValue<String>,
    showsInspector: NativeValue<Bool>,
    mode: NativeValue<SessionViewMode>, fork: NativeValue<ForkViewState?> = .constant(nil),
    actions: ConversationActions, composerActions: ComposerActions,
    extras: ConversationExtras = ConversationExtras(), liveRows: LiveTranscriptRows? = nil,
    updateTerminal: @escaping @MainActor (NativeView, NativeViewContext) -> Void = { _, _ in },
    terminal: @escaping @MainActor (NativeViewContext) -> NativeView
  ) {
    self.init(
      state: state, composer: composer, draft: ComposerDraft(draft), showsInspector: showsInspector,
      mode: mode, fork: fork, actions: actions, composerActions: composerActions,
      extras: extras, liveRows: liveRows, updateTerminal: updateTerminal, terminal: terminal)
  }
  /// Creates the screen without a terminal mode.
  public init(
    state: ConversationViewState, composer: ComposerViewState, draft: NativeValue<String>,
    showsInspector: NativeValue<Bool>, actions: ConversationActions,
    composerActions: ComposerActions, extras: ConversationExtras = ConversationExtras()
  ) {
    self.init(
      state: state, composer: composer, draft: draft, showsInspector: showsInspector,
      mode: .constant(.chat), actions: actions, composerActions: composerActions, extras: extras
    ) { _ in NativeView(frame: .zero) }
  }
  /// Builds the retained conversation view.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView { ConversationBody(self, in: context) }
  /// Applies the current session to its mounted conversation view.
  public func update(_ view: NativeView, in context: NativeViewContext) { (view as? ConversationBody)?.apply(self, in: context) }
  var sendCommand: @MainActor () -> Void {
    let ext = composerActions.extras
    guard !composer.submitWithCommandReturn, !composer.queue.isEmpty, let sendAll = ext.history.sendAllQueued, let queueDraft = ext.queueDraft else { return composerActions.send }
    return {
      queueDraft()
      sendAll()
    }
  }
}
private final class WidthSlot: NativeSlot {
  var measureWidth: ((CGFloat) -> Void)?
  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    measureWidth?(rect.width)
  }
}
@MainActor @Observable private final class TasksPreviewSource {
  var read: (@MainActor () -> ChatTasksPreviewState?)?
  @ObservationIgnored var open: (@MainActor () -> Void)?
}
private final class ConversationBody: NativeSlot {
  private struct Signals: Equatable {
    let mode: SessionViewMode
    let scroll, focus, picker: Int
    let find: Bool
    let target: DecisionShortcutTarget?
    let owner: CommandReturnOwner
  }
  private struct OriginKey: Equatable {
    let id: String
    let title: String?
    let isSideChat, isDark, isRightToLeft, isEnabled: Bool
    let textSize: InterfaceTextSize
    let theme: OmnigentTheme
  }
  private struct TasksKey: Equatable {
    let sessionID: String
    let hasDeviceHinge: Bool
    let contentWidth: TranscriptContentWidth
    let isDark, isRightToLeft, isEnabled: Bool
    let textSize: InterfaceTextSize
    let theme: OmnigentTheme
  }
  private final class Memory {
    let (drafts, surfaces, find, commandRelay) = (DecisionDrafts(), DecisionSurfaces(), TranscriptFind(), FocusedActionsRelay<SessionCommandActions>())
    let (hasDraftText, renaming, renameText) = (NativeValue.local(false), NativeValue.local(nil as SessionSummary?), NativeValue.local(""))
    let (scrollReq, focusReq, pickerReq, approveCandidate) = (NativeValue.local(0), NativeValue.local(0), NativeValue.local(0), NativeValue.local(nil as DecisionShortcutTarget?))
  }
  private let (observation, column, viewport) = (NativeObservation(), vCol(0), WidthSlot(frame: .zero))
  private let (origin, tasks, search, drop, terminal) = (NativeSlot(), NativeSlot(), NativeSlot(), ChatDropTarget(frame: .zero), NativeSlot())
  private let (terminalBand, dock, composer, terminalGap) = (NativeSlot(), NativeSlot(), NativeSlot(), NativeView(frame: .zero))
  private let tasksSource = TasksPreviewSource()
  #if os(macOS)
    private lazy var chatArea = ChatOverlayArea(drop: drop)
    private let stackedBottom = vCol(0)
    private var floatsComposer: Bool?
  #else
    private lazy var mobileChatArea = MobileChatOverlayArea(drop: drop, input: inputArea)
    private let mobileStackedBottom = vCol(0)
    private var floatsComposer: Bool?
  #endif
  private var (screen, context): (ConversationScreen, TabCtx)
  private var (memory, chrome, lastGridFocus) = (Memory(), nil as SessionChromeView?, 0)
  private var (originKey, tasksKey): (OriginKey?, TasksKey?) = (nil, nil)
  private var (mountedPanes, presentedReplace, measured) = (false, false, LayoutWidth.regular)
  init(_ screen: ConversationScreen, in ctx: TabCtx) {
    (self.screen, context, lastGridFocus) = (screen, ctx, ctx.gridComposerFocusRequest)
    super.init(frame: .zero)
    viewport.content = column
    viewport.measureWidth = { [weak self] width in
      guard let self, !context.isTabContentHidden, width > 0 else { return }
      let next = LayoutWidth.measuring(width, compactBelow: 560, previous: measured)
      guard measured != next else { return }
      measured = next
      Task { @MainActor [weak self] in self?.refresh() }
    }
    for view in [origin, tasks, search] { column.append(view) }
    #if os(macOS)
      dock.hitTestBehavior = .passThroughBackground
      composer.hitTestBehavior = .passThroughBackground
      column.append(chatArea, share: 1)
    #else
      dock.hitTestBehavior = .passThroughBackground
      composer.hitTestBehavior = .passThroughBackground
      column.append(mobileChatArea, share: 1)
    #endif
    column.append(terminalBand)
    column.append(terminal, share: 1)
    #if os(macOS)
      column.append(stackedBottom)
    #else
      column.append(mobileStackedBottom)
    #endif
    column.append(terminalGap, fixed: 10)
    attachmentDidChange = { [weak self] in if $0 { self?.refresh() } else { self?.observation.cancel() } }
    apply(screen, in: ctx)
  }
  required init?(coder: NSCoder) { nil }
  func apply(_ screen: ConversationScreen, in ctx: TabCtx) {
    if self.screen.state.header.id != screen.state.header.id {
      (memory, presentedReplace, mountedPanes, originKey, tasksKey) = (Memory(), false, false, nil, nil)
      (tasksSource.read, tasksSource.open) = (nil, nil)
      for slot in [origin, tasks, search, terminal, composer, dock] { slot.content = nil }
    }
    if ctx.gridComposerFocusRequest != lastGridFocus {
      lastGridFocus = ctx.gridComposerFocusRequest
      if lastGridFocus > 0 { memory.focusReq.value += 1 }
    }
    if context.isTabContentHidden && !ctx.isTabContentHidden { viewport.requestLayout() }
    (self.screen, context) = (screen, ctx)
    context.presentationAnchor = self
    context.applyCLIPalette()
    if ctx.hostsSessionChrome {
      (chrome, content) = (nil, viewport)
    } else if chrome == nil {
      let host = SessionChromeView(content: viewport, ownsSession: true)
      (chrome, content) = (host, host)
    }
    refresh()
  }
  private var offersTerminal: Bool { screen.state.terminalAvailable && context.offersTerminalView }
  private var showsTerminal: Bool { screen.mode == .terminal && offersTerminal }
  private var sendOpen: Bool {
    !showsTerminal && screen.composer.availability == .available && screen.composer.delivery.acceptsSend(canQueue: screen.composerActions.extras.queueDraft != nil)
  }
  private var canSend: Bool { sendOpen && (memory.hasDraftText.value || !screen.composer.attachments.isEmpty || !screen.composer.mentions.isEmpty) }
  private var commandOwner: CommandReturnOwner { memory.approveCandidate.value.map { .resolve(canSend: canSend, approvableCardID: $0.cardID) } ?? .send }
  private var sessionChrome: SessionChrome {
    var chr = SessionChrome(
      state: screen.state, extras: screen.extras, actions: screen.actions, mode: screen.$mode,
      showsInspector: screen.$showsInspector, fork: screen.$fork)
    #if os(iOS)
      if context.hasDeviceHinge || context.usesPhoneTabMenu {
        chr.harnessMenus = SessionHarnessMenus(
          state: screen.composer, actions: screen.composerActions,
          includeConfiguration: context.usesPhoneTabMenu)
      }
      chr.composerConnection = screen.composer.connection
      chr.composerLiveness = screen.composer.liveness
      chr.reconnectSession = screen.composerActions.extras.reconnect
      chr.livenessActions = screen.composerActions.extras.liveness
    #endif
    return chr
  }
  private struct ObservationKey: Hashable {
    let sessionID: String
    let sendOpen, hasAttachments: Bool
  }
  private func refresh() {
    let key = ObservationKey(
      sessionID: screen.state.header.id, sendOpen: sendOpen,
      hasAttachments: !screen.composer.attachments.isEmpty || !screen.composer.mentions.isEmpty)
    observation.bind(key: key, { [weak self] () -> Signals? in
      self.map {
        Signals(
          mode: $0.screen.mode, scroll: $0.memory.scrollReq.value, focus: $0.memory.focusReq.value,
          picker: $0.memory.pickerReq.value, find: $0.memory.find.isPresented,
          target: $0.memory.approveCandidate.value, owner: $0.commandOwner)
      }
    }) { [weak self] _ in self?.renderScreen() }
  }
  private func renderScreen() {
    _ = countsRenders("screen")
    var vals = context
    let (active, chat, owner, state) = (vals.isShownTabPane, !showsTerminal, commandOwner, screen.state)
    if let chrome {
      chrome.update(sessionChrome, in: vals)
      vals = chrome.childContext
    }
    if measured == .compact { vals.layoutWidth = .compact }
    (vals.decisionDrafts, vals.decisionSurfaces, vals.conversationActions, vals.commandReturnOwner, vals.promptCommands) = (
      memory.drafts, memory.surfaces, screen.actions, owner, screen.composer.slashCommands
    )
    #if os(macOS)
      vals.transcriptFind = active && chat ? memory.find : nil
      if memory.find.isPresented && chat && !vals.isTabContentHidden {
        search.show(TranscriptFindBar(find: memory.find, state: state, liveRows: screen.liveRows, loadOlder: screen.actions.loadOlder), in: vals)
      } else {
        search.content = nil
      }
    #endif
    let nextOriginKey: OriginKey? = screen.actions.openSession.flatMap { _ in
      (state.sideChatSourceID ?? state.parentSessionID).map { src in
        let title = screen.extras.menuContext.parent.flatMap { $0.id == src ? $0.title : nil }
        return OriginKey(
          id: src, title: title, isSideChat: state.sideChatSourceID != nil,
          isDark: vals.isDark, isRightToLeft: vals.isRightToLeft, isEnabled: vals.isEnabled,
          textSize: vals.dynamicTypeSize, theme: vals.omnigentTheme)
      }
    }
    if nextOriginKey != originKey {
      originKey = nextOriginKey
      origin.content = nextOriginKey.map { key in
        SessionOriginBar(relation: key.isSideChat ? .sideChatOf : .subagentOf, origin: CreatingSession(id: key.id, title: key.title)) { [weak self] id in
          self?.screen.actions.openSession?(id)
        }.makeView(in: vals)
      }
    }
    let nextTasksKey: TasksKey? =
      chat && screen.extras.tasksPreview != nil && screen.extras.showTasks != nil
      ? TasksKey(
        sessionID: state.header.id, hasDeviceHinge: vals.hasDeviceHinge,
        contentWidth: vals.transcriptAppearance.contentWidth, isDark: vals.isDark,
        isRightToLeft: vals.isRightToLeft, isEnabled: vals.isEnabled,
        textSize: vals.dynamicTypeSize, theme: vals.omnigentTheme)
      : nil
    if let nextTasksKey {
      tasksSource.open = screen.extras.showTasks
      tasksSource.read = screen.extras.tasksPreview
      if nextTasksKey != tasksKey {
        tasksKey = nextTasksKey
        tasks.content = chatTasksPreviewBar(read: { [tasksSource] in tasksSource.read?() }, open: { [tasksSource] in tasksSource.open?() }, in: vals)
      }
    } else if tasksKey != nil || tasks.content != nil {
      tasksKey = nil
      (tasksSource.read, tasksSource.open, tasks.content) = (nil, nil, nil)
    }
    showTranscript(chat: chat, in: vals)
    showTerminal(!chat, in: vals)
    showDock(chat: chat, in: vals)
    if !screen.composer.asksToReplaceDraft { presentedReplace = false }
    if active, contentIsAttached, !presentedReplace, screen.composer.asksToReplaceDraft {
      let ext = screen.composerActions.extras
      presentedReplace = ReplaceDraftPrompt(isAsking: true, replace: ext.replaceDraftWithEdit, keep: ext.keepDraftOverEdit).present(in: vals)
    }
    if vals.isShownTabPane {
      var cmds = makeCommands()
      let offersSend = memory.approveCandidate.value == nil ? sendOpen : canSend
      cmds.send = offersSend ? cmds.send.map { send in { [weak self] in if self?.canSend == true { send() } } } : nil
      cmds.approveOwnsCommandReturn = owner == .approve
      var output = vals
      output.sessionCommands = memory.commandRelay.publish(cmds)
      output.workspaceCommands?(output)
    } else {
      _ = memory.commandRelay.publish(nil)
    }
    column.requestLayout()
  }
  private func showTranscript(chat: Bool, in vals: TabCtx) {
    #if os(macOS)
      chatArea.isHidden = !chat
    #else
      drop.isHidden = !chat
    #endif
    let canEdit = chat && !screen.composer.isReadOnly
    drop.configure(isEnabled: canEdit && screen.composer.acceptsAttachments, in: vals, add: screen.composerActions.addAttachments)
    var acts = screen.actions
    if canEdit {
      acts.typeIntoComposer = { [draft = screen.draft, memory] chars in
        draft.set(draft.get() + chars)
        memory.focusReq.value += 1
      }
    }
    if let reply = acts.replyWithSelection {
      acts.replyWithSelection = { [memory] in
        reply($0)
        memory.focusReq.value += 1
      }
    }
    var rows = vals.decisionApproveShortcut(memory.approveCandidate.value, on: .inline, owner: vals.commandReturnOwner)
    rows.isTabContentHidden = vals.isTabContentHidden || !chat
    drop.show(TranscriptView(state: screen.state, liveRows: screen.liveRows, actions: acts, scrollToLatestRequest: memory.scrollReq.value), in: rows)
    #if os(macOS)
      (drop.content as? TableTranscriptView)?.bottomOverlayInset = chatArea.overlayHeight
    #else
      (drop.content as? TableTranscriptView)?.bottomOverlayInset = mobileChatArea.overlayHeight
    #endif
  }
  private func showDock(chat: Bool, in vals: TabCtx) {
    let state = screen.state
    var dockVals = vals
    #if os(macOS)
      let floating = chat && !vals.transcriptAppearance.isCLI
      if floatsComposer != floating {
        floatsComposer = floating
        if floating {
          stackedBottom.setViews([])
          stackedBottom.isHidden = true
          chatArea.overlay.setViews([dock, composer])
          chatArea.overlay.isHidden = false
        } else {
          chatArea.overlay.setViews([])
          chatArea.overlay.isHidden = true
          stackedBottom.setViews([dock, composer])
          stackedBottom.isHidden = false
        }
        chatArea.requestLayout()
      }
    #else
      inputArea.inline = chat && dockVals.usesCompactHeightComposer && !state.decisions.isEmpty
      dockVals.usesCompactHeightComposer = inputArea.inline
      if inputArea.inline { dockVals.layoutWidth = .compact }
      let floating = chat && !vals.transcriptAppearance.isCLI && !vals.hasDeviceHinge && vals.usesPhoneTabMenu
      mobileChatArea.updateMist(in: vals)
      if floatsComposer != floating {
        floatsComposer = floating
        if floating {
          mobileStackedBottom.setViews([])
          mobileStackedBottom.isHidden = true
          mobileChatArea.setFloating(true)
        } else {
          mobileChatArea.setFloating(false)
          mobileStackedBottom.setViews([inputArea])
          mobileStackedBottom.isHidden = false
        }
        mobileChatArea.requestLayout()
      }
    #endif
    if !chat { dockVals.decisionSurfaces = nil }
    var decisionDock = DecisionDock(state: state, actions: screen.actions)
    decisionDock.onShortcutChange = { [memory] in memory.approveCandidate.value = $0 }
    dock.show(decisionDock, in: dockVals)
    terminalGap.isHidden = chat || state.decisions.isEmpty
    guard chat else {
      composer.content = nil
      return
    }
    var compState = screen.composer
    compState.modelPickerRequest = memory.pickerReq.value
    let input = TranscriptComposer(draft: screen.draft, state: compState, actions: screen.composerActions, focusRequest: memory.focusReq.value + screen.composer.editLoads) { [memory] in
      if memory.hasDraftText.value != $0 { memory.hasDraftText.value = $0 }
    }
    composer.show(input, in: vals)
    #if os(macOS)
      if floating { chatArea.requestLayout() }
    #else
      if floating { mobileChatArea.requestLayout() }
    #endif
  }
  #if os(iOS)
    private lazy var inputArea = MobileConversationInput(dock: dock, composer: composer)
  #endif
  private func showTerminal(_ showing: Bool, in ctx: TabCtx) {
    terminal.isHidden = !showing
    guard showing && !ctx.isTabContentHidden else {
      (terminal.content, terminalBand.content, mountedPanes) = (nil, nil, false)
      return
    }
    let (status, resume) = (screen.state.terminal, screen.actions.resume)
    let showsPanes = status == .ready || status == .none || screen.state.terminalKeepsPanes
    let offline = status == .harnessNotRunning ? "The harness is not running." : "The sandbox is offline."
    let resumeTitle = status == .sandboxOffline ? "Resume sandbox" : "Resume session"
    if showsPanes, status != .ready, status != .none {
      let row = hRow(Gap.small, insets: .edges(0, Gap.small))
      row.appendSpace()
      if status == .sandboxOffline || status == .harnessNotRunning {
        row.append(ctx.note(offline, "powersleep"))
        if let resume { row.append(ContentAction(resumeTitle, in: ctx, action: resume)) }
      } else {
        row.append(LoadingCaptionView(title: status == .resuming ? "Resuming…" : "Starting up…"))
      }
      row.appendSpace()
      terminalBand.content = vCol(0, [row, contentDivider()]).named("terminal-state-band")
    } else {
      terminalBand.content = nil
    }
    func centered(_ views: [NativeView?], id: String) -> NativeView {
      let col = vCol(Gap.medium, alignment: .center)
      col.appendSpace()
      for view in views.compactMap(\.self) { col.append(view) }
      col.appendSpace()
      return col.named(id)
    }
    if showsPanes {
      terminal.identify("session-terminal")
      if mountedPanes, let mounted = terminal.content { screen.updateTerminal(mounted, ctx) } else { terminal.content = screen.terminal(ctx) }
    } else {
      terminal.identify(nil)
      switch status {
      case .ready, .none: terminal.content = nil
      case .startingUp(let stage):
        terminal.content = centered([LoadingCaptionView(title: stage.map { "\($0)…" } ?? "Starting up…"), ctx.formDetail("The terminal will connect automatically.")], id: "terminal-starting")
      case .sandboxOffline, .harnessNotRunning, .resuming:
        let detail = status != .harnessNotRunning ? "Resume it to reconnect the terminal." : "Resume the session to reconnect the terminal."
        let btn = resume.map { act -> NativeView in
          ContentAction(status == .resuming ? "Resuming…" : resumeTitle, in: ctx, action: act).tabWith { $0.isEnabled = status != .resuming }
        }
        terminal.content = centered([contentIcon("powersleep", size: 32), ctx.text(offline, style: .headline), ctx.formDetail(detail), btn], id: "terminal-offline")
      }
    }
    mountedPanes = showsPanes
  }
  private func makeCommands() -> SessionCommandActions {
    let (chat, comp, compActs, ext, chr) = (!showsTerminal, screen.composer, screen.composerActions, screen.extras, sessionChrome)
    let toggleMode: (@MainActor () -> Void)? = offersTerminal ? { @MainActor [val = screen.$mode] in val.wrappedValue = val.wrappedValue == .chat ? .terminal : .chat } : nil
    let openChanges: (@MainActor () -> Void)? = ext.showsWorkspaceFiles ? { @MainActor in chr.showPanel(.changes) } : nil
    var cmds = SessionCommandActions(
      send: screen.sendCommand, interrupt: comp.isRunning ? compActs.interrupt : nil,
      jumpToLatest: chat ? { @MainActor [memory] in memory.scrollReq.value += 1 } : nil,
      focusComposer: chat ? { @MainActor [memory] in memory.focusReq.value += 1 } : nil,
      toggleInspector: ext.togglePanel ?? { @MainActor [val = screen.$showsInspector] in val.value.toggle() },
      previousSession: ext.navigation.previousSession, nextSession: ext.navigation.nextSession,
      toggleViewMode: toggleMode, openChanges: openChanges)
    if chat, let cfg = comp.configuration, cfg.acceptsChanges {
      if let sel = compActs.selectModel, !cfg.visibleModels.isEmpty {
        cmds.chooseModel = { [memory] in memory.pickerReq.value += 1 }
        cmds.cycleModel = cfg.nextModelID.map { next in { @MainActor in sel(next) } }
      }
      if let sel = compActs.selectEffort, let next = cfg.nextEffort { cmds.cycleEffort = { @MainActor in sel(next) } }
    }
    if let sum = screen.state.summary {
      let acts = ext.sessionActions
      if sum.canRename, acts.rename != nil {
        cmds.rename = { [memory, context] in
          (memory.renameText.value, memory.renaming.value) = (sum.title, sum)
          context.sessionRenamePrompt(memory.renaming, text: memory.renameText, rename: acts.rename)
        }
      }
      cmds.toggleUnread = acts.setUnread.map { run in { @MainActor in run(sum, !(acts.isUnread?(sum.id) ?? false)) } }
      cmds.togglePin = sum.canPin && !sum.isArchived ? acts.setPinned.map { run in { @MainActor in run(sum, !sum.isPinned) } } : nil
      cmds.archive = sum.canArchive && !sum.isArchived ? acts.setArchived.map { run in { @MainActor in run(sum, true) } } : nil
      cmds.fork = acts.forkUnavailableReason?(sum) == nil ? acts.fork.map { run in { @MainActor in run(sum) } } : nil
    }
    cmds.addNestedAgent = chr.addNestedAgentCommand
    if offersTerminal { ext.terminalSplit?.addCommands(to: &cmds, isShown: showsTerminal) }
    return cmds
  }
}
/// Optional pieces of the conversation screen the host supplies.
public struct ConversationExtras {
  /// Title-menu session actions.
  public var sessionActions: SessionListActions
  /// Switch Host route; `nil` hides it.
  public var switchHost: HostMoveRoute?
  /// Agent cost tags for session overview sub-agents.
  public var agentCosts: AgentCostSource?
  /// Session uncommitted changes for overview metrics.
  public var overviewChanges: SessionChangesSummarySource?
  /// Whether this session's workspace files and changes tabs are available.
  public var showsWorkspaceFiles = true
  /// Share sheet state and actions; `nil` hides Share.
  public var share: (state: ShareViewState, actions: ShareActions)?
  /// Resolves fork actions for the current fork dialog.
  public var forkActions: (@MainActor () -> ForkActions)?
  /// Previous and next session commands.
  public var navigation: SessionCommandActions
  /// Project, sharing, and lineage metadata for session menus.
  public var menuContext: SessionMenuContext
  /// Exports the transcript as a file; `nil` hides Export.
  public var exportTranscript: (@MainActor () -> Void)?
  /// Raw execution log source; `nil` hides Execution Logs.
  public var executionLogs: ExecutionLogSource?
  /// Called when the Share sheet opens to refresh grants.
  public var shareOpened: (@MainActor () -> Void)?
  /// Selects a right-panel tab when hosted externally.
  public var showPanelTab: (@MainActor (InspectorTab) -> Void)?
  /// Toggles an externally hosted right panel.
  public var togglePanel: (@MainActor () -> Void)?
  /// Sandbox status panel operations.
  public var sandbox: SandboxStatusActions
  /// Opens the reconnect flow when the session's host is offline.
  public var reconnectHost: (@MainActor () -> Void)?
  /// Opens the pull requests list or tab from the top-right PR pill.
  public var openPullRequests: (@MainActor () -> Void)?
  /// Opens a specific pull request URL from the top-right PR hover preview.
  public var openPullRequest: (@MainActor (String) -> Void)?
  /// Selects the browser target; `nil` hides browser target controls.
  public var chooseBrowserTarget: (@MainActor (BrowserTargetChoice) -> Void)?
  /// Reads task preview state above the transcript; `nil` hides it.
  public var tasksPreview: (@MainActor () -> ChatTasksPreviewState?)?
  /// Opens the Tasks tab from the preview bar.
  public var showTasks: (@MainActor () -> Void)?
  /// Split controls for Terminal mode; `nil` hides split controls.
  public var terminalSplit: TerminalSplitControls?
  /// Creates conversation extras.
  public init(
    sessionActions: SessionListActions = SessionListActions(),
    sandbox: SandboxStatusActions = SandboxStatusActions(), share: (state: ShareViewState, actions: ShareActions)? = nil,
    forkActions: (@MainActor () -> ForkActions)? = nil, navigation: SessionCommandActions = SessionCommandActions(),
    menuContext: SessionMenuContext = SessionMenuContext(), exportTranscript: (@MainActor () -> Void)? = nil,
    shareOpened: (@MainActor () -> Void)? = nil
  ) {
    (self.sessionActions, self.share, self.sandbox) = (sessionActions, share, sandbox)
    (self.forkActions, self.navigation, self.menuContext, self.exportTranscript, self.shareOpened) = (forkActions, navigation, menuContext, exportTranscript, shareOpened)
  }
}
/// Project, sharing, and lineage metadata for session menu actions.
nonisolated public struct SessionMenuContext: Hashable, Sendable {
  /// Projects the session can move to.
  public var projects: [SessionProject]
  /// Project ID the session is filed in.
  public var projectID: String?
  /// Whether the session is shared by another owner.
  public var isShared: Bool
  /// Session that created this worker.
  public var createdBy: CreatingSession?
  /// Parent session of a sub-agent or side chat.
  public var parent: CreatingSession?
  /// Worktree branch offered for removal on Delete.
  public var branch: String?
  /// Creates a session menu context.
  public init(
    projects: [SessionProject] = [], projectID: String? = nil, isShared: Bool = false,
    createdBy: CreatingSession? = nil, parent: CreatingSession? = nil, branch: String? = nil
  ) {
    (self.projects, self.projectID, self.isShared, self.createdBy, self.parent, self.branch) = (projects, projectID, isShared, createdBy, parent, branch)
  }
  /// Project the session is filed in.
  public var project: SessionProject? { projects.first { $0.id == projectID } }
}
/// Reference to the session that spawned another session.
nonisolated public struct CreatingSession: Hashable, Sendable {
  /// Session identifier.
  public var id: String
  /// Session title when known to the viewer.
  public var title: String?
  /// Creates a creating-session reference.
  public init(id: String, title: String?) { (self.id, self.title) = (id, title) }
}
extension DecisionDock: SlotContent {}
extension ConversationViewState {
  private func foreign(_ id: String?) -> String? { id.flatMap { $0.isEmpty || $0 == header.id ? nil : $0 } }
  var parentSessionID: String? { foreign(header.settings?.parentId) }
  var sideChatSourceID: String? { foreign(header.settings?.sideChatSourceId) }
}
extension SessionChrome {
  /// Action to add a nested agent on an unarchived top-level session, or `nil` when disabled.
  public var addNestedAgentCommand: (@MainActor () -> Void)? {
    guard let sum = state.summary, let add = extras.sessionActions.addNestedAgent,
      !extras.menuContext.isShared, !sum.isArchived, state.parentSessionID == nil, state.sideChatSourceID == nil
    else { return nil }
    return { add(sum) }
  }
}
extension NativeViewContext {
  private enum ToolbarPubTag {}
  private typealias ToolbarPubFn = @MainActor (ConversationToolbarItems?) -> Void
  var isShownTabPane: Bool { isActiveTabPane && !isTabContentHidden }
  var publishConversationToolbar: (@MainActor (ConversationToolbarItems?) -> Void)? {
    get { self[NilContextKey<ToolbarPubTag, ToolbarPubFn>.self] }
    set { self[NilContextKey<ToolbarPubTag, ToolbarPubFn>.self] = newValue }
  }
  mutating func setComposerLayout(for items: ConversationToolbarItems?) {
    #if os(iOS)
      let phoneBottomControls = usesPhoneTabMenu && !usesVerticalSessionToolbar
      usesPhonePortraitComposer = !usesCompactHeightComposer && items?.hasHinge == true && items?.usesVerticalSessionToolbar == false
      showsModelInSessionToolbar = isActiveTabPane && (
        (items?.usesVerticalSessionToolbar == true && items?.harnessMenus?.offersModel == true)
        || (phoneBottomControls && items?.harnessMenus?.configuration != nil)
      )
      showsApprovalsInSessionToolbar = isActiveTabPane && items?.harnessMenus?.approval != nil
    #endif
  }
}
#if os(macOS)
  private final class ChatOverlayArea: NativeLayoutView {
    let drop: ChatDropTarget
    let overlay = vCol(0)
    private(set) var overlayHeight: CGFloat = 0
    init(drop: ChatDropTarget) {
      self.drop = drop
      super.init(frame: .zero)
      overlay.hitTestBehavior = .passThroughBackground
      addSubviews([drop, overlay])
    }
    required init?(coder: NSCoder) { nil }
    override func arrange(in rect: CGRect) {
      let height = overlay.isHidden ? 0 : ceil(overlay.contentSizeThatFits(width: rect.width).height)
      overlayHeight = height
      drop.place(in: rect)
      overlay.place(x: rect.minX, y: rect.maxY - height, width: rect.width, height: height)
      if let table = drop.content as? TableTranscriptView, table.bottomOverlayInset != height {
        table.bottomOverlayInset = height
        if table.bounds.width > 0 { table.layoutNow() }
      }
    }
  }
#else
  private final class MobileChatOverlayArea: NativeLayoutView {
    let drop: ChatDropTarget
    let input: MobileConversationInput
    private let bottomMist = CAGradientLayer()
    private var isFloating = false
    private var lastCanvasColor: UIColor?
    private(set) var overlayHeight: CGFloat = 0
    init(drop: ChatDropTarget, input: MobileConversationInput) {
      (self.drop, self.input) = (drop, input)
      super.init(frame: .zero)
      input.hitTestBehavior = .passThroughBackground
      bottomMist.startPoint = CGPoint(x: 0.5, y: 0)
      bottomMist.endPoint = CGPoint(x: 0.5, y: 1)
      bottomMist.locations = [0, 0.36, 0.72, 1]
      addSubview(drop)
      layer.addSublayer(bottomMist)
      bottomMist.isHidden = true
    }
    required init?(coder: NSCoder) { nil }
    func setFloating(_ floating: Bool) {
      isFloating = floating
      bottomMist.isHidden = !floating
      if floating {
        if input.superview !== self { addSubview(input) }
        input.isHidden = false
      } else {
        if input.superview === self { input.removeFromSuperview() }
        overlayHeight = 0
        if let table = drop.content as? TableTranscriptView, table.bottomOverlayInset != 0 {
          table.bottomOverlayInset = 0
        }
      }
      requestLayout()
    }
    func updateMist(in ctx: TabCtx) {
      let color = (ctx.omnigentTheme.palette(for: ctx.colorScheme).canvas ?? .systemBackground).resolvedColor(with: traitCollection)
      guard lastCanvasColor != color else { return }
      lastCanvasColor = color
      withoutLayerAnimations {
        bottomMist.colors = [
          color.withAlphaComponent(0).cgColor,
          color.withAlphaComponent(0.72).cgColor,
          color.withAlphaComponent(0.97).cgColor,
          color.cgColor,
        ]
      }
    }
    override func arrange(in rect: CGRect) {
      drop.place(in: rect)
      guard isFloating else {
        overlayHeight = 0
        return
      }
      let height = input.isHidden ? 0 : ceil(input.contentSizeThatFits(width: rect.width).height)
      overlayHeight = height
      input.place(x: rect.minX, y: rect.maxY - height, width: rect.width, height: height)
      let mistH = height + 24
      withoutLayerAnimations {
        bottomMist.frame = CGRect(x: rect.minX, y: rect.maxY - mistH, width: rect.width, height: mistH)
      }
      if let table = drop.content as? TableTranscriptView, table.bottomOverlayInset != height {
        table.bottomOverlayInset = height
        if table.bounds.width > 0 { table.layoutNow() }
      }
    }
  }
  private final class MobileConversationInput: NativeLayoutView {
    private let (dock, composer): (NativeSlot, NativeSlot)
    var inline = false { didSet { if inline != oldValue { invalidateMeasurement() } } }
    init(dock: NativeSlot, composer: NativeSlot) {
      (self.dock, self.composer) = (dock, composer)
      super.init(frame: .zero)
      addSubviews([dock, composer])
    }
    required init?(coder: NSCoder) { nil }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let wid = limit.width ?? bounds.width
      let req = requestSize(wid)
      let field = composer.contentSizeThatFits(width: inline ? wid - req.width : wid)
      return cgSize(wid, inline ? max(req.height, field.height) : req.height + field.height)
    }
    override func arrange(in rect: CGRect) {
      let req = requestSize(rect.width)
      let edge: CGRectEdge = inline ? (isLayoutRightToLeft ? .maxXEdge : .minXEdge) : .minYEdge
      let (btn, input) = rect.divided(atDistance: inline ? req.width : req.height, from: edge)
      dock.place(in: btn)
      composer.place(in: input)
    }
    private func requestSize(_ wid: CGFloat) -> CGSize {
      guard inline else { return dock.contentSizeThatFits(width: wid) }
      let size = dock.contentSizeThatFits()
      return cgSize(min(wid / 3, max(44, size.width + 12)), max(44, size.height))
    }
  }
#endif
