import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

extension HarnessDetailView: PageContent {}

/// What a fix sheet is for: one harness on one host, in one mode.
struct HarnessFixTarget: Identifiable, Equatable {
  let harness: String
  let name: String
  let hostID: String
  let mode: HarnessFixMode
  var id: String { "\(hostID)/\(harness)/\(mode)" }
}

/// Settings > Harnesses > a harness: its details on the selected host, with the fix sheet
/// (switch account, device sign-in, update) and, for steps the app cannot do itself, the setup
/// sheet. The host is captured when a fix opens, so changing hosts cannot redirect it.
struct HarnessDetailContainer: PageAdapter {
  let setup: HarnessSetupStore
  let fix: HarnessFixStore
  let harness: String
  let name: String
  let hostID: String
  let back: @MainActor () -> Void
  @NativeValue var setupTarget: HarnessSetupTarget?
  @Observable final class Fields {
    var fixTarget: HarnessFixTarget?
    var nextSetup: HarnessSetupTarget?
    var notice: String?
    var openSkill: HarnessCatalogState.Skill?
  }
  var local = Fields()
  var identity: AnyHashable { "\(hostID)/\(harness)" }

  func render(in page: PageAdapterContent<Self>) {
    if let detail {
      page.show(HarnessDetailView(state: state(detail), actions: actions(detail)))
      page.load("startup", key: identity) {
        await fix.loadStartup(harness: harness, hostID: hostID, hostName: detail.hostName)
        guard !Task.isCancelled, HarnessCatalogAdapter.offersCatalog(detail) else { return }
        await setup.loadCatalog(harness: harness, hostID: hostID)
      }
    } else {
      let button = ContentAction(
        "Harnesses", symbol: "chevron.left", in: page.context, action: back)
      page.unavailable(
        "This host is no longer connected.", symbol: "network.slash", actions: [button])
    }
    guard let target = local.fixTarget else {
      page.dismissSheet()
      return
    }
    page.present(
      FixPresentation(parent: self, target: target), id: target.id, title: target.name,
      size: CGSize(width: 520, height: 430),
      onDismiss: {
        fix.cancel()
        local.fixTarget = nil
        if let pending = local.nextSetup {
          local.nextSetup = nil
          setupTarget = pending
        }
      })
  }

  private var detail: HarnessDetail? {
    setup.detail(harness: harness, name: name, hostID: hostID)
  }

  private func state(_ detail: HarnessDetail) -> HarnessDetailState {
    var state = HarnessFixAdapter.detail(
      detail, startup: fix.startup["\(hostID)/\(harness)"],
      notice: setup.mcpSwitchError.map { "Couldn\u{2019}t change the MCP server: \($0.message)" }
        ?? local.notice)
    state.catalog = HarnessCatalogAdapter.catalog(
      setup.catalogs["\(hostID)/\(harness)"], detail: detail)
    let prefix = HarnessSetupStore.mcpToolsKey(hostID, harness, "")
    state.catalog = state.catalog.map {
      HarnessCatalogAdapter.switching(
        HarnessCatalogAdapter.probing(
          $0, tools: setup.mcpTools, prefix: prefix, harness: harness, host: detail.hostName),
        setup.mcpSwitching, prefix: prefix)
    }
    if let openSkill = local.openSkill {
      let key = HarnessSetupStore.skillKey(hostID, harness, openSkill.name)
      state.skillPage = HarnessCatalogAdapter.skillPage(
        openSkill, load: setup.skillContents[key], host: detail.hostName)
    }
    return state
  }

  private func actions(_ detail: HarnessDetail) -> HarnessDetailActions {
    var actions = HarnessDetailActions(
      back: back,
      fixWarning: { open(detail.warning?.mode ?? detail.mode, detail: detail) },
      fixCredential: {
        guard let action = detail.credentialAction else { return }
        open(HarnessFixAdapter.mode(for: action, detail: detail), detail: detail)
      })
    let (setup, harness, hostID) = (setup, harness, hostID)
    actions.openSkill = { skill in
      local.openSkill = skill
      Task {
        await setup.loadSkill(
          skill.name, sourceID: skill.sourceID, harness: harness, hostID: hostID)
      }
    }
    actions.closeSkill = { local.openSkill = nil }
    let servers = setup.catalogs["\(hostID)/\(harness)"]?.value?.mcpServers ?? []
    actions.probeServer = { id in
      guard let server = servers.first(where: { $0.id == id }) else { return }
      Task { await setup.loadMcpTools(server, harness: harness, hostID: hostID) }
    }
    actions.setServerEnabled = { id, enabled in
      guard let server = servers.first(where: { $0.id == id }) else { return }
      Task {
        await setup.setMcpServerEnabled(server, enabled: enabled, harness: harness, hostID: hostID)
      }
    }
    return actions
  }

  /// Runs `mode` in the fix sheet, or opens the setup sheet for steps only it can do: an
  /// install or a credential with no account sign-in, as the web's setup dialog does.
  private func open(_ mode: HarnessFixMode, detail: HarnessDetail) {
    local.notice = nil
    if mode == .reconfigure, setup.authenticationChoices(harness: harness, hostID: hostID) != nil {
      fix.cancel()
      local.fixTarget = HarnessFixTarget(harness: harness, name: name, hostID: hostID, mode: mode)
      return
    }
    let signsIn = detail.supportsDeviceLogin || detail.personalLoginCommand != nil
    if mode == .install || (mode == .reconfigure && !signsIn) {
      setupTarget = HarnessSetupTarget(harness: harness, hostID: hostID)
      return
    }
    local.fixTarget = HarnessFixTarget(harness: harness, name: name, hostID: hostID, mode: mode)
    Task { await fix.begin(mode, detail: detail, hostID: hostID) }
  }

  private struct FixPresentation: PageAdapter {
    let parent: HarnessDetailContainer
    let target: HarnessFixTarget
    var local: Void = ()
    var identity: AnyHashable { target.id }

    func render(in page: PageAdapterContent<Self>) {
      let setup = parent.setup
      let fix = parent.fix
      let current = setup.detail(harness: target.harness, name: target.name, hostID: target.hostID)
      if let current, target.mode == .reconfigure,
        setup.authenticationChoices(harness: target.harness, hostID: target.hostID) != nil
      {
        page.show(
          HarnessAuthenticationFlow(
            setup: setup, fix: fix, detail: current, hostID: target.hostID,
            close: parent.fixActions(target, detail: current).close))
      } else if let current,
        let state = HarnessFixAdapter.sheet(
          fix.phase, mode: target.mode, detail: current, isChecking: fix.isChecking)
      {
        page.show(
          HarnessFixSheet(state: state, actions: parent.fixActions(target, detail: current)))
      } else {
        page.show(LoadingCaptionView(title: "Loading…"))
      }
    }
  }

  private func fixActions(_ target: HarnessFixTarget, detail: HarnessDetail) -> HarnessFixActions {
    HarnessFixActions(
      confirmSwitch: { email in
        Task { await fix.confirmSwitch(detail: detail, hostID: target.hostID, email: email) }
      },
      checkAgain: { Task { await fix.checkAgain(detail: detail, hostID: target.hostID) } },
      retry: { Task { await fix.begin(target.mode, detail: detail, hostID: target.hostID) } },
      continueSetup: {
        local.fixTarget = nil
        local.nextSetup = HarnessSetupTarget(harness: target.harness, hostID: target.hostID)
      },
      close: {
        if case .done(let message) = fix.phase { local.notice = message }
        local.fixTarget = nil
      })
  }
}
