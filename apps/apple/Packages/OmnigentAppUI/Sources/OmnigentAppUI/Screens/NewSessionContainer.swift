public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  public import AppKit
  public import OmnigentStores
#else
  import OmnigentStores
  import UIKit
#endif
extension NewSessionPage: PageContent {}
struct NewSessionContainer: PageAdapter {
  let connection: ConnectionStore
  let open: IDAction
  let nestedSourceID: String?
  let openWithNotice: (@MainActor (String, String) -> Void)?
  let continueInNewSession: VoidAction?
  let project: ProjectSummary?
  let isFloating: Bool
  let onlyThisMachine: Bool
  let nestedDrafts: NestedComposerDrafts?
  let webPages: EmbeddedWebPagesHost?
  var local: NewSessionLifecycle
  var form: NewSessionForm { local.form }
  var identity: AnyHashable {
    [ObjectIdentifier(connection), nestedSourceID, project?.name] as [AnyHashable]
  }
  private var draft: String {
    get { local.draft.value }
    nonmutating set { local.draft.value = newValue }
  }
  var serverURLText: String { connection.connectedServer?.baseUrl ?? "" }
  init(
    connection: ConnectionStore, form: NewSessionForm = NewSessionForm(),
    nestedSourceID: String? = nil, open: @escaping IDAction,
    openWithNotice: (@MainActor (String, String) -> Void)? = nil,
    continueInNewSession: VoidAction? = nil, project: ProjectSummary? = nil,
    isFloating: Bool = false, onlyThisMachine: Bool = false,
    nestedDrafts: NestedComposerDrafts? = nil, webPages: EmbeddedWebPagesHost? = nil
  ) {
    (self.connection, self.open, self.nestedSourceID) = (connection, open, nestedSourceID)
    (self.openWithNotice, self.continueInNewSession) = (openWithNotice, continueInNewSession)
    (self.project, self.isFloating) = (project, isFloating)
    (self.onlyThisMachine, self.nestedDrafts, self.webPages) = (
      onlyThisMachine, nestedDrafts, webPages
    )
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
    page.load("open", key: ObjectIdentifier(creation)) {
      guard let nestedSourceID else {
        if let handed = creation.composerDrafts.removeValue(forKey: "") { draft = handed }
        let pending = creation.pendingProject
        if pending != nil { creation.pendingProject = nil }
        await form.load(creation)
        if let targetProject = pending ?? project { await form.applyProject(targetProject, creation) }
        return
      }
      nestedDrafts?.arrive(nestedSourceID, creation: creation)
      draft = creation.composerDrafts[nestedSourceID] ?? ""
      if await form.resumeNested(nestedSourceID, creation) { return }
      form.nested = NestedComposer(sourceID: nestedSourceID)
      await form.loadNested(creation)
    }
    if let nested = form.nested, nested.source == nil {
      let action: (title: String, run: VoidAction)? =
        if nested.phase == .sourceUnavailable, let continueInNewSession {
          (
            "Continue in a new session",
            {
              if !draft.isEmpty { creation.composerDrafts[""] = draft }
              continueInNewSession()
            }
          )
        } else { nil }
      page.show(
        NewSessionNotice(
          title: NestedComposer.heading, message: nested.notice,
          isWaiting: nested.phase == .loading, action: action
        ).makeView(in: page.context))
      return
    }
    local.refresh(creation, connection: connection, in: page)
    let (context, list) = (page.context, connection.sessionList)
    let showsIdeas =
      webPages != nil && !isFloating && nestedSourceID == nil && project == nil
      && form.project == nil
    let ideasView: EmbeddedNewSessionIdeasView? =
      if showsIdeas, let webPages {
        local.ensureIdeasView(host: webPages, in: context)
      } else {
        nil
      }
    let ideasShown = showsIdeas && local.ideasAvailable.value
    let focusRevision = local.focusComposerRevision.value
    let importSessions: VoidAction? =
      if list.isLoaded, !list.hasSessions {
        if let openSettingsAt = context.openSettingsAt {
          {
            openSettingsAt(
              .server(url: connection.supervisedServerURL ?? serverURLText, pane: .importSessions))
          }
        } else if let url = URL(string: serverURLText)?.appending(path: "settings/import") {
          { context.openURL(url) }
        } else {
          nil
        }
      } else { nil }
    let nestedChoices = form.nestedChoices(creation)
    let offersConnect = nestedChoices?.offersConnectHost ?? (form.nested == nil)
    page.show(
      NewSessionPage(
        draft: local.draft,
        composer: form.composerState(
          creation, connection: connection, launch: local.launch,
          submitWithCommandReturn: local.preferences.value.submitWithCommandReturn,
          nestedChoices: nestedChoices),
        actions: actions(creation, offersConnect: offersConnect),
        heading: form.heading(branded: connection.pages?.offered?.branding?.heading),
        subtitle: form.nested?.subtitle, importSessions: importSessions,
        options: form.options(creation, projects: list.projects),
        optionActions: optionActions(creation, offersConnect: offersConnect),
        isFloating: isFloating,
        supplementary: ideasView, supplementaryShown: ideasShown,
        focusComposerRevision: focusRevision))
    local.handleCompletion(
      creation, list: connection.sessionList,
      opened: { sessionID in
        finish(creation)
        open(sessionID)
      },
      unfinished: form.nested != nil
        ? openWithNotice.map { notify in
          { sessionID in
            finish(creation)
            notify(
              sessionID, "Session created, but setup didn't finish. Open the session to continue.")
          }
        } : nil)
  }
  func stop() {
    nestedDrafts?.leave(form.nested?.sourceID, creation: local.creation)
    local.detach()
  }
  func actions(_ creation: CreationStore, offersConnect: Bool) -> ComposerActions {
    let form = form
    return ComposerActions(
      send: {
        form.start(
          creation,
          text: local.launch?.message(draft, harness: form.selectedAgent(creation)?.harness)
            ?? draft)
      }, addAttachments: { form.stage($0, in: creation) },
      removeAttachment: { if let id = UUID(uuidString: $0.id) { creation.removeAttachment(id) } },
      retryAttachment: asyncAction { _ in await creation.retryFirstMessage() },
      selectModel: { model in
        let current = ComposerConfiguration(
          modelOptions: NewSessionAdapter.models(creation.models.value ?? []),
          selectedModelId: form.selection.model, selectedEffort: form.selection.reasoningEffort)
        form.selection.smartRouting = false
        form.selection.reasoningEffort = current.effortKept(selecting: model)
        form.selection.model = model
      }, selectEffort: {
        form.selection.smartRouting = false
        form.selection.reasoningEffort = $0
      },
      selectAgent: { form.selectAgent($0, creation) },
      acknowledgeUncertainDelivery: { creation.acknowledgeUncertain() },
      dismissDeliveryError: {
        (form.attachmentError, form.projectError) = (nil, nil)
        let failedSession: String? =
          if case .created(let sessionID, .some) = creation.phase { sessionID } else { nil }
        creation.reset()
        if let failedSession { open(failedSession) }
      }, extras: extraActions(creation, offersConnect: offersConnect))
  }
  func extraActions(_ creation: CreationStore, offersConnect: Bool) -> ComposerExtraActions {
    let (form, allowsCustom) = (form, !form.isSandbox && form.nested == nil)
    let connectHost: VoidAction? = offersConnect ? { @MainActor in presentHost(creation) } : nil
    let createAgent: VoidAction? =
      allowsCustom
      ? { @MainActor in
        guard let store = local.customAgents else { return }
        local.page?.present(
          CreateAgentContainer(
            store: store, allowsImport: creation.catalog.value?.agentInstall == true,
            created: { agent in
              local.page?.dismissSheet()
              Task { await form.agentInstalled(agent, creation) }
            },
            drafted: {
              local.page?.dismissSheet()
              form.adoptPendingAgent($0)
            }, cancel: { local.page?.dismissSheet() }), id: "create-agent",
          title: "Create Custom Agent", size: CGSize(width: 600, height: 600), onDismiss: {})
      } : nil
    let importBundle: VoidAction? =
      allowsCustom && creation.catalog.value?.agentInstall == true
      ? { @MainActor in
        if let context = local.page?.context {
          importAgentBundle(
            in: context, store: local.customAgents,
            imported: asyncAction { await form.agentInstalled($0, creation) })
        }
      } : nil
    var extras = ComposerExtraActions(
      selectHost: { form.chooseHostRow($0.id, creation) }, connectHost: connectHost,
      selectApprovalMode: {
        form.selection.approvalMode = $0.id == NewSessionForm.inheritMode ? nil : $0.id
      }, togglePlan: form.planToggle(creation), isPlanOn: form.isPlanOn, createAgent: createAgent,
      importAgentBundle: importBundle)
    extras.pasteTarget = ComposerPasteTarget(owner: creation) {
      creation.stagePastedFile(filename: $0, mediaType: $1, data: $2, isTextPaste: $3)?.uuidString
    }
    extras.stagePastedText = { creation.stagePastedText(filename: $0, data: $1) }
    extras.setSmartRouting = { form.selection.smartRouting = $0 }
    if let launch = local.launch {
      extras.attachMention = { launch.addMention($0) }
      extras.setMentionRemoval(launch.removeMention)
    }
    return extras
  }
  func optionActions(_ creation: CreationStore, offersConnect: Bool) -> NewSessionOptionActions {
    let (form, list) = (form, connection.sessionList)
    var actions = NewSessionOptionActions(
      selectFolder: { form.selectFolder(creation, $0) },
      browse: {
        await creation.directory(hostID: form.selection.hostId, path: $0).mapError(
          FolderBrowseError.init)
      },
      selectWorktree: {
        form.worktree = $0
        form.applyWorktree()
      }, isValidBranch: { isValidBranchName(name: $0) },
      repositories: SandboxChoices.repositoryActions(form.sandboxes) { form.sandbox.repos = $0 },
      profiles: SandboxChoices.profileActions(
        form.sandbox.profileProvider(creation.catalog.value), sandboxes: form.sandboxes
      ) { form.sandbox.profile = $0 },
      setUpHarness: {
        guard let harness = form.setupHarness(creation),
          let store = local.harnessSetup ?? connection.harnessSetup()
        else { return }
        local.harnessSetup = store
        Task { await store.load() }
        let target = HarnessSetupTarget(harness: harness, hostID: form.selection.hostId)
        local.page?.present(
          HarnessSetupContainer(store: store, target: target) { local.page?.dismissSheet() },
          id: target, title: "Set Up Harness", size: CGSize(width: 640, height: 560),
          onDismiss: asyncAction { await form.reloadCatalog(creation) })
      })
    if offersConnect {
      actions.connectHost = { presentHost(creation) }
    }
    actions.setName = { form.name = $0 }
    guard form.nested == nil else { return actions }
    actions.mcpServices = McpLaunchActions(
      toggle: { form.toggleMcpService($0, enabled: $1) },
      reload: asyncAction(creation.loadMcpServices))
    if let server = connection.connectedServer, var url = URL(string: server.baseUrl) {
      url.append(path: "settings/mcp")
      actions.mcpServices?.signIn = { local.signIn(url) }
    }
    actions.selectProject = { name in
      guard let project = name.flatMap({ name in list.projects.first { $0.name == name } }) else {
        (form.project, form.projectError) = (nil, nil)
        return
      }
      Task { await form.applyProject(project, creation) }
    }
    return actions
  }
  private func finish(_ creation: CreationStore) {
    if let sourceID = form.nested?.sourceID {
      creation.composerDrafts[sourceID] = nil
      nestedDrafts?.discard(sourceID)
    }
    local.chosenIdea = nil
    local.ideasView?.setChosenIdea(nil)
    draft = ""
    local.launch?.clearMentions()
  }
  private func presentHost(_ creation: CreationStore) {
    guard let context = local.page?.context else { return }
    let useLocal: (@MainActor () async -> String?)? =
      if let use = context.useThisMachine, let url = URL(string: serverURLText) {
        { await use(url) }
      } else { nil }
    let close: VoidAction = { [weak local] in local?.hostSheet?.dismiss() }
    var connectedViaSSH = false
    let sheet = ConnectHostSheet(
      serverURL: serverURLText, useThisMachine: useLocal,
      sshConnected: asyncAction { id in
        await form.reloadCatalog(creation)
        guard
          creation.catalog.value?.hosts.contains(where: { $0.hostId == id && $0.isAvailable })
            == true
        else { return }
        connectedViaSSH = true
        form.chooseHostRow(id, creation)
        close()
      }, close: close)
    local.hostSheet = context.presentSheet(
      "Connect a Host", size: CGSize(width: 600, height: 540), showsDone: false,
      onDismiss: { [weak local, form] in
        local?.hostSheet = nil
        if !connectedViaSSH { Task { await form.reloadCatalog(creation) } }
      }, content: { sheet.makeView(in: $0) })
  }
}
/// Connects this Mac as a host for a server ("Use this machine").
public struct UseThisMachineAction: Sendable {
  private let run: @MainActor @Sendable (URL) async -> String?
  /// Creates the action.
  public init(_ run: @escaping @MainActor @Sendable (URL) async -> String?) { self.run = run }
  /// Starts hosting for `serverURL`.
  @MainActor public func callAsFunction(_ serverURL: URL) async -> String? { await run(serverURL) }
}
extension NativeViewContext {
  /// Connects this Mac as a host; unavailable where the edition cannot.
  public var useThisMachine: UseThisMachineAction? {
    get { self[LocalHostKey.self] }
    set { self[LocalHostKey.self] = newValue }
  }
  private enum LocalHostKey: NativeContextKey {
    static let defaultValue: UseThisMachineAction? = nil
  }
}
final class NewSessionLifecycle: NSObject {
  let form: NewSessionForm
  let draft = NativeValue.local("")
  let ideasAvailable = NativeValue.local(false)
  let focusComposerRevision = NativeValue.local(0)
  let preferences = NativeValue.local(StoredComposerPreferences.stored())
  weak var page: PageAdapterContent<NewSessionContainer>?
  var (previousDraft, creation, hostSheet): (String, CreationStore?, NativeSheet?) = ("", nil, nil)
  var ideasView: EmbeddedNewSessionIdeasView?
  var chosenIdea: (title: String, prompt: String)?
  var (harnessSetup, customAgents, launch):
    (HarnessSetupStore?, CustomAgentsStore?, LaunchCompletionsStore?) = (nil, nil, nil)
  private let draftWatch = Watch()
  private var currentMentionTarget: LaunchCompletionsStore.Target?
  private lazy var alwaysUseWorktree = StoredPreference(
    GitPreferences.alwaysUseWorktreeKey, default: false, store: form.preferences)
  private var preferenceReader: ComposerPreferencesReader?
  private var (waitingForSignIn, priorWorktreeDefault) = (false, false)
  private var (priorWorktrees, priorCatalog): (Load<[HostWorktree]>?, Load<CoreCatalog>?) = (
    nil, nil
  )
  private var phase: OmnigentStores.CreationPhase = .editing
  init(form: NewSessionForm) {
    self.form = form
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(refreshServices),
      name: NativeApplication.didBecomeActiveNotification, object: nil)
  }
  deinit { NotificationCenter.default.removeObserver(self) }
  func attach(
    _ page: PageAdapterContent<NewSessionContainer>, creation: CreationStore,
    connection: ConnectionStore
  ) {
    (self.page, self.creation) = (page, creation)
    // Clear a finished creation that landed while this view was detached so we never stick in .sending.
    if case .created(let sessionID, nil) = creation.phase {
      form.nestedCreated(sessionID, creation)
      form.fileInLabelProject(sessionID, list: connection.sessionList)
      creation.reset()
      form.name = ""
    }
    (phase, priorCatalog) = (creation.phase, creation.catalog)
    if customAgents == nil { customAgents = connection.customAgents() }
    if launch == nil { launch = connection.launchCompletions() }
    if form.sandboxes == nil { form.sandboxes = connection.sandboxes() }
    preferenceReader = ComposerPreferencesReader(
      preferences: preferences, defaults: page.context.settingsDefaults)
    previousDraft = draft.value
    draftWatch.bind(
      key: ObjectIdentifier(creation),
      { [draft] in draft.value },
      update: { [weak self, weak creation] text in
        guard let self, let creation else { return }
        guard text != self.previousDraft else { return }
        self.previousDraft = text
        self.launch?.draftChanged(text, target: self.currentMentionTarget)
        if let chosen = self.chosenIdea, !chosen.prompt.isEmpty, text != chosen.prompt {
          self.chosenIdea = nil
          self.ideasView?.setChosenIdea(nil)
        }
        if let sourceID = self.form.nested?.sourceID {
          creation.composerDrafts[sourceID] = text.isEmpty ? nil : text
        }
      })
  }
  func ensureIdeasView(host: EmbeddedWebPagesHost, in context: ViewContext)
    -> EmbeddedNewSessionIdeasView
  {
    if let existing = ideasView {
      existing.update(in: context)
      return existing
    }
    let view = EmbeddedNewSessionIdeasView(host: host, in: context)
    view.onStateChange = { [weak self] available in
      guard let self, ideasAvailable.value != available else { return }
      ideasAvailable.value = available
    }
    view.onChooseIdea = { [weak self] title, prompt in
      guard let self else { return }
      chosenIdea = (title, prompt)
      if !prompt.isEmpty { draft.value = prompt }
      focusComposerRevision.value += 1
    }
    ideasView = view
    return view
  }
  func detach() {
    draftWatch.cancel()
    waitingForSignIn = false
    hostSheet?.dismiss()
    creation?.composingProject = nil
    ideasAvailable.value = false
    (hostSheet, creation, preferenceReader, priorWorktrees, page, ideasView, chosenIdea) = (
      nil, nil, nil, nil, nil, nil, nil
    )
  }
  func refresh(
    _ creation: CreationStore, connection: ConnectionStore,
    in page: PageAdapterContent<NewSessionContainer>
  ) {
    if priorCatalog != creation.catalog {
      priorCatalog = creation.catalog
      if form.limitsMachines {
        form.allowedMachineIDs = Set(
          [connection.sessionList.thisMachineHostID()].compactMap(\.self))
      }
      form.enforceNestedPolicy(creation)
    }
    let mentionTarget = form.mentionTarget(creation)
    if mentionTarget != currentMentionTarget {
      currentMentionTarget = mentionTarget
      launch?.draftChanged(draft.value, target: mentionTarget)
    }
    let project = form.nested == nil ? form.project : nil
    if creation.composingProject != project { creation.composingProject = project }
    if let next = creation.pendingProject, form.nested == nil {
      creation.pendingProject = nil
      Task { await form.applyProject(next, creation) }
    }
    if priorWorktrees != creation.worktrees || priorWorktreeDefault != alwaysUseWorktree.value {
      (priorWorktrees, priorWorktreeDefault) = (creation.worktrees, alwaysUseWorktree.value)
      form.seedWorktree(creation)
    }
    let list = connection.sessionList
    page.load("host", key: form.needsHost(creation)) { [form] in await form.waitForHost(creation) }
    page.load("folder", key: form.folderSeedTrigger(creation, list: list)) { [form] in
      await form.seedFolder(creation, list: list)
    }
    let request = form.skillsRequest(creation)
    page.load("skills", key: request) { [launch] in
      await launch?.loadSkills(request.target, unavailable: request.unavailable)
    }
    let hasMcpRegistry = creation.catalog.value?.mcpRegistry == true
    page.load("mcp", key: hasMcpRegistry) { [form] in
      if hasMcpRegistry, creation.mcpServices == .idle { await form.loadMcpServices(creation) }
    }
    guard form.isSandbox, let sandboxes = form.sandboxes else { return }
    let catalog = creation.catalog.value
    let sandboxKey = [
      form.sandbox.provider ?? "",
      form.sandbox.profileProvider(catalog) ?? "",
      String(catalog?.githubConnection == true),
    ]
    page.load("sandbox", key: sandboxKey) { [form] in
      await form.sandbox.load(creation.catalog.value, sandboxes: sandboxes)
      await form.defaultSandboxProfile(creation.catalog.value)
    }
    page.load("profile", key: form.sandboxProfileCheck(creation)) { [form] in
      await form.sandbox.checkChosenProfile(creation.catalog.value, sandboxes: sandboxes)
    }
  }
  func handleCompletion(
    _ creation: CreationStore, list: ListStore, opened: IDAction, unfinished: IDAction?
  ) {
    guard phase != creation.phase else { return }
    phase = creation.phase
    if let token = creation.lastSubmissionToken, token != form.lastSubmittedToken { return }
    if case .failed = phase {
      form.nestedCreateFailed(creation)
      if form.isSandbox { Task { await form.reloadSandboxChoices(creation) } }
    }
    guard case .created(let sessionID, let firstMessageError) = phase else { return }
    form.nestedCreated(sessionID, creation)
    form.fileInLabelProject(sessionID, list: list)
    guard firstMessageError == nil || unfinished != nil else { return }
    creation.reset()
    form.name = ""
    if firstMessageError == nil { opened(sessionID) } else { unfinished?(sessionID) }
  }
  func signIn(_ url: URL) {
    waitingForSignIn = true
    page?.context.openURL(url)
  }
  @objc private func refreshServices() {
    guard waitingForSignIn else { return }
    waitingForSignIn = false
    Task { [creation] in await creation?.loadMcpServices() }
  }
}
#if os(macOS)
  /// The floating New Agent panel's content (the desktop app's `/compose/floating`).
  public struct FloatingNewAgentView {
    private let connection: ConnectionStore
    private let opened: IDAction
    private let claimsEscape: @MainActor (Bool) -> Void
    /// Creates the panel's content.
    public init(
      connection: ConnectionStore, claimsEscape: @escaping @MainActor (Bool) -> Void = { _ in },
      opened: @escaping @MainActor (String) -> Void
    ) { (self.connection, self.claimsEscape, self.opened) = (connection, claimsEscape, opened) }
    private var composer: NewSessionContainer {
      NewSessionContainer(
        connection: connection, open: opened, isFloating: true, onlyThisMachine: true)
    }
    private func panelContext(_ context: ViewContext) -> ViewContext {
      var child = context
      (child.composerFillsWindow, child.composerClaimsEscape) = (true, claimsEscape)
      return child
    }
    /// The composer's top inset clears the panel's Close button.
    public func makeView(in context: NativeViewContext = .init()) -> NSView {
      NativeStack.filling(
        insets: .init(top: 24, leading: 12, bottom: 12, trailing: 12),
        fill: composer.makeView(in: panelContext(context))
      ).named("floating-new-agent")
    }
    /// Refreshes the panel while retaining its draft and first responder.
    public func update(_ view: NSView, in context: NativeViewContext) {
      if let content = view.subviews.first { composer.update(content, in: panelContext(context)) }
    }
  }
#endif
