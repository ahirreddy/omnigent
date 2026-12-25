import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension AutomationEditorSheet {
  func projectMenu(in env: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: {
        draft.projectID.isEmpty
          ? (draft.projectName ?? "No project")
          : (context.projects.first { $0.id == draft.projectID }?.name ?? "Project unavailable")
      },
      render: { name in
        contentMenu(name, symbol: "chevron.up.chevron.down", iconOnly: false, in: env) {
          projectEntries(in: env)
        }.named("automation-project")
      })
  }

  private func projectEntries(in env: NativeViewContext) -> [TabMenuEntry] {
    let projects = context.projects
    let none = draft.projectID.isEmpty && draft.projectName == nil
    var items: [TabMenuEntry] = [
      .item("No project", symbol: none ? "checkmark" : nil) {
        (draft.projectID, draft.projectName) = ("", nil)
      }
    ]
    if !projects.isEmpty { items.append(.divider) }
    items += projects.map { project in
      let selected =
        draft.projectID.isEmpty ? project.name == draft.projectName : project.id == draft.projectID
      return .item(project.name, symbol: selected ? "checkmark" : nil) {
        (draft.projectID, draft.projectName) = (project.id, nil)
      }
    }
    if let name = draft.projectName, !projects.contains(where: { $0.name == name }) {
      items.append(
        .item(name, symbol: draft.projectID.isEmpty ? "checkmark" : nil) { draft.projectID = "" })
    }
    items += [
      .divider,
      .item("New Project…") {
        env.presentSheet("New Project", size: CGSize(width: 400, height: 220), showsDone: false) {
          sheet in
          let text = NativeValue.local("")
          let submit: @MainActor () -> Void = {
            let name = text.value.trimmed
            guard !name.isEmpty else { return }
            (draft.projectID, draft.projectName) = ("", name)
            sheet.dismiss()
          }
          let form = PageSheet(
            "New Project", action: "Create", identifier: "automation-project-create", in: sheet,
            cancel: sheet.dismiss, submit: submit)
          let field = sheet.textField("Name", text: text, focus: true)
          field.onSubmit = submit
          form.fields.set([
            field, sheet.formDetail("The project is made when you save the automation."),
          ])
          form.validate { .init(enabled: !text.value.trimmed.isEmpty) }
          return form
        }
      },
    ]
    return items
  }

  var showsWorkflowField: Bool {
    context.offersWorkflows && (!context.workflows.isEmpty || draft.workflow != nil)
  }

  func workflowSection(in env: NativeViewContext) -> NativeView {
    let row: NativeView
    if draft.workflowLocked, let workflow = draft.workflow {
      row = env.labeledPair("Workflow", contentCaption(workflow.name, symbol: "flowchart", in: env))
        .named("automation-workflow")
    } else {
      let options =
        draft.workflow.flatMap { chosen in
          context.workflows.contains(where: { $0.id == chosen.id })
            ? nil : [chosen] + context.workflows
        } ?? context.workflows
      let items: [(String?, String)] = [(nil, "No workflow")] + options.map { ($0.id, $0.name) }
      let choice = NativeValue<String?>(
        get: { draft.workflow?.id },
        set: { id in draft.workflow = id.flatMap { id in options.first { $0.id == id } } })
      row = env.formChoice(
        "Workflow", selection: choice, options: items, identifier: "automation-workflow")
    }
    return env.cardSection([
      row,
      draft.workflow != nil && !draft.showsInstructions
        ? env.formDetail("Each run follows this workflow as saved.")
          .named("automation-workflow-note") : nil,
    ])
  }

  var showsWorktreeRow: Bool {
    !draft.runsInSandbox && !draft.workspace.isEmpty
      && (context.worktreeCheck == .repository || draft.baseBranch != nil)
  }

  func worktreeRow(in env: NativeViewContext) -> NativeView {
    if context.worktreeCheck == .repository {
      let isOn = NativeValue(
        get: { draft.baseBranch != nil }, set: { draft.baseBranch = $0 ? "HEAD" : nil })
      let help =
        draft.continuesSession
        ? "Creates a randomly named worktree from the repository\u{2019}s current HEAD when starting a session. Later runs reuse it."
        : "Creates a fresh randomly named worktree from the repository\u{2019}s current HEAD for each run."
      return NativeStack.column(
        spacing: Theme.Spacing.extraSmall,
        [
          ContentToggle(
            "Random worktree", isOn: isOn, identifier: "automation-random-worktree", in: env),
          env.formDetail(help),
        ])
    }
    return NativeStack.column(
      spacing: Theme.Spacing.extraSmall,
      [
        env.formDetail("Random worktree is enabled. \(context.worktreeCheck.status)"),
        env.button("Turn Off Random Worktree", id: "automation-random-worktree-off") {
          draft.baseBranch = nil
        },
      ])
  }

  func workspaceField(in env: NativeViewContext) -> NativeView {
    let field = env.textField(
      "No workspace", text: $draft.workspace, id: "automation-workspace", label: "Workspace",
      verbatim: true)
    field.field.explain("An absolute path on the host. Empty runs in the host’s home directory.")
    let browseBtn = context.browseWorkspace.map { browse in
      env.button(
        "Browse…", style: .secondary,
        help: draft.hostID.isEmpty ? "Pick a host before pinning a workspace." : nil,
        id: "automation-workspace-browse", enabled: !draft.hostID.isEmpty
      ) {
        env.presentSheet("Workspace", showsDone: false) { sheet in
          FolderBrowserView(
            initialPath: draft.workspace.isEmpty ? nil : draft.workspace, load: browse,
            choose: { path in
              draft.workspace = path
              sheet.dismiss()
            }, cancel: sheet.dismiss
          ).makeView(in: sheet)
        }
      }
    }
    return WorkspaceSelection(
      NativeStack.spread(field, [browseBtn]), field: field, draft: $draft, in: env)
  }
}

private final class WorkspaceSelection: NativeSlot {
  private let observer = NativeObservation()
  init(
    _ content: NativeView, field: ContentField, draft: NativeValue<AutomationDraftState>,
    in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    self.content = content
    var previous = [draft.value.hostID, draft.value.workspace]
    observer.bind(
      { [draft.value.hostID, draft.value.workspace] },
      update: { path in
        field.setEditable(context.isEnabled && (!path[0].isEmpty || !path[1].isEmpty))
        guard previous != path else { return }
        previous = path
        if draft.value.baseBranch != nil { draft.value.baseBranch = nil }
      })
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
