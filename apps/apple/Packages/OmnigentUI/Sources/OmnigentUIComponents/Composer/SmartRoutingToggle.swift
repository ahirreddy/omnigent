struct SmartRoutingToggle {
  let configuration: ComposerConfiguration
  let set: (@MainActor (Bool) -> Void)?

  var entry: TabMenuEntry? {
    guard configuration.smartRouting != .unavailable, let set else { return nil }
    let enabled = configuration.isSmartRoutingOn
    return .action(
      .init(
        title: ComposerConfiguration.smartRoutingTitle,
        symbol: enabled ? "checkmark" : "wand.and.sparkles", identifier: "composer-smart-routing",
        help: "Picks the model and effort for each turn", enabled: configuration.acceptsChanges
      ) {
        set(!enabled)
      })
  }
}
