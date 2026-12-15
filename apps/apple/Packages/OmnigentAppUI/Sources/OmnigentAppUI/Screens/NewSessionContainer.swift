import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NewSessionPage: PageContent {}

/// The web's new-session page over the core's ``CreationStore``: the composer in start mode with
/// the host (or a new sandbox, or Connect a Host), the agent grouped as on the web (with Create
/// Custom Agent and Import Bundle), the model, effort, approval and Plan mode, attachments, and
/// under it the folder, worktree or sandbox repositories and a Set Up notice for a harness that
/// is not ready. Start creates the session and sends the first message immediately; creation is
/// never repeated, and an unclear outcome blocks until the user acknowledges it. Beside a source
/// session it is the Add nested agent composer.
struct NewSessionContainer: PageAdapter {
  let connection: ConnectionStore
  let open: @MainActor (String) -> Void
  /// The session a nested agent starts beside; `nil` for a new session.
  let nestedSourceID: String?
  /// Opens a created nested agent whose setup didn't finish, with this notice over it.
  let openWithNotice: (@MainActor (String, String) -> Void)?
  /// Leaves a nested composer for a new session's, which takes the draft.
  let continueInNewSession: (@MainActor () -> Void)?
  /// The project the session is filed in from the start: a project board's composer.
  let project: ProjectSummary?
  /// Only the composer, floated over a project's board.
  let isFloating: Bool
  /// Opens the Workflows page on a workflow, after its planning chat starts or Cancel.
  let openWorkflow: (@MainActor (String) -> Void)?
  /// Offers only this Mac and new sandboxes, as the floating New Agent panel does.
  let onlyThisMachine: Bool
  /// What nested composers keep while the user is elsewhere; `nil` keeps nothing.
  let nestedDrafts: NestedComposerDrafts?

  var local: NewSessionLifecycle
  var form: NewSessionForm { local.form }
  var identity: AnyHashable {
    Owner(connection: ObjectIdentifier(connection), nested: nestedSourceID, project: project?.name)
  }
  private struct Owner: Hashable {
    let connection: ObjectIdentifier
    let nested: String?
    let project: String?
  }

  private var draft: String {
    get { local.draft.value }
    nonmutating set { local.draft.value = newValue }
  }

  init(
    connection: ConnectionStore, form: NewSessionForm = NewSessionForm(),
    nestedSourceID: String? = nil, open: @escaping @MainActor (String) -> Void,
    openWithNotice: (@MainActor (String, String) -> Void)? = nil,
    continueInNewSession: (@MainActor () -> Void)? = nil,
    project: ProjectSummary? = nil, isFloating: Bool = false,
    openWorkflow: (@MainActor (String) -> Void)? = nil, onlyThisMachine: Bool = false,
    nestedDrafts: NestedComposerDrafts? = nil
  ) {
    self.nestedDrafts = nestedDrafts
    self.openWorkflow = openWorkflow
    self.onlyThisMachine = onlyThisMachine
    self.connection = connection
    self.open = open
    self.nestedSourceID = nestedSourceID
    self.openWithNotice = openWithNotice
    self.continueInNewSession = continueInNewSession
    self.project = project
    self.isFloating = isFloating
    local = NewSessionLifecycle(form: form)
  }

  func render(in page: PageAdapterContent<Self>) {
    guard page.isVisible else { return }
    guard let creation = local.creation ?? connection.creation() else {
      page.unavailable(
        "Cannot Start Sessions", symbol: "exclamationmark.triangle",
        message: connection.issues.last?.error.message ?? "The client core did not start.")
      return
    }
    if local.creation == nil {
      local.attach(page, creation: creation, connection: connection)
      if onlyThisMachine {
        form.limitsMachines = true
        form.allowedMachineIDs = Set(
          [connection.sessionList.thisMachineHostID()].compactMap(\.self))
      }
      if let nestedSourceID, form.nested?.sourceID != nestedSourceID {
        form.nested = NestedComposer(sourceID: nestedSourceID)
      }
    }
    page.load("open", key: ObjectIdentifier(creation)) { await begin(creation) }
    if let nested = form.nested, nested.source == nil {
      let notice = NewSessionNotice(
        title: NestedComposer.heading, message: nested.notice,
        isWaiting: nested.phase == .loading,
        action: continueAction(creation, nested).map {
          (title: NestedComposer.continueTitle, run: $0)
        })
      page.show(notice.makeView(in: page.context))
      return
    }
    local.refresh(creation, connection: connection, in: page)
    if creation.workflowLaunch != nil { takeWorkflowLaunch(creation) }
    if local.previousDraft != draft {
      local.previousDraft = draft
      local.launch?.draftChanged(draft, target: form.mentionTarget(creation))
      keepNestedDraft(creation)
    }
    page.show(composer(creation, in: page.context))
    local.handleCompletion(
      creation, list: connection.sessionList,
      opened: { opened($0, creation) }, unfinished: openUnfinished(creation))
  }

  func stop() {
    nestedDrafts?.leave(form.nested?.sourceID, creation: local.creation)
    local.detach()
  }

  private func composer(_ creation: CreationStore, in context: NativeViewContext) -> NewSessionPage
  {
    NewSessionPage(
      draft: local.draft,
      composer: form.composerState(
        creation, connection: connection, launch: local.launch,
        submitWithCommandReturn: local.preferences.value.submitWithCommandReturn),
      actions: actions(creation),
      // The web's hero: a nested agent's, the project's name, else "What should we build?".
      heading: form.heading(branded: connection.pages?.offered?.branding?.heading),
      subtitle: form.nested?.subtitle ?? form.workflowSubtitle,
      importSessions: importSessions(context.openURL, context.openSettingsAt),
      options: form.options(creation, projects: connection.sessionList.projects),
      optionActions: optionActions(creation), isFloating: isFloating,
      workflow: form.workflowControls(clearDraft: { draft = "" }, openWorkflow: openWorkflow)
    )
  }

  /// A bundle the sheet installed becomes the form's agent.
  func agentCreated(_ creation: CreationStore) -> @MainActor (ManagedAgent) -> Void {
    { agent in
      local.page?.dismissSheet()
      Task { await form.agentInstalled(agent, creation) }
    }
  }
  func actions(_ creation: CreationStore) -> ComposerActions {
    let form = form
    return ComposerActions(
      send: {
        let harness = form.selectedAgent(creation)?.harness
        form.start(creation, text: local.launch?.message(draft, harness: harness) ?? draft)
      },
      addAttachments: { form.stage($0, in: creation) },
      removeAttachment: { chip in
        if let id = UUID(uuidString: chip.id) { creation.removeAttachment(id) }
      },
      retryAttachment: { _ in Task { await creation.retryFirstMessage() } },
      // Reuse the loaded model list so choosing a model doesn't block starting the session.
      selectModel: { model in
        let current = ComposerConfiguration(
          modelOptions: NewSessionAdapter.models(creation.models.value ?? []),
          selectedModelId: form.selection.model, selectedEffort: form.selection.reasoningEffort)
        form.selection.reasoningEffort = current.effortKept(selecting: model)
        form.selection.model = model
      },
      selectEffort: { effort in form.selection.reasoningEffort = effort },
      selectAgent: { agentID in form.selectAgent(agentID, creation) },
      acknowledgeUncertainDelivery: { creation.acknowledgeUncertain() },
      dismissDeliveryError: {
        form.attachmentError = nil
        form.projectError = nil
        if case .created(let sessionID, .some) = creation.phase {
          // The session exists; open it so the user can send again there.
          creation.reset()
          open(sessionID)
        } else {
          creation.reset()
        }
      },
      extras: extraActions(creation))
  }

  func extraActions(_ creation: CreationStore) -> ComposerExtraActions {
    let form = form
    // A new agent uploads with the session, so it needs no `agent_install`; importing a bundle
    // installs it. A managed sandbox has no create path for an uploaded bundle.
    var createAgent: (@MainActor () -> Void)?
    var importBundle: (@MainActor () -> Void)?
    // A nested agent starts on a registered agent; a new one would upload as a custom bundle.
    if !form.isSandbox, form.nested == nil {
      createAgent = { presentAgent(creation) }
      if creation.catalog.value?.agentInstall == true {
        importBundle = { importBundleFile(creation) }
      }
    }
    var connectHost: (@MainActor () -> Void)?
    if offersConnectHost(creation) { connectHost = { presentHost(creation) } }
    var extras = ComposerExtraActions(
      selectHost: { host in form.chooseHostRow(host.id, creation) },
      connectHost: connectHost,
      selectApprovalMode: { option in
        form.selection.approvalMode = option.id == NewSessionForm.inheritMode ? nil : option.id
      },
      togglePlan: form.planToggle(creation), isPlanOn: form.isPlanOn,
      createAgent: createAgent, importAgentBundle: importBundle)
    extras.pasteTarget = ComposerPasteTarget(owner: creation) { name, type, data, isTextPaste in
      creation.stagePastedFile(
        filename: name, mediaType: type, data: data, isTextPaste: isTextPaste)?.uuidString
    }
    extras.stagePastedText = { creation.stagePastedText(filename: $0, data: $1) }
    extras.setSmartRouting = { form.selection.smartRouting = $0 }
    if let launch = local.launch {
      extras.attachMention = { launch.addMention($0) }
      extras.setMentionRemoval(launch.removeMention)
    }
    return extras
  }

}

/// The options under the composer: folder, worktree, sandbox, harness setup, MCPs and project.
extension NewSessionContainer {
  func optionActions(_ creation: CreationStore) -> NewSessionOptionActions {
    let form = form
    let list = connection.sessionList
    var actions = NewSessionOptionActions(
      selectFolder: { path in form.selectFolder(creation, path) },
      browse: { path in
        let hostID = form.selection.hostId
        return await creation.directory(hostID: hostID, path: path)
          .map(NewSessionAdapter.listing)
          .mapError { FolderBrowseError(message: $0.message) }
      },
      selectWorktree: { choice in
        form.worktree = choice
        form.applyWorktree()
      },
      isValidBranch: { isValidBranchName(name: $0) },
      repositories: SandboxChoices.repositoryActions(form.sandboxes) { form.sandbox.repos = $0 },
      profiles: SandboxChoices.profileActions(
        form.sandbox.profileProvider(creation.catalog.value), sandboxes: form.sandboxes
      ) { form.sandbox.profile = $0 },
      setUpHarness: { presentSetup(creation) })
    if offersConnectHost(creation) { actions.connectHost = { presentHost(creation) } }
    actions.setName = { form.name = $0 }
    guard form.nested == nil else { return actions }
    actions.mcpServices = McpLaunchActions(
      toggle: { id, enabled in form.toggleMcpService(id, enabled: enabled) },
      reload: { Task { await creation.loadMcpServices() } })
    if let server = connection.connectedServer, var url = URL(string: server.baseUrl) {
      url.append(path: "settings/mcp")
      actions.mcpServices?.signIn = {
        local.signIn(url)
      }
    }
    actions.selectProject = { name in
      guard let project = name.flatMap({ name in list.projects.first { $0.name == name } }) else {
        form.project = nil
        return
      }
      Task { await form.applyProject(project, creation) }
    }
    return actions
  }
}

/// Add nested agent: opening beside the source, the source's draft, and what follows a create.
extension NewSessionContainer {
  /// Opens the page: beside its source, with that source's draft, or as a new session with any
  /// draft handed to it.
  private func begin(_ creation: CreationStore) async {
    guard let nestedSourceID else {
      if let handed = creation.composerDrafts.removeValue(forKey: "") { draft = handed }
      takeWorkflowLaunch(creation)
      await form.load(creation)
      if let project { await form.applyProject(project, creation) }
      return
    }
    nestedDrafts?.arrive(nestedSourceID, creation: creation)
    draft = creation.composerDrafts[nestedSourceID] ?? ""
    if await form.resumeNested(nestedSourceID, creation) { return }
    form.nested = NestedComposer(sourceID: nestedSourceID)
    await form.loadNested(creation)
  }

  /// A created session opens, except a planning chat: its workflow's page opens with it.
  private func opened(_ sessionID: String, _ creation: CreationStore) {
    let planned = form.planningStarted(
      sessionID, creation: creation, workflows: connection.workflows, openWorkflow: openWorkflow)
    finish(creation)
    if !planned { open(sessionID) }
  }

  /// A workflow the Workflows page asked to run or plan; a planning chat's prompt is the draft.
  private func takeWorkflowLaunch(_ creation: CreationStore) {
    if let prompt = form.takeWorkflowLaunch(creation) { draft = prompt }
  }

  /// Keeps a nested composer's text under its source, so it comes back with the composer.
  private func keepNestedDraft(_ creation: CreationStore) {
    guard let sourceID = form.nested?.sourceID else { return }
    creation.composerDrafts[sourceID] = draft.isEmpty ? nil : draft
  }

  /// A created session takes the draft with it.
  private func finish(_ creation: CreationStore) {
    if let sourceID = form.nested?.sourceID {
      creation.composerDrafts[sourceID] = nil
      nestedDrafts?.discard(sourceID)
    }
    form.clearWorkflow()
    draft = ""
    local.launch?.clearMentions()
  }

  /// A nested agent whose create went through but whose setup didn't opens anyway, saying so.
  private func openUnfinished(_ creation: CreationStore) -> (@MainActor (String) -> Void)? {
    guard form.nested != nil, let openWithNotice else { return nil }
    return { sessionID in
      finish(creation)
      openWithNotice(sessionID, NestedComposer.setupNotice)
    }
  }

  /// "Continue in a new session" when the source can't be read: the draft goes along.
  private func continueAction(
    _ creation: CreationStore, _ nested: NestedComposer
  ) -> (@MainActor () -> Void)? {
    guard nested.phase == .sourceUnavailable, let continueInNewSession else { return nil }
    return {
      if !draft.isEmpty { creation.composerDrafts[""] = draft }
      continueInNewSession()
    }
  }

  /// Connect a Host, except where a nested agent's policy keeps it to the source's host.
  private func offersConnectHost(_ creation: CreationStore) -> Bool {
    form.nestedChoices(creation)?.offersConnectHost ?? (form.nested == nil)
  }
}
