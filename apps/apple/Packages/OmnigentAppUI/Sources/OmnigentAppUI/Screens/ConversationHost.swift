import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
import OmnigentUIComponents

final class ConversationHost: NativeSlot {
  private(set) var input: ConversationContainer
  private let body = NativeSlot(content: nil)
  private let display = NativeObservation()
  private let terminal = NativeObservation()
  private let running = NativeObservation()
  private let configuration = NativeObservation()
  private let preferences: ComposerPreferencesReader
  private let tasks = TasksTabOnOpen()
  private let goal = SessionGoalObservation()
  private let rewind = SessionRewindPresenter()
  private let queueWatch = VisibleActivity()
  private let queueChanges = NativeObservation()
  private var activeQueue: QueueRead?
  private let media = MessageMediaEnvironment()
  private let prLinks = NativeObservation()
  private let prLoading = ConversationRead<ObjectIdentifier>()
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
  private struct QueueRead: Equatable {
    let owner: ObjectIdentifier
    let running: Bool
    let waiting: Bool
    let reconnections: Int
  }
  init(_ input: ConversationContainer, in context: NativeViewContext) {
    self.input = input
    preferences = ComposerPreferencesReader(
      preferences: input.local.composerPreferences, defaults: context.settingsDefaults)
    super.init(frame: .zero)
    #if DEBUG
      let root = NativeStack()
      root.append(
        PerformanceHooks(PerfConversationHooks.names) { [weak self] name in
          self?.hooks?.perform(name)
        }, fixed: 0)
      root.append(body, share: 1)
      content = root
    #else
      content = body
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
  deinit { settings?.cancel() }
  func apply(_ next: ConversationContainer, in context: NativeViewContext) {
    (input, input.context) = (next.keepingState(of: input), context)
    input.context.presentationAnchor = self
    if attached { refresh() }
  }
  private func refresh() {
    let (chat, context) = (input, input.context)
    if context.isTabContentHidden {
      stop()
      if let view = body.content { chat.screen(chat.state).update(view, in: context) }
      return
    }
    let (store, composer) = (chat.conversation, chat.conversation.composer)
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
      let work: (@MainActor (Bool) async -> Void)? =
        if running { { _ in await composer.watchRunningSubmissionModes() } } else { nil }
      self?.modes.update(work, attached: running, in: context)
    }
    terminal.bind {
      chat.terminals?.terminals.harness
    } update: { _ in
      chat.attachHarness()
    }
    prLinks.bind { [panel = chat.panel] () -> Bool in
      guard let panel, panel.referenceInfo == nil else { return false }
      if ComposerAdapter.quickAnswer(store)?.answer.contains("#") == true { return true }
      return store.displayRows.reversed().contains {
        ($0.role == .assistant || $0.role == .user) && $0.text.contains("#")
      }
    } update: { [weak self, panel = chat.panel] needed in
      self?.prLoading.update(needed ? panel.map(ObjectIdentifier.init) : nil) { _ in
        await panel?.loadChatReferenceInfo()
      }
    }
    let report: @MainActor (String) -> Void = { [list = chat.failureList] in
      list.messages.append($0)
    }
    var values = context
    values.setWorkspaceComposerOwner(store)
    media.update(
      &values, workspace: chat.workspace, viewer: chat.linkedWorkspace, conversation: store,
      report: report)
    values.answerSessionDirectory = chat.answerSessions
    goal.update(
      SessionGoalPresenter(
        conversation: store, summary: chat.summary, isPresented: chat.local.showsGoal,
        health: chat.connectionHealth, report: report), in: context)
    rewind.update(
      composer: composer, open: chat.toolRoutes.openSession, report: report, in: context)
    dialogs.update(chat, in: context)
    panel.update(chat.windowLoadsPanel ? nil : chat)
    #if DEBUG
      hooks = PerfConversationHooks(
        showPanel: PerfConversationHooks.showingPanel(
          window: chat.tabRoutes?.windowPanel?.chrome, ownPanel: chat.showsInspector,
          ownTab: chat.local.inspectorTab), openBrowser: chat.tabRoutes?.openBrowser,
        openSideChat: chat.tabRoutes?.openNewSideChat)
    #endif
    display.start {
      let state = chat.state
      var local = values
      (local.chatPullRequestScope, local.taskMarkerLinks, local.openDecisionBrowser) = (
        state.chatPullRequestReferences, chat.taskMarkerLinks, chat.decisionBrowserAction
      )
      return (chat.screen(state), local, state.terminalAvailable, chat.composerWatch)
    } deliver: { [weak self] screen, local, available, watchComposer in
      guard let self else { return }
      observeQueue(chat, terminalAvailable: available, in: local)
      watch.update(watchComposer, attached: true, in: local)
      body.mount(screen, in: local)
    }
  }
  private func observeQueue(
    _ chat: ConversationContainer, terminalAvailable: Bool, in context: NativeViewContext
  ) {
    queueChanges.bind { () -> QueueRead? in
      guard !context.isTabContentHidden,
        !(terminalAvailable && context.offersTerminalView && chat.modeRoute.mode == .terminal),
        chat.conversation.composer.tracksNativeQueue,
        chat.connectionHealth?.reachability.isDisrupted != true
      else { return nil }
      return QueueRead(
        owner: ObjectIdentifier(chat.conversation), running: chat.conversation.isRunning,
        waiting: chat.conversation.composer.nativeQueue?.items.isEmpty == false,
        reconnections: chat.connectionHealth?.reconnections ?? 0)
    } update: { [weak self] read in
      guard let self, activeQueue != read else { return }
      let previous = activeQueue
      activeQueue = read
      queueWatch.update(nil, attached: false, in: context)
      guard let read else { return }
      let queueChanged =
        previous?.owner == read.owner && previous?.reconnections == read.reconnections
        && previous?.waiting != read.waiting
      queueWatch.update(
        { resumed in
          if resumed || !queueChanged { await chat.conversation.composer.refreshNativeQueue() }
          await chat.watchNativeQueue(chat.local.legacyQueue)
        }, attached: true, in: context)
    }
  }
  private func observeSession() {
    let (store, composer) = (input.conversation, input.conversation.composer)
    var initial = true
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
    for observer in [display, terminal, submission, queueChanges, prLinks] { observer.cancel() }
    activeQueue = nil
    modes.update(nil, attached: false, in: input.context)
    watch.update(nil, attached: false, in: input.context)
    queueWatch.update(nil, attached: false, in: .init())
    prLoading.stop()
    tasks.stop()
    media.stop()
    goal.stop()
    rewind.stop()
    panel.stop()
    dialogs.stop()
    #if DEBUG
      hooks = nil
    #endif
  }
}
struct ConversationHarnessTerminal: PageContent {
  let surface: TerminalSurfaceController?
  let harness: String?
  let error: GhosttyError?
  var terminals: TerminalStore?
  var split: TerminalSplitPanes?
  var attachShell: @MainActor (String) -> TerminalSurfaceController? = { _ in nil }
  var report: @MainActor (String) -> Void = { _ in }
  var opener: TerminalLinkOpener?
  func makeView(in context: NativeViewContext) -> NativeView {
    let host = HarnessTerminalHost(frame: .zero)
    update(host, in: context)
    return host
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? HarnessTerminalHost)?.apply(self, in: context)
  }
  fileprivate var closePrompt: ShellClosePrompt {
    ShellClosePrompt(
      pending: NativeValue(get: { split?.closingShell }, set: { split?.closingShell = $0 }),
      targets: { id in
        guard let terminals else { return [nil] }
        let name = terminals.terminals.rows.first { $0.terminal.id == id }?.terminal.displayLabel
        return [ShellCloseTarget(store: terminals, terminalID: id, name: name)]
      },
      close: { id in
        guard let store = terminals?.terminals else { return }
        split?.closingShell = nil
        Task {
          await store.delete(id)
          if let error = store.lastError {
            report("The shell could not be closed: \(error.message)")
          }
        }
      })
  }
}
private final class HarnessTerminalHost: NativeSlot {
  private let changes = NativeObservation()
  private let prompt = ConversationRead<String>()
  private let pruning = ConversationRead<String>()
  private var splitView: NativeView?
  private var focusedPane: TerminalPaneKey?
  private var focusTask: Task<Void, Never>?
  private var input: ConversationHarnessTerminal?
  private var context = NativeViewContext()
  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached, let input {
        apply(input, in: context)
      } else {
        changes.cancel()
        prompt.stop()
        pruning.stop()
        focusTask?.cancel()
      }
    }
  }
  func apply(_ input: ConversationHarnessTerminal, in context: NativeViewContext) {
    (self.input, self.context) = (input, context)
    let split = input.split
    changes.start {
      (split?.state, input.terminals?.terminals.rows.map(\.terminal.id), split?.closingShell)
    } deliver: { [weak self] snapshot in
      guard let self else { return }
      if let ids = snapshot.1 { split?.follow(listedTerminalIDs: Set(ids)) }
      if contentIsAttached {
        prompt.update(snapshot.2) { _ in await input.closePrompt.present(in: context) }
        let shells = snapshot.0?.layout.keys.compactMap(\.shellID) ?? []
        pruning.update(shells.isEmpty ? nil : split?.sessionID) { _ in
          guard let store = input.terminals?.terminals,
            case .success(let listed) = await store.list(), !Task.isCancelled
          else { return }
          split?.prune(keeping: Set(listed.map(\.id)))
        }
      }
      guard input.surface != nil || snapshot.0 != nil else {
        (splitView, focusedPane) = (nil, nil)
        let body = NativeStack()
        body.append(TerminalPlaceholderView(harness: input.harness).makeView(in: context), share: 1)
        if let error = input.error {
          body.append(
            contentCaption(
              String(describing: error), symbol: "exclamationmark.triangle", in: context,
              color: .errorRed))
        }
        content = body
        return
      }
      let selected = snapshot.0?.focused ?? .agent
      let layout = TerminalSplitView(
        state: snapshot.0, resize: { split?.resize(at: $0, to: $1) },
        updatePane: { view, key, values in
          (view as? HarnessPane)?.update(key, input: input, selected: selected, in: values)
        },
        pane: { key, values in
          let view = HarnessPane(frame: .zero)
          view.update(key, input: input, selected: selected, in: values)
          return view
        })
      if let splitView {
        layout.update(splitView, in: context)
      } else {
        splitView = layout.makeView(in: context)
        content = splitView
      }
      if let focusedPane, focusedPane != selected {
        focusTask?.cancel()
        focusTask = Task { [weak self] in
          guard (try? await Task.sleep(for: .milliseconds(100))) != nil, let self,
            contentIsAttached, context.isActiveTabPane, !context.isTabContentHidden,
            let input = self.input
          else { return }
          let controller =
            selected.shellID.flatMap { input.terminals?.controllers[$0] } ?? input.surface
          if controller?.hasKeyboardFocus == false { controller?.focus() }
        }
      }
      focusedPane = selected
    }
  }
}
private final class HarnessPane: NativeSlot {
  private let focus = NativeObservation()
  private weak var controller: TerminalSurfaceController?
  func update(
    _ key: TerminalPaneKey, input: ConversationHarnessTerminal, selected: TerminalPaneKey,
    in context: NativeViewContext
  ) {
    let next: TerminalSurfaceController? =
      switch key {
      case .agent: input.surface
      case .shell(let id): controller ?? input.attachShell(id)
      }
    if next !== controller || content == nil {
      controller = next
      focus.cancel()
      if let next {
        content = SessionTerminalView(controller: next, opener: input.opener)
        var initial = true
        focus.bind {
          next.hasKeyboardFocus
        } update: { [weak split = input.split] hasFocus in
          if !initial, hasFocus { split?.focus(key) }
          initial = false
        }
      } else {
        let label = contentCaption("Terminal Unavailable", symbol: "apple.terminal", in: context)
        if key == .agent { label.identify("terminal-split-agent-unavailable") }
        content = label
      }
    }
    guard let terminal = content as? SessionTerminalView else { return }
    (terminal.openTerminalURL, terminal.isEnabled) = (input.opener, context.isEnabled)
    terminal.updateFocus(
      isShown: !context.isTabContentHidden, isActive: context.isActiveTabPane && key == selected)
  }
}
struct ClaudeTerminalQueue: Equatable {
  let ids: [String]
  let canSubmit: Bool
  init(screen: String, pending: [HarnessQueueItem]) {
    var faint = false
    let rendered = screen.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
      ScreenLine($0, faint: &faint)
    }
    let lines = rendered.map(\.text)
    guard let bottom = Self.lastRule(in: lines[...]),
      let top = Self.lastRule(in: lines[..<bottom.lowerBound]),
      lines[top].elementsEqual(lines[bottom]),
      let hint = Self.actionHintStart(in: lines[..<top.lowerBound])
    else {
      (ids, canSubmit) = ([], false)
      return
    }
    let editor = top.upperBound..<bottom.lowerBound
    let prompt = lines[editor].filter { !$0.isEmpty }
    let empty = prompt == ["❯"] || Self.isPlaceholder(prompt, in: rendered[editor])
    var (remaining, matches) = (lines[..<hint], [String]())
    for row in pending.reversed() {
      while remaining.last?.isEmpty == true { remaining = remaining.dropLast() }
      guard let start = remaining.lastIndex(where: { $0.hasPrefix("❯") }) else { break }
      let display = [String(remaining[start].dropFirst())] + remaining[(start + 1)...]
      guard Self.displayEnd(of: row.text, in: display) == display.endIndex else { break }
      matches.append(row.id)
      remaining = remaining[..<start]
    }
    ids = Array(matches.reversed())
    canSubmit = empty && !ids.isEmpty && ids == pending.map(\.id)
  }
  private struct ScreenLine {
    var text = ""
    var regular = ""
    init(_ line: Substring, faint: inout Bool) {
      var start = line.startIndex
      for control in line.matches(
        of: #/\u{1B}\[([0-9;:]*)m|\u{1B}\](?:8|10|11);[^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\)/#)
      {
        let span = line[start..<control.range.lowerBound]
        text.append(contentsOf: span)
        if !faint { regular.append(contentsOf: span) }
        switch control.1 {
        case "2": faint = true
        case "", "0", "22": faint = false
        default: break
        }
        start = control.range.upperBound
      }
      text.append(contentsOf: line[start...])
      if !faint { regular.append(contentsOf: line[start...]) }
      text = text.trimmingCharacters(in: .whitespaces)
    }
  }
  private static func isPlaceholder(_ prompt: [String], in rows: ArraySlice<ScreenLine>) -> Bool {
    let placeholder = "❯ Press up to edit queued messages"
    let line = prompt.first?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
    let clipped =
      prompt.count == 1 && line.hasPrefix("❯ Press up") && line.hasSuffix("…")
      && placeholder.hasPrefix(line.dropLast())
    guard clipped || displayEnd(of: placeholder, in: prompt) == prompt.endIndex else {
      return false
    }
    let regular = rows.map(\.regular).joined().filter { !$0.isWhitespace }
    return ["", "❯", "P", "❯P"].contains(regular)
  }
  private static func actionHintStart(in lines: ArraySlice<String>) -> Int? {
    let hint = "ctrl+x ctrl+s to send now"
    guard let latestPrompt = lines.lastIndex(where: { $0.hasPrefix("❯") }) else { return nil }
    return lines[(latestPrompt + 1)...].indices.last { index in
      let first = lines[index]
      guard !first.isEmpty, hint.hasPrefix(first) else { return false }
      return displayEnd(of: hint, in: lines[index...].prefix { !$0.isEmpty }) != nil
    }
  }
  private static func displayEnd<Lines: Collection>(of text: String, in lines: Lines) -> Lines
    .Index? where Lines.Element == String
  {
    var remainder = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")[...]
    guard !remainder.isEmpty else { return nil }
    for index in lines.indices {
      let fragment = lines[index].split(whereSeparator: \.isWhitespace).joined(separator: " ")
      guard remainder.hasPrefix(fragment) else { return nil }
      remainder = remainder.dropFirst(fragment.count)
      if remainder.first == " " { remainder = remainder.dropFirst() }
      if remainder.isEmpty { return lines.index(after: index) }
    }
    return nil
  }
  private static func lastRule(in lines: ArraySlice<String>) -> Range<Int>? {
    func isSegment(_ line: String) -> Bool { !line.isEmpty && line.allSatisfy { $0 == "─" } }
    guard let last = lines.lastIndex(where: isSegment) else { return nil }
    var first = last
    while first > lines.startIndex && isSegment(lines[first - 1]) { first -= 1 }
    return lines[first].count >= 3 ? first..<(last + 1) : nil
  }
}
@Observable @MainActor
final class ClaudeQueuePresentation {
  var visible: ClaudeTerminalQueue?
  var pressedIDs: [String] = []
}
extension ConversationContainer {
  func watchNativeQueue(_ presentation: ClaudeQueuePresentation) async {
    let composer = conversation.composer
    while !Task.isCancelled {
      let visible = legacyClaudeQueue()
      if visible != presentation.visible { presentation.visible = visible }
      if !presentation.pressedIDs.isEmpty, !composer.nativeQueueIsStale,
        presentation.pressedIDs != composer.nativeQueue?.items.map(\.id)
      {
        presentation.pressedIDs = []
      }
      let waiting = composer.nativeQueue?.items.isEmpty == false
      guard conversation.isRunning || waiting,
        (try? await Task.sleep(for: .seconds(waiting ? 1 : 3))) != nil
      else { return }
      await composer.refreshNativeQueue()
    }
  }
  func pendingSubmission(for rowID: String) -> PendingSubmission? {
    let composer = conversation.composer
    guard isSessionOwner, !ComposerAdapter.isReadOnly(conversation),
      let queue = composer.nativeQueue,
      let input = conversation.pendingMessages.input(for: rowID, in: queue)
    else { return nil }
    let all = queue.scope == "all" || queue.scope == "pending"
    let action =
      queue.scope == "pending"
      ? terminalSubmission(local.legacyQueue) : (all ? queue.items.first?.action : input.action)
    let reason = submissionBlocker(queue, input: input, action: action)
    return PendingSubmission(startsAll: all && queue.items.count > 1, unavailableReason: reason) {
      guard reason == nil, let action, isSessionOwner, composer.nativeQueue == queue,
        !composer.nativeQueueIsStale, composer.startingQueueAction == nil,
        ComposerAdapter.availability(conversation).reason == nil,
        conversation.pendingMessages.input(for: rowID, in: queue)?.id == input.id
      else { return }
      composerActions.extras.startHarnessQueue?(action)
    }
  }
  private func submissionBlocker(_ queue: HarnessQueue, input: HarnessQueueItem, action: String?)
    -> String?
  {
    if let reason = ComposerAdapter.availability(conversation).reason { return reason }
    if conversation.composer.nativeQueueIsStale { return "Waiting for the queue to reconnect" }
    if conversation.composer.startingQueueAction != nil { return "Starting queued input…" }
    guard action == nil else { return nil }
    if queue.scope == "first", input.id != queue.items.first?.id {
      return "Only the first queued message can start now"
    }
    guard queue.scope == "pending" else { return "Waiting for the agent to allow Submit now" }
    guard usesClaudeTerminal else { return "This host doesn’t offer Submit now" }
    let presentation = local.legacyQueue
    if !presentation.pressedIDs.isEmpty { return "Submit now requested" }
    guard let connection = harnessSurface?.connection,
      case .attached(let readOnly) = connection.state
    else { return "Waiting for Claude’s terminal to connect" }
    if readOnly { return "The terminal is read-only" }
    return presentation.visible?.ids == queue.items.map(\.id)
      ? "Waiting for an empty terminal prompt" : "Waiting for Claude to confirm the queue"
  }
  private func terminalSubmission(_ presentation: ClaudeQueuePresentation) -> String? {
    let composer = conversation.composer
    guard isSessionOwner, ComposerAdapter.availability(conversation).reason == nil,
      !composer.nativeQueueIsStale, let queue = composer.nativeQueue, queue.scope == "pending",
      let visible = presentation.visible, visible.canSubmit, visible.ids == queue.items.map(\.id),
      presentation.pressedIDs.isEmpty,
      harnessSurface?.connection?.state == .attached(readOnly: false)
    else { return nil }
    return visible.ids.first
  }
  func nativeQueueActions(_ extras: ComposerExtraActions, _ presentation: ClaudeQueuePresentation)
    -> ComposerExtraActions
  {
    guard conversation.composer.nativeQueue?.scope == "pending" else { return extras }
    var actions = extras
    actions.startHarnessQueue = { id in
      guard terminalSubmission(presentation) == id else { return }
      let current = legacyClaudeQueue()
      guard let visible = current, visible == presentation.visible,
        let connection = harnessSurface?.connection
      else {
        presentation.visible = current
        return
      }
      presentation.pressedIDs = visible.ids
      connection.send([0x18, 0x13])
    }
    return actions
  }
  private var usesClaudeTerminal: Bool {
    let (settings, config) = (conversation.header?.settings, conversation.composer.configuration)
    return [settings?.harness, settings?.wrapper, config?.harness, config?.wrapper].contains(
      "claude-native")
  }
  func legacyClaudeQueue() -> ClaudeTerminalQueue? {
    guard let queue = conversation.composer.nativeQueue, queue.scope == "pending",
      !queue.items.isEmpty, usesClaudeTerminal,
      let surface = harnessSurface, case .attached = surface.connection?.state,
      let screen = surface.styledScreenTailForQueue()
    else { return nil }
    return ClaudeTerminalQueue(screen: screen, pending: queue.items)
  }
  func applyTerminalQueue(
    _ presentation: ClaudeQueuePresentation, to state: inout ComposerViewState
  ) {
    guard let queue = presentation.visible, !queue.ids.isEmpty, state.harnessQueueScope == "pending"
    else { return }
    state.harnessQueueScope = "all"
    let action = state.isReadOnly ? nil : terminalSubmission(presentation)
    state.harnessQueue = state.harnessQueue.map { row in
      HarnessQueuedPrompt(
        id: row.id, text: row.text, action: action == row.id ? row.id : nil,
        isQueued: row.isQueued || queue.ids.contains(row.id))
    }
  }
}
