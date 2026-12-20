public import OmnigentPlatform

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
