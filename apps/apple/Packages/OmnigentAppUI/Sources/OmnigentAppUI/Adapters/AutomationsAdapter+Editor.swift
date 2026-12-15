import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

extension AutomationsAdapter {
  func editor(_ pages: PagesStore, target: Editing) -> AutomationEditorSheet {
    let saved = pages.automations.value?.first { $0.id == target.automationID }
    var inputs = AutomationEditorMapping.Inputs(
      draft: local.draft, saved: saved, sessionLink: sessionLink, isSaving: local.isSaving,
      saveError: local.saveError)
    inputs.worktreeCheck = local.worktreeCheck
    inputs.switchTriggerEvent = { event in
      if let trigger = local.draft.trigger {
        local.draft.trigger = AutomationTriggerMapping.switched(trigger, toEvent: event)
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
