import Foundation
import OmnigentPlatform

@testable import OmnigentUIComponents

/// The Tasks tab's stopping run and a step's Markdown description, and an automation that can't
/// be shared and a new one that can't be created yet.
extension LookFixtures {
  static func tasksStopping(in values: NativeViewContext) -> NativeView {
    let started = now.addingTimeInterval(-300)
    let list = TaskListState(
      planName: "Ship the JSON flag", updatedAt: started, summary: "1 of 3 finished",
      counts: [TaskCountLine(state: .running, text: "1 running")], isStopping: true,
      fromPlan: true,
      rows: [
        TaskRowState(
          id: "build", number: 1, name: "Build", state: .done, stateLabel: "Done",
          detail: .text("Compiled"), endedAt: started),
        TaskRowState(
          id: "test", number: 2, name: "Run the tests", state: .running, stateLabel: "Running",
          detail: .text("Running the suite"), runningSince: started),
        TaskRowState(
          id: "ship", number: 3, name: "Ship it", state: .waiting, stateLabel: "Not started",
          detail: .text("Inputs: the green build. Open the change for review"),
          dependsOn: ["Run the tests"]),
      ])
    return TasksPanel(
      content: TasksPanelContent(
        state: .loaded(list), taskToShow: nil, perform: { _, _ in }, stop: {},
        continuePlan: {}, showInChat: { _ in }, retry: {}, shown: {})
    ).makeView(in: values)
  }

  static let stepGoal = """
    **Inputs:** the pull request named in the run's request, and its CI checks.

    **What it does:**
    - Reads the logs of each failing check, including the ones that time out after a long wait
    - Fixes the cause and pushes

    **Outputs:** the pull request with passing checks.

    **Details:** list the checks with `gh pr checks <number> --json name,state`.
    """

  static func taskHistory(in values: NativeViewContext) -> NativeView {
    let started = now.addingTimeInterval(-600)
    let row = TaskRowState(
      id: "fix", number: 2, name: "Fix the failing checks", state: .running,
      stateLabel: "Running", detail: .started(since: started, text: "Reading the logs"),
      runningSince: started, dependsOn: ["Build"], goal: stepGoal,
      history: [
        TaskHistoryLine(
          id: "s1", label: "Started", state: .running, text: "Reading the logs", date: started,
          restarted: false)
      ])
    let rows = InspectorTaskRows([row], expanded: [row.id], showsWorkflows: false)
    return HistoryFixture(
      row: row, formatted: rows.ids.contains(.formattedHistory(row.id)), in: values)
  }

  static func legacyShareDetail(in values: NativeViewContext) -> NativeView {
    var state = AutomationUXFixtures.detail
    state.shareDisabledReason = "This is a legacy automation. Recreate it to share it."
    return AutomationDetailView(state: state, actions: AutomationUXFixtures.detailActions).makeView(
      in: values)
  }

  static func newAutomation(in values: NativeViewContext) -> NativeView {
    return AutomationEditorSheet(
      draft: .constant(AutomationUXFixtures.scheduleDraft),
      context: AutomationUXFixtures.editorContext(), save: {}, cancel: {}
    ).makeView(in: values)
  }
}

extension LookFixtures {
  // MARK: New project

  private static let projectChoices = [
    ProjectRunChoice(id: "mac", title: "Studio Mac"),
    ProjectRunChoice(id: "__sandbox__:modal", title: "Modal Sandbox", isSandbox: true),
  ]

  /// New project's Folder source with a working directory picked on the host.
  static func newProjectFolder(in values: NativeViewContext) -> NativeView {
    var draft = ProjectRepositoryDraft()
    draft.targetID = "mac"
    draft.workspace = "/Users/dev/code/garden"
    return newProject(draft, in: values)
  }

  /// New project's Repository source, cloned into a folder Browse picked.
  static func newProjectRepository(in values: NativeViewContext) -> NativeView {
    var draft = ProjectRepositoryDraft()
    draft.targetID = "mac"
    draft.fromRepository = true
    draft.url = "https://github.com/example/garden"
    draft.cloneParent = "~/code"
    draft.destination = "~/code/garden"
    return newProject(draft, in: values)
  }

  private static func newProject(_ draft: ProjectRepositoryDraft, in values: NativeViewContext)
    -> NativeView
  {
    var actions = ProjectCreationActions()
    actions.browse = { _, _ in .success(FolderListing(path: "/", parent: nil, folders: [])) }
    actions.cloneDestination = { _ in "~/garden" }
    let name = ContentField("Name", text: .local("Garden"), in: values)
    let repository = ProjectRepositoryFields(
      choices: projectChoices, draft: .local(draft), actions: actions, projectName: "Garden")
    return settings(
      NativeStack(spacing: Theme.Spacing.medium, views: [name, repository.makeView(in: values)]))
  }
}

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

private final class HistoryFixture: NativeLayoutView {
  private let history = TaskHistoryCard(frame: .zero)

  init(row: TaskRowState, formatted: Bool, in context: NativeViewContext) {
    super.init(frame: .zero)
    addSubview(history)
    history.updateFormattedGoal(formatted ? row : nil, environment: context)
    history.show(row, environment: context)
    history.heightChanged = { [weak self] _ in self?.invalidateMeasurement() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 480
    return CGSize(width: width, height: history.place(width: width))
  }

  override func arrange(in rect: CGRect) {
    _ = history.place(width: rect.width)
    history.place(in: rect)
  }
}
