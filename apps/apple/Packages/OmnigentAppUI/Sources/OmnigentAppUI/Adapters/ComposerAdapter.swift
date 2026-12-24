import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import UniformTypeIdentifiers

/// Builds the composer's view state from a ``ConversationStore`` and turns the composer's
/// inputs into store calls.
enum ComposerAdapter {
  private static func applyNativeQueue(
    _ store: ConversationStore, to state: inout ComposerViewState
  ) {
    let composer = store.composer
    guard composer.tracksNativeQueue else { return }
    state.activePrompt = store.isRunning ? store.transcriptDigest.lastConsumedPrompt : nil
    let explicit = store.pendingMessages.queuedReceiptIDs
    state.harnessQueue =
      composer.nativeQueue?.items.map {
        HarnessQueuedPrompt(
          id: $0.id, text: $0.text, action: $0.action,
          isQueued: composer.nativeQueue?.scope != "pending" || explicit.contains($0.id))
      } ?? []
    state.harnessQueueScope = composer.nativeQueue?.scope
    state.startingHarnessQueue =
      composer.startingQueueAction != nil || composer.nativeQueueIsStale
  }

  /// The composer's view state.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - isStopping: An interrupt is in flight.
  ///   - dismissedError: A send failure the user dismissed; it stays hidden until a new one.
  ///   - server: The connected server, for the execution context.
  ///   - submitWithCommandReturn: Return inserts a newline and Command-Return sends.
  ///   - windowShowsOutage: The window's line says the server can't be reached, so the
  ///     composer's line, the same outage, stays away.
  /// - Returns: The state.
  static func state(
    _ store: ConversationStore, isStopping: Bool, dismissedError: CoreError?,
    server: OmnigentCoreFFI.ConnectedServer? = nil, submitWithCommandReturn: Bool = false,
    windowShowsOutage: Bool = false
  ) -> ComposerViewState {
    let composer = store.composer
    let settings = store.header?.settings
    var state = ComposerViewState(
      availability: availability(store), delivery: delivery(composer, dismissed: dismissedError),
      isRunning: store.isRunning, isStopping: isStopping,
      attachments: composer.attachments.items.map(attachment),
      configuration: configuration(composer, settings: settings),
      approvalModes: composer.approvalModeMenu.map(approvalModes),
      slashCommands: composer.slashCommands,
      mentionCandidates: composer.mentionCandidates,
      queue: composer.queue.items.map(queued),
      submitWithCommandReturn: submitWithCommandReturn,
      context: context(store, server: server), canSteer: composer.supportsSteering)
    state.canQueueWhileRunning = composer.supportsBusyQueue
    state.isReadOnly = isReadOnly(store)
    applyNativeQueue(store, to: &state)
    state.configuration?.busyReason = configurationBusyReason(store)
    // With no model chosen and no default named, the model it has been running on is shown.
    if state.configuration?.usesModelReport == false, state.configuration?.baseModel == nil {
      state.configuration?.baseModel = modelInUse(store.sections)
    }
    state.offersUnsentMessage = !composer.unsentOffers.isEmpty
    state.commandNotice = composer.commandNotice ?? composer.queueStartNotice
    state.mcpPanel = mcpPanel(store, server: server)
    state.quickAnswer = quickAnswer(store)
    state.slashCommandsNote = composer.skillsProblem
    state.mentionsNote = composer.mentionProblem
    state.mentions = composer.mentions
    state.reviewComments = composer.reviewComments.map { comment in
      ComposerReviewComment.make(
        id: comment.id, path: comment.path, old: comment.anchor.side == .left,
        lines: (comment.anchor.startLine ?? comment.anchor.line)...comment.anchor.line,
        body: comment.body)
    }
    state.quotes = composer.quotes
    state.approvalPickerRequest = composer.approvalPickerRequests
    state.asksToReplaceDraft = composer.pendingEdit != nil
    state.editLoads = composer.editLoads
    state.connection = windowShowsOutage && !store.isOffline ? nil : connection(store)
    state.statusPlaceholder = statusPlaceholder(store, connection: state.connection)
    state.liveness = LivenessAdapter.notice(store, serverURL: server?.baseUrl)
    if let fraction = contextFraction(store.sections) {
      var tray = ComposerTray(contextFraction: fraction)
      tray.contextTokens = contextTokens(store.sections)
      state.tray = tray
    }
    return state
  }

  static func slashCommand(_ command: OmnigentCoreFFI.SlashCommand)
    -> OmnigentUIComponents.SlashCommand
  {
    command
  }

  /// Whether the session can never take a message from this viewer (read-only, archived, closed
  /// or ended), unlike a session still loading.
  static func isReadOnly(_ store: ConversationStore) -> Bool {
    store.isClosed
      || store.header.map { $0.readOnly || $0.archived || $0.settings?.closed == true } ?? false
  }

  /// The approval-mode chip from the core's menu: clear names, the harness's own names, risk.
  static func approvalModes(_ menu: OmnigentCoreFFI.ApprovalModeMenu) -> ApprovalModes {
    ApprovalModes(
      title: "\(menu.harness) approvals", options: menu.options, selectedID: menu.selected)
  }

  static func queued(_ item: MessageQueue.Item) -> QueuedMessage {
    let state: QueuedMessage.State =
      switch item.state {
      case .queued: .queued
      case .sending: .sending
      case .waitingForHost: .waitingForHost
      case .failed(let message): .failed(message: message)
      }
    return QueuedMessage(
      id: String(item.id), text: item.text, state: state,
      files: item.extras.files.map { QueuedMessage.File(name: $0.name, isImage: $0.isImage) },
      mentions: item.extras.mentions)
  }

  /// Where the session runs: agent, host, workspace, server and sandbox, and why nothing can
  /// run there now.
  static func context(
    _ store: ConversationStore, server: OmnigentCoreFFI.ConnectedServer?
  ) -> ExecutionContext {
    let composer = store.composer
    let configuration = composer.configuration
    let harness = configuration?.harness ?? store.header?.settings?.harness
    let workspace = composer.workspace.flatMap { $0.hasPrefix("/") || $0.hasPrefix("~") ? $0 : nil }
    let sandbox = store.sections.first { $0.id == "sandbox" }.map {
      "Managed sandbox \u{00B7} \($0.summary)"
    }
    return ExecutionContext(
      agent: composer.configurationLabels?.harness ?? HarnessAppearance(harness: harness).label,
      harness: harness,
      host: ExecutionContext.hostDisplayName(
        composer.configurationCatalog?.host?.name ?? store.header?.settings?.hostId),
      hostKind: sandbox == nil ? .machine : .cloud,
      isHostOnline: configuration?.hostOnline ?? store.header?.settings?.hostOnline,
      server: ExecutionContext.serverDisplayName(
        name: server?.serverName, baseURL: server?.baseUrl),
      directory: workspace, branch: configuration?.gitBranch, sandbox: sandbox,
      unavailableReason: composer.executionUnavailableReason)
  }

  /// The composer's queue, approval-mode, history and mention actions over the store. A queue
  /// change while no turn runs drains it at once.
  static func extras(
    _ composer: ComposerStore, isRunning: @escaping @MainActor () -> Bool,
    reconnect: (@MainActor () -> Void)? = nil, prompts: (@MainActor () -> [String])? = nil
  ) -> ComposerExtraActions {
    let drain: @MainActor () -> Void = {
      Task { await composer.drainQueue(isRunning: isRunning()) }
    }
    var extras = ComposerExtraActions(
      selectApprovalMode: { mode in Task { await composer.selectApprovalMode(mode.id) } },
      editQueued: { message, text in
        guard let id = Int(message.id) else { return }
        composer.editQueued(id, text: text)
        drain()
      },
      sendQueuedNow: { message in
        guard let id = Int(message.id) else { return }
        Task { await composer.sendQueuedNow(id) }
      },
      removeQueued: { message in
        guard let id = Int(message.id) else { return }
        composer.removeQueued(id)
        drain()
      },
      moveQueued: { offsets, destination in
        composer.moveQueued(fromOffsets: offsets, toOffset: destination)
      },
      recallPrevious: recall(prompts),
      queueDraft: {
        composer.queueDraft()
        drain()
      },
      reconnect: reconnect,
      dismissCommandNotice: { composer.dismissCommandNotice() })
    extras.submitToHarness = { intent in
      isRunning() && composer.submitDraftToHarness(queueAfterTurn: intent == .queue)
    }
    extras.startHarnessQueue = { action in Task { await composer.startNativeQueue(action) } }
    extras.restoreUnsent = { composer.restoreUnsent() }
    extras.history = history(composer, prompts: prompts)
    extras.stagePastedText = composer.stagePastedText
    extras.attachMention = { composer.addMention($0) }
    extras.setMentionRemoval(composer.removeMention)
    extras.quotes = ComposerQuoteActions(
      remove: { composer.removeQuote(at: $0) },
      editLead: { composer.editQuoteLead(at: $0, text: $1) })
    extras.setSmartRouting = { enabled in Task { await composer.setSmartRouting(enabled) } }
    extras.replaceDraftWithEdit = { composer.replaceDraftWithEdit() }
    extras.keepDraftOverEdit = { composer.keepDraftOverEdit() }
    extras.liveness.checkAgain = reconnect
    return extras
  }
}

extension ComposerAdapter {
  static func availability(_ store: ConversationStore) -> ComposerAvailability {
    if store.isClosed { return .unavailable(reason: "This session is no longer available.") }
    if let settings = store.header?.settings, settings.closed {
      // Web `SideChatPane` and `readOnlyReasonForSessionLabels`.
      return .unavailable(
        reason: settings.isSideChat
          ? "This side chat has ended and can't be continued."
          : "This sub-agent session is closed.")
    }
    if let header = store.header {
      if header.readOnly { return .unavailable(reason: "You can read this session but not send.") }
      if header.archived { return .unavailable(reason: "This session is archived.") }
    }
    if store.isOffline {
      return .unavailable(reason: "Offline \u{2014} you can send once the server is back.")
    }
    if !store.isHydrated {
      // A stream retrying after a failure is reconnecting, not loading for the first time.
      if case .reconnecting(_, let failures, _) = store.link, failures > 0 {
        return .unavailable(reason: "Reconnecting\u{2026}")
      }
      return .unavailable(reason: "Waiting for the session to load\u{2026}")
    }
    return .available
  }

  static func delivery(_ composer: ComposerStore, dismissed: CoreError?) -> DeliveryState {
    if composer.isSending { return .sending }
    let error = composer.lastError == dismissed ? nil : composer.lastError
    if composer.isBlocked {
      return .uncertain(
        message: error?.message
          ?? "The last message may not have been delivered. Check the transcript, then continue.")
    }
    if let error { return .failed(message: error.message) }
    // A message that waits to be restored keeps its banner after the failure is dismissed.
    if let note = composer.unsentOffers.last?.failure { return .failed(message: note) }
    return .idle
  }

  static func attachment(_ item: OmnigentCoreFFI.DraftAttachment)
    -> OmnigentUIComponents.DraftAttachment
  {
    let state = attachmentState(item.status)
    return OmnigentUIComponents.DraftAttachment(
      id: String(item.id), title: item.filename, kind: item.isImage ? .image : .file,
      byteCount: Int64(clamping: item.byteCount), state: state)
  }

  static func attachmentState(_ status: UploadStatus) -> DraftAttachmentState {
    switch status {
    case .staged: .ready
    case .uploading(let progress): .uploading(progress: progress.isFinite ? progress : nil)
    case .uploaded: .uploaded
    case .failed(let message): .failed(message: message)
    case .uncertain(let message): .uncertain(message: message)
    }
  }

}

extension ComposerAdapter {
  /// Stages each input and uploads it. Core failures stay on the composer's error; files that
  /// could not be read are returned for the caller to show.
  /// - Parameters:
  ///   - inputs: Files or data the user added.
  ///   - composer: The composer.
  /// - Returns: One message per unreadable file.
  static func add(_ inputs: [ComposerAttachmentInput], to composer: ComposerStore) async -> [String]
  {
    let before = Set(composer.attachments.items.map(\.id))
    var failures: [String] = []
    for input in inputs {
      do {
        let file = try input.contents()
        composer.addAttachment(filename: file.name, mediaType: file.mediaType, data: file.data)
      } catch {
        failures.append("Could not read \(input.suggestedName): \(error.localizedDescription)")
      }
    }
    for item in composer.attachments.items where !before.contains(item.id) {
      guard composer.attachments.items.contains(where: { $0.id == item.id }) else { continue }
      await composer.upload(item.id)
    }
    return failures
  }

  /// The newest prompt, for composers that recall one (the CLI style).
  static func recall(_ prompts: (@MainActor () -> [String])?) -> (@MainActor () -> String?)? {
    guard let prompts else { return nil }
    return { prompts().last }
  }

  /// The user's messages, oldest first, for Up and Down recall; read on the key press only.
  static func prompts(_ store: ConversationStore) -> [String] {
    store.rows.compactMap { $0.role == .user && !$0.text.isEmpty ? $0.text : nil }
  }

  /// Up and Down recall, pulling back the last queued message, and ⌘Return's send-all.
  static func history(
    _ composer: ComposerStore, prompts: (@MainActor () -> [String])?
  ) -> ComposerHistoryActions {
    ComposerHistoryActions(
      prompts: prompts, takeLastQueued: { composer.takeLastQueued() },
      sendAllQueued: { Task { await composer.sendAllQueuedNow() } })
  }
}

extension ComposerAdapter {
  /// The web's placeholder while the user must act elsewhere first: a pending question or
  /// form above, or a session whose stream failed.
  static func statusPlaceholder(
    _ store: ConversationStore, connection: ComposerConnectionNotice?
  ) -> String? {
    if store.decisions.pending.contains(where: { $0.kind != .approval }) {
      return "Respond to the pending request above to continue"
    }
    if connection?.isFailure == true {
      return "Session offline \u{2014} reconnect below to continue"
    }
    return nil
  }

  /// Smart Routing's toggle: shown where the core offers it, and while it is on so it can be
  /// turned off.
  static func smartRouting(_ composer: ComposerStore) -> SmartRoutingState {
    if composer.isSmartRoutingOn { return .enabled }
    return composer.offersSmartRouting ? .disabled : .unavailable
  }

  /// Why the core would refuse an agent, model, routing or effort change now: it takes them
  /// only while the session is idle. The approval mode switches at any time.
  static func configurationBusyReason(_ store: ConversationStore) -> String? {
    switch store.header?.status {
    case .running: "The agent is working. Wait for the reply or stop it to change these."
    case .needsResponse: "A request is waiting for you. Answer it to change these."
    case .idle, nil: nil
    }
  }
}

// MARK: - Configuration

extension ComposerAdapter {
  static func configuration(
    _ composer: ComposerStore, settings: OmnigentCoreFFI.SessionSettings?
  ) -> ComposerConfiguration? {
    guard let loaded = composer.configuration else { return settings.map(configuration) }
    if let settings, !composer.acceptsTerminalSettings(settings) { return configuration(composer) }
    if let settings,
      (settings.agentId != nil && settings.agentId != loaded.agentId)
        || (settings.harness != nil && settings.harness != loaded.harness)
        || (settings.wrapper != nil && settings.wrapper != loaded.wrapper),
      usesHarnessModelReport(harness: settings.harness, wrapper: settings.wrapper)
        || usesHarnessModelReport(harness: loaded.harness, wrapper: loaded.wrapper)
    {
      return configuration(settings)
    }
    return configuration(composer, report: settings)
  }

  private static func showTerminalReports(
    _ value: inout ComposerConfiguration, wrapper: String?,
    effort: OmnigentCoreFFI.ReportedValue?, report: OmnigentCoreFFI.SessionSettings? = nil
  ) {
    guard usesHarnessModelReport(harness: value.harness, wrapper: wrapper) else { return }
    if let report, report.harness != nil || report.wrapper != nil || report.baseModel != nil {
      value.baseModel = report.baseModel
    }
    value.reportedEffort = (report?.reportedReasoningEffort ?? effort).map(
      OmnigentUIComponents.ReportedValue.init)
    value.usesModelReport = true
    value.selectedModelId =
      value.modelOptions.option(reported: value.baseModel)?.id ?? value.baseModel
  }

  static func configuration(_ settings: OmnigentCoreFFI.SessionSettings)
    -> ComposerConfiguration
  {
    var configuration = ComposerConfiguration(
      harness: settings.harness, selectedAgentId: settings.agentId,
      modelOptions: settings.modelOptions.map(OmnigentUIComponents.ModelOption.init),
      selectedModelId: settings.modelOverride.reportedID, baseModel: settings.baseModel,
      selectedEffort: settings.reasoningEffort.reportedID)
    showTerminalReports(
      &configuration, wrapper: settings.wrapper, effort: settings.reportedReasoningEffort)
    if settings.routingMode == "on" { configuration.smartRouting = .enabled }
    return configuration
  }

  /// The model, effort and harness menus from the composer's loaded configuration (the
  /// core's labels, model list with the host preview merged in, and harness verdicts).
  static func configuration(
    _ composer: ComposerStore, report: OmnigentCoreFFI.SessionSettings? = nil
  ) -> ComposerConfiguration {
    let current = composer.configuration
    let models = composer.modelChoices.map { choice in
      var row = OmnigentUIComponents.ModelOption(
        id: choice.value, model: choice.model, displayName: choice.title,
        defaultReasoningEffort: choice.defaultReasoningEffort,
        supportedReasoningEfforts: composer.efforts(for: choice.value),
        isDefault: choice.isDefault ?? false, hidden: choice.hidden ?? false)
      row.catalogID = choice.id
      return row
    }
    let harnesses = composer.harnessOptions.map { option in
      OmnigentUIComponents.HarnessChoice(
        id: option.choice.id, name: option.choice.title, harness: option.choice.harness,
        builtin: option.choice.builtin,
        unavailableReason: option.isCurrent ? nil : option.unavailableReason)
    }
    var configuration = ComposerConfiguration(
      harness: current?.harness, agentName: composer.configurationLabels?.harness,
      harnessChoices: harnesses, selectedAgentId: current?.agentId,
      modelOptions: composer.supportsModelChoice ? models : [],
      selectedModelId: current?.modelOverride, baseModel: current?.baseModel,
      selectedEffort: composer.supportsEffortChoice ? current?.effort : nil,
      isApplying: composer.isApplyingConfiguration,
      errorMessage: composer.configurationError?.message)
    if usesHarnessModelReport(harness: current?.harness, wrapper: current?.wrapper) {
      configuration.selectedEffort = current?.effort
    }
    showTerminalReports(
      &configuration, wrapper: current?.wrapper, effort: current?.reportedReasoningEffort,
      report: report)
    configuration.smartRouting = smartRouting(composer)
    return configuration
  }
}

extension OmnigentCoreFFI.ReportedValue {
  fileprivate var reportedID: String? {
    if case .value(let value) = self { return value }
    return nil
  }
}

// MARK: - MCP Panel

/// The `/mcp` panel (the web's `McpServerMenu`): the core's rows in the web's words, and its
/// buttons over ``McpPanelStore``.
extension ComposerAdapter {
  /// Live states a Reconnect can change, as in Claude Code's own `/mcp`.
  static let reconnectableMcpStatuses: Set<String> = ["failed", "needs-auth"]

  /// The panel for a started session; side chats have none, as on the web.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - server: The connected server, whose MCP settings page signs in to a registry service.
  /// - Returns: The panel, or `nil`.
  static func mcpPanel(_ store: ConversationStore, server: ConnectedServer?)
    -> McpServersPanelState?
  {
    guard let header = store.header, header.settings?.isSideChat != true else { return nil }
    let mcp = store.composer.mcp
    guard !store.isOffline else {
      return McpServersPanelState(status: "MCP server status is unavailable while offline.")
    }
    guard let panel = mcp.panel else {
      return McpServersPanelState(isLoading: true, scopeID: mcp.scopeID)
    }
    var registrySignIn = server.flatMap { URL(string: $0.baseUrl) }
    registrySignIn?.append(path: "settings/mcp")
    let rows = panel.rows.map { row in
      mcpRow(
        row, reconnecting: mcp.reconnecting, failure: mcp.reconnectFailure,
        canReconnect: !isReadOnly(store), registrySignIn: registrySignIn)
    }
    // With live status unavailable no row carries the harness's name, so the panel says it.
    let failure = mcp.reconnectFailure.flatMap { failure in
      panel.rows.contains { $0.liveName == failure.name }
        ? nil : "Reconnecting \(failure.name) failed: \(failure.message)"
    }
    let signInError = mcp.signInFailed ? "The browser could not open the sign-in page." : nil
    return McpServersPanelState(
      rows: rows, status: panel.status, failure: signInError ?? failure, scopeID: mcp.scopeID)
  }

  /// One row: its symbol, account and live lines, and its button.
  static func mcpRow(
    _ row: McpPanelRow, reconnecting: String?, failure: McpPanelStore.ReconnectFailure?,
    canReconnect: Bool, registrySignIn: URL?
  ) -> McpServersPanelState.Row {
    let live = row.live
    var state = McpServersPanelState.Row(
      id: row.key, name: row.name, detail: row.description, symbol: mcpSymbol(row))
    if let account = row.account {
      state.account = (live == nil ? "" : "Account: ") + mcpAccountLabel(account)
      state.accountTone = account == .signInRequired ? .warning : .secondary
    }
    if let live {
      state.live = "In this session: \(mcpLiveLabel(live))"
      state.liveTone =
        switch live.status {
        case "failed": .failure
        case "needs-auth": .warning
        default: .secondary
        }
    }
    let liveTrouble = live.map { reconnectableMcpStatuses.contains($0.status) } ?? false
    // Signing in comes first; the row offers Reconnect once the account is connected.
    if row.account == .signInRequired {
      state.action = mcpSignIn(row.signIn, registrySignIn: registrySignIn)
    } else if liveTrouble, canReconnect, let name = row.liveName {
      state.action = .reconnect(
        name: name, isReconnecting: reconnecting == name, isEnabled: reconnecting == nil)
    }
    // Once the row recovers, an old failure no longer describes it.
    if liveTrouble, let failure, failure.name == row.liveName {
      state.error = "Reconnect failed: \(failure.message)"
    }
    return state
  }

  /// The panel's reads and buttons.
  /// - Parameters:
  ///   - mcp: The panel's store.
  ///   - signIn: Opens a sign-in page in the browser.
  ///   - openSettings: Opens a server settings pane; `nil` hides the Settings links.
  ///   - openHarness: Opens the Harnesses pane on a host and harness.
  /// - Returns: The actions.
  static func mcpActions(
    _ mcp: McpPanelStore, signIn: @escaping @MainActor (URL) async -> Bool,
    openSettings: (@MainActor (ServerSettingsPane) -> Void)?,
    openHarness: (@MainActor (HarnessSettingsFocus) -> Void)? = nil
  ) -> McpServersPanelActions {
    var openHarnesses: (@MainActor () -> Void)?
    if let openHarness {
      // Go to Settings opens the session's harness on its host, as the web's link does.
      openHarnesses = {
        openHarness(
          HarnessSettingsFocus(
            harness: mcp.panel?.settingsHarness, hostID: mcp.panel?.settingsHostId))
      }
    } else if let openSettings {
      openHarnesses = { openSettings(.harnesses) }
    }
    let scope = mcp.scopeID
    return McpServersPanelActions(
      watch: { await mcp.watch() },
      perform: { action in
        guard scope == mcp.scopeID else { return }
        switch action {
        case .signIn(let url): Task { await mcp.signIn { await signIn(url) } }
        case .signInFromSettings: openSettings?(.mcp)
        case .reconnect(let name, _, _): Task { await mcp.reconnect(name) }
        }
      },
      openSettings: openHarnesses)
  }

  private static func mcpSignIn(_ signIn: McpSignIn?, registrySignIn: URL?)
    -> McpServersPanelState.Action?
  {
    switch signIn {
    case .url(let url): URL(string: url).map { .signIn($0) }
    case .registry(_, let typed): typed ? .signInFromSettings : registrySignIn.map { .signIn($0) }
    case nil: nil
    }
  }

  private static func mcpSymbol(_ row: McpPanelRow) -> McpServersPanelState.Symbol {
    switch row.live?.status {
    case "failed": return .failed
    case "pending": return .connecting
    case "needs-auth": return .needsSignIn
    default: break
    }
    if row.account == .signInRequired { return .needsSignIn }
    if row.account == .unavailable { return .unavailable }
    let connected = row.live.map { $0.status == "connected" } ?? (row.account == .connected)
    return connected ? .connected : .idle
  }

  private static func mcpAccountLabel(_ account: McpAccount) -> String {
    switch account {
    case .connected: "Connected"
    case .signInRequired: "Sign-in required"
    case .unavailable: "Not available to your account"
    }
  }

  private static func mcpLiveLabel(_ live: McpLiveState) -> String {
    let label =
      switch live.status {
      case "connected": "Connected"
      case "failed": "Failed"
      case "needs-auth": "Needs sign-in"
      case "pending": "Connecting\u{2026}"
      case "disabled": "Disabled"
      // The harness answered without this server: it is not loaded in the session.
      case "not-loaded": "Not loaded"
      default: live.status
      }
    guard live.status == "failed", let error = live.error else { return label }
    return "\(label): \(error)"
  }
}

// MARK: - Quick Answer

/// The `/btw` answer over the composer, from the session's `quick-answer` section.
extension ComposerAdapter {
  /// The answer, until it is closed here.
  /// - Parameter store: The conversation.
  /// - Returns: The answer, or `nil`.
  static func quickAnswer(_ store: ConversationStore) -> ComposerQuickAnswer? {
    guard let section = store.sections.first(where: { $0.id == "quick-answer" }) else {
      return nil
    }
    func detail(_ id: String) -> String? { section.details.first { $0.id == id }?.text }
    let question = detail("question") ?? section.summary
    let answer = detail("answer") ?? ""
    let key = ComposerStore.quickAnswerKey(question: question, answer: answer)
    guard key != store.composer.dismissedQuickAnswer else { return nil }
    return ComposerQuickAnswer(
      question: question, answer: answer, isTruncated: detail("truncated") != nil)
  }

  /// Closes the answer shown now.
  /// - Parameter store: The conversation.
  /// - Returns: The action.
  static func dismissQuickAnswer(_ store: ConversationStore) -> @MainActor () -> Void {
    {
      guard let answer = quickAnswer(store) else { return }
      store.composer.dismissQuickAnswer(
        ComposerStore.quickAnswerKey(question: answer.question, answer: answer.answer))
    }
  }
}

/// A leading `!` in a native Claude Code or Codex session: the hint, and why a send is refused.
extension ComposerAdapter {
  /// `draft`'s shell hint, or `nil` when it is not a shell command. The composer asks as it
  /// draws, so typing redraws the composer alone.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - draft: The text in the field.
  /// - Returns: The hint.
  static func shellHint(_ store: ConversationStore, draft: String) -> ComposerShellHint? {
    store.composer.shellInput(text: draft, permissionLevel: store.header?.permissionLevel)
  }
}

// MARK: - Usage

/// What the composer reads from the core's usage section: how full the context is, and the
/// model the session has been running on.
extension ComposerAdapter {
  /// How full the context window is, from the core's usage section; `nil` until both the
  /// tokens in context and the window are reported.
  static func contextFraction(_ sections: [OmnigentCoreFFI.EventSection]) -> Double? {
    guard let tokens = contextTokens(sections) else { return nil }
    return min(1, max(0, Double(tokens.used) / Double(tokens.window)))
  }

  /// The tokens in context and the window, from the core's usage section.
  static func contextTokens(_ sections: [OmnigentCoreFFI.EventSection]) -> ContextTokens? {
    guard let usage = sections.first(where: { $0.id == "usage" }) else { return nil }
    func value(_ id: String) -> Double? {
      usage.details.first { $0.id == id }.flatMap { Double($0.text) }
    }
    guard let tokens = value("context_tokens"), let window = value("context_window"),
      tokens.isFinite, window.isFinite, window > 0
    else { return nil }
    return ContextTokens(used: count(tokens), window: count(window))
  }

  /// `value` as a count; the server's unsigned 64-bit numbers can be past what `Int` holds.
  static func count(_ value: Double) -> Int {
    let rounded = value.rounded()
    if rounded >= 0x1p63 { return .max }
    return rounded < -0x1p63 ? .min : Int(rounded)
  }

  /// The model the session's usage report says it has run on most.
  static func modelInUse(_ sections: [OmnigentCoreFFI.EventSection]) -> String? {
    sections.first { $0.id == "usage" }?.details.first { $0.id == "model_in_use" }?.text
  }
}

// MARK: - Connection Reason

extension ComposerAdapter {
  /// The stream's state under the composer while it is not live. A closed or superseded
  /// session has its own banner, so it shows nothing here.
  static func connection(_ store: ConversationStore) -> ComposerConnectionNotice? {
    guard !store.isClosed, store.supersededBy == nil,
      let message = ConversationAdapter.connectionStatus(store)
    else { return nil }
    if store.isOffline { return ComposerConnectionNotice(message: message, isOffline: true) }
    switch store.link {
    case .closed, .stopped, .failed:
      return ComposerConnectionNotice(message: message, isFailure: true)
    default: return ComposerConnectionNotice(message: message)
    }
  }
}

/// Why the connection dropped, in one plain line for the connection lines: what the system said,
/// without the layers that carried it ("Could not reach the server: connection failed:
/// offline: ..."), or what the failure means when the system said nothing a person would.
enum ConnectionReason {
  /// The plain line for `error`.
  static func text(_ error: CoreError) -> String {
    switch error {
    case .Transport(_, let message):
      return sentence(innermost(message))
    case .HttpStatus(let status, _):
      return "The server answered HTTP \(status)."
    case .Link(let kind, let message, _):
      switch kind {
      case .endOfStream, .socketClosed: return "The server closed the connection."
      case .stalled: return "The server stopped responding."
      default: return sentence(innermost(message))
      }
    default:
      return sentence(error.message)
    }
  }

  /// The last of the colon-separated layers: the system's own words.
  private static func innermost(_ message: String) -> String {
    let parts = message.components(separatedBy: ": ")
    return parts.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? message
  }

  /// `text` as a sentence: a capital first letter and a closing period.
  private static func sentence(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let first = trimmed.first else { return trimmed }
    let capitalized = first.uppercased() + trimmed.dropFirst()
    return [".", "!", "?", ")"].contains { capitalized.hasSuffix($0) }
      ? capitalized : capitalized + "."
  }
}
