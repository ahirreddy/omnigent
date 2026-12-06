import Testing

@testable import OmnigentUIComponents

@MainActor
struct SessionHarnessMenuTests {
  private let config = ComposerConfiguration(
    modelOptions: [ModelOption(id: "model", supportedReasoningEfforts: ["low", "high"])],
    selectedModelId: "model", selectedEffort: "high")

  @Test func choicesFollowTheSelectedHarnessAndItsActions() throws {
    var selections: [String] = []
    var actions = ComposerActions(
      send: {}, selectModel: { selections.append($0 ?? "default model") },
      selectEffort: { selections.append($0 ?? "default effort") })
    actions.extras.selectApprovalMode = { selections.append($0.id) }
    var state = ComposerViewState(
      configuration: config, approvalModes: ComposerSamples.codexModes())
    let menus = try #require(SessionHarnessMenus(state: state, actions: actions))
    #expect(menus.offersModel && menus.offersEffort)
    let configuration = try #require(menus.configuration)
    #expect(configuration.configuration.effortTitle == "High")
    configuration.actions.selectModel?(nil)
    configuration.actions.selectEffort?("low")
    menus.approval?.choose("approve-for-me")

    state.approvalModes = ComposerSamples.claudeModes()
    state.configuration?.smartRouting = .enabled
    let next = try #require(SessionHarnessMenus(state: state, actions: actions))
    #expect(next.offersModel && !next.offersEffort)
    next.approval?.choose("approve-for-me")
    next.approval?.choose("acceptEdits")
    #expect(selections == ["default model", "low", "approve-for-me", "acceptEdits"])
  }

  @Test func onlyOffersControlsThatCanBeUsedByThisSession() throws {
    let actions = ComposerActions(send: {}, selectEffort: { _ in })
    var state = ComposerViewState(
      configuration: config, approvalModes: ComposerSamples.codexModes())
    let menus = try #require(SessionHarnessMenus(state: state, actions: actions))
    #expect(!menus.offersModel && menus.offersEffort && menus.approval == nil)
    state.isReadOnly = true
    #expect(SessionHarnessMenus(state: state, actions: actions) == nil)
    state.isReadOnly = false
    state.availability = .unavailable(reason: "Disconnected")
    #expect(SessionHarnessMenus(state: state, actions: actions) == nil)
    state.purpose = .start
    state.availability = .available
    #expect(SessionHarnessMenus(state: state, actions: actions) == nil)
    state.purpose = .session
    state.configuration?.modelOptions = []
    #expect(SessionHarnessMenus(state: state, actions: actions) == nil)
  }
}
