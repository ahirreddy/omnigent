import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

struct AutomationsAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: (String) -> Void
  var defaults = UserDefaults.standard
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
  struct Editing: Identifiable {
    let id: String
    var automationID: String? { id.isEmpty ? nil : id }
  }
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
        pages: pages, filter: local.filter, sort: local.sort, search: local.search,
        now: local.time.value)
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
      page.present(
        intro, id: "intro", title: "Automations", size: CGSize(width: 800, height: 540)
      ) {
        guide.markSeen()
        local.showGuide = false
      }
    } else {
      page.dismissSheet()
    }
  }
  private func runNow(_ pages: PagesStore, id: String) async {
    await Self.runNow(
      pages, id: id,
      started:
        "Run triggered, it will start shortly. Open automation details to check run history.",
      notify: { local.banner.value = TransientBanner(message: $0) })
  }
  private func automation(_ pages: PagesStore, id: String) -> Automation? {
    pages.automations.value?.first { $0.id == id }
      ?? pages.sharedAutomations.value?.first { $0.id == id }
  }
  private func shareSheet(_ pages: PagesStore, target: SharingTarget) -> AutomationShareSheet {
    .make(
      grants: pages.automationGrants[target.id], continuesSession: target.continuesSession,
      isSaving: pages.isSavingAutomationGrant, error: pages.automationGrantError,
      add: { await pages.grantAutomationAccess(target.id, to: $0) },
      remove: { await pages.revokeAutomationAccess(target.id, from: $0) },
      done: {
        pages.dismissAutomationGrantError()
        local.sharing = nil
      })
  }
  private func shareAction(_ pages: PagesStore, automation: Automation) -> (@MainActor () -> Void)?
  {
    guard pages.offered?.automationSharing == true, !automation.sharedWithMe,
      ShareAdapter.unavailableReason(pages.offered, automation: automation) == nil
    else { return nil }
    let target = SharingTarget(id: automation.id, continuesSession: automation.continuesSession)
    return { local.sharing = target }
  }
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
    if pages.offered?.automationsV2 == true { actions.openDetail = { local.detailID = $0 } }
    actions.setPaused = asyncAction(pages.setAutomationPaused)
    actions.runNow = asyncAction { await runNow(pages, id: $0) }
    actions.showIntro = { local.showGuide = true }
    actions.delete = asyncAction(pages.deleteAutomation)
    if pages.offered?.automationClone == true {
      actions.clone = asyncAction { await clone(pages, id: $0) }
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
      actions.loadShared = asyncAction(pages.loadSharedAutomations)
      actions.loadMoreShared = asyncAction(pages.loadMoreSharedAutomations)
    }
    actions.openSession = { open($0) }
    actions.retry = asyncAction(pages.loadAutomations)
    actions.dismissError = pages.dismissAutomationError
    return actions
  }
  private func edit(_ pages: PagesStore, id: String) {
    guard let automation = pages.automations.value?.first(where: { $0.id == id }) else { return }
    local.draft = AutomationsMapping.draft(automation, workflows: pages.offered?.workflows == true)
    present(id: id)
  }
  private func clone(_ pages: PagesStore, id: String) async {
    guard let automation = pages.automations.value?.first(where: { $0.id == id }),
      let copy = await pages.cloneAutomation(automation)
    else { return }
    local.banner.value = TransientBanner(message: automationCloneMessage(clone: copy))
    if pages.offered?.automationsV2 == true { local.detailID = copy.id }
  }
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
    (next.name, next.continuesSession) = (source.title, false)
    (next.sourceSessionID, next.sourceSessionTitle) = (source.sessionID, source.title)
    if let agent = source.agentID { next.agentID = agent }
    if let host = source.hostID { next.hostID = host }
    (next.workspace, next.model) = (source.workspace ?? "", source.model ?? "")
    next.effort = source.effort ?? ""
    local.draft = next
    present(id: "")
  }
  private func present(id: String) {
    local.saveError = nil
    local.typeDrafts = [:]
    if id.isEmpty {
      local.draft = AutomationsMapping.withDefaultProject(
        local.draft, offered: connection.pages?.offered)
    }
    local.editing = Editing(id: id)
  }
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
        if fromSession, pages.offered?.automationsV2 == true,
          let created = pages.automations.value?.first(where: {
            $0.sourceSessionId != nil
              && $0.name == request.name.trimmingCharacters(in: .whitespaces)
          })
        {
          local.detailID = created.id
        }
      } else {
        local.saveError = pages.automationError?.message
        pages.dismissAutomationError()
      }
    }
  }
  private func filed(
    _ request: OmnigentCoreFFI.AutomationDraft, draft: AutomationDraftState, pages: PagesStore
  ) async -> OmnigentCoreFFI.AutomationDraft? {
    if let filed = await AutomationsMapping.withProject(
      request, draft: draft, pages: pages, list: connection.sessionList)
    {
      return filed
    }
    local.isSaving = false
    local.saveError =
      "Couldn\u{2019}t create the project \u{201C}\(draft.projectName ?? "")\u{201D}."
    return nil
  }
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
      save: { save(pages, saved: saved) }, cancel: { local.editing = nil })
  }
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
  @MainActor
  static func createFromSession(
    _ connection: ConnectionStore, matches: PaletteSessionMatches? = nil,
    show: @escaping @MainActor () -> Void
  ) -> (@MainActor (OmnigentUIComponents.SessionSummary) -> Void)? {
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
  static func offersAutomation(from session: OmnigentCoreFFI.SessionSummary?) -> Bool {
    guard let session, session.automationSourceId == nil else { return false }
    return session.configuration?.agentId?.isEmpty == false
  }
}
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
struct AutomationsIntroPresenter {
  let connection: ConnectionStore
  let defaults: UserDefaults
  static func seenKey(baseURL: String?, userID: String?) -> String? {
    guard let baseURL, let userID else { return nil }
    return "omnigent.automationsIntro.v1.\(baseURL).\(userID)"
  }
  private var key: String? {
    Self.seenKey(
      baseURL: connection.connectedServer?.baseUrl, userID: connection.connectedServer?.userId)
  }
  var shouldPresent: Bool {
    guard connection.pages?.automations.value != nil, let key else { return false }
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
  func minuteClock(_ date: NativeValue<Date>) {
    poll("time", key: "minute", every: .seconds(60)) { date.value = .now }
  }
}
