import Foundation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

// MARK: - Agent Tree

/// The Agents tab's spawn tree from the core's read of it.
enum AgentTreeAdapter {
  /// How often the shown tab reads the tree again; sub-agents of other agents report no events
  /// to this chat.
  static let refreshInterval: Duration = .seconds(15)

  /// The panel state, each agent tagged with its cost from `costs`.
  static func state(_ tools: SessionToolsStore, costs: [String: String] = [:]) -> AgentTreeState {
    AgentTreeState(
      nodes: tools.agentTree?.nodes.map { AgentTreeNode($0, costLabel: costs[$0.sessionId]) } ?? [],
      currentID: tools.sessionID,
      isLoading: tools.agentTree == nil && tools.agentTreeError == nil,
      errorMessage: tools.agentTreeError?.message)
  }

  /// The session overview's sub-agent costs (`agent_costs`).
  static func costSource(_ conversation: ConversationStore) -> AgentCostSource {
    AgentCostSource {
      do throws(CoreError) {
        return .success(try await conversation.agentCostTags())
      } catch {
        return .failure(LogReadFailure(message: error.message))
      }
    }
  }

  /// The Agents tab over the conversation's spawn tree.
  static func panel(
    _ conversation: ConversationStore, open: @escaping @MainActor (String) -> Void,
    in context: NativeViewContext = .init()
  ) -> NativeView {
    AgentTreePanelHost(conversation: conversation, open: open).makeView(in: context)
  }

  /// What changes when this chat's own sub-agents start or change state, so the tree is read
  /// again then.
  static func childSignature(_ store: ConversationStore) -> [String] {
    store.sections.filter { $0.id.hasPrefix("child-") }.map { section in
      let state = section.details.first { $0.id == "state" }?.text ?? ""
      return "\(section.id):\(state)"
    }
  }
}

/// The Agents tab: reads the tree when shown, when this chat's sub-agents change and every
/// ``AgentTreeAdapter/refreshInterval`` while shown. With `session_overview` each agent shows
/// its cost, read with the tree (`agent_costs`).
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
        actions: AgentTreeActions(open: open, refresh: { Task { await load(costs: costs) } })))
    let signature = AgentTreeAdapter.childSignature(conversation) + [String(costs)]
    page.load("tree", key: signature) { await load(costs: costs) }
    page.load("poll", key: costs) {
      while !Task.isCancelled {
        do { try await Task.sleep(for: refreshInterval) } catch { return }
        await load(costs: costs)
      }
    }
  }

  private func load(costs: Bool) async {
    await conversation.tools.loadAgentTree()
    guard costs, local.value.isSupported, !Task.isCancelled else { return }
    let next = await local.value.read(conversation)
    if !Task.isCancelled { local.value = next }
  }
}

/// The agents' cost tags, read again while shown; a server without them is asked no more.
struct AgentCostReading {
  private(set) var tags: [String: String] = [:]
  private(set) var isSupported = true
  /// Why the latest read failed; the last tags stay.
  private(set) var failure: String?

  /// These tags read again: the new ones, or the old ones and why the read failed.
  func read(_ conversation: ConversationStore) async -> Self {
    var next = self
    do throws(CoreError) {
      if let read = try await conversation.agentCostTags() {
        next.tags = read
      } else {
        next.isSupported = false
      }
      next.failure = nil
    } catch {
      next.failure = error.message
    }
    return next
  }
}

// MARK: - Answer Session Directory

extension AnswerSessionDirectory {
  init(list: SessionListStore, current: String) {
    let eligible: @MainActor @Sendable (OmnigentCoreFFI.SessionSummary) -> AnswerSession? = { row in
      guard row.id != current, !row.id.hasPrefix("temp:"), !row.isArchived,
        row.configuration?.parentId == nil
      else {
        return nil
      }
      return AnswerSession(id: row.id, title: row.title)
    }
    self.init(
      loaded: {
        list.sessionsByID.values.sorted {
          $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt
        }.compactMap(eligible)
      },
      search: { query in
        let page = try? await list.searchTitles(query, after: nil, limit: 50)
        return page?.sessions.compactMap(eligible) ?? []
      })
  }
}

// MARK: - Fork

/// What one open fork sheet copies: the source session, the response it is cut after, and the
/// sheet's kind.
struct ForkContext: Equatable {
  /// The session being forked.
  let source: OmnigentCoreFFI.SessionSummary
  /// The last response to copy; `nil` copies the whole session.
  let upToResponseID: String?
  /// The sheet's title and buttons.
  let kind: ForkViewState.Kind
}

/// The fork sheet's view state, from the core's plan and the store's phase, and the request
/// the sheet's choices make.
enum ForkAdapter {
  /// The sheet for `context`.
  /// - Parameters:
  ///   - context: What is being forked.
  ///   - plan: The core's choices for the source.
  ///   - models: The chosen host's models for the chosen agent.
  ///   - isForking: Whether the request is in flight (or blocked), which disables the sheet.
  ///   - errorMessage: The request's or the catalog's failure.
  /// - Returns: The sheet's state.
  static func state(
    context: ForkContext, plan: ForkPlan, models: [ModelChoice] = [], isForking: Bool,
    errorMessage: String?
  ) -> ForkViewState {
    var state = ForkViewState(
      id: "fork-\(context.source.id)-\(context.upToResponseID ?? "all")", kind: context.kind,
      agents: plan.agents,
      // The source's workspace is the one that went missing: Continue asks for another.
      agentID: plan.agentId,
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

  /// The host, model and approval choices: Continue keeps the source's host and agent setup.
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
      hosts: plan.hosts,
      offersSandbox: plan.offersSandbox, models: NewSessionAdapter.models(models),
      approvalModes: modes)
    options.sourceHostID = plan.hostId
    options.sourceSandboxProvider = plan.sourceSandboxProvider
    options.harnessNames = harnessNames
    return options
  }

  /// The request for the sheet's choices. Keeping the source's agent sends no agent, and a
  /// start launches on the plan's host in `directory`.
  /// - Parameters:
  ///   - context: What is being forked.
  ///   - plan: The core's choices for the source.
  ///   - agentID: The chosen agent.
  ///   - directory: The chosen directory.
  ///   - start: Whether to start the fork ("Clone & start").
  /// - Returns: The request.
  static func request(
    context: ForkContext, plan: ForkPlan, agentID: String, directory: String, start: Bool
  ) -> ForkRequest {
    request(
      context: context, plan: plan,
      choices: ForkChoices(agentID: agentID, directory: directory, start: start))
  }

  /// The request for every choice in the sheet: a start on the chosen host (else the
  /// source's) with an optional worktree branch, or a new sandbox, and the run configuration.
  static func request(context: ForkContext, plan: ForkPlan, choices: ForkChoices) -> ForkRequest {
    let branch = choices.branch.trimmingCharacters(in: .whitespaces)
    let forkStart: ForkStart? =
      if choices.start, !choices.isSandbox, let hostID = choices.hostID ?? plan.hostId {
        ForkStart(
          hostId: hostID, workspace: choices.directory, branch: branch.isEmpty ? nil : branch)
      } else {
        nil
      }
    let title = choices.title.trimmingCharacters(in: .whitespaces)
    return ForkRequest(
      sourceId: context.source.id, upToResponseId: context.upToResponseID,
      agentId: choices.agentID == plan.agentId ? nil : choices.agentID,
      title: title.isEmpty ? nil : title, start: forkStart,
      // The sandbox inherits the original's repositories until the sheet's picker sets them.
      sandbox: choices.isSandbox
        ? ForkSandbox(provider: choices.sandboxProvider, workspaces: nil) : nil,
      model: choices.model, reasoningEffort: choices.effort, approvalMode: choices.approvalMode,
      agent: choices.approvalMode == nil ? nil : plan.agents.first { $0.id == choices.agentID })
  }

  /// The row a "Fork from here" cuts after: a settled assistant message with a response.
  /// - Parameter row: The transcript row.
  /// - Returns: Its response id, or `nil` when it cannot be a fork point.
  static func forkPoint(_ row: OmnigentUIComponents.Row) -> String? {
    guard row.role == .assistant, !row.isStreaming, !row.isEphemeral else { return nil }
    return row.responseId
  }
}

// MARK: - Share

/// The Share sheet over a ``ShareStore``: general access (restricted, or anyone with the link
/// can view, or edit where the server allows), and people with Read or Edit access. The owner's
/// own grant is not listed.
@MainActor
enum ShareAdapter {
  static let restricted = "Restricted"
  static let anyoneWithLink = "Anyone with the link can view"
  static let anyoneCanEdit = "Anyone with the link can edit"

  /// Why Share shows disabled: the web's wording for a server whose admin turned sharing off;
  /// `nil` where Share works or is hidden (single-user servers, pages not read yet).
  static func unavailableReason(_ pages: ServerPages?) -> String? {
    pages?.sharingDisabled == true
      ? automationShareDisabledReason(sharingDisabled: true, shareable: true, canClone: false)
      : nil
  }

  /// Why an automation's Share shows disabled: sharing off, else a legacy automation the server
  /// can't keep grants for (which it may offer to clone and share); `nil` where Share works.
  static func unavailableReason(_ pages: ServerPages?, automation: Automation) -> String? {
    automationShareDisabledReason(
      sharingDisabled: pages?.sharingDisabled == true, shareable: automation.shareable,
      canClone: pages?.automationClone == true)
  }

  /// Whether Share appears at all: on a server that shares, or one that turned sharing off.
  static func offered(_ pages: ServerPages?) -> Bool {
    pages.map { $0.sharing || $0.sharingDisabled } ?? false
  }

  /// The sheet's state.
  /// - Parameters:
  ///   - store: The session's sharing.
  ///   - link: The session's link.
  /// - Returns: The state.
  static func state(_ store: ShareStore, link: URL?) -> ShareViewState {
    let grants = (store.grants.value ?? []).filter {
      !$0.isOwner && $0.userId != publicGrantee()
    }
    let loadError: String? =
      if case .failed(let error) = store.grants { error.message } else { nil }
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
    // As the web: a public link is offered where the server allows one, and an existing one
    // can still be turned off.
    let offersPublic = (policy?.publicSharing ?? true) && blockedReason == nil
    var options = offersPublic || store.isPublic ? [restricted, anyoneWithLink] : [restricted]
    // Public Edit only up to the server's cap, never under read-only sharing; one already
    // granted stays listed.
    let offersPublicEdit =
      offersPublic && policy?.publicEdit == true && policy?.sharingReadOnly != true
    if offersPublicEdit || store.publicLevel == 2 { options.append(anyoneCanEdit) }
    var state = ShareViewState(
      generalAccessOptions: options, generalAccess: generalAccess(store.publicLevel),
      grants: grants.map { grant in
        ShareGrant(
          id: grant.userId, principal: grant.userId, role: grant.level >= 2 ? .edit : .read)
      },
      link: link, isSaving: store.isSaving || store.grants == .loading,
      errorMessage: store.error?.message ?? loadError)
    if policy?.sharingReadOnly == true {
      state.roles = [.read]
      state.isReadOnlySharing = true
    }
    state.mobileLink = link.flatMap { OmnigentDeepLinks.DeepLinkRoute.mobileShareURL(session: $0) }
    state.blockedReason = blockedReason
    state.managedBy = store.managedBy.map { $0.name.isEmpty ? "Automation" : $0.name }
    state.workspaceFiles = store.workspaceFiles?.enabled ?? false
    return state
  }

  /// The general access choice for what the link grants.
  static func generalAccess(_ publicLevel: UInt8?) -> String {
    switch publicLevel {
    case nil: restricted
    case 1: anyoneWithLink
    default: anyoneCanEdit
    }
  }

  /// The wire level for a role.
  static func level(_ role: ShareGrant.Role) -> UInt8 { role == .edit ? 2 : 1 }

  /// The sheet's actions.
  /// - Parameters:
  ///   - store: The session's sharing.
  ///   - openAutomation: Opens an automation's page on its share sheet.
  /// - Returns: The actions.
  static func actions(
    _ store: ShareStore, openAutomation: (@MainActor (String) -> Void)? = nil
  ) -> ShareActions {
    var actions = ShareActions(
      setGeneralAccess: { access in
        let level: UInt8? =
          switch access {
          case anyoneWithLink: 1
          case anyoneCanEdit: 2
          default: nil
          }
        Task { await store.setPublicLevel(level) }
      },
      addGrant: { person, role in
        Task { await store.grant(person, level: level(role)) }
      },
      setRole: { grant, role in
        Task { await store.grant(grant.principal, level: level(role)) }
      },
      removeGrant: { grant in
        Task { await store.revoke(grant.principal) }
      })
    if let openAutomation, let id = store.managedBy?.id {
      actions.openManagingAutomation = { openAutomation(id) }
    }
    // As the web: the files toggle shows only for a session with a working directory.
    if store.workspaceFiles?.workspace != nil {
      actions.setWorkspaceFiles = { enabled in Task { await store.setWorkspaceFiles(enabled) } }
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

// MARK: - Execution Logs

/// Execution logs (the web's `ExecutionLogsPanel`): the session's raw items, and its
/// sub-agents' from the children it reports, or the events its open stream delivered.
enum ExecutionLogsAdapter {
  /// The sessions the logs offer: "main", then each sub-agent by its title.
  static func sessions(_ store: ConversationStore) -> [ExecutionLogSource.Session] {
    let children = store.sections.filter { $0.id.hasPrefix("child-") }.map { section in
      ExecutionLogSource.Session(
        id: section.sessionId ?? String(section.id.dropFirst("child-".count)),
        title: section.title, isMain: false)
    }
    return [ExecutionLogSource.Session(id: store.sessionID, title: "main", isMain: true)]
      + children
  }

  /// The logs' source over `store`.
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
        } catch {
          return .failure(LogReadFailure(message: error.message))
        }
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

// MARK: - Browser Target

/// The session's browser choice (the `omnigent.browser_target` label) for the Mac toolbar's chip
/// and the iOS title menu.
@MainActor
enum BrowserTargetAdapter {
  /// The chip's state.
  /// - Parameters:
  ///   - panel: The session's panel store, which reads the choice.
  ///   - isShared: The session is someone else's or shared with others: This Mac is off.
  /// - Returns: `nil`, which hides the chip, until the server offers the agent browser and the
  ///   choice is read.
  static func state(_ panel: SessionPanelStore?, isShared: Bool) -> BrowserTargetState? {
    guard let panel, panel.offersAgentBrowser, let target = panel.browserTarget else {
      return nil
    }
    return BrowserTargetState(
      choice: choice(target), localUnavailableReason: isShared ? BrowserTargetState.ownerOnly : nil)
  }

  /// What picking a browser does: saves it, and reports a refusal through `report`.
  /// - Returns: `nil` where the server offers no agent browser.
  static func chooser(
    _ panel: SessionPanelStore?, report: @escaping @MainActor (String) -> Void
  ) -> (@MainActor (BrowserTargetChoice) -> Void)? {
    guard let panel, panel.offersAgentBrowser else { return nil }
    return { choice in
      Task {
        if let error = await panel.setBrowserTarget(target(choice)) { report(failure(error)) }
      }
    }
  }

  /// What a refused change says: the server's 403 is the owner-only rule.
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

// MARK: - Terminal

/// Maps the core's terminal records onto the components' states.
enum TerminalAdapter {
  /// The session header's Chat/Terminal state from the core's harness terminal.
  /// - Parameter harness: `SessionTerminalsStore.harness`.
  /// - Returns: The status; `unavailable` offers "Resume sandbox".
  static func status(_ harness: HarnessTerminal) -> OmnigentUIComponents.TerminalStatus {
    switch harness {
    case .notTerminalFirst: .none
    case .startingUp: .startingUp(stage: nil)
    case .unavailable: .sandboxOffline
    case .ready: .ready
    }
  }
}
