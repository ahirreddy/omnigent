public import OmnigentCoreFFI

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

  func acceptsConfiguration(_ value: SessionConfiguration) -> Bool {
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

  func withTerminalReports(_ value: SessionConfiguration?) -> SessionConfiguration? {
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
