import Foundation
import OmnigentPlatform

@testable import OmnigentUIComponents

/// Sharing, presence, reconnecting and the automation editor's defaults.
extension LookFixtures {
  /// The share sheet of an automation's session: the managed notice and the workspace files
  /// switch.
  static func shareManaged(in values: NativeViewContext) -> NativeView {
    var state = ShareViewState(
      workspaceFiles: true,
      grants: [ShareGrant(id: "g1", principal: "dev@example.com", role: .read)],
      link: URL(string: "https://omnigent.example.com/sessions/s1"))
    state.managedBy = "Nightly triage"
    var actions = ShareActions(
      setGeneralAccess: { _ in }, setWorkspaceFiles: { _ in }, addGrant: { _, _ in },
      setRole: { _, _ in }, removeGrant: { _ in })
    actions.openManagingAutomation = {}
    return ShareSheet(state: state, actions: actions, done: {}).makeView(in: values)
  }

  /// The reconnect sheet for a session whose host was this Mac.
  static func reconnectThisMac(in values: NativeViewContext) -> NativeView {
    var actions = SessionLivenessActions(checkAgain: {}, fork: {})
    actions.reconnectThisMachine = { nil }
    let notice = SessionLivenessNotice(
      liveness: .hostOffline(isOwner: true), sessionID: "s1",
      serverURL: "https://omnigent.example.com", wrapper: nil, harness: "claude-native")
    return ReconnectSessionSheet(notice: notice, actions: actions, show: { _ in }).makeView(
      in: values)
  }

  /// Who else is reading: three avatars, one idle, and the rest as "+N".
  static func presence(in values: NativeViewContext) -> NativeView {
    let names = [
      "ada@example.com", "grace.hopper@example.com", "linus@example.com", "margaret@example.com",
      "alan@example.com",
    ]
    let viewers = names.enumerated().map { index, name in
      SectionReading.Viewer(id: "v\(index)", name: name, isIdle: index == 1)
    }
    let avatars = PresenceAvatars(viewers: viewers).makeView(in: values)
    return NativeStack(insets: .init(Theme.Spacing.medium), views: [avatars])
  }

  /// A new automation filed into the default project, in this device's zone, with Browse and
  /// Random worktree under Advanced.
  static func newAutomationDefaults(in values: NativeViewContext) -> NativeView {
    var draft = AutomationUXFixtures.scheduleDraft
    draft.projectID = ""
    draft.projectName = "Omnigent Automation"
    draft.timezone = "America/New_York"
    draft.workspace = "/Users/dev/code/garden"
    draft.baseBranch = AutomationWorktreeRow.baseRef
    var context = AutomationUXFixtures.editorContext()
    context.browseWorkspace = { _ in .failure(FolderBrowseError(message: "Not in a render")) }
    context.worktreeCheck = .repository
    return AutomationEditorForm(
      AutomationEditorSheet(
        draft: .constant(draft), context: context, save: {}, cancel: {}),
      showsAdvanced: true, in: values)
  }

  /// An edited trigger's Advanced settings: the polling session's note, then its matching
  /// sessions' harness, model, effort and permissions.
  static func triggerWorkers(in values: NativeViewContext) -> NativeView {
    var draft = AutomationUXFixtures.triggerDraft
    draft.permissionMode = "auto"
    draft.trigger?.worker = AutomationTriggerWorker(
      inSandboxes: false, agentID: nil, model: "sonnet", effort: "", permissionMode: "")
    var context = AutomationUXFixtures.triggerContext
    context.isEditing = true
    context.hasContinuingSession = true
    context.workerOptions = context.overrides
    context.workerInheritsPolling = true
    context.workerModesApply = true
    return AutomationEditorForm(
      AutomationEditorSheet(
        draft: .constant(draft), context: context, save: {}, cancel: {}),
      showsAdvanced: true, in: values)
  }

  /// The sidebar with Gitspoke's New session page open (its own row, collapsed folder) and a
  /// shared automation run in the "Omnigent Automation" placeholder folder.
  static func projectFolders(in values: NativeViewContext) -> NativeView {
    var state = PreviewData.sidebar
    var runs = SessionProject(
      id: "automation-runs-placeholder", name: "Omnigent Automation", sessionIds: ["sess_a4"])
    runs.isPlaceholder = true
    state.projects = PreviewData.projects + [runs]
    state.composingFolderID = "proj_gitspoke"
    return SidebarView(
      state: state, selection: .constant(.newSession), searchText: .constant(""),
      actions: GalleryActions.sidebar { _ in }
    ).makeView(in: values)
  }

  /// A sandboxed automation with the provider's notice under Advanced.
  static func sandboxNotice(in values: NativeViewContext) -> NativeView {
    var draft = AutomationUXFixtures.scheduleDraft
    draft.hostID = ""
    draft.runsInSandbox = true
    var context = AutomationUXFixtures.editorContext()
    context.sandboxNotice =
      "Sandboxes stop after 2 hours, so long runs may not finish. Results stay in the session."
    // Advanced settings open, where the notice sits.
    return AutomationEditorForm(
      AutomationEditorSheet(
        draft: .constant(draft), context: context, save: {}, cancel: {}),
      showsAdvanced: true, in: values)
  }
}
