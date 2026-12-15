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
      guard let source = AutomationTriggerMapping.source(id) else { return }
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
    let current = local.draft.trigger?.source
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
