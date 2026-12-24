public import OmnigentCoreFFI

/// A harness the session may switch to, and why it cannot when it cannot.
public struct HarnessOption: Hashable, Sendable, Identifiable {
  /// The built-in agent.
  public let choice: HarnessChoice
  /// Why it cannot be selected now, or `nil` (the core's rule).
  public let unavailableReason: String?
  /// The session runs on it now.
  public let isCurrent: Bool

  /// The agent id.
  public var id: String { choice.id }
}

/// The core's verdicts on a composer's configuration, recomputed only when the configuration,
/// catalog or skills change.
struct ConfigurationRules {
  var effective: SessionConfiguration?
  var modelChoices: [ModelChoice] = []
  var effortsByModel: [String?: [String]] = [:]
  var harnessOptions: [HarnessOption] = []
  var supportsModelChoice = false
  var supportsEffortChoice = false
  var approvalModeMenu: ApprovalModeMenu?
  var executionUnavailableReason: String?
  var slashCommands: [SlashCommand] = []
  var offersSmartRouting = false

  init() {}

  init(
    configuration: SessionConfiguration?, catalog: ConfigurationCatalog?, skills: [Skill],
    options: SlashOptions
  ) {
    guard let configuration else { return }
    let effective =
      catalog.map { configurationWithCatalogModels(catalog: $0, current: configuration) }
      ?? configuration
    self.effective = effective
    modelChoices = effective.models.filter { $0.hidden != true }
    effortsByModel[nil] = configurationEfforts(configuration: effective, model: nil)
    for choice in modelChoices {
      effortsByModel[choice.value] = configurationEfforts(
        configuration: effective, model: choice.value)
    }
    if let catalog {
      harnessOptions = catalog.agents.map { choice in
        HarnessOption(
          choice: choice,
          unavailableReason: harnessSwitchUnavailableReason(
            catalog: catalog, target: choice, current: configuration),
          isCurrent: choice.id == configuration.agentId)
      }
    }
    supportsModelChoice = configurationSupportsModels(configuration: configuration)
    supportsEffortChoice = configurationSupportsEffort(configuration: configuration)
    approvalModeMenu = OmnigentCoreFFI.approvalModeMenu(configuration: configuration)
    executionUnavailableReason = OmnigentCoreFFI.executionUnavailableReason(
      configuration: configuration)
    slashCommands = OmnigentCoreFFI.slashCommands(
      configuration: configuration, skills: skills, options: options)
    offersSmartRouting = OmnigentCoreFFI.offersSmartRouting(
      configuration: configuration, options: options)
  }
}

extension ComposerStore {
  /// The models to offer: the runner's, or the host's preview when the runner reported none.
  /// Hidden rows are excluded.
  public var modelChoices: [ModelChoice] { rules.modelChoices }

  /// Efforts selectable with `model` (`nil`: the runner's default model). Empty when the
  /// session's wrapper does not forward effort changes.
  /// - Parameter model: The model's value, or `nil`.
  /// - Returns: The efforts, in the runner's order.
  public func efforts(for model: String?) -> [String] {
    if let cached = rules.effortsByModel[model] { return cached }
    guard let configuration = rules.effective else { return [] }
    return configurationEfforts(configuration: configuration, model: model)
  }

  /// The harnesses the session may switch to, each with the core's availability verdict.
  public var harnessOptions: [HarnessOption] { rules.harnessOptions }

  /// Whether the harness has a runner-owned model picker.
  public var supportsModelChoice: Bool { rules.supportsModelChoice }

  /// The session's approval modes and the current one; `nil` when its harness has no live
  /// switch.
  public var approvalModeMenu: ApprovalModeMenu? { rules.approvalModeMenu }

  /// Whether a message sent mid-turn steers the running turn.
  public var supportsSteering: Bool {
    nativeSubmissionModes?.canSteer == true
  }

  /// Whether a busy session can take a queued follow-up.
  public var supportsBusyQueue: Bool {
    nativeSubmissionModes?.canQueue == true
  }

  /// Why nothing can run in this session now, or `nil` (the core's rule).
  public var executionUnavailableReason: String? { rules.executionUnavailableReason }

  /// Whether the wrapper forwards reasoning-effort changes.
  public var supportsEffortChoice: Bool { rules.supportsEffortChoice }

  /// The `/` menu: the built-ins this harness supports, then the session's skills.
  public var slashCommands: [SlashCommand] { rules.slashCommands }

  /// Whether the model picker offers Smart Routing for this session (the core's rule).
  public var offersSmartRouting: Bool { rules.offersSmartRouting }

  /// Smart Routing is on: the router picks the model and effort each turn.
  public var isSmartRoutingOn: Bool { configuration?.routingMode == "on" }

  /// The configuration with the host's model preview merged in when the runner reported none.
  var effectiveConfiguration: SessionConfiguration? { rules.effective }

  func refreshRules() {
    rules = ConfigurationRules(
      configuration: withTerminalReports(configuration), catalog: configurationCatalog,
      skills: skills,
      options: commandOptions)
  }

  /// Reads the session's configuration and what it may switch to. Failures are kept in
  /// ``configurationError``; a failed host model preview is in the catalog's
  /// `modelOptionsError` and does not hide the harness list.
  public func loadConfiguration() async {
    let revision = configurationRevision
    do {
      guard
        let summary = try await currentConfigurationRead(
          snapshotRead, revision: revision,
          load: { [core, sessionID] in
            try await core.configurationSnapshot(sessionId: sessionID)
          }),
        !Task.isCancelled, revision == configurationRevision
      else { return }
      if let read = summary.configuration, !acceptsConfiguration(read) { return }
      adopt(summary)
      async let submissionModes: Void = loadNativeSubmissionModes()
      guard
        let catalog = try await currentConfigurationRead(
          catalogRead, revision: revision,
          load: { [core, sessionID] in
            try await core.configurationCatalog(sessionId: sessionID)
          }), !Task.isCancelled, revision == configurationRevision
      else { return }
      configurationCatalog = catalog
      try await submissionModes
      if revision == configurationRevision { configurationError = nil }
    } catch {
      if !Task.isCancelled, revision == configurationRevision {
        configurationError = coreError(error)
      }
    }
  }

  func loadNativeSubmissionModes() async throws {
    let revision = submissionHarnessRevision
    let modes = try await submissionModesRead.value(revision: revision) { [core, sessionID] in
      try await core.nativeSubmissionModes(sessionId: sessionID)
    }
    if !Task.isCancelled, revision == submissionHarnessRevision, nativeSubmissionModes != modes {
      nativeSubmissionModes = modes
    }
  }

  /// A visible, running conversation follows changes to its native queue and terminal readiness.
  public func watchRunningSubmissionModes() async {
    while !Task.isCancelled {
      try? await loadNativeSubmissionModes()
      do {
        try await Task.sleep(for: .seconds(5))
      } catch {
        return
      }
    }
  }

  /// Chooses `model` (`nil`: the harness default). The effort is kept when the new model
  /// supports it. The choice shows at once and goes back if it fails. Never retried; an
  /// uncertain outcome is in ``configurationError``.
  /// - Parameter model: The model's value.
  public func selectModel(_ model: String?) async {
    guard await stopRoutingForChoice() else { return }
    guard let baseline = effectiveConfiguration else {
      configurationError = .InvalidState(message: "Settings have not loaded yet.")
      return
    }
    let edit = configurationSelectModel(edit: configurationEdit(baseline: baseline), model: model)
    await apply(edit)
  }

  /// Chooses `effort` (`nil`: the harness default).
  /// - Parameter effort: The effort value.
  public func selectEffort(_ effort: String?) async {
    guard await stopRoutingForChoice() else { return }
    guard let baseline = effectiveConfiguration else {
      configurationError = .InvalidState(message: "Settings have not loaded yet.")
      return
    }
    var edit = configurationEdit(baseline: baseline)
    edit.effortSelected = true
    edit.effort = effort
    await apply(edit)
  }

  /// Switches the session in place to the built-in agent `agentID`, keeping its history.
  /// - Parameter agentID: The target agent.
  public func switchHarness(to agentID: String) async {
    guard let baseline = configuration else {
      configurationError = .InvalidState(message: "Settings have not loaded yet.")
      return
    }
    isApplyingConfiguration = true
    defer { isApplyingConfiguration = false }
    do {
      let summary = try await core.switchHarness(
        sessionId: sessionID, targetId: agentID, baseline: baseline)
      if let next = summary.configuration,
        SessionRuntimeIdentity(baseline).conflicts(with: .init(next))
      {
        transcript?.tools.scopeGoal(to: .init(harness: next.harness, wrapper: next.wrapper))
        supersededTerminal = .init(baseline)
        terminalSettings = nil
        lastApprovalSectionMode = nil
        reportedApprovalMode = nil
      }
      adopt(summary)
      configurationCatalog = try await core.configurationCatalog(sessionId: sessionID)
      try await loadNativeSubmissionModes()
      configurationError = nil
    } catch {
      configurationError = coreError(error)
    }
  }

  /// Switches the live approval mode to `value`, also while a turn runs. The mode shows at once;
  /// when the switch fails or the harness lands on another mode, the session's mode is read back
  /// and ``configurationError`` says so.
  /// - Parameter value: The mode's wire value.
  public func selectApprovalMode(_ value: String) async {
    let revision = configurationRevision
    let settled = configuration?.approvalMode
    isApplyingConfiguration = true
    defer { isApplyingConfiguration = false }
    show(approvalMode: value)
    let previousReport = lastApprovalSectionMode
    do {
      let result = try await core.setApprovalMode(sessionId: sessionID, value: value)
      guard revision == configurationRevision else { return }
      adoptMode(result, since: previousReport)
      configurationError = nil
    } catch {
      guard revision == configurationRevision else { return }
      let failure = coreError(error)
      show(approvalMode: settled)
      do {
        let read = try await core.configurationSnapshot(sessionId: sessionID)
        guard revision == configurationRevision else { return }
        adoptMode(read, since: previousReport)
        configurationError = failure
      } catch {
        configurationError = .InvalidState(
          message:
            "\(failure.message) The current mode could not be read: \(coreError(error).message)")
      }
    }
  }

  /// Turns Smart Routing on or off. Never retried; an uncertain outcome is in
  /// ``configurationError``.
  /// - Parameter enabled: Whether the router picks the model and effort.
  public func setSmartRouting(_ enabled: Bool) async {
    isApplyingConfiguration = true
    defer { isApplyingConfiguration = false }
    do {
      adopt(try await core.setSmartRouting(sessionId: sessionID, enabled: enabled))
      configurationError = nil
    } catch {
      configurationError = coreError(error)
    }
  }

  /// A model or effort chosen while Smart Routing is on pins it, as on the web: routing turns
  /// off first. Returns whether the choice can go ahead.
  private func stopRoutingForChoice() async -> Bool {
    guard isSmartRoutingOn else { return true }
    await setSmartRouting(false)
    return configurationError == nil
  }

  /// Clears ``configurationError`` after the user has seen it.
  public func dismissConfigurationError() {
    configurationError = nil
  }

  /// Sends `edit`. Its model and effort show at once; a failure shows the last values the
  /// server gave again and is kept in ``configurationError``.
  private func apply(_ edit: ConfigurationEdit) async {
    let revision = configurationRevision
    let settled = configuration
    isApplyingConfiguration = true
    defer { isApplyingConfiguration = false }
    show(model: edit.model, effort: edit.effort)
    do {
      let summary = try await core.applyConfiguration(sessionId: sessionID, edit: edit)
      guard revision == configurationRevision else { return }
      adopt(summary)
      configurationError = nil
    } catch {
      guard revision == configurationRevision else { return }
      show(model: settled?.modelOverride, effort: settled?.effort)
      configurationError = coreError(error)
    }
  }

  /// Shows `model` and `effort` as the session's, leaving the rest of its configuration as read.
  private func show(model: String?, effort: String?) {
    var shown = configuration
    shown?.modelOverride = model
    shown?.effort = effort
    if shown != configuration { configuration = shown }
  }

  /// Shows `mode` as the session's approval mode.
  private func show(approvalMode mode: String?) {
    if configuration?.approvalMode != mode { configuration?.approvalMode = mode }
  }

  /// The harness reported its approval mode on the stream. A session that never switched has no
  /// label for its configuration to read, so this is the only word on its mode.
  /// - Parameter mode: The mode's raw value; `nil` when none was reported.
  func harnessReported(mode: String?) {
    guard let mode, mode != lastApprovalSectionMode else { return }
    lastApprovalSectionMode = mode
    reportedApprovalMode = mode
    show(approvalMode: mode)
  }

  private func adoptMode(_ summary: SessionSummary, since previous: String?) {
    if lastApprovalSectionMode == previous, let mode = summary.configuration?.approvalMode {
      reportedApprovalMode = mode
    }
    adopt(summary)
  }

  /// Takes the server's `summary` as the session's configuration. A choice already shown is
  /// usually what comes back, so only what differs is assigned.
  private func adopt(_ summary: SessionSummary) {
    var read = withTerminalReports(summary.configuration)
    if let read, let previous = configuration,
      SessionRuntimeIdentity(previous).conflicts(with: .init(read)),
      terminalSettings.map({ SessionRuntimeIdentity($0).conflicts(with: .init(read)) }) != false
    {
      lastApprovalSectionMode = nil
      reportedApprovalMode = nil
    }
    if let reportedApprovalMode { read?.approvalMode = reportedApprovalMode }
    if configuration != read { configuration = read }
    if workspace != summary.workspace { workspace = summary.workspace }
    let labels = read.map { OmnigentCoreFFI.configurationLabels(configuration: $0) }
    if configurationLabels != labels { configurationLabels = labels }
  }
}

// MARK: - ConfigurationRead

/// Concurrent views of a composer share each in-flight configuration GET for the same harness.
@MainActor
final class ConfigurationRead<Value: Sendable> {
  private var pending: (revision: Int, read: Task<Value, any Error>)?

  func value(revision: Int, load: @escaping @MainActor () async throws -> Value) async throws
    -> Value
  {
    if let pending, pending.revision == revision { return try await pending.read.value }
    let read = Task { try await load() }
    pending = (revision, read)
    defer { if pending?.read == read { pending = nil } }
    return try await read.value
  }
}

extension ComposerStore {
  private nonisolated struct ReadID: Equatable, Sendable {
    let store: ObjectIdentifier
    let revision: Int
  }

  /// Restarts a view's configuration reader when its session store or harness is replaced.
  public var configurationLoadID: some Equatable & Sendable {
    ReadID(store: ObjectIdentifier(self), revision: configurationRevision)
  }

  private func currentConfigurationRead<Value: Sendable>(
    _ request: ConfigurationRead<Value>, revision: Int,
    load: @escaping @MainActor () async throws -> Value
  ) async throws -> Value? {
    var delay = Duration.milliseconds(100)
    while revision == configurationRevision {
      try Task.checkCancellation()
      do {
        return try await request.value(revision: revision, load: load)
      } catch CoreError.Session(.configuration, _, _, _, _) {
        // Both read endpoints report this only when newer session metadata overtakes their GET.
        try await Task.sleep(for: delay)
        delay = min(delay * 2, .seconds(2))
      }
    }
    return nil
  }
}

// MARK: - SessionRuntimeIdentity

/// Session settings and streamed sections belong to the agent that produced them.
struct SessionRuntimeIdentity: Equatable {
  let agent: String?
  let harness: String?
  let wrapper: String?

  init(_ settings: SessionSettings) {
    agent = settings.agentId
    harness = settings.harness
    wrapper = settings.wrapper
  }

  init(_ configuration: SessionConfiguration) {
    agent = configuration.agentId
    harness = configuration.harness
    wrapper = configuration.wrapper
  }

  func conflicts(with other: Self) -> Bool {
    func differ(_ first: String?, _ second: String?) -> Bool {
      first != nil && second != nil && first != second
    }
    return differ(agent, other.agent) || differ(harness, other.harness)
      || differ(wrapper, other.wrapper)
  }
}

extension ComposerStore {
  /// A confirmed local switch can reach the picker before the previous terminal's header is replaced.
  public func acceptsTerminalSettings(_ settings: SessionSettings) -> Bool {
    supersededTerminal?.conflicts(with: .init(settings)) ?? true
  }

  private func acceptsConfiguration(_ value: SessionConfiguration) -> Bool {
    let scope = SessionRuntimeIdentity(value)
    return supersededTerminal?.conflicts(with: scope) != false
      && terminalSettings.map({ scope.conflicts(with: .init($0)) }) != true
  }

  /// Keeps the running settings separate from the configured values used for edits.
  func adoptTerminalReports(_ settings: SessionSettings?) {
    guard let settings, acceptsTerminalSettings(settings) else { return }
    let next = SessionRuntimeIdentity(settings)
    if terminalSettings.map({ next.conflicts(with: .init($0)) }) == true {
      lastApprovalSectionMode = nil
      reportedApprovalMode = nil
      if configuration.map({ next.conflicts(with: .init($0)) }) != false {
        configurationRevision &+= 1
        configuration = nil
        configurationCatalog = nil
        configurationLabels = nil
        configurationError = nil
      }
    }
    supersededTerminal = nil
    terminalSettings = settings
    let updated = withTerminalReports(configuration)
    if updated != configuration { configuration = updated }
  }

  private func withTerminalReports(_ value: SessionConfiguration?) -> SessionConfiguration? {
    guard let settings = terminalSettings, var value,
      !SessionRuntimeIdentity(value).conflicts(with: .init(settings)),
      usesHarnessModelReport(harness: settings.harness, wrapper: settings.wrapper)
    else { return value }
    value.baseModel = settings.baseModel
    if let report = settings.reportedReasoningEffort { value.reportedReasoningEffort = report }
    return value
  }
}

/// A native terminal harness (`codex-native`, `native-pi`), which runs only on a machine.
nonisolated public func isNativeTerminalHarness(_ harness: String?) -> Bool {
  guard let harness else { return false }
  return harness.hasSuffix("-native") || harness.hasPrefix("native-")
}
