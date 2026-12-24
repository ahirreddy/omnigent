import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Whether a session shows its chat transcript or its harness's terminal (TUI).
nonisolated public enum SessionViewMode: String, Hashable, Sendable, CaseIterable {
  /// The chat transcript and composer.
  case chat
  /// The harness's terminal surface (Claude Code, Codex, Pi and other native harnesses).
  case terminal
}

/// A whole conversation, laid out like the web's session page: the toolbar header (title menu,
/// viewers, Info, Chat/Terminal, Share, right-panel toggle), the transcript or the harness's
/// terminal on the theme canvas, pending decisions docked above the composer, and the right
/// panel with Files, Changes, Pull Requests, Agents and Info.
public struct ConversationScreen {
  let state: ConversationViewState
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
  let externalInspectorTab: NativeValue<InspectorTab>?

  /// Creates the screen.
  /// - Parameters:
  ///   - state: The conversation.
  ///   - composer: The composer state.
  ///   - draft: The draft text, read only by the composer.
  ///   - showsInspector: Whether the right panel shows.
  ///   - inspectorTab: The right panel's tab; `nil` keeps it in the screen (Files first).
  ///   - mode: Chat or Terminal.
  ///   - fork: The Fork dialog's state; non-`nil` shows it.
  ///   - actions: Conversation actions.
  ///   - composerActions: Composer actions.
  ///   - extras: Title menu, right-panel content, Share and navigation.
  ///   - liveRows: Reads the rows inside the transcript, so streaming re-renders only the
  ///     transcript; `nil` uses `state.rows`.
  ///   - updateTerminal: Refreshes a mounted terminal without rebuilding it.
  ///   - terminal: The terminal surface the app supplies (for example the libghostty view).
  public init(
    state: ConversationViewState, composer: ComposerViewState, draft: ComposerDraft,
    showsInspector: NativeValue<Bool>, inspectorTab: NativeValue<InspectorTab>? = nil,
    mode: NativeValue<SessionViewMode>, fork: NativeValue<ForkViewState?> = .constant(nil),
    actions: ConversationActions, composerActions: ComposerActions,
    extras: ConversationExtras = ConversationExtras(), liveRows: LiveTranscriptRows? = nil,
    updateTerminal: @escaping @MainActor (NativeView, NativeViewContext) -> Void = { _, _ in },
    terminal: @escaping @MainActor (NativeViewContext) -> NativeView
  ) {
    self.state = state
    self.composer = composer
    self.draft = draft
    _showsInspector = showsInspector
    externalInspectorTab = inspectorTab
    _mode = mode
    _fork = fork
    self.actions = actions
    self.composerActions = composerActions
    self.extras = extras
    self.liveRows = liveRows
    self.terminal = terminal
    self.updateTerminal = updateTerminal
  }

  /// Builds the retained conversation.
  /// - Parameter context: The host pane's state and actions.
  /// - Returns: The mounted conversation, including its transcript and controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    ConversationBody(self, in: context)
  }

  /// Applies the current session to its mounted conversation.
  /// - Parameters:
  ///   - view: The conversation returned by ``makeView(in:)``.
  ///   - context: The host pane's state and actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ConversationBody)?.apply(self, in: context)
  }
}

/// Reports the width remaining after the inspector and overview take their space.
private final class ConversationViewport: NativeSlot {
  var measureWidth: ((CGFloat) -> Void)?

  override func arrange(in rect: CGRect) {
    super.arrange(in: rect)
    measureWidth?(rect.width)
  }
}

/// The scrolling surface stays mounted under a terminal, with independent updates for live rows.
private final class ConversationBody: NativeSlot {
  private let observation = NativeObservation()
  private var screen: ConversationScreen
  private var context: NativeViewContext
  private var memory = ConversationMemory()
  private let viewport = ConversationViewport(frame: .zero)
  private let column = NativeStack(.vertical)
  private let origin = NativeSlot(frame: .zero)
  private let tasks = NativeSlot(frame: .zero)
  private let search = NativeSlot(frame: .zero)
  private let drop = ChatDropTarget(frame: .zero)
  private let terminal = NativeSlot(frame: .zero)
  private let terminalBand = NativeSlot(frame: .zero)
  private let dock = NativeSlot(frame: .zero)
  private let composer = NativeSlot(frame: .zero)
  #if os(iOS)
    private lazy var inputArea = MobileConversationInput(dock: dock, composer: composer)
  #endif
  private let terminalGap = NativeView(frame: .zero)
  private var mountedPanes = false
  private var chrome: SessionChromeView?
  private var lastGridFocus: Int
  private var presentedReplace = false
  private var measured: LayoutWidth = .regular

  init(_ screen: ConversationScreen, in context: NativeViewContext) {
    self.screen = screen
    self.context = context
    lastGridFocus = context.gridComposerFocusRequest
    super.init(frame: .zero)
    viewport.content = column
    viewport.measureWidth = { [weak self] in self?.measure($0) }
    column.append(origin)
    column.append(tasks)
    column.append(search)
    column.append(drop, share: 1)
    column.append(terminalBand)
    column.append(terminal, share: 1)
    #if os(iOS)
      column.append(inputArea)
    #else
      column.append(dock)
      column.append(composer)
    #endif
    column.append(terminalGap, fixed: 10)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached { self.refresh() } else { self.observation.cancel() }
    }
    apply(screen, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ screen: ConversationScreen, in context: NativeViewContext) {
    if self.screen.state.header.id != screen.state.header.id {
      memory = ConversationMemory()
      presentedReplace = false
      search.content = nil
      terminal.content = nil
      mountedPanes = false
      composer.content = nil
      dock.content = nil
    }
    if context.gridComposerFocusRequest != lastGridFocus {
      lastGridFocus = context.gridComposerFocusRequest
      if lastGridFocus > 0 { memory.focusRequest += 1 }
    }
    if self.context.isTabContentHidden && !context.isTabContentHidden { viewport.requestLayout() }
    self.screen = screen
    self.context = context
    self.context.presentationAnchor = self
    self.context.applyCLIPalette()
    if context.hostsSessionChrome {
      chrome = nil
      content = viewport
    } else if chrome == nil {
      let host = SessionChromeView(content: viewport, ownsSession: true)
      chrome = host
      content = host
    }
    refresh()
  }

  private func measure(_ width: CGFloat) {
    guard !context.isTabContentHidden, width > 0 else { return }
    let result = LayoutWidth.measuring(width, compactBelow: 560, previous: measured)
    if measured != result {
      measured = result
      Task { @MainActor [weak self] in self?.refresh() }
    }
  }

  private func refresh() {
    let render = ConversationRender(screen: screen, memory: memory, context: context)
    // Track only changes that affect the containing regions or keyboard ownership.
    observation.bind({ render.signals }, update: { [weak self] _ in self?.display(render) })
  }

  private func display(_ render: ConversationRender) {
    _ = countsRenders("screen")
    var values = context
    let active = values.isShownTabPane
    let chat = !render.showsTerminal
    if let chrome {
      chrome.update(render.chrome, in: values)
      values = chrome.childContext
    }
    if measured == .compact { values.layoutWidth = .compact }
    values.decisionDrafts = memory.drafts
    values.decisionSurfaces = memory.surfaces
    values.conversationActions = screen.actions
    values.commandReturnOwner = render.commandReturn.owner
    values.promptCommands = screen.composer.slashCommands
    #if os(macOS)
      values.transcriptFind = active && chat ? memory.find : nil
      showFindBar(chat: chat, in: values)
    #endif
    origin.content = render.originBar?.makeView(in: values)
    if chat, let read = screen.extras.tasksPreview, let show = screen.extras.showTasks {
      tasks.content = ChatTasksPreviewBar(read: read, open: show).makeView(in: values)
    } else {
      tasks.content = nil
    }
    showTranscript(render, chat: chat, in: values)
    showTerminal(!chat, in: values)
    showDock(render, chat: chat, in: values)
    if !screen.composer.asksToReplaceDraft { presentedReplace = false }
    if active, contentIsAttached, !presentedReplace, screen.composer.asksToReplaceDraft {
      presentedReplace = ReplaceDraftPrompt(
        isAsking: true, replace: screen.composerActions.extras.replaceDraftWithEdit,
        keep: screen.composerActions.extras.keepDraftOverEdit
      ).present(in: values)
    }
    ActivePaneCommands(
      commands: render.commands, commandReturn: render.commandReturn,
      relay: memory.commandRelay
    ).publish(in: values)
    column.requestLayout()
  }

  #if os(macOS)
    private func showFindBar(chat: Bool, in values: NativeViewContext) {
      if memory.find.isPresented && chat && !values.isTabContentHidden {
        let bar = TranscriptFindBar(
          find: memory.find, state: screen.state,
          liveRows: screen.liveRows, loadOlder: screen.actions.loadOlder)
        if let view = search.content {
          bar.update(view, in: values)
        } else {
          search.content = bar.makeView(in: values)
        }
      } else {
        search.content = nil
      }
    }
  #endif

  private func showTranscript(
    _ render: ConversationRender, chat: Bool, in values: NativeViewContext
  ) {
    drop.isHidden = !chat
    drop.configure(
      isEnabled: chat && screen.composer.acceptsAttachments
        && screen.composer.availability == .available,
      in: values, add: screen.composerActions.addAttachments)
    let transcript = TranscriptView(
      state: screen.state, liveRows: screen.liveRows, actions: render.transcriptActions,
      scrollToLatestRequest: memory.scrollRequest)
    var rows = values.decisionApproveShortcut(
      memory.approveCandidate, on: .inline, owner: values.commandReturnOwner)
    rows.isTabContentHidden = values.isTabContentHidden || !chat
    if let mounted = drop.content {
      transcript.update(mounted, in: rows)
    } else {
      drop.content = transcript.makeView(in: rows)
    }
  }

  private func showDock(_ render: ConversationRender, chat: Bool, in values: NativeViewContext) {
    let state = screen.state
    var dockValues = values
    #if os(iOS)
      inputArea.inline = chat && values.usesCompactHeightComposer && !state.decisions.isEmpty
      dockValues.usesCompactHeightComposer = inputArea.inline
      if inputArea.inline { dockValues.layoutWidth = .compact }
    #endif
    if !chat { dockValues.decisionSurfaces = nil }
    var decisionDock = DecisionDock(state: state, actions: screen.actions)
    decisionDock.onShortcutChange = { [memory] in memory.approveCandidate = $0 }
    if let view = dock.content {
      decisionDock.update(view, in: dockValues)
    } else {
      dock.content = decisionDock.makeView(in: dockValues)
    }
    terminalGap.isHidden = chat || state.decisions.isEmpty
    if chat {
      let input = TranscriptComposer(
        draft: screen.draft, state: render.composerState, actions: screen.composerActions,
        focusRequest: memory.focusRequest + screen.composer.editLoads
      ) { [memory] in memory.draftPresence.report($0) }
      if let mounted = composer.content {
        input.update(mounted, in: values)
      } else {
        composer.content = input.makeView(in: values)
      }
    } else {
      composer.content = nil
    }
  }

  private func showTerminal(_ showing: Bool, in context: NativeViewContext) {
    terminal.isHidden = !showing
    guard showing && !context.isTabContentHidden else {
      terminal.content = nil
      terminalBand.content = nil
      mountedPanes = false
      return
    }
    let pane = TerminalPane(
      status: screen.state.terminal, keepsPanes: screen.state.terminalKeepsPanes,
      resume: screen.actions.resume)
    terminalBand.content = pane.band(in: context)
    if pane.showsPanes {
      terminal.identify("session-terminal")
      if mountedPanes, let mounted = terminal.content {
        screen.updateTerminal(mounted, context)
      } else {
        terminal.content = screen.terminal(context)
      }
    } else {
      terminal.identify(nil)
      terminal.content = pane.stateView(in: context)
    }
    mountedPanes = pane.showsPanes
  }
}

// MARK: - ConversationScreenParts

/// Optional pieces of the conversation screen the host supplies.
public struct ConversationExtras {
  /// Title-menu actions (Pin, Share, Fork, Rename, Mark as unread, Move, Archive, Delete).
  public var sessionActions: SessionListActions
  /// The title menu's Switch Host: move the session to another machine; `nil` hides it.
  public var switchHost: HostMoveRoute?
  /// The agents' cost tags, for the session overview's sub-agents.
  public var agentCosts: AgentCostSource?
  /// The session's uncommitted changes, for the session overview's Files changed and Lines.
  public var overviewChanges: ChangesModel?
  /// Files and Changes content for the right panel.
  public var slots: WorkspaceSlots
  /// The Share sheet's state and actions; `nil` hides Share.
  public var share: (state: ShareViewState, actions: ShareActions)?
  /// Resolve actions after the dialog opens so they target the current fork.
  public var forkActions: (@MainActor () -> ForkActions)?
  /// Previous and next session commands from the host's list.
  public var navigation: SessionCommandActions
  /// The session's projects and sharing, for Move session and the owner-only items.
  public var menuContext: SessionMenuContext
  /// Save the transcript as a file (Export); `nil` hides it.
  public var exportTranscript: (@MainActor () -> Void)?
  /// The session's raw items (Execution Logs); `nil` hides them.
  public var executionLogs: ExecutionLogSource?
  /// The Share sheet opened: read the current grants.
  public var shareOpened: (@MainActor () -> Void)?
  /// Shows the right panel on a tab, where the window shows the session's panel itself; `nil`
  /// where the conversation shows its own.
  public var showPanelTab: (@MainActor (InspectorTab) -> Void)?
  /// Shows or hides the right panel, where the window shows the session's panel itself; `nil`
  /// where the conversation shows its own.
  public var togglePanel: (@MainActor () -> Void)?
  /// What the sandbox status panel's buttons ask the server for.
  public var sandbox: SandboxStatusActions
  /// Points the agent at another browser; `nil` hides the browser chip and submenu.
  public var chooseBrowserTarget: (@MainActor (BrowserTargetChoice) -> Void)?
  /// The session's tasks for the preview above the chat, read as it draws; `nil` hides it.
  public var tasksPreview: (@MainActor () -> ChatTasksPreviewState?)?
  /// Shows the Tasks tab, from the preview.
  public var showTasks: (@MainActor () -> Void)?
  /// The Terminal view's split actions, for its owner where the server splits it; `nil` hides
  /// them.
  public var terminalSplit: TerminalSplitControls?

  /// Creates extras.
  /// - Parameters:
  ///   - sessionActions: Title-menu actions.
  ///   - slots: Right-panel content.
  ///   - sandbox: The sandbox panel's operations.
  ///   - share: Share sheet.
  ///   - forkActions: Fork dialog actions.
  ///   - navigation: Session navigation commands.
  ///   - menuContext: Projects and sharing for the session menu.
  ///   - exportTranscript: Export the transcript.
  ///   - shareOpened: The Share sheet opened.
  public init(
    sessionActions: SessionListActions = SessionListActions(),
    slots: WorkspaceSlots = WorkspaceSlots(),
    sandbox: SandboxStatusActions = SandboxStatusActions(),
    share: (state: ShareViewState, actions: ShareActions)? = nil,
    forkActions: (@MainActor () -> ForkActions)? = nil,
    navigation: SessionCommandActions = SessionCommandActions(),
    menuContext: SessionMenuContext = SessionMenuContext(),
    exportTranscript: (@MainActor () -> Void)? = nil,
    shareOpened: (@MainActor () -> Void)? = nil
  ) {
    self.sessionActions = sessionActions
    self.slots = slots
    self.share = share
    self.forkActions = forkActions
    self.navigation = navigation
    self.menuContext = menuContext
    self.exportTranscript = exportTranscript
    self.shareOpened = shareOpened
    self.sandbox = sandbox
  }
}

/// What the session menu needs beyond the session itself.
nonisolated public struct SessionMenuContext: Hashable, Sendable {
  /// The projects the session can move to.
  public var projects: [SessionProject]
  /// The project it is filed in.
  public var projectID: String?
  /// Shared with the viewer by someone else: Leave instead of Delete, no filing.
  public var isShared: Bool
  /// The session that started this independent worker, linked in the session menu.
  public var createdBy: CreatingSession?
  /// The session a sub-agent belongs to, as "Sub-agent of" links to it.
  public var parent: CreatingSession?
  /// The session's worktree branch, which Delete offers to remove too.
  public var branch: String?

  /// Creates a context.
  /// - Parameters:
  ///   - projects: Move targets.
  ///   - projectID: The current project.
  ///   - isShared: Someone else's session.
  ///   - createdBy: The session that started this worker.
  ///   - parent: The session a sub-agent belongs to.
  ///   - branch: The worktree branch.
  public init(
    projects: [SessionProject] = [], projectID: String? = nil, isShared: Bool = false,
    createdBy: CreatingSession? = nil, parent: CreatingSession? = nil, branch: String? = nil
  ) {
    self.projects = projects
    self.projectID = projectID
    self.isShared = isShared
    self.createdBy = createdBy
    self.parent = parent
    self.branch = branch
  }

  /// The project the session is filed in.
  public var project: SessionProject? { projects.first { $0.id == projectID } }
}

/// The session that started an independent worker, or a sub-agent's parent.
nonisolated public struct CreatingSession: Hashable, Sendable {
  /// Its id.
  public var id: String
  /// Its title; `nil` when the viewer's list does not have it.
  public var title: String?

  /// Creates a reference.
  /// - Parameters:
  ///   - id: Session id.
  ///   - title: Title, when known.
  public init(id: String, title: String?) {
    self.id = id
    self.title = title
  }
}

/// The session's actions (Pin, Share, Fork, Move session, Archive, Copy Session ID) in the
/// toolbar, where the tabs replace the title and its menu: a menu, so its submenus nest.
struct SessionActionsButton {
  var systemImage = "ellipsis.circle"
  let actions: @MainActor () -> [TabMenuEntry]

  func makeView(in context: NativeViewContext) -> NativeView {
    let button = contentMenu("Session", symbol: systemImage, in: context, entries: actions)
    button.explain("Session actions")
    return button.named("header-session-menu")
  }
}

struct ViewModePicker {
  @NativeValue var mode: SessionViewMode
  let status: TerminalStatus

  func makeView(in context: NativeViewContext) -> NativeView {
    #if os(macOS)
      let buttons = MacTabModeButtons { mode = $0 }
      buttons.show(mode, environment: context, hoverColor: .secondaryText.applyingOpacity(0.1))
    #else
      let buttons = MobileTabModeSwitch(frame: .zero)
      buttons.choose = { mode = $0 }
      buttons.show(mode, in: context)
    #endif
    buttons.explain("Chat or Terminal (Option-Command-\\)")
    return SizedContent(buttons, width: 78, height: 26)
  }
}

struct SessionMenuDialogs {
  @NativeValue var renaming: SessionSummary?
  @NativeValue var renameText: String
  @NativeValue var confirmingDelete: SessionSummary?
  @NativeValue var confirmingLeave: SessionSummary?
  @NativeValue var confirmingStop: SessionSummary?
  let actions: SessionListActions
  var branch: String?

  @discardableResult
  func present(in context: NativeViewContext) -> Bool {
    let info = confirmingDelete.map { [$0.id: SessionRowInfo(branch: branch)] } ?? [:]
    return SessionDialogs(
      renaming: $renaming, renameText: $renameText,
      confirmingDelete: $confirmingDelete, confirmingBulkDelete: .constant([]),
      confirmingLeave: $confirmingLeave, confirmingStop: $confirmingStop,
      rowInfo: info, actions: actions, deletedMany: {}
    ).present(in: context)
  }
}

extension ConversationScreen {
  /// Creates the screen over a draft binding, for previews and the gallery whose draft is view
  /// state. The app passes a ``ComposerDraft`` so typing does not re-render the screen.
  public init(
    state: ConversationViewState, composer: ComposerViewState, draft: NativeValue<String>,
    showsInspector: NativeValue<Bool>, inspectorTab: NativeValue<InspectorTab>? = nil,
    mode: NativeValue<SessionViewMode>, fork: NativeValue<ForkViewState?> = .constant(nil),
    actions: ConversationActions, composerActions: ComposerActions,
    extras: ConversationExtras = ConversationExtras(), liveRows: LiveTranscriptRows? = nil,
    updateTerminal: @escaping @MainActor (NativeView, NativeViewContext) -> Void = { _, _ in },
    terminal: @escaping @MainActor (NativeViewContext) -> NativeView
  ) {
    self.init(
      state: state, composer: composer, draft: ComposerDraft(draft),
      showsInspector: showsInspector, inspectorTab: inspectorTab, mode: mode, fork: fork,
      actions: actions, composerActions: composerActions, extras: extras, liveRows: liveRows,
      updateTerminal: updateTerminal, terminal: terminal)
  }

  /// ⌘Return sends the draft; with messages queued it sends them all now, the draft joining
  /// them at the end (the composer's ⇧⌘Return when ⌘Return is the send chord).
  var sendCommand: @MainActor () -> Void {
    let extras = composerActions.extras
    guard !composer.submitWithCommandReturn, !composer.queue.isEmpty,
      let sendAll = extras.history.sendAllQueued, let queueDraft = extras.queueDraft
    else { return composerActions.send }
    return {
      queueDraft()
      sendAll()
    }
  }
}

extension ConversationScreen {
  /// Creates the screen without a terminal mode.
  /// - Parameters:
  ///   - state: The conversation.
  ///   - composer: The composer state.
  ///   - draft: The draft text.
  ///   - showsInspector: Whether the right panel shows.
  ///   - actions: Conversation actions.
  ///   - composerActions: Composer actions.
  ///   - extras: Title menu, right-panel content, Share and navigation.
  public init(
    state: ConversationViewState, composer: ComposerViewState, draft: NativeValue<String>,
    showsInspector: NativeValue<Bool>, actions: ConversationActions,
    composerActions: ComposerActions,
    extras: ConversationExtras = ConversationExtras()
  ) {
    self.init(
      state: state, composer: composer, draft: draft, showsInspector: showsInspector,
      mode: .constant(.chat), actions: actions, composerActions: composerActions, extras: extras
    ) { _ in NativeView(frame: .zero) }
  }
}

// MARK: - CompactHeader

// The compact (iPhone) header, as the web's mobile header: the title keeps its menu, which leads
// with Chat and Terminal and lists the right panel's tabs with their counts.

extension ConversationViewState {
  /// A sub-agent's parent session.
  var parentSessionID: String? {
    header.settings?.parentId.flatMap { $0.isEmpty || $0 == header.id ? nil : $0 }
  }

  /// The session a side chat was forked from.
  var sideChatSourceID: String? {
    header.settings?.sideChatSourceId.flatMap { $0.isEmpty || $0 == header.id ? nil : $0 }
  }
}

extension SessionChrome {
  /// Add Nested Agent (Option-Command-A) for the viewer's own top-level session that is not
  /// archived; `nil` disables it.
  public var addNestedAgentCommand: (@MainActor () -> Void)? {
    guard let summary = state.summary, let add = extras.sessionActions.addNestedAgent,
      !extras.menuContext.isShared, !summary.isArchived, state.parentSessionID == nil,
      state.sideChatSourceID == nil
    else { return nil }
    return { add(summary) }
  }
}

extension SessionViewMode {
  /// The mode's label.
  var title: String {
    switch self {
    case .chat: "Chat"
    case .terminal: "Terminal"
    }
  }

  /// The mode's SF Symbol.
  var systemImage: String {
    switch self {
    case .chat: "bubble.left.and.text.bubble.right"
    case .terminal: "apple.terminal"
    }
  }
}

/// Chat and Terminal at the top of the compact title menu, the current one checked.
struct CompactViewModeItems {
  @NativeValue var mode: SessionViewMode
  var entries: [TabMenuEntry] {
    SessionViewMode.allCases.map { choice in
      .action(
        .init(
          title: choice.title, symbol: choice == mode ? "checkmark" : choice.systemImage,
          identifier: "header-view-mode-\(choice.rawValue)"
        ) { mode = choice })
    }
  }
}

struct CompactPanelItems {
  let labels: InspectorTabLabels
  let show: (InspectorTab) -> Void

  var entries: [TabMenuEntry] {
    labels.tabs.map { tab in
      .action(
        .init(
          title: labels.label(for: tab), symbol: tab.systemImage,
          identifier: "header-panel-\(tab.rawValue)"
        ) { show(tab) })
    }
  }
}

// MARK: - ConversationRender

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
    guard let open = actions.openSession,
      let source = state.sideChatSourceID ?? state.parentSessionID
    else { return nil }
    let parent = extras.menuContext.parent
    return SessionOriginBar(
      relation: state.sideChatSourceID != nil ? .sideChatOf : .subagentOf,
      origin: CreatingSession(id: source, title: parent?.id == source ? parent?.title : nil),
      open: open)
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

// MARK: - ConversationTabVisibility

extension NativeViewContext {
  var isShownTabPane: Bool { isActiveTabPane && !isTabContentHidden }

  var publishConversationToolbar: (@MainActor (ConversationToolbarItems?) -> Void)? {
    get { self[ToolbarPublication.self] }
    set { self[ToolbarPublication.self] = newValue }
  }

  private enum ToolbarPublication: NativeContextKey {
    static let defaultValue: (@MainActor (ConversationToolbarItems?) -> Void)? = nil
  }

  mutating func setComposerLayout(for items: ConversationToolbarItems?) {
    #if os(iOS)
      usesPhonePortraitComposer =
        !usesCompactHeightComposer && items?.hasHinge == true
        && items?.usesVerticalSessionToolbar == false
      showsModelInSessionToolbar =
        isActiveTabPane && items?.usesVerticalSessionToolbar == true
        && items?.harnessMenus?.offersModel == true
      showsApprovalsInSessionToolbar = isActiveTabPane && items?.harnessMenus?.approval != nil
    #endif
  }
}

struct ActivePaneCommands {
  let commands: SessionCommandActions
  let commandReturn: CommandReturnArbitration
  let relay: FocusedActionsRelay<SessionCommandActions>

  func publish(in context: NativeViewContext) {
    guard context.isShownTabPane else {
      _ = relay.publish(nil)
      return
    }
    var output = context
    output.sessionCommands = relay.publish(resolved)
    output.workspaceCommands?(output)
  }

  /// Send Message while it is offered; otherwise the request's Approve may own the key.
  private var resolved: SessionCommandActions {
    var commands = commands
    let arbitration = commandReturn
    if !arbitration.offersSend {
      commands.send = nil
    } else if let send = commands.send {
      // Checked when chosen: an empty draft is not sent.
      commands.send = { if arbitration.canSend { send() } }
    }
    commands.approveOwnsCommandReturn = arbitration.owner == .approve
    return commands
  }
}

// MARK: - MobileConversationInput

#if os(iOS)
  /// Share a row with Review when the keyboard would cover the conversation.
  final class MobileConversationInput: NativeLayoutView {
    private let dock: NativeSlot
    private let composer: NativeSlot
    var inline = false {
      didSet { if inline != oldValue { invalidateMeasurement() } }
    }

    init(dock: NativeSlot, composer: NativeSlot) {
      self.dock = dock
      self.composer = composer
      super.init(frame: .zero)
      addSubview(dock)
      addSubview(composer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = limit.width ?? bounds.width
      let request = requestSize(width)
      let editor = composer.contentSizeThatFits(width: inline ? width - request.width : width)
      let height = inline ? max(request.height, editor.height) : request.height + editor.height
      return CGSize(width: width, height: height)
    }

    override func arrange(in rect: CGRect) {
      let request = requestSize(rect.width)
      let edge: CGRectEdge = inline ? (isLayoutRightToLeft ? .maxXEdge : .minXEdge) : .minYEdge
      let (button, input) = rect.divided(
        atDistance: inline ? request.width : request.height, from: edge)
      dock.place(in: button)
      composer.place(in: input)
    }

    private func requestSize(_ width: CGFloat) -> CGSize {
      guard inline else { return dock.contentSizeThatFits(width: width) }
      let size = dock.contentSizeThatFits()
      return CGSize(width: min(width / 3, max(44, size.width + 12)), height: max(44, size.height))
    }
  }
#endif
