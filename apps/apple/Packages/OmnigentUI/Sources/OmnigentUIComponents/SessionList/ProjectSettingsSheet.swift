import Observation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Where a new project's sessions can run: an online host or a new sandbox.
nonisolated public struct ProjectRunChoice: Hashable, Sendable, Identifiable {
  /// Host or sandbox identifier.
  public var id: String
  /// Display title.
  public var title: String
  /// Whether each session runs in a new sandbox from a repository.
  public var isSandbox: Bool
  /// Creates a run target choice.
  public init(id: String, title: String, isSandbox: Bool = false) {
    (self.id, self.title, self.isSandbox) = (id, title, isSandbox)
  }
}

/// Repository and working directory fields for creating a new project.
nonisolated public struct ProjectRepositoryDraft: Hashable, Sendable {
  /// Chosen ``ProjectRunChoice`` identifier.
  public var targetID: String?
  /// Whether a host project starts from a repository instead of a folder.
  public var fromRepository = false
  /// Repository URL.
  public var url = ""
  /// Optional branch name.
  public var branch = ""
  /// Clone destination path on a host.
  public var destination = ""
  /// Whether the user manually edited ``destination``.
  public var destinationEdited = false
  /// Parent directory selected for host cloning.
  public var cloneParent = "~"
  /// Whether the user explicitly chose a target host.
  public var targetChosen = false
  /// Folder project working directory on its host.
  public var workspace = ""
  /// Whether to create `~/<project name>` as the working directory.
  public var createsFolder = false
  /// Previously created folder reused across retries.
  public var createdFolder: CreatedFolder?

  /// A folder created on a host for a project.
  public struct CreatedFolder: Hashable, Sendable {
    /// Host identifier.
    public var hostID: String
    /// Project name the folder was created for.
    public var name: String
    /// Absolute folder path.
    public var path: String
    /// Creates a record of a created folder.
    public init(hostID: String, name: String, path: String) {
      (self.hostID, self.name, self.path) = (hostID, name, path)
    }
  }

  /// Creates an empty draft.
  public init() {}
  /// Whether the project starts from a repository (always on a sandbox, optional on a host).
  public func startsFromRepository(_ choices: [ProjectRunChoice]) -> Bool {
    fromRepository || choices.first { $0.id == targetID }?.isSandbox == true
  }
  /// Whether a folder project specifies its host.
  public var namesHost: Bool { targetChosen || createsFolder || !workspace.isEmpty }
  /// Joins `parent` with a child path component.
  public static func join(_ parent: String, _ name: String) -> String {
    let base = parent.hasSuffix("/") ? String(parent.dropLast()) : parent
    return base.isEmpty ? name : "\(base)/\(name)"
  }
}

/// Callbacks for creating repository- or folder-backed projects.
public struct ProjectCreationActions {
  /// Creates a repository project and returns an error message on failure.
  public var create: (@MainActor (String, String?, ProjectRepositoryDraft) async -> String?)?
  /// Validates a repository URL and branch, returning an error message if invalid.
  public var problem: (@MainActor (String, String) -> String?)?
  /// Suggests a host clone destination for a repository URL.
  public var cloneDestination: (@MainActor (String) -> String?)?
  /// Loads available hosts and sandboxes.
  public var loadChoices: (@MainActor () -> Void)?
  /// Creates a folder project and returns an error message on failure.
  public var createFolderProject:
    (@MainActor (String, String?, ProjectRepositoryDraft) async -> String?)?
  /// Creates `~/<name>` on a host and returns its path or an error.
  public var createFolder: (@MainActor (String, String) async -> Result<String, FolderBrowseError>)?
  /// Lists host folders for browsing.
  public var browse:
    (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Builds repository picker state for the current selection.
  public var repositoryPicker: (@MainActor ([SandboxRepoChoice]) -> SandboxRepositoriesState)?
  /// Builds repository picker actions wired to a selection callback.
  public var repositoryPickerActions:
    (@MainActor (@escaping @MainActor ([SandboxRepoChoice]) -> Void) -> SandboxRepositoriesActions)?
  /// Creates actions with all callbacks unset.
  public init() {}
}

struct ProjectRepositoryFields {
  let choices: [ProjectRunChoice]
  @NativeValue var draft: ProjectRepositoryDraft
  let actions: ProjectCreationActions
  let projectName: String

  func makeView(in context: NativeViewContext) -> NativeView {
    makeView(name: { projectName }, in: context)
  }

  func makeView(name: @escaping @MainActor () -> String, in context: NativeViewContext)
    -> NativeView
  {
    if draft.targetID == nil { draft.targetID = choices.first?.id }
    let form = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    form.append(
      ProjectChoicePicker(
        "Run on", id: "project-run-on",
        choices: choices.map { ProjectSettingsChoice(id: $0.id, title: $0.title) },
        selection: NativeValue(
          get: { draft.targetID },
          set: { (draft.targetID, draft.targetChosen) = ($0, true) }),
        optional: false, in: context))
    form.append(
      ObservedContent(reading: { choice?.isSandbox == false }) { visible in
        guard visible else { return nil }
        let source = ContentSegments(
          "Source", labels: ["Folder", "Repository"],
          selection: NativeValue<Int>(
            get: { draft.fromRepository ? 1 : 0 }, set: { draft.fromRepository = $0 == 1 }),
          in: context)
        source.content?.identify("project-source")
        return source
      })
    form.append(
      ObservedContent(reading: { mode }) { mode in
        switch mode {
        case .none: nil
        case .folder: workingDirectory(name: name, in: context)
        case .repository: repository(in: context)
        }
      })
    return form
  }

  private enum Mode: Equatable {
    case none, folder
    case repository(ProjectRunChoice?)
  }
  private var choice: ProjectRunChoice? { choices.first { $0.id == draft.targetID } }
  private var mode: Mode {
    draft.startsFromRepository(choices) ? .repository(choice) : (choice == nil ? .none : .folder)
  }

  private func workingDirectory(
    name: @escaping @MainActor () -> String, in context: NativeViewContext
  ) -> NativeView {
    let directory = NativeStack(.vertical, spacing: Theme.Spacing.small)
    directory.append(contentLabel("Working Directory", font: context.font(.headline)))
    directory.append(
      SidebarOption(
        "Create a folder using the project name", value: $draft.createsFolder,
        id: "project-create-folder", in: context))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(contentLabel("Folder", font: context.font(.body)))
    row.append(
      ObservedContent(reading: { folderShown(name()) }) { path in
        let label = contentLabel(path, font: context.font(.body), color: .secondaryText, lines: 1)
        label.lineBreakMode = .byTruncatingMiddle
        label.explain(path)
        return label
      }, share: 1)
    row.append(
      ObservedContent(reading: { draft.createsFolder }) { creates in
        let browse = ContentAction("Browse…", in: context) {
          browseFolder(working: true, in: context)
        }
        browse.isEnabled = !creates && actions.browse != nil && context.isEnabled
        return browse.named("project-workspace-browse")
      })
    directory.append(row)
    directory.append(
      contentLabel(
        "Optional. Sessions in this project start here.", font: context.font(.caption1),
        color: .secondaryText))
    return directory
  }

  private func folderShown(_ displayed: String) -> String {
    if draft.createsFolder {
      let name = displayed.trimmingCharacters(in: .whitespacesAndNewlines)
      return ProjectRepositoryDraft.join("~", name.isEmpty ? "Project name" : name)
    }
    return draft.workspace.isEmpty ? "Not selected" : draft.workspace
  }

  private func browseFolder(working: Bool, in context: NativeViewContext) {
    guard let host = draft.targetID, let browse = actions.browse else { return }
    let workspace = draft.workspace.isEmpty ? nil : draft.workspace
    _ = context.projectFolder(
      host: host, initialPath: working ? workspace : draft.cloneParent, browse: browse
    ) { path in
      guard host == draft.targetID else { return }
      if working {
        draft.workspace = path
      } else {
        (draft.cloneParent, draft.destinationEdited, draft.destination) = (
          path, false, cloneDestination(draft.url)
        )
      }
    }
  }

  private func cloneDestination(_ url: String) -> String {
    guard let suggested = actions.cloneDestination?(url),
      let name = suggested.split(separator: "/").last
    else { return "" }
    return ProjectRepositoryDraft.join(draft.cloneParent, String(name))
  }

  private var location: NativeValue<String> {
    NativeValue(
      get: { draft.url },
      set: { url in
        guard draft.url != url else { return }
        draft.url = url
        if !draft.destinationEdited { draft.destination = cloneDestination(url) }
      })
  }

  private func repository(in context: NativeViewContext) -> NativeView {
    let section = NativeStack(.vertical, spacing: Theme.Spacing.small)
    section.append(contentLabel("Repository", font: context.font(.headline)))
    if let picker = actions.repositoryPicker, let change = actions.repositoryPickerActions {
      let editor = RepositoryPickerSlot(frame: .zero)
      let events = change { repositories in
        (location.value, draft.branch) = (
          repositories.first?.url ?? "", repositories.first?.branch ?? ""
        )
      }
      editor.observe(in: context) {
        let chosen =
          draft.url.isEmpty ? [] : [SandboxRepoChoice(url: draft.url, branch: draft.branch)]
        return SandboxRepositoriesEditor(state: picker(chosen), actions: events)
      }
      section.append(editor)
    } else {
      section.append(
        context.projectField(
          "Repository URL", prompt: "https://github.com/org/repo", id: "project-repository-url",
          value: location))
      section.append(
        context.projectField(
          "Branch", prompt: "Default branch", id: "project-repository-branch", value: $draft.branch)
      )
    }
    let sandbox = choice?.isSandbox == true
    if !sandbox {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      row.append(
        context.projectField(
          "Clone into", prompt: "~/repository", id: "project-clone-into",
          value: NativeValue(
            get: { draft.destination },
            set: { (draft.destination, draft.destinationEdited) = ($0, true) })), share: 1)
      let browse = ContentAction("Browse…", in: context) {
        browseFolder(working: false, in: context)
      }
      browse.isEnabled = context.isEnabled && actions.browse != nil
      row.append(browse.named("project-clone-browse"))
      section.append(row)
    }
    section.append(
      ObservedContent(reading: { actions.problem?(draft.url, draft.branch) }) { message in
        message.map {
          contentLabel($0, font: context.font(.callout), color: Theme.failure.resolve(in: context))
            .named("project-repository-problem")
        }
      })
    let note =
      sandbox
      ? "Saved with this project. The repository will be prepared when you start a session."
      : "Cloned onto \(choice?.title ?? "the host") before the project is saved."
    section.append(contentLabel(note, font: context.font(.caption1), color: .secondaryText))
    return section
  }
}

private final class RepositoryPickerSlot: NativeSlot {
  private let observation = NativeObservation()
  func observe(
    in context: NativeViewContext, model: @escaping @MainActor () -> SandboxRepositoriesEditor
  ) {
    observation.observe { [weak self] in
      guard let self else { return }
      let editor = model()
      if let content { editor.update(content, in: context) } else {
        content = editor.makeView(in: context)
      }
    }
  }
}

/// New-session defaults for a project: host, working directory, worktree, and agent.
public struct ProjectSettingsSheet {
  fileprivate let state: ProjectSettingsViewState
  @NativeValue fileprivate var draft: ProjectSettingsDraft
  fileprivate let actions: ProjectSettingsActions

  /// Creates the project settings sheet.
  public init(
    state: ProjectSettingsViewState, draft: NativeValue<ProjectSettingsDraft>,
    actions: ProjectSettingsActions
  ) {
    (self.state, self.actions) = (state, actions)
    _draft = draft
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
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  func show(_ next: ProjectSettingsSheet, in context: NativeViewContext) {
    model = next
    let state = next.state
    var fields = state
    (fields.saveError, fields.isSaving) = (nil, false)
    if current != fields || self.context.isEnabled != context.isEnabled
      || self.context.dynamicTypeSize != context.dynamicTypeSize
    {
      (current, self.context) = (fields, context)
      configure(fields, in: context)
    }
    let cancel = SidebarDialog.button(
      "Cancel", role: .cancel, in: context, action: next.actions.cancel)
    let save = SidebarDialog.button(
      "Save", role: .accept, id: "project-settings-save", in: context, action: next.actions.save)
    save.isEnabled = context.isEnabled && state.phase == .loaded && !state.isSaving
    (controls.content, saveError.content, saveError.isHidden) = (
      SidebarDialog.footer([cancel, save]), state.saveError.map { error($0, in: context) },
      state.saveError == nil
    )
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
    case .loading: form.append(LoadingCaptionView(title: "Loading project settings…"))
    case .failed(let message):
      form.append(
        error(
          "Couldn’t load this project’s settings: \(message). Saving is off so they aren’t overwritten.",
          in: context
        ).named("project-settings-load-error"))
    case .loaded: configureFields(state, in: context)
    }
    form.append(saveError)
  }

  private func error(_ text: String, in context: NativeViewContext) -> NativeView {
    let (warning, color) = (
      NativeStack(.horizontal, spacing: 6, alignment: .start), Theme.failure.resolve(in: context)
    )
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
        "Host", id: "project-settings-host", choices: state.hosts, selection: draft.hostID,
        in: context))
    form.append(directory)
    host.bind { draft.value.hostID } update: { [weak self, weak directory] identifier in
      guard let self else { return }
      browser?.dismiss()
      browser = nil
      directory?.content =
        state.hostTakesFolder
        ? workspace(draft, in: context)
        : (identifier == nil
          ? ContentPair(
            contentLabel("Working directory", font: context.font(.body)),
            contentLabel("Pick a host first", font: context.font(.body), color: .secondaryText))
          : nil)
    }
    form.append(
      contentLabel(
        "Where new sessions run by default.", font: context.font(.caption1), color: .secondaryText))
    form.append(
      SidebarOption(
        "Random worktree", value: draft.useWorktree, id: "project-settings-worktree", in: context))
    form.append(
      ObservedContent(reading: { draft.value.useWorktree }) {
        $0
          ? context.projectField(
            "Base branch", prompt: "e.g. main", id: "project-settings-base-branch",
            value: draft.baseBranch) : nil
      })
    form.append(
      contentLabel(
        "Start each new session in a fresh worktree. Overrides Settings › Git. A blank base branch uses the current branch.",
        font: context.font(.caption1), color: .secondaryText))
    form.append(
      ProjectChoicePicker(
        "Agent", id: "project-settings-agent", choices: state.agents, selection: draft.agentID,
        in: context))
    if state.showsModel {
      form.append(
        ProjectChoicePicker(
          "Model", id: "project-settings-model", choices: state.models, selection: draft.model,
          in: context))
    }
    if state.showsEffort {
      form.append(
        ProjectChoicePicker(
          "Effort", id: "project-settings-effort", choices: state.efforts, selection: draft.effort,
          in: context))
    }
  }

  private func workspace(_ draft: NativeValue<ProjectSettingsDraft>, in context: NativeViewContext)
    -> NativeView
  {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(
      context.projectField(
        "Working directory", prompt: "/path/to/repo", id: "project-settings-workspace",
        value: draft.workspace), share: 1)
    if let host = model?.state.browsableHost, model?.actions.browse != nil {
      let browse = ContentAction("Browse…", in: context) { [weak self] in
        guard let self, let load = model?.actions.browse else { return }
        browser = context.projectFolder(
          host: host.id, initialPath: draft.value.workspace, browse: load
        ) { path in if draft.value.hostID == host.id { draft.value.workspace = path } }
      }
      row.append(browse.named("project-settings-workspace-browse"))
    }
    return row
  }
}

enum ProjectPrompt: Identifiable {
  case create(moving: SessionSummary?)
  case rename(SessionProject)
  var id: String {
    switch self {
    case .create(let session): "create-\(session?.id ?? "")"
    case .rename(let project): "rename-\(project.id)"
    }
  }
}

struct ProjectDialogs {
  @NativeValue var prompt: ProjectPrompt?
  @NativeValue var name: String
  @NativeValue var confirmingDelete: SessionProject?
  let actions: SidebarActions
  var runChoices: [ProjectRunChoice] = []

  @discardableResult func present(
    in context: NativeViewContext, presenter: ProjectFormPresenter? = nil
  ) -> Bool {
    if let prompt {
      let creation = actions.repositoryProjects
      let offersRepo = if case .create(nil) = prompt { creation.create != nil } else { false }
      let sheet = ProjectNameSheet(
        prompt, name: $name, actions: actions, choices: offersRepo ? runChoices : [])
      let size = CGSize(width: offersRepo ? 510 : 380, height: offersRepo ? 580 : 230)
      let result = context.presentSheet(
        sheet.title, size: size, showsDone: false,
        onDismiss: { if self.prompt?.id == prompt.id { self.prompt = nil } },
        content: { sheet.makeView(in: $0) })
      if let result, offersRepo {
        if let presenter { (presenter.form, presenter.presentation) = (sheet, result) }
        creation.loadChoices?()
      }
      return result != nil
    }
    guard let project = confirmingDelete else { return false }
    return context.confirm(
      "Delete project?",
      message:
        "This deletes the project \(project.name) and archives all of its sessions. Their history is kept. You can find and restore them anytime from Settings.",
      accept: "Delete Project", destructive: true, onCancel: { confirmingDelete = nil },
      action: {
        confirmingDelete = nil
        actions.deleteProject?(project)
      })
  }
}

final class ProjectFormPresenter {
  fileprivate weak var form: ProjectNameSheet?
  fileprivate weak var presentation: NativeSheet?
  func update(_ choices: [ProjectRunChoice]) {
    if presentation != nil, form?.choices != choices { form?.choices = choices }
  }
}

@Observable private final class ProjectNameSheet {
  let prompt: ProjectPrompt
  let actions: SidebarActions
  var choices: [ProjectRunChoice]
  private let editedName: NativeValue<String>
  private var name: String
  private var icon: String
  private var repository = ProjectRepositoryDraft()
  private var creating = false
  private var failure: String?

  init(
    _ prompt: ProjectPrompt, name: NativeValue<String>, actions: SidebarActions,
    choices: [ProjectRunChoice]
  ) {
    (self.prompt, self.actions, self.choices, editedName, self.name) = (
      prompt, actions, choices, name, name.value)
    icon = if case .rename(let project) = prompt { project.icon ?? "" } else { "" }
  }

  private var isRename: Bool { if case .rename = prompt { true } else { false } }
  var title: String { isRename ? "Rename Project" : "New Project" }
  private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool { !trimmed.isEmpty && trimmed.count <= 120 && !creating }
  private var creation: ProjectCreationActions { actions.repositoryProjects }

  func makeView(in context: NativeViewContext) -> NativeView {
    let root = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: ContentInsets(Theme.Spacing.large))
    root.identify("project-name-sheet")
    let form = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    let value = NativeValue(
      get: { [self] in name }, set: { [self] in (name, editedName.value) = ($0, $0) })
    let field = ContentField("Name", text: value, in: context)
    field.field.identify("project-name-field")
    field.onSubmit = { [self] in create(context.dismiss) }
    field.attachmentDidChange = { [weak field] attached in
      if attached { Task { @MainActor [weak field] in field?.focus() } }
    }
    form.append(field)
    form.append(iconEditor(in: context))
    form.append(
      ObservedContent(reading: { [self] in choices }) { [self] options in
        guard !options.isEmpty else { return nil }
        let draft = NativeValue(get: { [self] in repository }, set: { [self] in repository = $0 })
        return ProjectRepositoryFields(
          choices: options, draft: draft, actions: creation, projectName: name
        ).makeView(name: { [self] in name }, in: context)
      })
    form.append(
      ObservedContent(reading: { [self] in failure }) { message in
        message.map {
          contentLabel(
            $0, font: context.font(.body), color: Theme.failure.resolve(in: context),
            selectable: true
          ).named("project-create-failure")
        }
      })
    root.append(NativeScrollPane(content: form), share: 1)
    root.append(
      ObservedContent(reading: { [self] in creating }) {
        $0 ? LoadingCaptionView(title: "Creating project…") : nil
      })
    root.append(
      ObservedContent(reading: { [self] in valid }) { [self] valid in
        let cancel = SidebarDialog.button(
          "Cancel", role: .cancel, in: context, action: context.dismiss)
        let confirm = SidebarDialog.button(
          isRename ? "Rename" : "Create", role: .accept, id: "project-name-confirm", in: context
        ) { [self] in create(context.dismiss) }
        confirm.isEnabled = valid && context.isEnabled
        return SidebarDialog.footer([cancel, confirm])
      })
    return root
  }

  private func iconEditor(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(contentLabel("Icon", font: context.font(.body)), share: 1)
    let choice = NativeValue(
      get: { [self] in icon }, set: { [self] in icon = $0.last.map(String.init) ?? "" })
    let field = ContentField("None", text: choice, in: context)
    field.field.identify("project-icon-field")
    field.field.describeContent("Icon")
    row.append(field, fixed: 48)
    #if os(macOS)
      row.append(
        ContentAction("Choose…", in: context) { [weak field] in
          field?.focus()
          NSApp.orderFrontCharacterPalette(nil)
        })
    #endif
    row.append(
      ObservedContent(reading: { [self] in icon.isEmpty }) { empty in
        empty
          ? nil
          : ContentAction("Remove icon", symbol: "xmark.circle.fill", iconOnly: true, in: context) {
            choice.value = ""
          }
      })
    return row
  }

  private var repositoryProblem: String? {
    repository.url.trimmingCharacters(in: .whitespaces).isEmpty
      ? "Add the repository this project starts from."
      : creation.problem?(repository.url, repository.branch)
  }

  private func create(_ dismiss: @escaping @MainActor () -> Void) {
    guard valid else { return }
    let (title, image, clones) = (
      trimmed, icon.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init),
      repository.startsFromRepository(choices)
    )
    let action = clones ? creation.create : creation.createFolderProject
    if choices.isEmpty || (!clones && !repository.namesHost) || action == nil {
      switch prompt {
      case .create(let session): actions.createProject?(title, image, session)
      case .rename(let project): actions.renameProject?(project, title, image)
      }
      dismiss()
      return
    }
    guard let action else { return }
    if clones, let problem = repositoryProblem {
      failure = problem
      return
    }
    (failure, creating) = (nil, true)
    Task { [repository] in
      var input = repository
      if !clones, input.createsFolder {
        switch await folder(for: input, name: title) {
        case .success(let path): input.workspace = path
        case .failure(let error):
          (failure, creating) = (error.message, false)
          return
        }
      }
      (failure, creating) = (await action(title, image, input), false)
      if failure == nil { dismiss() }
    }
  }

  private func folder(for draft: ProjectRepositoryDraft, name: String) async -> Result<
    String, FolderBrowseError
  > {
    guard let host = draft.targetID, let create = creation.createFolder else {
      return .failure(.init(message: "Connect a host before creating a working directory."))
    }
    if let made = draft.createdFolder, made.hostID == host, made.name == name {
      return .success(made.path)
    }
    let result = await create(host, name)
    if case .success(let path) = result {
      repository.createdFolder = .init(hostID: host, name: name, path: path)
    }
    return result
  }
}

final class ProjectChoicePicker: NativeSlot {
  private let observation = NativeObservation()

  init(
    _ title: String, id: String, choices: [ProjectSettingsChoice], selection: NativeValue<String?>,
    optional: Bool = true, in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    var options = choices.map { (id: Optional($0.id), title: $0.title, enabled: !$0.isDisabled) }
    if optional { options.insert((nil, "No default", true), at: 0) }
    let items = options.enumerated().map {
      NativeMenuItem(title: $1.title, identifier: String($0), isEnabled: $1.enabled)
    }
    let picker = NativeChoicePicker(items: items, label: title, id: id) { chosen in
      if let index = Int(chosen), options.indices.contains(index), options[index].enabled {
        selection.value = options[index].id
      }
    }
    picker.isEnabled = context.isEnabled && !options.isEmpty
    observation.bind { selection.value } update: { [weak picker] value in
      guard let picker, let index = options.firstIndex(where: { $0.id == value }) else { return }
      picker.selectedID = String(index)
      picker.configureAccessibility(value: options[index].title)
    }
    content = ContentPair(
      contentLabel(title, font: context.font(.body)), picker, minimumLeading: 66)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

extension NativeViewContext {
  func projectField(_ label: String, prompt: String? = nil, id: String, value: NativeValue<String>)
    -> NativeView
  {
    let field = ContentField(prompt ?? label, text: value, in: self)
    field.field.identify(id)
    field.field.describeContent(label)
    #if os(iOS)
      (
        field.field.autocorrectionType, field.field.autocapitalizationType,
        field.field.smartQuotesType, field.field.smartDashesType
      ) = (.no, .none, .no, .no)
    #endif
    return prompt == nil
      ? field : ContentPair(contentLabel(label, font: font(.body)), field, minimumLeading: 110)
  }

  func projectFolder(
    host: String, initialPath: String?,
    browse:
      @escaping @MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>,
    choose: @escaping @MainActor (String) -> Void
  ) -> NativeSheet? {
    presentSheet("Choose a Folder", size: CGSize(width: 460, height: 520), showsDone: false) {
      sheet in
      FolderBrowserView(
        initialPath: initialPath, load: { await browse(host, $0) },
        choose: {
          choose($0)
          sheet.dismiss()
        }, cancel: sheet.dismiss
      ).makeView(in: sheet)
    }
  }
}
