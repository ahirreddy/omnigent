public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
  /// The session that started this independent worker, as "Created by" links to it.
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
