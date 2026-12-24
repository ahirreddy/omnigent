import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The composer's Add (+) menu tools (side chat, goal, plan mode) and the tray's task
/// indicators (pull requests, background tasks, sub-agents, goal), over the conversation's
/// stores. Which tools a session offers is the core's rule.
enum SessionToolsAdapter {
  /// What the Add menu and the tray need from the screen around the composer.
  struct Routes {
    /// Opens a session's chat (a sub-agent) next to this one.
    var openSession: @MainActor (String) -> Void
    /// Opens a new side chat with a draft, sending it at once when the flag is set; `nil` where
    /// the window has no tabs to open it in.
    var openNewSideChat: (@MainActor (String, Bool) -> Void)?
    /// A typed `/side` is going to an agent that forks the side chat itself: the window opens
    /// the fork in a tab when the session reports it. Returns what withdraws the wait when the
    /// message was not sent.
    var awaitForkedSideChat: (@MainActor () -> ForkedSideChats.Withdraw?)?
    /// Shows the right panel's Pull Requests tab.
    var showPullRequests: @MainActor () -> Void
    /// Opens the goal sheet.
    var showGoal: @MainActor () -> Void
    /// Shows a failure.
    var report: @MainActor (String) -> Void
    /// Shows one linked pull request in the Pull Requests tab; `nil` shows the tab.
    var showPullRequest: (@MainActor (String) -> Void)?
  }

  /// How the session takes a goal, or `nil` when it has no goal control.
  static func goalControl(_ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?)
    -> GoalControl?
  {
    let settings = store.header?.settings
    if let settings, !store.composer.acceptsTerminalSettings(settings),
      let current = store.composer.configuration
    {
      return OmnigentCoreFFI.goalControl(
        wrapper: current.wrapper, harness: current.harness, agentName: nil,
        parentId: current.parentId)
    }
    return OmnigentCoreFFI.goalControl(
      wrapper: settings?.wrapper, harness: settings?.harness, agentName: summary?.agentName,
      parentId: settings?.parentId)
  }

  /// Codex plan mode, where it applies.
  struct PlanMode: Equatable {
    /// It is on.
    var isOn: Bool
  }

  /// Codex plan mode, or `nil` when the session has none.
  static func planMode(_ store: ConversationStore) -> PlanMode? {
    codexPlanMode(
      wrapper: store.header?.settings?.wrapper,
      collaborationMode: store.sections.first { $0.id == "collaboration" }?.summary
    ).map(PlanMode.init)
  }

  /// Adds the Add menu's Side chat, Goal and Plan, and the tray indicators' actions.
  static func add(
    to extras: inout ComposerExtraActions, store: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?, routes: Routes
  ) {
    let tools = store.tools
    let readOnly = ComposerAdapter.isReadOnly(store)
    extras.newSideChat = sideChat(store, routes: routes)
    switch goalControl(store, summary: summary) {
    case .managed: extras.setGoal = routes.showGoal
    case .command: if !readOnly || tools.goal != nil { extras.setGoal = routes.showGoal }
    case nil: break
    }
    // Every viewer sees the Plan mode badge; only a writer can switch it.
    if let isOn = planMode(store)?.isOn {
      extras.isPlanOn = isOn
    }
    if let isOn = planMode(store)?.isOn, !readOnly {
      extras.togglePlan = {
        guard !tools.isBusy else { return }
        Task {
          await tools.setPlanMode(!isOn)
          if let error = tools.lastError {
            routes.report("Could not \(isOn ? "exit" : "enter") Plan mode: \(error.message)")
          }
        }
      }
    }
    extras.indicators = ComposerIndicatorActions(
      openPullRequests: routes.showPullRequests, openPullRequest: routes.showPullRequest,
      openSubagent: routes.openSession, openGoal: extras.setGoal)
  }

  /// Side chat, for a session the viewer can write to and may start one in, and that is not
  /// itself a side chat; `nil` hides it.
  static func sideChat(_ store: ConversationStore, routes: Routes) -> (@MainActor () -> Void)? {
    guard offersSideChat(store) else { return nil }
    return { startSideChat(store, routes: routes) }
  }

  /// Whether the session offers a side chat: see ``sideChat(_:routes:)``. Who may start one is
  /// the server's answer, read by the core (web `supportsSideChat`, `useCanStartSideChat`).
  static func offersSideChat(_ store: ConversationStore) -> Bool {
    let settings = store.header?.settings
    return !ComposerAdapter.isReadOnly(store) && settings?.isSideChat != true
      && settings?.sideChatSourceId == nil
      && OmnigentCoreFFI.offersSideChat(
        harness: settings?.harness, sideChatAllowed: settings?.sideChatAllowed,
        permissionLevel: store.header?.permissionLevel)
  }

  /// Sends the composer's draft and does what its command leaves to the screen: `/new` opens a
  /// blank session, `/side` a side chat, `/goal` the Goal sheet, and a claude-sdk `/clear` the
  /// session it continues in. A `/side` the agent forks itself is a message like any other,
  /// whose fork the window then waits for; `/rewind`'s picker shows from the composer.
  static func send(
    _ store: ConversationStore, newSession: (@MainActor () -> Void)?, routes: Routes
  ) async {
    watchForks(store, routes: routes)
    switch await store.composer.send() {
    case .handled, .rewind: break
    case .newSession: newSession?()
    case .sideChat(let question):
      // A typed `/side` is done once its side chat opens.
      if startSideChat(store, routes: routes, question: question) { store.composer.text = "" }
    case .goal: routes.showGoal()
    case .openSession(let sessionID): routes.openSession(sessionID)
    }
  }

  /// Opens in this window the side chat that each `/side` message asks the agent to fork, sent
  /// now or later from the queue: the composer asks for the wait as the message goes out.
  static func watchForks(_ store: ConversationStore, routes: Routes) {
    store.composer.awaitSideChatFork = routes.awaitForkedSideChat
  }

  /// Opens a new side chat next to this chat, whatever the harness; its first message creates
  /// it. A `quote` (selected transcript text) starts its draft quoted; a `question` typed after
  /// `/side` is sent at once.
  /// - Returns: Whether it opened; a window without tabs says why not.
  @discardableResult
  static func startSideChat(
    _ store: ConversationStore, routes: Routes, quote: String? = nil, question: String = ""
  ) -> Bool {
    guard let open = routes.openNewSideChat else {
      routes.report("Side chats open in tabs, which this window doesn't have.")
      return false
    }
    let start = sideChatStart(harness: store.header?.settings?.harness, quote: quote)
    open(question.isEmpty ? start.draft : question, !question.isEmpty)
    return true
  }

  /// "Reply" and "Ask in side chat" for text selected in the transcript, for a viewer who can
  /// write (web `SelectionPopup`).
  static func addSelectionActions(
    to actions: inout ConversationActions, store: ConversationStore, routes: Routes
  ) {
    guard !ComposerAdapter.isReadOnly(store) else { return }
    let composer = store.composer
    actions.replyWithSelection = { text in composer.quote(text) }
    if sideChat(store, routes: routes) != nil {
      actions.askInSideChat = { text in startSideChat(store, routes: routes, quote: text) }
    } else if let settings = store.header?.settings,
      settings.isSideChat || settings.sideChatSourceId != nil
    {
      // In a side chat, asking quotes into its own composer (web `sideChatSelectionTarget`).
      actions.askInSideChat = { text in
        composer.text = replyQuote(draft: composer.text, selection: text)
      }
    }
  }

  /// The tray's task indicators.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - screen: The screen's state, for the sub-agent sections and their requests.
  /// - Returns: The indicators.
  static func indicators(_ store: ConversationStore, screen: ConversationViewState)
    -> ComposerTaskIndicators
  {
    let background = store.sections.first { $0.id == "status" }?.details
      .first { $0.id == "background" }.flatMap { Int($0.text) }
    let tasks = backgroundTasks(store.sections)
    var indicators = ComposerTaskIndicators(
      backgroundTasks: background ?? 0, backgroundTaskList: tasks.list,
      backgroundTaskNote: tasks.note,
      subagents: SubagentGroup(state: screen)?.tally ?? [],
      goal: store.tools.goal.map(goal))
    indicators.agentWorking = screen.header.status == .running
    return indicators
  }

  /// The named background tasks of the core's `background-tasks` section, and its note about
  /// the ones it could not name.
  static func backgroundTasks(_ sections: [OmnigentCoreFFI.EventSection])
    -> (list: [ComposerBackgroundTask], note: String?)
  {
    let details = sections.first { $0.id == "background-tasks" }?.details ?? []
    let list = details.filter { $0.id != "undetailed" }.map { detail in
      ComposerBackgroundTask(
        id: detail.id, title: detail.title, command: detail.text.isEmpty ? nil : detail.text)
    }
    return (list, details.first { $0.id == "undetailed" }?.text)
  }

  /// "#1234", or "3 PRs"; `nil` without linked pull requests.
  /// The composer chip's linked PRs with their live status, the ones that need the user first
  /// (the web's order); equal statuses keep the server's order.
  static func pullRequestPreview(_ panel: SessionPanelStore?) -> [PullRequestSummary] {
    guard let panel, case .loaded(let rows, _) = PullRequestAdapter.state(panel) else { return [] }
    return rows.enumerated()
      .sorted { ($0.element.status.priority, $0.offset) < ($1.element.status.priority, $1.offset) }
      .map(\.element)
  }

  /// Puts the linked PRs' label, top status and hover preview on the composer tray.
  static func setPullRequests(
    _ panel: SessionPanelStore?, label: String?, on tray: inout ComposerTray
  ) {
    tray.pullRequest = label
    tray.pullRequestPreview = pullRequestPreview(panel)
    tray.pullRequestStatus = tray.pullRequestPreview.first?.status
  }

  static func pullRequestLabel(_ panel: SessionPanelStore?) -> String? {
    guard case .loaded(let list) = panel?.pullRequests else { return nil }
    switch list.pullRequests.count {
    case 0: return nil
    case 1: return list.pullRequests.first.map { "\($0.numberPrefix)\($0.number)" }
    case let count: return "\(count) PRs"
    }
  }

  static func goal(_ goal: SessionGoal) -> ComposerGoal {
    ComposerGoal(
      objective: goal.objective, status: goal.status,
      usage: ComposerGoal.usage(
        tokensUsed: goal.tokensUsed, tokenBudget: goal.tokenBudget,
        seconds: goal.timeUsedSeconds),
      tokenBudget: goal.tokenBudget, canPause: goal.canPause, canResume: goal.canResume)
  }

  /// The goal sheet for the session's goal control, `nil` when it has none.
  static func goalSheet(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> GoalSheetState? {
    let tools = store.tools
    let mode: GoalSheetState.Mode
    switch goalControl(store, summary: summary) {
    case .managed: mode = .managed(goal: tools.goal.map(goal))
    case .command(let backend): mode = .command(backend: backend, goal: tools.goal.map(goal))
    case nil: return nil
    }
    return GoalSheetState(
      mode: mode, isBusy: tools.isBusy, errorMessage: tools.lastError?.message,
      isReadOnly: ComposerAdapter.isReadOnly(store))
  }

  /// The goal sheet's actions: save, pause or clear a managed goal; send a command goal.
  static func goalActions(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?,
    dismiss: @escaping @MainActor () -> Void, report: @escaping @MainActor (String) -> Void
  ) -> GoalSheetActions {
    let tools = store.tools
    if case .command = goalControl(store, summary: summary) {
      let send: @MainActor (String) -> Void = { condition in
        guard !ComposerAdapter.isReadOnly(store), let command = goalCommand(condition: condition)
        else { return }
        let composer = store.composer
        guard composer.text.isEmpty, composer.attachments.items.isEmpty, composer.quotes.isEmpty,
          composer.mentions.isEmpty, composer.reviewComments.isEmpty
        else {
          report("Send or clear the message you are writing before changing the goal.")
          return
        }
        composer.text = command
        dismiss()
        Task { await composer.send() }
      }
      var actions = GoalSheetActions(submit: { condition, _ in send(condition) }, dismiss: dismiss)
      // A native Claude control accepts clear. A framework agent named Polly only starts goals.
      if goalControl(store, summary: nil) == .command(backend: "Claude"),
        !ComposerAdapter.isReadOnly(store)
      {
        actions.clear = { send("clear") }
      }
      return actions
    }
    return GoalSheetActions(
      submit: { objective, budget in
        Task {
          let isNew = tools.goal == nil
          if await tools.saveGoal(objective: objective, tokenBudget: budget, activate: isNew) {
            dismiss()
          }
        }
      },
      setActive: { active in Task { await tools.setGoalActive(active) } },
      clear: {
        Task {
          await tools.clearGoal()
          if tools.lastError == nil { dismiss() }
        }
      },
      dismiss: {
        tools.dismissError()
        dismiss()
      })
  }
}

// MARK: - Session Goal Presenter

/// Keeps the visible session's goal current and opens its controls.
struct SessionGoalPresenter {
  let conversation: ConversationStore
  let summary: OmnigentCoreFFI.SessionSummary?
  @NativeValue var isPresented: Bool
  var health: ConnectionHealth?
  let report: @MainActor (String) -> Void

  fileprivate struct FallbackRead: Equatable {
    var owner: ObjectIdentifier
    var active: Bool
    var reconnections: Int
    var running: Bool
  }

  fileprivate var currentSummary: OmnigentCoreFFI.SessionSummary? {
    summary?.id == conversation.sessionID ? summary : nil
  }

  fileprivate var control: GoalControl? {
    SessionToolsAdapter.goalControl(conversation, summary: currentSummary)
  }

  fileprivate func fallback(in context: NativeViewContext) -> FallbackRead? {
    guard control == .managed,
      !conversation.tools.acceptsGoal(currentSummary?.currentGoalObservation),
      !conversation.tools.acceptsGoal(conversation.header?.goalObservation),
      !context.isTabContentHidden, health?.reachability.isDisrupted != true
    else { return nil }
    return FallbackRead(
      owner: ObjectIdentifier(conversation), active: context.appearsActive,
      reconnections: health?.reconnections ?? 0, running: conversation.isRunning)
  }

}

extension GoalSheet: PageContent {}

/// Owns the optional fallback read separately from the sheet's live progress.
final class SessionGoalObservation {
  private let changes = NativeObservation()
  private let form = NativeObservation()
  private let activity = VisibleActivity()
  private let presentation = PageAdapterSheet()
  private var read: SessionGoalPresenter.FallbackRead?
  private var control: GoalControl?
  private weak var owner: ConversationStore?
  private var loading: Task<Void, Never>?

  deinit { loading?.cancel() }

  func update(_ input: SessionGoalPresenter, in context: NativeViewContext) {
    let conversation = input.conversation
    if let owner, owner !== conversation {
      stop()
      input.isPresented = false
    }
    owner = conversation
    changes.start {
      (input.currentSummary?.currentGoalObservation, input.control, input.fallback(in: context))
    } deliver: { [weak self] snapshot in
      guard let self else { return }
      conversation.tools.observeGoal(snapshot.0)
      let offers = snapshot.1 != nil
      if conversation.composer.offersGoal != offers { conversation.composer.offersGoal = offers }
      if control != nil, control != snapshot.1 { input.isPresented = false }
      control = snapshot.1
      guard read != snapshot.2 else { return }
      read = snapshot.2
      activity.update(nil, attached: false, in: context)
      guard read != nil else { return }
      activity.update(
        { _ in
          var seconds = 5
          while !Task.isCancelled {
            let available = await conversation.tools.refreshGoal(quietly: true)
            seconds = available ? 5 : min(seconds * 2, 60)
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
          }
        }, attached: true, in: context)
    }
    form.observe { [weak self] in self?.show(input, in: context) }
  }

  private func show(_ input: SessionGoalPresenter, in context: NativeViewContext) {
    let store = input.conversation
    let summary = input.currentSummary
    guard input.isPresented, let state = SessionToolsAdapter.goalSheet(store, summary: summary)
    else {
      loading?.cancel()
      loading = nil
      presentation.dismiss()
      return
    }
    let dismiss = { @MainActor in input.isPresented = false }
    let actions = SessionToolsAdapter.goalActions(
      store, summary: summary, dismiss: dismiss, report: input.report)
    presentation.show(
      GoalSheet(state: state, actions: actions),
      id: ObjectIdentifier(store), layout: ("Session Goal", CGSize(width: 490, height: 470)),
      in: context, onDismiss: dismiss)
    if input.control == .managed, loading == nil {
      loading = Task { await store.tools.refreshGoal(quietly: false) }
    }
  }

  func stop() {
    changes.cancel()
    form.cancel()
    presentation.dismiss()
    activity.update(nil, attached: false, in: .init())
    loading?.cancel()
    loading = nil
    read = nil
    control = nil
    owner = nil
  }
}

// MARK: - Rewind Adapter

/// The `/rewind` picker's view state and actions over the composer's ``RewindPicker``.
enum RewindAdapter {
  static func state(_ picker: RewindPicker) -> RewindPickerState {
    let phase: RewindPickerState.Phase =
      switch picker.phase {
      case .loading: .loading
      case .loaded: .loaded
      case .failed(let message): .failed(message)
      }
    let older: RewindPickerState.Older =
      switch picker.older {
      case .loading: .loading
      case .failed(let message): .failed(message)
      case .idle: picker.olderCursor == nil ? .none : .available
      }
    return RewindPickerState(
      phase: phase,
      prompts: picker.prompts.map { RewindPickerState.Prompt(id: $0.itemId, text: $0.text) },
      older: older)
  }

  /// Choosing a prompt rewinds, then opens the new session; a warning about attachments that
  /// did not come back is reported once it opens.
  static func actions(
    _ picker: RewindPicker, composer: ComposerStore, open: @escaping @MainActor (String) -> Void,
    report: @escaping @MainActor (String) -> Void
  ) -> RewindPickerActions {
    RewindPickerActions(
      choose: { id in
        guard let prompt = picker.prompts.first(where: { $0.itemId == id }) else { return }
        Task {
          guard let outcome = await composer.rewind(to: prompt) else { return }
          open(outcome.sessionID)
          if let warning = outcome.warning { report(warning) }
        }
      },
      loadOlder: { Task { await picker.loadOlder() } },
      dismiss: { composer.dismissRewindPicker() })
  }
}

/// Shows the composer's `/rewind` picker, which reads its prompts as it opens.
final class SessionRewindPresenter {
  private let changes = NativeObservation()
  private let presentation = PageAdapterSheet()
  private weak var current: RewindPicker?
  private var loading: Task<Void, Never>?

  deinit { loading?.cancel() }

  func update(
    composer: ComposerStore, open: @escaping @MainActor (String) -> Void,
    report: @escaping @MainActor (String) -> Void, in context: NativeViewContext
  ) {
    changes.observe { [weak self] in
      guard let self else { return }
      guard let picker = composer.rewindPicker else { return close() }
      let sheet = RewindPickerSheet(
        state: RewindAdapter.state(picker),
        actions: RewindAdapter.actions(picker, composer: composer, open: open, report: report))
      presentation.show(
        sheet, id: ObjectIdentifier(picker),
        layout: ("Rewind", CGSize(width: 560, height: 540)), in: context
      ) {
        if composer.rewindPicker === picker { composer.dismissRewindPicker() }
      }
      if current !== picker {
        current = picker
        loading?.cancel()
        loading = Task { await picker.load() }
      }
    }
  }

  func stop() {
    changes.cancel()
    close()
  }

  private func close() {
    current = nil
    loading?.cancel()
    loading = nil
    presentation.dismiss()
  }
}

extension RewindPickerSheet: PageContent {}
