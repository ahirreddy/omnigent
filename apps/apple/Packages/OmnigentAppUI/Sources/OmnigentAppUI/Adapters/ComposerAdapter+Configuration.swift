import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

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
