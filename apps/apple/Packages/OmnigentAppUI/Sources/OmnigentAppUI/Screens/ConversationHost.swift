import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The tab keeps its editor and viewport. Background work belongs to the visible conversation.
final class ConversationHost: NativeLayoutView {
  private(set) var input: ConversationContainer
  private let body = NativeSlot(frame: .zero)
  private let display = NativeObservation()
  private let terminal = NativeObservation()
  private let running = NativeObservation()
  private let configuration = NativeObservation()
  private let preferences: ComposerPreferencesReader
  private let tasks = TasksTabOnOpen()
  private let goal = SessionGoalObservation()
  private let rewind = SessionRewindPresenter()
  private let queue = NativeQueueReader()
  private let media = MessageMediaEnvironment()
  private let links = ChatPullRequestEnvironment()
  private let panel = ConversationPanelEffects()
  private let dialogs = ConversationDialogs()
  private let watch = VisibleActivity()
  private let taskList = ConversationRead<ObjectIdentifier>()
  private let sharing = ConversationRead<ObjectIdentifier>()
  private var settings: Task<Void, Never>?
  private let modes = VisibleActivity()
  private let submission = NativeObservation()
  private var attached = false
  private var active = false
  #if DEBUG
    private var hooks: PerfConversationHooks?
  #endif

  init(_ input: ConversationContainer, in context: NativeViewContext) {
    self.input = input
    preferences = ComposerPreferencesReader(
      preferences: input.local.composerPreferences, defaults: context.settingsDefaults)
    super.init(frame: .zero)
    addSubview(body)
    #if DEBUG
      addSubview(
        PerformanceHooks(PerfConversationHooks.names) { [weak self] name in
          self?.hooks?.perform(name)
        })
    #endif
    attachmentDidChange = { [weak self] visible in
      guard let self, attached != visible else { return }
      attached = visible
      if visible {
        observeSession()
        refresh()
      } else {
        configuration.cancel()
        running.cancel()
        settings?.cancel()
        sharing.stop()
        taskList.stop()
        stop()
      }
    }
    apply(input, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  deinit {
    settings?.cancel()
  }

  override func arrange(in rect: CGRect) { body.place(in: rect) }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    body.preferredSize(in: limit)
  }

  func apply(_ next: ConversationContainer, in context: NativeViewContext) {
    input = next.keepingState(of: input)
    input.context = context
    input.context.presentationAnchor = self
    if attached { refresh() }
  }

  private func refresh() {
    let chat = input
    let context = chat.context
    if context.isTabContentHidden {
      stop()
      if let view = body.content {
        let screen = chat.state
        chat.screen(screen).update(view, in: context)
      }
      return
    }
    let store = chat.conversation
    let composer = store.composer
    if !active {
      active = true
      if chat.local.shareStore == nil { chat.local.shareStore = chat.makeShareStore?() }
    }
    if chat.offersShare, let share = chat.local.shareStore,
      ConversationAdapter.ownedByViewer(chat.summary, server: chat.server)
    {
      sharing.update(ObjectIdentifier(share)) { _ in await share.load() }
    }
    taskList.update(chat.tasks.map(ObjectIdentifier.init)) { _ in await chat.tasks?.load() }
    composer.searchMentions = chat.workspace.map(ConversationContainer.mentionSearch)
    SessionToolsAdapter.watchForks(store, routes: chat.toolRoutes)
    tasks.update(chat, in: context)
    submission.bind {
      store.isRunning
    } update: { [weak self] running in
      guard let self else { return }
      if running {
        modes.update(
          { _ in await composer.watchRunningSubmissionModes() }, attached: true, in: context)
      } else {
        modes.update(nil, attached: false, in: context)
      }
    }
    terminal.bind {
      chat.terminals?.terminals.harness
    } update: { _ in
      chat.attachHarness()
    }
    links.update(panel: chat.panel, conversation: store)
    observeDisplay(chat, in: updatePresentation(chat, in: context))
  }

  private func observeDisplay(_ chat: ConversationContainer, in values: NativeViewContext) {
    display.start {
      let state = chat.state
      var local = values
      local.chatPullRequestScope = state.chatPullRequestReferences
      local.taskMarkerLinks = chat.taskMarkerLinks
      local.openDecisionBrowser = chat.decisionBrowserAction
      return (chat.screen(state), local, state.terminalAvailable, chat.composerWatch)
    } deliver: { [weak self] result in
      guard let self else { return }
      let (screen, local, available, watchComposer) = result
      queue.update(chat, terminalAvailable: available, in: local)
      watch.update(watchComposer, attached: true, in: local)
      if let view = body.content {
        screen.update(view, in: local)
      } else {
        body.content = screen.makeView(in: local)
      }
    }
  }

  private func updatePresentation(_ chat: ConversationContainer, in context: NativeViewContext)
    -> NativeViewContext
  {
    let store = chat.conversation
    let report: @MainActor (String) -> Void = { [list = chat.failureList] in
      list.messages.append($0)
    }
    var values = context
    #if os(macOS)
      values.workspaceComposerOwner = store
    #endif
    media.update(
      &values, workspace: chat.workspace, viewer: chat.linkedWorkspace,
      conversation: store, report: report)
    values.answerSessionDirectory = chat.answerSessions
    goal.update(
      SessionGoalPresenter(
        conversation: store, summary: chat.summary,
        isPresented: chat.local.showsGoal, health: chat.connectionHealth, report: report),
      in: context)
    rewind.update(
      composer: store.composer, open: chat.toolRoutes.openSession, report: report, in: context)
    dialogs.update(chat, in: context)
    panel.update(chat.windowLoadsPanel ? nil : chat)
    #if DEBUG
      hooks = PerfConversationHooks(
        showPanel: PerfConversationHooks.showingPanel(
          window: chat.tabRoutes?.windowPanel?.chrome, ownPanel: chat.showsInspector,
          ownTab: chat.local.inspectorTab),
        openBrowser: chat.tabRoutes?.openBrowser, openSideChat: chat.tabRoutes?.openNewSideChat)
    #endif
    return values
  }

  private func observeSession() {
    let store = input.conversation
    let composer = store.composer
    var initial = true
    // Client-queued drafts must advance even if another tab is selected.
    running.bind {
      store.isRunning
    } update: { isRunning in
      if !initial { Task { await composer.drainQueue(isRunning: isRunning) } }
      initial = false
    }
    configuration.bind {
      composer.configurationLoadID
    } update: { [weak self] _ in
      self?.settings?.cancel()
      self?.settings = Task {
        await composer.loadConfiguration()
        guard !Task.isCancelled else { return }
        if let agentID = composer.configuration?.agentId {
          await store.loadAgentInfo(agentID: agentID)
        }
        if !Task.isCancelled { await composer.loadSkills() }
      }
    }
  }

  private func stop() {
    guard active else { return }
    active = false
    display.cancel()
    terminal.cancel()
    submission.cancel()
    modes.update(nil, attached: false, in: input.context)
    tasks.stop()
    links.stop()
    media.stop()
    watch.update(nil, attached: false, in: input.context)
    queue.stop()
    goal.stop()
    rewind.stop()
    panel.stop()
    dialogs.stop()
    #if DEBUG
      hooks = nil
    #endif
  }
}
