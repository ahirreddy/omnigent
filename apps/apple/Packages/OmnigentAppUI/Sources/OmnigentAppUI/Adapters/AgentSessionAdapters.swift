import Foundation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

// MARK: - Agent Tree
enum AgentTreeAdapter {
  static let refreshInterval: Duration = .seconds(15)
  static func state(_ tools: SessionToolsStore, costs: [String: String] = [:]) -> AgentTreeState {
    AgentTreeState(
      nodes: tools.agentTree?.nodes.map { AgentTreeNode($0, costLabel: costs[$0.sessionId]) } ?? [],
      currentID: tools.sessionID,
      isLoading: tools.agentTree == nil && tools.agentTreeError == nil,
      errorMessage: tools.agentTreeError?.message)
  }
  static func costSource(_ conversation: ConversationStore) -> AgentCostSource {
    AgentCostSource {
      do throws(CoreError) {
        return .success(try await conversation.agentCostTags())
      } catch { return .failure(LogReadFailure(message: error.message)) }
    }
  }
  static func childSignature(_ store: ConversationStore) -> [String] {
    store.sections.filter { $0.id.hasPrefix("child-") }.map { section in
      let state = section.details.first { $0.id == "state" }?.text ?? ""
      return "\(section.id):\(state)"
    }
  }
}
struct AgentTreePanelHost: PageAdapter {
  let conversation: ConversationStore
  let open: @MainActor (String) -> Void
  var refreshInterval = AgentTreeAdapter.refreshInterval
  var local = NativeValue.local(AgentCostReading())
  var identity: AnyHashable { ObjectIdentifier(conversation) }
  func render(in page: PageAdapterContent<Self>) {
    let costs = page.context.offersSessionOverview
    page.show(
      AgentTreePanel(
        state: AgentTreeAdapter.state(conversation.tools, costs: costs ? local.value.tags : [:]),
        actions: AgentTreeActions(open: open, refresh: asyncAction { await load(costs: costs) })))
    let signature = AgentTreeAdapter.childSignature(conversation) + [String(costs)]
    page.load("tree", key: signature) { await load(costs: costs) }
    page.poll("poll", key: costs, every: refreshInterval, immediately: false) {
      await load(costs: costs)
    }
  }
  private func load(costs: Bool) async {
    await conversation.tools.loadAgentTree()
    guard costs, local.value.isSupported, !Task.isCancelled else { return }
    let next = await local.value.read(conversation)
    if !Task.isCancelled { local.value = next }
  }
}
struct AgentCostReading {
  private(set) var tags: [String: String] = [:]
  private(set) var isSupported = true
  private(set) var failure: String?
  func read(_ conversation: ConversationStore) async -> Self {
    var next = self
    do throws(CoreError) {
      if let read = try await conversation.agentCostTags() {
        next.tags = read
      } else {
        next.isSupported = false
      }
      next.failure = nil
    } catch { next.failure = error.message }
    return next
  }
}

// MARK: - Answer Session Directory
extension AnswerSessionDirectory {
  init(list: SessionListStore, current: String) {
    let eligible: @MainActor @Sendable (OmnigentCoreFFI.SessionSummary) -> AnswerSession? = { row in
      guard row.id != current, !row.id.hasPrefix("temp:"), !row.isArchived,
        row.configuration?.parentId == nil
      else { return nil }
      return AnswerSession(id: row.id, title: row.title)
    }
    self.init(
      loaded: {
        list.sessionsByID.values.sorted {
          $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt
        }.compactMap(eligible)
      },
      search: { query in
        (try? await list.searchTitles(query, after: nil, limit: 50))?.sessions.compactMap(eligible)
          ?? []
      })
  }
}

// MARK: - Fork
struct ForkContext: Equatable {
  let source: OmnigentCoreFFI.SessionSummary
  let upToResponseID: String?
  let kind: ForkViewState.Kind
}
enum ForkAdapter {
  static func state(
    context: ForkContext, plan: ForkPlan, models: [ModelChoice] = [], isForking: Bool,
    errorMessage: String?
  ) -> ForkViewState {
    var state = ForkViewState(
      id: "fork-\(context.source.id)-\(context.upToResponseID ?? "all")", kind: context.kind,
      agents: plan.agents, agentID: plan.agentId,
      directory: context.kind == .anotherDirectory ? "" : plan.directory, isForking: isForking,
      errorMessage: errorMessage, startUnavailableReason: plan.startUnavailableReason)
    state.options = options(plan, models: models)
    state.needsDestination = plan.isCoding || context.kind == .anotherDirectory
    if !context.source.title.isEmpty {
      state.namePlaceholder = "Fork of \(context.source.title)"
    }
    state.options.originalApprovalMode = context.source.configuration?.approvalMode
    if context.kind == .anotherDirectory { state.options.offersSandbox = false }
    return state
  }
  static func options(_ plan: ForkPlan, models: [ModelChoice]) -> ForkOptions {
    var modes: [String: [OmnigentUIComponents.ApprovalModeOption]] = [:]
    var harnessNames: [String: String] = [:]
    for agent in plan.agents {
      if let menu = creationApprovalModeMenu(agent: agent) {
        modes[agent.id] = ComposerAdapter.approvalModes(menu).options
        harnessNames[agent.id] = menu.harness
      }
    }
    var options = ForkOptions(
      hosts: plan.hosts, offersSandbox: plan.offersSandbox,
      models: NewSessionAdapter.models(models), approvalModes: modes)
    options.sourceHostID = plan.hostId
    options.sourceSandboxProvider = plan.sourceSandboxProvider
    options.harnessNames = harnessNames
    return options
  }
  static func request(context: ForkContext, plan: ForkPlan, choices: ForkChoices) -> ForkRequest {
    let branch = choices.branch.trimmingCharacters(in: .whitespaces)
    let forkStart: ForkStart? =
      if choices.start, !choices.isSandbox, let hostID = choices.hostID ?? plan.hostId {
        ForkStart(
          hostId: hostID, workspace: choices.directory, branch: branch.isEmpty ? nil : branch)
      } else { nil }
    let title = choices.title.trimmingCharacters(in: .whitespaces)
    return ForkRequest(
      sourceId: context.source.id, upToResponseId: context.upToResponseID,
      agentId: choices.agentID == plan.agentId ? nil : choices.agentID,
      title: title.isEmpty ? nil : title, start: forkStart,
      sandbox: choices.isSandbox
        ? ForkSandbox(provider: choices.sandboxProvider, workspaces: nil) : nil,
      model: choices.model, reasoningEffort: choices.effort, approvalMode: choices.approvalMode,
      agent: choices.approvalMode == nil ? nil : plan.agents.first { $0.id == choices.agentID })
  }
  static func forkPoint(_ row: OmnigentUIComponents.Row) -> String? {
    row.role == .assistant && !row.isStreaming && !row.isEphemeral ? row.responseId : nil
  }
}

// MARK: - Share
@MainActor
enum ShareAdapter {
  static let restricted = "Restricted"
  static let anyoneWithLink = "Anyone with the link can view"
  static let anyoneCanEdit = "Anyone with the link can edit"
  static func unavailableReason(_ pages: ServerPages?) -> String? {
    pages?.sharingDisabled == true
      ? automationShareDisabledReason(sharingDisabled: true, shareable: true, canClone: false)
      : nil
  }
  static func unavailableReason(_ pages: ServerPages?, automation: Automation) -> String? {
    automationShareDisabledReason(
      sharingDisabled: pages?.sharingDisabled == true, shareable: automation.shareable,
      canClone: pages?.automationClone == true)
  }
  static func offered(_ pages: ServerPages?) -> Bool {
    pages.map { $0.sharing || $0.sharingDisabled } ?? false
  }
  static func state(_ store: ShareStore, link: URL?) -> ShareViewState {
    let grants = (store.grants.value ?? []).filter { !$0.isOwner && $0.userId != publicGrantee() }
    let policy = store.policy
    var blockedReason: String?
    if policy?.sharingRestricted == true,
      let workspace = store.workspaceFiles?.workspace ?? store.workspace,
      workspaceSharingBlocked(workspace: workspace)
    {
      blockedReason =
        "This session's working directory (a home or root directory) cannot be shared on this "
        + "Omnigent server."
    }
    let offersPublic = (policy?.publicSharing ?? true) && blockedReason == nil
    var options = offersPublic || store.isPublic ? [restricted, anyoneWithLink] : [restricted]
    let offersPublicEdit =
      offersPublic && policy?.publicEdit == true && policy?.sharingReadOnly != true
    if offersPublicEdit || store.publicLevel == 2 { options.append(anyoneCanEdit) }
    var state = ShareViewState(
      generalAccessOptions: options, generalAccess: generalAccess(store.publicLevel),
      grants: grants.map {
        ShareGrant(id: $0.userId, principal: $0.userId, role: $0.level >= 2 ? .edit : .read)
      },
      link: link, isSaving: store.isSaving || store.grants.isLoading,
      errorMessage: store.error?.message ?? store.grants.errorMessage)
    if policy?.sharingReadOnly == true {
      (state.roles, state.isReadOnlySharing) = ([.read], true)
    }
    state.mobileLink = link.flatMap { OmnigentDeepLinks.DeepLinkRoute.mobileShareURL(session: $0) }
    state.blockedReason = blockedReason
    state.managedBy = store.managedBy.map { $0.name.isEmpty ? "Automation" : $0.name }
    state.workspaceFiles = store.workspaceFiles?.enabled ?? false
    return state
  }
  static func generalAccess(_ publicLevel: UInt8?) -> String {
    switch publicLevel {
    case nil: restricted
    case 1: anyoneWithLink
    default: anyoneCanEdit
    }
  }
  static func level(_ role: ShareGrant.Role) -> UInt8 { role == .edit ? 2 : 1 }
  static func actions(
    _ store: ShareStore, openAutomation: (@MainActor (String) -> Void)? = nil
  ) -> ShareActions {
    var actions = ShareActions(
      setGeneralAccess: asyncAction { access in
        let level: UInt8? =
          switch access {
          case anyoneWithLink: 1
          case anyoneCanEdit: 2
          default: nil
          }
        await store.setPublicLevel(level)
      },
      addGrant: asyncAction { await store.grant($0, level: level($1)) },
      setRole: asyncAction { await store.grant($0.principal, level: level($1)) },
      removeGrant: asyncAction { await store.revoke($0.principal) })
    if let openAutomation, let id = store.managedBy?.id {
      actions.openManagingAutomation = { openAutomation(id) }
    }
    if store.workspaceFiles?.workspace != nil {
      actions.setWorkspaceFiles = asyncAction(store.setWorkspaceFiles)
    }
    if let workspace = store.workspaceFiles?.workspace, store.workspaceFilesError == nil,
      store.grants.value != nil,
      !(store.policy?.sharingRestricted == true && workspaceSharingBlocked(workspace: workspace))
    {
      actions.prepareMobileFile = {
        guard !store.isSaving else { return false }
        if store.workspaceFiles?.enabled == true { return true }
        await store.setWorkspaceFiles(true)
        return store.error == nil && store.workspaceFilesError == nil
          && store.workspaceFiles?.enabled == true
      }
    }
    return actions
  }
}

// MARK: - Execution Logs, Browser Target & Terminal
enum ExecutionLogsAdapter {
  static func sessions(_ store: ConversationStore) -> [ExecutionLogSource.Session] {
    let children = store.sections.filter { $0.id.hasPrefix("child-") }.map {
      ExecutionLogSource.Session(
        id: $0.sessionId ?? String($0.id.dropFirst("child-".count)), title: $0.title, isMain: false)
    }
    return [ExecutionLogSource.Session(id: store.sessionID, title: "main", isMain: true)]
      + children
  }
  static func source(_ store: ConversationStore) -> ExecutionLogSource {
    ExecutionLogSource(
      sessions: sessions(store),
      read: { sessionID, cursor in
        do throws(CoreError) {
          let page = try await store.executionLogPage(of: sessionID, after: cursor)
          return .success(
            ExecutionLogPage(
              items: page.items.map {
                ExecutionLogItem(id: $0.id, compact: $0.compact, pretty: $0.pretty)
              },
              next: page.next))
        } catch { return .failure(LogReadFailure(message: error.message)) }
      },
      isRunning: { store.isRunning },
      stream: { sessionID, after in
        store.streamLog(of: sessionID, after: after).map {
          ExecutionStreamEvent(
            index: $0.index,
            receivedAt: Date(timeIntervalSince1970: TimeInterval($0.receivedAtMs) / 1_000),
            compact: $0.compact, pretty: $0.pretty)
        }
      })
  }
}
@MainActor
enum BrowserTargetAdapter {
  static func state(_ panel: SessionPanelStore?, isShared: Bool) -> BrowserTargetState? {
    guard let panel, panel.offersAgentBrowser, let target = panel.browserTarget else { return nil }
    return BrowserTargetState(
      choice: choice(target), localUnavailableReason: isShared ? BrowserTargetState.ownerOnly : nil)
  }
  static func chooser(
    _ panel: SessionPanelStore?, report: @escaping @MainActor (String) -> Void
  ) -> (@MainActor (BrowserTargetChoice) -> Void)? {
    guard let panel, panel.offersAgentBrowser else { return nil }
    return asyncAction {
      if let error = await panel.setBrowserTarget(target($0)) { report(failure(error)) }
    }
  }
  static func failure(_ error: CoreError) -> String {
    if case .Session(.forbidden, _, _, _, _) = error { return BrowserTargetState.ownerOnly }
    return error.message
  }
  static func choice(_ target: BrowserTarget) -> BrowserTargetChoice {
    switch target {
    case .auto: .auto
    case .local: .local
    case .remote: .remote
    }
  }
  static func target(_ choice: BrowserTargetChoice) -> BrowserTarget {
    switch choice {
    case .auto: .auto
    case .local: .local
    case .remote: .remote
    }
  }
}
enum TerminalAdapter {
  static func status(_ harness: HarnessTerminal) -> OmnigentUIComponents.TerminalStatus {
    switch harness {
    case .notTerminalFirst: .none
    case .startingUp: .startingUp(stage: nil)
    case .unavailable: .sandboxOffline
    case .ready: .ready
    }
  }
}
