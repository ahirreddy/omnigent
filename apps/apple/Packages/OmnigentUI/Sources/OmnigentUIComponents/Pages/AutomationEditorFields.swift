import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// No project, a saved project, or a name to create when saving.
struct AutomationProjectMenu {
  @NativeValue var draft: AutomationDraftState
  let projects: [AutomationOption]

  var title: String {
    if !draft.projectID.isEmpty {
      return projects.first { $0.id == draft.projectID }?.name ?? "Project unavailable"
    }
    return draft.projectName ?? "No project"
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { title },
      render: { name in
        contentMenu(name, symbol: "chevron.up.chevron.down", iconOnly: false, in: context) {
          entries(in: context)
        }.named("automation-project")
      })
  }

  private func entries(in context: NativeViewContext) -> [TabMenuEntry] {
    var items = [
      choice("No project", selected: draft.projectID.isEmpty && draft.projectName == nil) {
        draft.projectID = ""
        draft.projectName = nil
      }
    ]
    if !projects.isEmpty { items.append(.divider) }
    for project in projects {
      let selected =
        draft.projectID.isEmpty ? project.name == draft.projectName : project.id == draft.projectID
      items.append(
        choice(project.name, selected: selected) {
          draft.projectID = project.id
          draft.projectName = nil
        })
    }
    if let name = draft.projectName, !projects.contains(where: { $0.name == name }) {
      items.append(choice(name, selected: draft.projectID.isEmpty) { draft.projectID = "" })
    }
    items.append(.divider)
    items.append(
      .action(
        .init(title: "New Project…") {
          context.presentSheet(
            "New Project", size: CGSize(width: 400, height: 220), showsDone: false
          ) { sheet in
            nameForm(in: sheet)
          }
        }))
    return items
  }

  private func choice(_ title: String, selected: Bool, action: @escaping @MainActor () -> Void)
    -> TabMenuEntry
  {
    .action(.init(title: title, symbol: selected ? "checkmark" : nil, run: action))
  }

  private func nameForm(in context: NativeViewContext) -> NativeView {
    let text = NativeValue.local("")
    let submit: @MainActor () -> Void = {
      let name = text.value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return }
      draft.projectID = ""
      draft.projectName = name
      context.dismiss()
    }
    let form = PageSheet(
      "New Project", action: "Create", identifier: "automation-project-create",
      in: context, cancel: context.dismiss, submit: submit)
    let field = ContentField("Name", text: text, in: context)
    field.onSubmit = submit
    field.focusWhenShown()
    form.fields.append(field)
    form.fields.append(context.formDetail("The project is made when you save the automation."))
    form.validate {
      .init(enabled: !text.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    return form
  }
}

// MARK: - AutomationWorkflowField

/// New automation's Workflow field (the web's `WorkflowField`): one of the caller's saved
/// workflows for each run to follow, or none. An automation made from a workflow shows it fixed.
struct AutomationWorkflowField {
  @NativeValue var draft: AutomationDraftState
  /// The saved workflows to choose from.
  let workflows: [AutomationOption]

  func makeView(in context: NativeViewContext) -> NativeView {
    let group = context.formSection()
    if draft.workflowLocked, let workflow = draft.workflow {
      group.append(
        ContentPair(
          contentLabel("Workflow", font: context.font(.body)),
          contentCaption(workflow.name, symbol: "flowchart", in: context)
        ).named("automation-workflow"))
    } else {
      let items: [(String?, String)] = [(nil, "No workflow")] + options.map { ($0.id, $0.name) }
      group.append(
        context.formChoice(
          "Workflow", selection: choice, options: items, identifier: "automation-workflow"))
    }
    if draft.workflow != nil, !draft.showsInstructions {
      group.append(
        context.formDetail("Each run follows this workflow as saved.").named(
          "automation-workflow-note"))
    }
    return group
  }

  /// The list, with the chosen workflow kept when it isn't in the page read.
  private var options: [AutomationOption] {
    guard let chosen = draft.workflow, !workflows.contains(where: { $0.id == chosen.id }) else {
      return workflows
    }
    return [chosen] + workflows
  }

  private var choice: NativeValue<String?> {
    NativeValue(
      get: { draft.workflow?.id },
      set: { id in draft.workflow = id.flatMap { id in options.first { $0.id == id } } })
  }
}

extension AutomationEditorSheet {
  /// The Workflow field shows where the server runs workflows and the caller has saved some,
  /// or one is already chosen.
  var showsWorkflowField: Bool {
    context.offersWorkflows && (!context.workflows.isEmpty || draft.workflow != nil)
  }

  var workflowField: AutomationWorkflowField {
    AutomationWorkflowField(draft: $draft, workflows: context.workflows)
  }
}

// MARK: - AutomationWorkspaceField

/// A folder on the pinned host, typed or chosen with Browse.
struct AutomationWorkspaceField {
  @NativeValue var draft: AutomationDraftState
  let browse: (@MainActor (String?) async -> Result<FolderListing, FolderBrowseError>)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let field = ContentField("No workspace", text: $draft.workspace, in: context)
    field.field.identify("automation-workspace")
    field.setVerbatim()
    field.field.describeContent("Workspace")
    field.field.explain("An absolute path on the host. Empty runs in the host’s home directory.")
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    line.append(field, share: 1)
    if let browse {
      let choose = ContentAction("Browse…", in: context) {
        context.presentSheet("Workspace", showsDone: false) { sheet in
          FolderBrowserView(
            initialPath: draft.workspace.isEmpty ? nil : draft.workspace, load: browse,
            choose: { path in
              draft.workspace = path
              sheet.dismiss()
            }, cancel: sheet.dismiss
          ).makeView(in: sheet)
        }
      }
      choose.isEnabled = context.isEnabled && !draft.hostID.isEmpty
      choose.explain(draft.hostID.isEmpty ? "Pick a host before pinning a workspace." : nil)
      line.append(choose.pageButton().named("automation-workspace-browse"))
    }
    return WorkspaceSelection(line, field: field, draft: $draft, in: context)
  }
}

/// A changed host or folder needs its own repository check.
private final class WorkspaceSelection: NativeSlot {
  private let folder = NativeObservation()
  private let enabled = NativeObservation()

  init(
    _ content: NativeView, field: ContentField, draft: NativeValue<AutomationDraftState>,
    in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    self.content = content
    var previous = [draft.value.hostID, draft.value.workspace]
    folder.bind {
      [draft.value.hostID, draft.value.workspace]
    } update: { path in
      guard previous != path else { return }
      previous = path
      if draft.value.baseBranch != nil { draft.value.baseBranch = nil }
    }
    enabled.bind {
      !draft.value.hostID.isEmpty || !draft.value.workspace.isEmpty
    } update: { ready in
      field.setEditable(context.isEnabled && ready)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

// MARK: - AutomationWorktreeRow

/// The editor's Random worktree switch under the Workspace row (the web's): each run starts in
/// a randomly named worktree from the repository's current HEAD. It shows only for a Git folder;
/// a saved one whose folder can't be confirmed says why, with a way to turn it off.
struct AutomationWorktreeRow {
  @NativeValue var draft: AutomationDraftState
  let check: AutomationWorktreeCheck

  /// The ref a random worktree branches from (the web's `RANDOM_WORKTREE_BASE_REF`).
  static let baseRef = "HEAD"

  /// Whether the row shows: a folder on a host that is a repository, or a saved worktree.
  static func shows(_ draft: AutomationDraftState, check: AutomationWorktreeCheck) -> Bool {
    guard !draft.runsInSandbox, !draft.workspace.isEmpty else { return false }
    return check == .repository || draft.baseBranch != nil
  }

  /// What the switch does, which depends on whether runs share a session.
  static func help(continuesSession: Bool) -> String {
    continuesSession
      ? "Creates a randomly named worktree from the repository\u{2019}s current HEAD when starting a session. Later runs reuse it."
      : "Creates a fresh randomly named worktree from the repository\u{2019}s current HEAD for each run."
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let body = NativeStack(spacing: Theme.Spacing.extraSmall)
    if check == .repository {
      body.append(
        ContentToggle(
          "Random worktree", isOn: isOn, identifier: "automation-random-worktree", in: context))
      body.append(context.formDetail(Self.help(continuesSession: draft.continuesSession)))
    } else {
      body.append(context.formDetail("Random worktree is enabled. \(check.status)"))
      let disable = ContentAction("Turn Off Random Worktree", in: context) {
        draft.baseBranch = nil
      }
      body.append(disable.named("automation-random-worktree-off"))
    }
    return body
  }

  private var isOn: NativeValue<Bool> {
    NativeValue(
      get: { draft.baseBranch != nil },
      set: { draft.baseBranch = $0 ? Self.baseRef : nil })
  }
}
