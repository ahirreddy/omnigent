import OmnigentCoreFFI
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

/// The model a session's menu names when neither the user nor the server names one.
@MainActor
@Suite("Composer: the model in use")
struct ComposerModelInUseTests {
  private typealias Fixtures = ConversationFixtures

  @Test(
    "Terminal reports drive the chat chip, picker and inspector across reconnect",
    arguments: ["claude-native", "codex-native"])
  func terminalModels(harness: String) async throws {
    var settings = Fixtures.settings(harness: harness, modelOverride: .value(value: "requested"))
    settings.baseModel = "active"
    settings.modelOptions = [
      OmnigentCoreFFI.ModelOption(
        id: "requested", model: nil, displayName: "Requested",
        defaultReasoningEffort: nil, supportedReasoningEfforts: [], isDefault: false, hidden: false)
    ]
    let previousUsage = Fixtures.section("usage", details: [("model_in_use", "historical")])
    let store = try await Fixtures.store(
      header: Fixtures.header(settings: settings), sections: [previousUsage])
    func shown() throws -> ComposerConfiguration {
      try #require(
        ComposerAdapter.state(store, isStopping: false, dismissedError: nil).configuration)
    }
    #expect(try shown().modelTitle == "active")
    #expect(try shown().defaultModelTitle == "Agent default")
    #expect(OmnigentUIComponents.SessionSettings(settings).modelLabel == "active")
    store.composer.configuration = staleConfiguration(harness: harness)
    #expect(store.composer.effectiveConfiguration?.baseModel == "active")
    #expect(try shown().modelTitle == "active")
    settings.baseModel = "system.ai.session-model.2.1"
    store.apply(
      revision: 2,
      change: TranscriptChange(rows: [], header: Fixtures.header(settings: settings), sections: nil)
    )
    #expect(try shown().modelTitle == "Updated")
    #expect(try shown().pickedModelId == "session-model-2-1")
    #expect(store.composer.configuration?.modelOverride == "requested")
    #expect(store.composer.configuration?.baseModel == settings.baseModel)
    settings.baseModel = nil
    store.reset(
      revision: 3, rows: [], header: Fixtures.header(settings: settings), sections: [previousUsage],
      decisions: [])
    #expect(try shown().modelTitle == "Model not reported")
    let missing = try shown()
    #expect(missing.effectiveModel == nil && missing.pickedModelId != nil)
    #expect(!missing.visibleModels.contains { $0.id == missing.pickedModelId })
    settings.harness = "claude-sdk"
    store.apply(
      revision: 4,
      change: TranscriptChange(rows: [], header: Fixtures.header(settings: settings), sections: nil)
    )
    #expect(try shown().modelTitle == "Requested")
    #expect(try !shown().usesModelReport)
  }

  private func staleConfiguration(harness: String) -> OmnigentCoreFFI.SessionConfiguration {
    var configured = Fixtures.configuration(harness: harness)
    configured.modelOverride = "requested"
    configured.baseModel = "old-read"
    configured.models = [
      ModelChoice(
        id: "requested", model: nil, displayName: "Requested", description: nil, hidden: nil,
        isDefault: true, defaultReasoningEffort: nil, supportedReasoningEfforts: nil,
        title: "Requested", value: "requested"),
      ModelChoice(
        id: "session-model-2-1", model: nil, displayName: "Updated", description: nil, hidden: nil,
        isDefault: false, defaultReasoningEffort: nil, supportedReasoningEfforts: nil,
        title: "Updated", value: "session-model-2-1"),
    ]
    return configured
  }

  @Test(
    "Smart Routing shows the confirmed model in both native harnesses",
    arguments: ["claude-native", "codex-native"])
  func routedModel(harness: String) {
    var settings = Fixtures.settings(harness: harness, modelOverride: .value(value: "requested"))
    settings.routingMode = "on"
    #expect(ComposerAdapter.configuration(settings).modelTitle == "Smart Routing")
    settings.baseModel = "running"
    let routed = ComposerAdapter.configuration(settings)
    #expect(routed.modelTitle == "running · Smart Routing")
    #expect(routed.pickedModelId != "requested")
  }

  @Test("With no model named, the menu shows the one the session has been running on")
  func modelInUse() async throws {
    let usage = OmnigentCoreFFI.EventSection(
      id: "usage", title: "", summary: "",
      details: [
        OmnigentCoreFFI.DetailSection(
          id: "model_in_use", title: "Model in use", text: "gpt-5.2-codex", isCode: false)
      ], sessionId: nil)
    let unnamed = try await Fixtures.store(
      header: Fixtures.header(settings: Fixtures.settings()), sections: [usage])
    let shown = ComposerAdapter.state(unnamed, isStopping: false, dismissedError: nil)
    #expect(shown.configuration?.baseModel == "gpt-5.2-codex")
    #expect(shown.configuration?.modelTitle == "gpt-5.2-codex")

    // Before its first turn a session has reported no usage, and the menu has nothing to name.
    let unused = try await Fixtures.store(header: Fixtures.header(settings: Fixtures.settings()))
    let empty = ComposerAdapter.state(unused, isStopping: false, dismissedError: nil)
    #expect(empty.configuration?.baseModel == nil)
    #expect(empty.configuration?.modelTitle == "Agent default")
  }
}
