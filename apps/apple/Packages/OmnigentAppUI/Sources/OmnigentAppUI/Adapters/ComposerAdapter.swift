import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import UniformTypeIdentifiers

enum ComposerAdapter {
  static let reconnectableMcpStatuses: Set<String> = ["failed", "needs-auth"]
  static func state(
    _ store: ConversationStore, isStopping: Bool, dismissedError: CoreError?,
    server: OmnigentCoreFFI.ConnectedServer? = nil, submitWithCommandReturn: Bool = false,
    windowShowsOutage: Bool = false
  ) -> ComposerViewState {
    let composer = store.composer
    var state = ComposerViewState(
      availability: availability(store), delivery: delivery(composer, dismissed: dismissedError),
      isRunning: store.isRunning, isStopping: isStopping,
      attachments: composer.attachments.items.map(attachment),
      configuration: configuration(composer, settings: store.header?.settings),
      approvalModes: composer.approvalModeMenu.map(approvalModes),
      slashCommands: composer.slashCommands, mentionCandidates: composer.mentionCandidates,
      queue: composer.queue.items.map(queued), submitWithCommandReturn: submitWithCommandReturn,
      context: context(store, server: server), canSteer: composer.supportsSteering)
    (state.canQueueWhileRunning, state.isReadOnly) = (composer.supportsBusyQueue, isReadOnly(store))
    if composer.tracksNativeQueue {
      let explicit = store.pendingMessages.queuedReceiptIDs
      (state.activePrompt, state.harnessQueueScope, state.startingHarnessQueue) = (
        store.isRunning ? store.transcriptDigest.lastConsumedPrompt : nil,
        composer.nativeQueue?.scope,
        composer.startingQueueAction != nil || composer.nativeQueueIsStale
      )
      state.harnessQueue =
        composer.nativeQueue.map { queue in
          queue.items
            .filter { !store.pendingMessages.tracks($0, in: queue) }
            .map {
              HarnessQueuedPrompt(
                id: $0.id, text: $0.text, action: $0.action,
                isQueued: queue.scope != "pending" || explicit.contains($0.id))
            }
        } ?? []
    }
    state.configuration?.busyReason = configurationBusyReason(store)
    if state.configuration?.usesModelReport == false, state.configuration?.baseModel == nil {
      state.configuration?.baseModel = store.sections.first { $0.id == "usage" }?.detail(
        "model_in_use")
    }
    (state.offersUnsentMessage, state.commandNotice) = (
      !composer.unsentOffers.isEmpty, composer.commandNotice ?? composer.queueStartNotice
    )
    (state.mcpPanel, state.quickAnswer, state.slashCommandsNote, state.mentionsNote) = (
      mcpPanel(store, server: server), quickAnswer(store), composer.skillsProblem,
      composer.mentionProblem
    )
    (state.mentions, state.quotes) = (composer.mentions, composer.quotes)
    state.reviewComments = composer.reviewComments.map {
      ComposerReviewComment.make(
        id: $0.id, path: $0.path, old: $0.anchor.side == .left,
        lines: ($0.anchor.startLine ?? $0.anchor.line)...$0.anchor.line, body: $0.body)
    }
    (state.approvalPickerRequest, state.asksToReplaceDraft, state.editLoads) = (
      composer.approvalPickerRequests, composer.pendingEdit != nil, composer.editLoads
    )
    state.connection = windowShowsOutage && !store.isOffline ? nil : connection(store)
    (state.statusPlaceholder, state.liveness) = (
      statusPlaceholder(store, connection: state.connection),
      LivenessAdapter.notice(store, serverURL: server?.baseUrl)
    )
    if let tokens = contextTokens(store.sections) {
      var tray = ComposerTray(
        contextFraction: min(1, max(0, Double(tokens.used) / Double(tokens.window))))
      tray.contextTokens = tokens
      state.tray = tray
    }
    return state
  }
  static func isReadOnly(_ store: ConversationStore) -> Bool {
    store.isClosed
      || store.header.map { $0.readOnly || $0.archived || $0.settings?.closed == true } ?? false
  }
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
  static func context(_ store: ConversationStore, server: OmnigentCoreFFI.ConnectedServer?)
    -> ExecutionContext
  {
    let (composer, config) = (store.composer, store.composer.configuration)
    let harness = config?.harness ?? store.header?.settings?.harness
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
      isHostOnline: config?.hostOnline ?? store.header?.settings?.hostOnline,
      server: ExecutionContext.serverDisplayName(
        name: server?.serverName, baseURL: server?.baseUrl), directory: workspace,
      branch: config?.gitBranch, sandbox: sandbox,
      unavailableReason: composer.executionUnavailableReason)
  }
  static func extras(
    _ composer: ComposerStore, isRunning: @escaping @MainActor () -> Bool,
    reconnect: (@MainActor () -> Void)? = nil, prompts: (@MainActor () -> [String])? = nil
  ) -> ComposerExtraActions {
    let drain = asyncAction { await composer.drainQueue(isRunning: isRunning()) }
    let recallPrevious: (@MainActor () -> String?)? =
      if let prompts { { prompts().last } } else { nil }
    var extras = ComposerExtraActions(
      selectApprovalMode: asyncAction { await composer.selectApprovalMode($0.id) },
      editQueued: { message, text in
        if let id = Int(message.id) {
          composer.editQueued(id, text: text)
          drain()
        }
      }, sendQueuedNow: asyncAction { if let id = Int($0.id) { await composer.sendQueuedNow(id) } },
      removeQueued: { message in
        if let id = Int(message.id) {
          composer.removeQueued(id)
          drain()
        }
      }, moveQueued: { composer.moveQueued(fromOffsets: $0, toOffset: $1) },
      recallPrevious: recallPrevious,
      queueDraft: {
        composer.queueDraft()
        drain()
      }, reconnect: reconnect, dismissCommandNotice: composer.dismissCommandNotice)
    extras.submitToHarness = {
      isRunning() && composer.submitDraftToHarness(queueAfterTurn: $0 == .queue)
    }
    (extras.startHarnessQueue, extras.restoreUnsent, extras.stagePastedText) = (
      asyncAction(composer.startNativeQueue), composer.restoreUnsent, composer.stagePastedText
    )
    (extras.history, extras.attachMention) = (
      ComposerHistoryActions(
        prompts: prompts, takeLastQueued: composer.takeLastQueued,
        sendAllQueued: asyncAction(composer.sendAllQueuedNow)), composer.addMention
    )
    extras.setMentionRemoval(composer.removeMention)
    extras.quotes = ComposerQuoteActions(
      remove: { composer.removeQuote(at: $0) },
      editLead: { composer.editQuoteLead(at: $0, text: $1) })
    (
      extras.setSmartRouting, extras.replaceDraftWithEdit, extras.keepDraftOverEdit,
      extras.liveness.checkAgain
    ) = (
      asyncAction(composer.setSmartRouting), composer.replaceDraftWithEdit,
      composer.keepDraftOverEdit, reconnect
    )
    return extras
  }
  static func availability(_ store: ConversationStore) -> ComposerAvailability {
    if store.isClosed { return .unavailable(reason: "This session is no longer available.") }
    if let settings = store.header?.settings, settings.closed {
      return .unavailable(
        reason: settings.isSideChat
          ? "This side chat has ended and can't be continued." : "This sub-agent session is closed."
      )
    }
    if let header = store.header {
      if header.readOnly { return .unavailable(reason: "You can read this session but not send.") }
      if header.archived { return .unavailable(reason: "This session is archived.") }
    }
    if store.isOffline {
      return .unavailable(reason: "Offline \u{2014} you can send once the server is back.")
    }
    if !store.isHydrated {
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
    if let note = composer.unsentOffers.last?.failure { return .failed(message: note) }
    return .idle
  }
  static func attachment(_ item: OmnigentCoreFFI.DraftAttachment)
    -> OmnigentUIComponents.DraftAttachment
  {
    OmnigentUIComponents.DraftAttachment(
      id: String(item.id), title: item.filename, kind: item.isImage ? .image : .file,
      byteCount: Int64(clamping: item.byteCount), state: attachmentState(item.status))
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
      if composer.attachments.items.contains(where: { $0.id == item.id }) {
        await composer.upload(item.id)
      }
    }
    return failures
  }
  static func prompts(_ store: ConversationStore) -> [String] {
    store.rows.compactMap { $0.role == .user && !$0.text.isEmpty ? $0.text : nil }
  }
  static func statusPlaceholder(_ store: ConversationStore, connection: ComposerConnectionNotice?)
    -> String?
  {
    if store.decisions.pending.contains(where: { $0.kind != .approval }) {
      return "Respond to the pending request above to continue"
    }
    return connection?.isFailure == true
      ? "Session offline \u{2014} reconnect below to continue" : nil
  }
  static func configurationBusyReason(_ store: ConversationStore) -> String? {
    switch store.header?.status {
    case .running: "The agent is working. Wait for the reply or stop it to change these."
    case .needsResponse: "A request is waiting for you. Answer it to change these."
    case .idle, nil: nil
    }
  }
  static func configuration(_ composer: ComposerStore, settings: OmnigentCoreFFI.SessionSettings?)
    -> ComposerConfiguration?
  {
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
    _ value: inout ComposerConfiguration, wrapper: String?, effort: OmnigentCoreFFI.ReportedValue?,
    report: OmnigentCoreFFI.SessionSettings? = nil
  ) {
    guard usesHarnessModelReport(harness: value.harness, wrapper: wrapper) else { return }
    if let report, report.harness != nil || report.wrapper != nil || report.baseModel != nil {
      value.baseModel = report.baseModel
    }
    value.reportedEffort = (report?.reportedReasoningEffort ?? effort).map(
      OmnigentUIComponents.ReportedValue.init)
    (value.usesModelReport, value.selectedModelId) = (
      true, value.modelOptions.option(reported: value.baseModel)?.id ?? value.baseModel
    )
  }
  static func configuration(_ settings: OmnigentCoreFFI.SessionSettings) -> ComposerConfiguration {
    var config = ComposerConfiguration(
      harness: settings.harness, selectedAgentId: settings.agentId,
      modelOptions: settings.modelOptions.map(OmnigentUIComponents.ModelOption.init),
      selectedModelId: settings.modelOverride.reportedID, baseModel: settings.baseModel,
      selectedEffort: settings.reasoningEffort.reportedID)
    showTerminalReports(
      &config, wrapper: settings.wrapper, effort: settings.reportedReasoningEffort)
    if settings.routingMode == "on" { config.smartRouting = .enabled }
    return config
  }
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
    let harnesses = composer.harnessOptions.map {
      OmnigentUIComponents.HarnessChoice(
        id: $0.choice.id, name: $0.choice.title, harness: $0.choice.harness,
        builtin: $0.choice.builtin, unavailableReason: $0.isCurrent ? nil : $0.unavailableReason)
    }
    var config = ComposerConfiguration(
      harness: current?.harness, agentName: composer.configurationLabels?.harness,
      harnessChoices: harnesses, selectedAgentId: current?.agentId,
      modelOptions: composer.supportsModelChoice ? models : [],
      selectedModelId: current?.modelOverride, baseModel: current?.baseModel,
      selectedEffort: composer.supportsEffortChoice ? current?.effort : nil,
      isApplying: composer.isApplyingConfiguration,
      errorMessage: composer.configurationError?.message)
    if usesHarnessModelReport(harness: current?.harness, wrapper: current?.wrapper) {
      config.selectedEffort = current?.effort
    }
    showTerminalReports(
      &config, wrapper: current?.wrapper, effort: current?.reportedReasoningEffort, report: report)
    config.smartRouting =
      composer.isSmartRoutingOn
      ? .enabled : (composer.offersSmartRouting ? .disabled : .unavailable)
    return config
  }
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
    let canReconnect = !isReadOnly(store)
    let rows = panel.rows.map { row -> McpServersPanelState.Row in
      let live = row.live
      let symbol: McpServersPanelState.Symbol =
        switch live?.status {
        case "failed": .failed
        case "pending": .connecting
        case "needs-auth": .needsSignIn
        default:
          if row.account == .signInRequired {
            .needsSignIn
          } else if row.account == .unavailable {
            .unavailable
          } else {
            (live.map { $0.status == "connected" } ?? (row.account == .connected))
              ? .connected : .idle
          }
        }
      var state = McpServersPanelState.Row(
        id: row.key, name: row.name, detail: row.description, symbol: symbol)
      if let account = row.account {
        let label =
          switch account {
          case .connected: "Connected"
          case .signInRequired: "Sign-in required"
          case .unavailable: "Not available to your account"
          }
        (state.account, state.accountTone) = (
          (live == nil ? "" : "Account: ") + label,
          account == .signInRequired ? .warning : .secondary
        )
      }
      if let live {
        let label =
          switch live.status {
          case "connected": "Connected"
          case "failed": "Failed"
          case "needs-auth": "Needs sign-in"
          case "pending": "Connecting\u{2026}"
          case "disabled": "Disabled"
          case "not-loaded": "Not loaded"
          default: live.status
          }
        state.live =
          "In this session: "
          + (live.status == "failed" ? (live.error.map { "\(label): \($0)" } ?? label) : label)
        state.liveTone =
          switch live.status {
          case "failed": .failure
          case "needs-auth": .warning
          default: .secondary
          }
      }
      let liveTrouble = live.map { reconnectableMcpStatuses.contains($0.status) } ?? false
      if row.account == .signInRequired {
        state.action =
          switch row.signIn {
          case .url(let url): URL(string: url).map { .signIn($0) }
          case .registry(_, let typed):
            typed ? .signInFromSettings : registrySignIn.map { .signIn($0) }
          case nil: nil
          }
      } else if liveTrouble, canReconnect, let name = row.liveName {
        state.action = .reconnect(
          name: name, isReconnecting: mcp.reconnecting == name, isEnabled: mcp.reconnecting == nil)
      }
      if liveTrouble, let failure = mcp.reconnectFailure, failure.name == row.liveName {
        state.error = "Reconnect failed: \(failure.message)"
      }
      return state
    }
    let failure = mcp.reconnectFailure.flatMap { error in
      panel.rows.contains { $0.liveName == error.name }
        ? nil : "Reconnecting \(error.name) failed: \(error.message)"
    }
    let signInError = mcp.signInFailed ? "The browser could not open the sign-in page." : nil
    return McpServersPanelState(
      rows: rows, status: panel.status, failure: signInError ?? failure, scopeID: mcp.scopeID)
  }
  static func mcpActions(
    _ mcp: McpPanelStore, signIn: @escaping @MainActor (URL) async -> Bool,
    openSettings: (@MainActor (ServerSettingsPane) -> Void)?,
    openHarness: (@MainActor (HarnessSettingsFocus) -> Void)? = nil
  ) -> McpServersPanelActions {
    let openHarnesses: (@MainActor () -> Void)? =
      if let openHarness {
        {
          openHarness(
            HarnessSettingsFocus(
              harness: mcp.panel?.settingsHarness, hostID: mcp.panel?.settingsHostId))
        }
      } else if let openSettings { { openSettings(.harnesses) } } else { nil }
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
      }, openSettings: openHarnesses)
  }
  static func quickAnswer(_ store: ConversationStore) -> ComposerQuickAnswer? {
    guard let section = store.sections.first(where: { $0.id == "quick-answer" }) else { return nil }
    let (question, answer) = (
      section.detail("question") ?? section.summary, section.detail("answer") ?? ""
    )
    guard
      ComposerStore.quickAnswerKey(question: question, answer: answer)
        != store.composer.dismissedQuickAnswer
    else { return nil }
    return ComposerQuickAnswer(
      question: question, answer: answer, isTruncated: section.detail("truncated") != nil)
  }
  static func dismissQuickAnswer(_ store: ConversationStore) -> @MainActor () -> Void {
    {
      if let answer = quickAnswer(store) {
        store.composer.dismissQuickAnswer(
          ComposerStore.quickAnswerKey(question: answer.question, answer: answer.answer))
      }
    }
  }
  static func contextTokens(_ sections: [OmnigentCoreFFI.EventSection]) -> ContextTokens? {
    guard let usage = sections.first(where: { $0.id == "usage" }),
      let tokens = usage.detail("context_tokens").flatMap(Double.init),
      let window = usage.detail("context_window").flatMap(Double.init), tokens.isFinite,
      window.isFinite, window > 0
    else { return nil }
    let clamp: (Double) -> Int = {
      let rounded = $0.rounded()
      return rounded >= 0x1p63 ? .max : (rounded < -0x1p63 ? .min : Int(rounded))
    }
    return ContextTokens(used: clamp(tokens), window: clamp(window))
  }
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
extension OmnigentCoreFFI.ReportedValue {
  fileprivate var reportedID: String? { if case .value(let value) = self { value } else { nil } }
}
enum ConnectionReason {
  static func text(_ error: CoreError) -> String {
    func sentence(_ raw: String) -> String {
      let inner = raw.components(separatedBy: ": ").last { !$0.trimmedText.isEmpty } ?? raw
      let trimmed = inner.trimmedText
      guard let first = trimmed.first else { return trimmed }
      let cap = first.uppercased() + trimmed.dropFirst()
      return [".", "!", "?", ")"].contains { cap.hasSuffix($0) } ? cap : cap + "."
    }
    return switch error {
    case .Transport(_, let message): sentence(message)
    case .HttpStatus(let status, _): "The server answered HTTP \(status)."
    case .Link(let kind, let message, _):
      switch kind {
      case .endOfStream, .socketClosed: "The server closed the connection."
      case .stalled: "The server stopped responding."
      default: sentence(message)
      }
    default: sentence(error.message)
    }
  }
}
