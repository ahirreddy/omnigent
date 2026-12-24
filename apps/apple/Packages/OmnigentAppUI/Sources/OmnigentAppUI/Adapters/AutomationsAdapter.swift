import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// The Automations page over ``PagesStore``: the caller's list, Shared with me and the
/// templates, an automation's run history page (`automations_v2`), their actions, the editor
/// sheet and the share sheet.
struct AutomationsAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: (String) -> Void
  /// Where the guide remembers it was seen.
  var defaults = UserDefaults.standard
  /// Opens a saved workflow's page, from a run that follows it.
  var openWorkflow: (@MainActor (String) -> Void)?
  var local = Fields()
  var identity: AnyHashable { ObjectIdentifier(connection) }

  @Observable final class Fields {
    var filter: AutomationsFilter = .all
    var sort: AutomationsSort = .nextRun
    var search = ""
    var editing: Editing?
    var draft = AutomationDraftState()
    var isSaving = false
    var saveError: String?
    var worktreeCheck = AutomationWorktreeCheck.unavailable
    var detailID: String?
    var sharing: SharingTarget?
    let banner = NativeValue<TransientBanner?>.local(nil)
    var showGuide = false
    let time = NativeValue<Date>.local(.now)
    var typeDrafts: [String: AutomationDraftState] = [:]
  }

  /// The sheet's subject: a new automation, or the one with this id.
  struct Editing: Identifiable {
    let id: String
    var automationID: String? { id.isEmpty ? nil : id }
  }

  /// The automation the share sheet is for.
  struct SharingTarget: Identifiable {
    let id: String
    let continuesSession: Bool
  }

  func render(in page: PageAdapterContent<Self>) {
    guard let pages = connection.pages else {
      page.unavailable("Automations are unavailable", symbol: "clock")
      return
    }
    page.banner(local.banner)
    page.load("catalog", key: connection.health.reconnections) {
      await pages.loadAutomations()
      await pages.loadAutomationCatalog()
      if pages.offered?.automationProjects == true { await pages.loadAutomationProjects() }
      if pages.offered?.automationTriggers == true { await pages.loadLongMessageHosts() }
    }
    if page.isVisible { followRequests(pages) }
    if let id = local.detailID, let automation = automation(pages, id: id) {
      let detail = AutomationDetailAdapter(
        pages: pages, automation: automation, open: open, back: { local.detailID = nil },
        edit: { edit(pages, id: id) }, share: shareAction(pages, automation: automation),
        notify: { local.banner.value = TransientBanner(message: $0) },
        connection: connection, openWorkflow: openWorkflow)
      page.show(detail, id: id)
    } else {
      page.minuteClock(local.time)
      let state = AutomationsMapping.state(
        pages: pages, filter: local.filter, sort: local.sort,
        search: local.search, now: local.time.value)
      page.show(AutomationsView(state: state, actions: actions(pages)), retain: true)
    }
    presentSheet(in: page, pages: pages)
  }

  private func followRequests(_ pages: PagesStore) {
    if pages.pendingAutomationSource != nil { openPendingSource(pages) }
    openPendingWorkflow(pages)
    guard let requested = pages.requestedAutomationID else { return }
    pages.requestedAutomationID = nil
    local.detailID = requested
    if pages.requestedAutomationShare, let automation = automation(pages, id: requested) {
      shareAction(pages, automation: automation)?()
    }
    pages.requestedAutomationShare = false
  }

  private func presentSheet(in page: PageAdapterContent<Self>, pages: PagesStore) {
    let guide = AutomationsIntroPresenter(connection: connection, defaults: defaults)
    if let target = local.editing {
      let form = AutomationEditorAdapter(parent: self, pages: pages, target: target)
      page.present(
        form, id: "editor-\(target.id)",
        title: target.id.isEmpty ? "New automation" : "Edit automation",
        size: CGSize(width: 600, height: 720)
      ) {
        if local.editing?.id == target.id { local.editing = nil }
      }
    } else if let target = local.sharing {
      page.load("grants", key: target.id) { await pages.loadAutomationGrants(target.id) }
      page.present(
        shareSheet(pages, target: target), id: "share-\(target.id)", title: "Share this automation",
        size: CGSize(width: 480, height: 460)
      ) {
        pages.dismissAutomationGrantError()
        if local.sharing?.id == target.id { local.sharing = nil }
      }
    } else if local.detailID == nil && (local.showGuide || guide.shouldPresent) {
      let intro = guide.guide { [weak page] in page?.dismissSheet() }
      page.present(intro, id: "intro", title: "Automations", size: CGSize(width: 800, height: 540))
      {
        guide.markSeen()
        local.showGuide = false
      }
    } else {
      page.dismissSheet()
    }
  }

  /// Starts a run from the list, saying so as the web's toast.
  private func runNow(_ pages: PagesStore, id: String) async {
    await Self.runNow(
      pages, id: id,
      started:
        "Run triggered, it will start shortly. Open automation details to check run history.",
      notify: { local.banner.value = TransientBanner(message: $0) })
  }

  /// The caller's automation, or one shared with them.
  private func automation(_ pages: PagesStore, id: String) -> Automation? {
    pages.automations.value?.first { $0.id == id }
      ?? pages.sharedAutomations.value?.first { $0.id == id }
  }

  private func shareSheet(_ pages: PagesStore, target: SharingTarget) -> AutomationShareSheet {
    let grants = pages.automationGrants[target.id]
    let state = AutomationShareState(
      people: (grants?.value ?? []).map {
        AutomationShareState.Person(id: $0.userId, name: $0.displayName)
      },
      continuesSession: target.continuesSession, isLoading: grants == .loading,
      isSaving: pages.isSavingAutomationGrant,
      errorMessage: pages.automationGrantError?.message ?? grants?.error?.message)
    return AutomationShareSheet(
      state: state,
      add: { person in Task { await pages.grantAutomationAccess(target.id, to: person) } },
      remove: { person in Task { await pages.revokeAutomationAccess(target.id, from: person) } },
      done: {
        pages.dismissAutomationGrantError()
        local.sharing = nil
      }
    )
  }

  /// Share for an automation the caller owns, on a server that shares them and hasn't turned
  /// sharing off; `nil` hides or disables it.
  private func shareAction(_ pages: PagesStore, automation: Automation) -> (@MainActor () -> Void)?
  {
    guard pages.offered?.automationSharing == true, !automation.sharedWithMe,
      ShareAdapter.unavailableReason(pages.offered, automation: automation) == nil
    else { return nil }
    let target = SharingTarget(id: automation.id, continuesSession: automation.continuesSession)
    return { local.sharing = target }
  }

  /// A session URL whose id the trigger's manager replaces with each worker's.
  var sessionLink: String {
    SidebarAdapter.webURL(
      server: connection.connectedServer, sessionID: triggerSessionLinkPlaceholder()
    )?.absoluteString ?? ""
  }

  func actions(_ pages: PagesStore) -> AutomationsActions {
    var actions = AutomationsActions()
    actions.filter = {
      local.filter = $0
      local.search = $1
    }
    actions.sort = { local.sort = $0 }
    actions.create = {
      local.draft = AutomationsMapping.newDraft(catalog: pages.automationCatalog.value)
      present(id: "")
    }
    actions.createTrigger = { id in
      guard let source = TriggerSource(id: id) else { return }
      let base = AutomationsMapping.newDraft(catalog: pages.automationCatalog.value)
      let schedule = AutomationsMapping.triggerSchedule(
        pages.offered, continuesSession: true, inSandbox: base.runsInSandbox)
      local.draft = AutomationTriggerMapping.newDraft(source, base: base, schedule: schedule)
      present(id: "")
      if pages.offered?.automationMcpServices == true {
        Task { await pages.loadAutomationMcpServices() }
      }
    }
    actions.edit = { edit(pages, id: $0) }
    if pages.offered?.automationsV2 == true {
      actions.openDetail = { local.detailID = $0 }
    }
    actions.setPaused = { id, paused in Task { await pages.setAutomationPaused(id, paused) } }
    actions.runNow = { id in Task { await runNow(pages, id: id) } }
    actions.showIntro = { local.showGuide = true }
    actions.delete = { id in Task { await pages.deleteAutomation(id) } }
    if pages.offered?.automationClone == true {
      actions.clone = { id in Task { await clone(pages, id: id) } }
    }
    if pages.offered?.automationSharing == true {
      actions.share = { id in
        guard let automation = pages.automations.value?.first(where: { $0.id == id }) else {
          return
        }
        local.sharing = SharingTarget(id: id, continuesSession: automation.continuesSession)
      }
    }
    if pages.offered?.automationSharedWithMe == true {
      actions.loadShared = { Task { await pages.loadSharedAutomations() } }
      actions.loadMoreShared = { Task { await pages.loadMoreSharedAutomations() } }
    }
    actions.openSession = { open($0) }
    actions.retry = { Task { await pages.loadAutomations() } }
    actions.dismissError = { pages.dismissAutomationError() }
    return actions
  }

  private func edit(_ pages: PagesStore, id: String) {
    guard let automation = pages.automations.value?.first(where: { $0.id == id }) else { return }
    local.draft = AutomationsMapping.draft(automation, workflows: pages.offered?.workflows == true)
    present(id: id)
  }

  /// Clones `id`, says what the copy is, and opens its page where the server has pages; a
  /// refusal shows in the page's error banner in the server's words.
  private func clone(_ pages: PagesStore, id: String) async {
    guard let automation = pages.automations.value?.first(where: { $0.id == id }),
      let copy = await pages.cloneAutomation(automation)
    else { return }
    local.banner.value = TransientBanner(message: automationCloneMessage(clone: copy))
    if pages.offered?.automationsV2 == true { local.detailID = copy.id }
  }

}

/// Opening and saving the editor.
extension AutomationsAdapter {
  /// Opens the editor on the session a menu asked to make an automation from.
  /// New automation from a workflow (the Workflows page's Create automation): named for it, each
  /// run a new session that runs it as saved.
  private func openPendingWorkflow(_ pages: PagesStore) {
    guard let workflow = connection.workflows?.pendingAutomation else { return }
    connection.workflows?.pendingAutomation = nil
    local.detailID = nil
    local.draft = AutomationsMapping.workflowDraft(workflow, catalog: pages.automationCatalog.value)
    present(id: "")
  }

  private func openPendingSource(_ pages: PagesStore) {
    guard let source = pages.takePendingAutomationSource() else { return }
    local.detailID = nil
    var next = AutomationsMapping.newDraft(catalog: pages.automationCatalog.value)
    next.name = source.title
    next.continuesSession = false
    next.sourceSessionID = source.sessionID
    next.sourceSessionTitle = source.title
    if let agent = source.agentID { next.agentID = agent }
    if let host = source.hostID { next.hostID = host }
    next.workspace = source.workspace ?? ""
    next.model = source.model ?? ""
    next.effort = source.effort ?? ""
    local.draft = next
    present(id: "")
  }

  private func present(id: String) {
    local.saveError = nil
    local.typeDrafts = [:]
    // A new automation files into "Omnigent Automation", as the web's.
    if id.isEmpty {
      local.draft = AutomationsMapping.withDefaultProject(
        local.draft, offered: connection.pages?.offered)
    }
    local.editing = Editing(id: id)
  }

  /// Switches a new automation between a schedule (`nil`) and an integration, as the web's.
  func switchTriggerType(_ pages: PagesStore, to id: String?) {
    let current = local.draft.trigger?.source.id
    local.draft = AutomationTriggerMapping.switchedType(
      local.draft, to: id, kept: &local.typeDrafts, offered: pages.offered)
    if id != nil, id != current, pages.offered?.automationMcpServices == true {
      Task { await pages.loadAutomationMcpServices() }
    }
  }

  func save(_ pages: PagesStore, saved: Automation?) {
    guard !local.isSaving else { return }
    local.isSaving = true
    let sendsOverrides = AutomationEditorMapping.sendsOverrides(pages: pages, draft: local.draft)
    // A new trigger's hidden schedule follows where it runs.
    if saved == nil, local.draft.trigger != nil,
      AutomationsMapping.scheduleProblem(
        local.draft.schedule, saved: nil, anchored: pages.offered?.automationsV2 == true, now: .now,
        limits: AutomationsMapping.limits(local.draft, offered: pages.offered)) != nil
    {
      local.draft.schedule = AutomationsMapping.triggerSchedule(
        pages.offered, continuesSession: local.draft.continuesSession,
        inSandbox: local.draft.runsInSandbox)
    }
    let saving = AutomationEditorMapping.withWorkflowSessions(local.draft)
    let triggerPrompt =
      saving.trigger == nil
      ? ""
      : AutomationEditorMapping.triggerPrompt(
        pages: pages, draft: saving, saved: saved, sessionLink: sessionLink)
    let prompt = AutomationsMapping.prompt(
      saving, triggerPrompt: triggerPrompt,
      skillPrefix: AutomationEditorMapping.skillPrefix(pages, agentID: saving.agentID),
      workerWorkflowIDs: pages.offered?.workflows == true
        && pages.offered?.sessionCreateWorkflowId == true)
    let request = AutomationsMapping.request(
      saving, prompt: prompt, saved: saved,
      sessionModes: pages.offered?.automationSessionModes == true, sendsOverrides: sendsOverrides,
      sendsMcpServices: AutomationEditorMapping.showsMcpServices(pages.offered, draft: saving),
      storesWorkflow: pages.offered?.scheduledTaskWorkflowId == true)
    let fromSession = saved == nil && local.draft.sourceSessionID != nil
    Task {
      guard let request = await filed(request, draft: saving, pages: pages) else { return }
      let didSave = await pages.saveAutomation(request, editing: saved)
      local.isSaving = false
      if didSave {
        local.editing = nil
        if saved == nil { local.banner.value = TransientBanner(message: "Automation created") }
        // As the web, a new automation made from a session opens its page.
        if fromSession, pages.offered?.automationsV2 == true,
          let created = pages.automations.value?.first(where: {
            $0.sourceSessionId != nil
              && $0.name == request.name.trimmingCharacters(in: .whitespaces)
          })
        {
          local.detailID = created.id
        }
      } else {
        // The sheet shows the failure; the page banner would repeat it.
        local.saveError = pages.automationError?.message
        pages.dismissAutomationError()
      }
    }
  }

  /// `request` filed into the project the draft names; when it can be neither found nor made,
  /// the sheet says so and nothing saves.
  private func filed(
    _ request: OmnigentCoreFFI.AutomationDraft, draft: AutomationDraftState, pages: PagesStore
  ) async -> OmnigentCoreFFI.AutomationDraft? {
    let list = connection.sessionList
    if let filed = await AutomationsMapping.withProject(
      request, draft: draft, pages: pages, list: list)
    {
      return filed
    }
    local.isSaving = false
    local.saveError =
      "Couldn\u{2019}t create the project \u{201C}\(draft.projectName ?? "")\u{201D}."
    return nil
  }
}

// MARK: - Editor

extension AutomationsAdapter {
  func editor(_ pages: PagesStore, target: Editing) -> AutomationEditorSheet {
    let saved = pages.automations.value?.first { $0.id == target.automationID }
    var inputs = AutomationEditorMapping.Inputs(
      draft: local.draft, saved: saved, sessionLink: sessionLink, isSaving: local.isSaving,
      saveError: local.saveError)
    inputs.worktreeCheck = local.worktreeCheck
    inputs.switchTriggerEvent = { event in
      if let trigger = local.draft.trigger {
        local.draft.trigger = trigger.switched(toEvent: event)
      }
    }
    inputs.replaceSchedule = { local.draft.schedule = $0 }
    inputs.switchTriggerType = { switchTriggerType(pages, to: $0) }
    inputs.workflows = connection.workflows?.owned.value ?? []
    inputs.browseFolders = AutomationsMapping.folderBrowser(connection.creation())
    return AutomationEditorSheet(
      draft: NativeValue(get: { local.draft }, set: { local.draft = $0 }),
      context: AutomationEditorMapping.context(pages: pages, inputs: inputs),
      save: { save(pages, saved: saved) },
      cancel: { local.editing = nil }
    )
  }
}

/// Isolate edits from the underlying list so changing the draft never re-renders the list.
struct AutomationEditorAdapter: PageAdapter {
  let parent: AutomationsAdapter
  let pages: PagesStore
  let target: AutomationsAdapter.Editing
  var local = Harness()
  var identity: AnyHashable { target.id }

  final class Harness { var agentID: String? }

  func render(in page: PageAdapterContent<Self>) {
    if page.isVisible { refreshOverrides() }
    let draft = parent.local.draft
    page.show(parent.editor(pages, target: target))
    if let source = AutomationModelSource.of(draft, pages: pages) {
      page.load("models", key: source) { await source.load(pages) }
    }
    let query = AutomationsMapping.worktreeQuery(draft, pages: pages)
    page.load("worktree", key: query) {
      parent.local.worktreeCheck = .checking
      do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
      let check = await AutomationsMapping.worktreeCheck(
        query, creation: parent.connection.creation())
      if !Task.isCancelled { parent.local.worktreeCheck = check }
    }
    page.load("choices", key: target.id) {
      if pages.offered?.workflows == true { await parent.connection.workflows?.loadOwned() }
      if AutomationEditorMapping.showsMcpServices(pages.offered, draft: draft) {
        await pages.loadAutomationMcpServices()
      }
    }
  }

  private func refreshOverrides() {
    var draft = parent.local.draft
    let previous = local.agentID
    let id = draft.agentID
    local.agentID = id
    guard let previous, previous != id else { return }
    let saved = pages.automations.value?.first { $0.id == target.automationID }
    AutomationsMapping.restoreOverrides(&draft, from: saved?.agentId == id ? saved : nil)
    if saved == nil {
      let agent = pages.automationCatalog.value?.agents.first { $0.id == id }
      draft.permissionMode = AutomationEditorMapping.newAutomationPermission(agent)
    }
    parent.local.draft = draft
  }
}

// MARK: - Runs

/// Run now from the list and the automation's page.
extension AutomationsAdapter {
  /// Starts a run of `id`, saying so as the web's toast; a run in flight is not an error.
  @MainActor @discardableResult
  static func runNow(
    _ pages: PagesStore, id: String, started: String, notify: @escaping @MainActor (String) -> Void
  ) async -> Bool {
    if await pages.runAutomation(id) {
      notify(started)
      return true
    }
    if case .HttpStatus(409, _) = pages.automationError {
      notify("This run is already in progress")
    } else {
      notify("Couldn\u{2019}t start the run")
    }
    pages.dismissAutomationError()
    return false
  }
}

// MARK: - Sources

/// New automations from a session row: the menu item and which sessions offer it.
extension AutomationsAdapter {
  /// Opens a new automation from a session row, where the server starts runs from a copy of
  /// a session; `nil` hides the menu item.
  /// - Parameters:
  ///   - connection: The server.
  ///   - matches: The window’s search rows outside the live list.
  ///   - show: Shows the Automations page.
  /// - Returns: The row action.
  @MainActor
  static func createFromSession(
    _ connection: ConnectionStore, matches: PaletteSessionMatches? = nil,
    show: @escaping @MainActor () -> Void
  )
    -> (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)?
  {
    guard let pages = connection.pages, let offered = pages.offered, offered.automations,
      offered.automationSourceSessions
    else { return nil }
    let list = connection.sessionList
    return { summary in
      let session = matches?.record(summary.id, connection: connection) ?? list.session(summary.id)
      let configuration = session?.configuration
      pages.requestAutomation(
        from: AutomationSource(
          sessionID: summary.id, title: summary.title, agentID: configuration?.agentId,
          hostID: configuration?.hostId,
          workspace: session.map(\.workspace).flatMap { $0.isEmpty ? nil : $0 },
          model: configuration?.modelOverride, effort: configuration?.effort))
      show()
    }
  }

  /// Whether a session can be an automation's source (web `canCreateAutomationFromSession`):
  /// a listed session with an agent that no automation runs from yet. Side chats are never
  /// listed, and the menus leave out shared and archived sessions.
  static func offersAutomation(from session: OmnigentCoreFFI.SessionSummary?) -> Bool {
    guard let session, session.automationSourceId == nil else { return false }
    return session.configuration?.agentId?.isEmpty == false
  }
}

// MARK: - Intro Presenter

/// Shows the Automations guide once per server and user, after the page's first successful
/// load, as the web does. Closing it any way marks it seen.
struct AutomationsIntroPresenter {
  let connection: ConnectionStore
  let defaults: UserDefaults
  /// The seen flag's key, or `nil` until the server and user are known.
  static func seenKey(baseURL: String?, userID: String?) -> String? {
    guard let baseURL, let userID else { return nil }
    return "omnigent.automationsIntro.v1.\(baseURL).\(userID)"
  }

  private var key: String? {
    Self.seenKey(
      baseURL: connection.connectedServer?.baseUrl, userID: connection.connectedServer?.userId)
  }

  private var isLoaded: Bool { connection.pages?.automations.value != nil }

  var shouldPresent: Bool {
    guard isLoaded, let key else { return false }
    return !defaults.bool(forKey: key)
  }

  func guide(dismiss: @escaping @MainActor () -> Void) -> AutomationsIntro {
    AutomationsIntro(
      steps: AutomationsIntro.steps(
        sessionModes: connection.pages?.offered?.automationSessionModes == true,
        sandboxes: connection.creationStore?.catalog.value?.managedSandboxes == true,
        triggers: connection.pages?.offered?.automationTriggers == true),
      appName: connection.pages?.offered?.branding?.appName ?? AppBranding.defaultAppName,
      dismiss: dismiss)
  }

  func markSeen() {
    guard let key, !defaults.bool(forKey: key) else { return }
    defaults.set(true, forKey: key)
  }
}

extension PageAdapterContent {
  /// Keep relative dates up to date only while the view is on screen.
  func minuteClock(_ date: NativeValue<Date>) {
    load("time", key: "minute") {
      while !Task.isCancelled {
        date.value = .now
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
      }
    }
  }
}
