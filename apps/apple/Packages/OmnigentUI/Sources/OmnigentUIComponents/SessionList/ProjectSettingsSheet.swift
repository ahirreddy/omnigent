public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A project's new-session defaults, as the web's Project settings dialog: host, working
/// directory, random worktree and base branch, agent, and the agent's model and effort. Each
/// is a starting point the new-session form fills in; "No default" stores nothing.
public struct ProjectSettingsSheet {
  fileprivate let state: ProjectSettingsViewState
  @NativeValue fileprivate var draft: ProjectSettingsDraft
  fileprivate let actions: ProjectSettingsActions

  /// Creates the sheet.
  /// - Parameters:
  ///   - state: Choices and load state.
  ///   - draft: The fields.
  ///   - actions: Save and Cancel.
  public init(
    state: ProjectSettingsViewState, draft: NativeValue<ProjectSettingsDraft>,
    actions: ProjectSettingsActions
  ) {
    self.state = state
    _draft = draft
    self.actions = actions
  }

  /// Builds the native settings form in the presenting window.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let pane = ProjectSettingsPane(frame: .zero)
    update(pane, in: context)
    return pane
  }

  /// Refreshes available choices, validation, and save status while retaining the editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ProjectSettingsPane)?.show(self, in: context)
  }
}

private final class ProjectSettingsPane: NativeSlot {
  private var model: ProjectSettingsSheet?
  private var context = NativeViewContext()
  private let root = NativeStack(
    .vertical, spacing: Theme.Spacing.medium, insets: ContentInsets(18))
  private let form = NativeStack(.vertical, spacing: Theme.Spacing.medium)
  private let controls = NativeSlot(frame: .zero)
  private let saveError = NativeSlot(frame: .zero)
  private weak var browser: NativeSheet?
  private let host = NativeObservation()
  private var current: ProjectSettingsViewState?

  override init(frame: CGRect) {
    super.init(frame: frame)
    root.append(NativeScrollPane(content: form), share: 1)
    root.append(controls)
    content = root
    identify("project-settings-sheet")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ next: ProjectSettingsSheet, in context: NativeViewContext) {
    model = next
    let state = next.state
    var fields = state
    fields.saveError = nil
    fields.isSaving = false
    if current != fields || self.context.isEnabled != context.isEnabled
      || self.context.dynamicTypeSize != context.dynamicTypeSize
    {
      current = fields
      self.context = context
      configure(fields, in: context)
    }
    let cancel = SidebarDialog.button(
      "Cancel", role: .cancel, in: context, action: next.actions.cancel)
    let save = SidebarDialog.button(
      "Save", role: .accept, id: "project-settings-save",
      in: context, action: next.actions.save)
    save.isEnabled = context.isEnabled && state.phase == .loaded && !state.isSaving
    controls.content = SidebarDialog.footer([cancel, save])
    saveError.content = state.saveError.map { error($0, in: context) }
    saveError.isHidden = state.saveError == nil
    form.invalidateMeasurement()
  }

  private func configure(_ state: ProjectSettingsViewState, in context: NativeViewContext) {
    form.reset()
    form.append(contentLabel("Project Settings", font: context.font(.headline)))
    form.append(
      contentLabel(
        "Defaults for new sessions in \(state.projectName). Each is a starting point you can change per session.",
        font: context.font(.body), color: .secondaryText))
    switch state.phase {
    case .loading:
      form.append(LoadingCaptionView(title: "Loading project settings…"))
    case .failed(let message):
      let warning = error(
        "Couldn’t load this project’s settings: \(message). Saving is off so they aren’t overwritten.",
        in: context)
      warning.identify("project-settings-load-error")
      form.append(warning)
    case .loaded:
      configureFields(state, in: context)
    }
    form.append(saveError)
  }

  private func error(_ text: String, in context: NativeViewContext) -> NativeView {
    let warning = NativeStack(.horizontal, spacing: 6, alignment: .start)
    let color = Theme.failure.resolve(in: context)
    warning.append(contentIcon("exclamationmark.triangle.fill", color: color))
    warning.append(
      contentLabel(text, font: context.font(.body), color: color, selectable: true), share: 1)
    return warning
  }

  private func configureFields(_ state: ProjectSettingsViewState, in context: NativeViewContext) {
    let draft = NativeValue(
      get: { [weak self] in self?.model?.draft ?? ProjectSettingsDraft() },
      set: { [weak self] in self?.model?.draft = $0 })
    let directory = NativeSlot(frame: .zero)
    form.append(
      ProjectChoicePicker(
        "Host", id: "project-settings-host",
        choices: state.hosts, selection: draft.hostID, in: context))
    form.append(directory)
    host.bind {
      draft.value.hostID
    } update: { [weak self, weak directory] identifier in
      guard let self else { return }
      self.browser?.dismiss()
      self.browser = nil
      if state.hostTakesFolder {
        directory?.content = self.workspace(draft, in: context)
      } else if identifier == nil {
        directory?.content = ContentPair(
          contentLabel("Working directory", font: context.font(.body)),
          contentLabel("Pick a host first", font: context.font(.body), color: .secondaryText))
      } else {
        directory?.content = nil
      }
    }
    form.append(
      contentLabel(
        "Where new sessions run by default.", font: context.font(.caption1),
        color: .secondaryText))
    form.append(
      SidebarOption(
        "Random worktree", value: draft.useWorktree,
        id: "project-settings-worktree", in: context))
    form.append(
      ObservedContent(
        reading: { draft.value.useWorktree },
        render: { show in
          show
            ? context.projectField(
              "Base branch", prompt: "e.g. main",
              id: "project-settings-base-branch", value: draft.baseBranch) : nil
        }))
    form.append(
      contentLabel(
        "Start each new session in a fresh worktree. Overrides Settings › Git. A blank base branch uses the current branch.",
        font: context.font(.caption1), color: .secondaryText))
    agentFields(state, draft: draft, in: context)
  }

  private func agentFields(
    _ state: ProjectSettingsViewState, draft: NativeValue<ProjectSettingsDraft>,
    in context: NativeViewContext
  ) {
    form.append(
      ProjectChoicePicker(
        "Agent", id: "project-settings-agent",
        choices: state.agents, selection: draft.agentID, in: context))
    if state.showsModel {
      form.append(
        ProjectChoicePicker(
          "Model", id: "project-settings-model",
          choices: state.models, selection: draft.model, in: context))
    }
    if state.showsEffort {
      form.append(
        ProjectChoicePicker(
          "Effort", id: "project-settings-effort",
          choices: state.efforts, selection: draft.effort, in: context))
    }
  }

  private func workspace(_ draft: NativeValue<ProjectSettingsDraft>, in context: NativeViewContext)
    -> NativeView
  {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(
      context.projectField(
        "Working directory", prompt: "/path/to/repo",
        id: "project-settings-workspace", value: draft.workspace), share: 1)
    if let host = model?.state.browsableHost, model?.actions.browse != nil {
      let browse = ContentAction("Browse…", in: context) { [weak self] in
        guard let self, let load = self.model?.actions.browse else { return }
        self.browser = context.projectFolder(
          host: host.id,
          initialPath: draft.value.workspace, browse: load
        ) { path in
          if draft.value.hostID == host.id { draft.value.workspace = path }
        }
      }
      browse.identify("project-settings-workspace-browse")
      row.append(browse)
    }
    return row
  }
}
