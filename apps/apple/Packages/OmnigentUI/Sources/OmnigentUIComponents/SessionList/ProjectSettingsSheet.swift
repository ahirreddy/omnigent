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
private struct ProjectRepositoryFields {
  let choices: [ProjectRunChoice]
  @NativeValue var draft: ProjectRepositoryDraft
  let actions: ProjectCreationActions
  let ctx: NativeViewContext
  func makeView(_ name: @escaping @MainActor () -> String) -> NativeView {
    if draft.targetID == nil { draft.targetID = choices.first?.id }
    let items = choices.map { ProjectSettingsChoice(id: $0.id, title: $0.title) }
    let sel = NativeValue({ draft.targetID }, { (draft.targetID, draft.targetChosen) = ($0, true) })
    let src = NativeValue<Int>({ draft.fromRepository ? 1 : 0 }, { draft.fromRepository = $0 == 1 })
    let rows: [NativeView?] = [
      ProjectChoicePicker("Run on", id: "project-run-on", items, sel, optional: false, in: ctx),
      ObservedContent({ choice?.isSandbox == false }, { sourcePicker($0, src) }),
      ObservedContent({ mode }, { modeView($0, name) }),
    ]
    return vCol(Space.medium, rows)
  }
  private func sourcePicker(_ visible: Bool, _ src: NativeValue<Int>) -> NativeView? {
    guard visible else { return nil }
    let seg = ContentSegments("Source", labels: ["Folder", "Repository"], selection: src, in: ctx)
    seg.content?.identify("project-source")
    return seg
  }
  private func modeView(_ current: Mode, _ name: @escaping @MainActor () -> String) -> NativeView? {
    switch current {
    case .none: nil
    case .folder: folderView(name)
    case .repository: repositoryView()
    }
  }
  private enum Mode: Equatable {
    case none, folder
    case repository(ProjectRunChoice?)
  }
  private var choice: ProjectRunChoice? { choices.first { $0.id == draft.targetID } }
  private var mode: Mode {
    draft.startsFromRepository(choices) ? .repository(choice) : (choice == nil ? .none : .folder)
  }
  private func folderView(_ name: @escaping @MainActor () -> String) -> NativeView {
    let row = hRow([ctx.bodyLabel("Folder")])
    row.append(ObservedContent({ folderShown(name()) }, { folderLabel($0) }), share: 1)
    let browse = ObservedContent(
      { draft.createsFolder },
      {
        ctx.browseButton("project-workspace-browse", enabled: !$0 && actions.browse != nil) {
          browseFolder(working: true)
        }
      })
    row.append(browse)
    let opt = SidebarOption(
      "Create a folder using the project name", value: $draft.createsFolder,
      id: "project-create-folder", in: ctx)
    return vCol([
      contentLabel("Working Directory", font: ctx.font(.headline)), opt, row,
      ctx.formDetail("Optional. Sessions in this project start here."),
    ])
  }
  private func folderLabel(_ path: String) -> NativeView {
    let label = ctx.bodyLabel(path, secondary: true, lines: 1)
    label.lineBreakMode = .byTruncatingMiddle
    label.explain(path)
    return label
  }
  private func folderShown(_ displayed: String) -> String {
    if draft.createsFolder {
      let name = displayed.trimmed
      return ProjectRepositoryDraft.join("~", name.isEmpty ? "Project name" : name)
    }
    return draft.workspace.isEmpty ? "Not selected" : draft.workspace
  }
  private func browseFolder(working: Bool) {
    guard let host = draft.targetID, let browse = actions.browse else { return }
    let initial = working ? (draft.workspace.isEmpty ? nil : draft.workspace) : draft.cloneParent
    _ = ctx.projectFolder(host: host, initialPath: initial, browse: browse) { path in
      guard host == draft.targetID else { return }
      if working {
        draft.workspace = path
      } else {
        (draft.cloneParent, draft.destinationEdited) = (path, false)
        draft.destination = cloneDestination(draft.url)
      }
    }
  }
  private func cloneDestination(_ url: String) -> String {
    guard let hit = actions.cloneDestination?(url), let name = hit.split(separator: "/").last
    else { return "" }
    return ProjectRepositoryDraft.join(draft.cloneParent, String(name))
  }
  private var location: NativeValue<String> {
    NativeValue(
      { draft.url },
      { url in
        guard draft.url != url else { return }
        draft.url = url
        if !draft.destinationEdited { draft.destination = cloneDestination(url) }
      })
  }
  private func repositoryView() -> NativeView {
    var views: [NativeView?] = [contentLabel("Repository", font: ctx.font(.headline))]
    if let picker = actions.repositoryPicker, let change = actions.repositoryPickerActions {
      let editor = RepositoryPickerSlot()
      let events = change {
        (location.value, draft.branch) = ($0.first?.url ?? "", $0.first?.branch ?? "")
      }
      editor.observe(in: ctx) {
        let repos =
          draft.url.isEmpty ? [] : [SandboxRepoChoice(url: draft.url, branch: draft.branch)]
        return SandboxRepositoriesEditor(state: picker(repos), actions: events)
      }
      views.append(editor)
    } else {
      views += [
        ctx.projectField(
          "Repository URL", "https://github.com/org/repo", "project-repository-url", location),
        ctx.projectField("Branch", "Default branch", "project-repository-branch", $draft.branch),
      ]
    }
    let sandbox = choice?.isSandbox == true
    if !sandbox {
      let dest = NativeValue(
        { draft.destination }, { (draft.destination, draft.destinationEdited) = ($0, true) })
      let field = ctx.projectField("Clone into", "~/repository", "project-clone-into", dest)
      let btn = ctx.browseButton("project-clone-browse", enabled: actions.browse != nil) {
        browseFolder(working: false)
      }
      views.append(NativeStack.spread(field, [btn]))
    }
    let note =
      sandbox
      ? "Saved with this project. The repository will be prepared when you start a session."
      : "Cloned onto \(choice?.title ?? "the host") before the project is saved."
    let prob = ObservedContent(
      { actions.problem?(draft.url, draft.branch) },
      { $0.map { ctx.failLabel($0, style: .callout, id: "project-repository-problem") } })
    views += [prob, ctx.formDetail(note)]
    return vCol(views)
  }
}
private final class RepositoryPickerSlot: NativeSlot {
  private let observation = NativeObservation()
  func observe(
    in ctx: NativeViewContext, model: @escaping @MainActor () -> SandboxRepositoriesEditor
  ) {
    observation.observe { [weak self] in
      guard let self else { return }
      let editor = model()
      if let content { editor.update(content, in: ctx) } else { content = editor.makeView(in: ctx) }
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
    let pane = ProjectSettingsPane()
    update(pane, in: context)
    return pane
  }
  /// Refreshes available choices, validation, and save status while retaining the editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ProjectSettingsPane)?.show(self, in: context)
  }
}
private final class ProjectSettingsPane: NativeSlot {
  private var (model, current): (ProjectSettingsSheet?, ProjectSettingsViewState?) = (nil, nil)
  private var ctx = NativeViewContext()
  private let form = vCol(Space.medium)
  private let (controls, saveError) = (NativeSlot(), NativeSlot())
  private let host = NativeObservation()
  private weak var browser: NativeSheet?
  override init(frame: CGRect) {
    super.init(frame: frame)
    let root = vCol(Space.medium, insets: ContentInsets(18))
    root.append(NativeScrollPane(content: form), share: 1)
    root.append(controls)
    content = root
    identify("project-settings-sheet")
  }
  func show(_ next: ProjectSettingsSheet, in env: NativeViewContext) {
    model = next
    var fields = next.state
    (fields.saveError, fields.isSaving) = (nil, false)
    if current != fields || ctx.isEnabled != env.isEnabled
      || ctx.dynamicTypeSize != env.dynamicTypeSize
    {
      (current, ctx) = (fields, env)
      configure(fields)
    }
    let cancel = SidebarDialog.button("Cancel", role: .cancel, in: env, action: next.actions.cancel)
    let save = SidebarDialog.button(
      "Save", role: .accept, id: "project-settings-save", in: env, action: next.actions.save)
    save.isEnabled = env.isEnabled && next.state.phase == .loaded && !next.state.isSaving
    controls.content = SidebarDialog.footer([cancel, save])
    saveError.display(next.state.saveError.map { errorView($0, in: env) })
    form.invalidateMeasurement()
  }
  private func configure(_ state: ProjectSettingsViewState) {
    let intro =
      "Defaults for new sessions in \(state.projectName). Each is a starting point you can change per session."
    var views: [NativeView?] = [
      contentLabel("Project Settings", font: ctx.font(.headline)),
      ctx.bodyLabel(intro, secondary: true),
    ]
    switch state.phase {
    case .loading: views.append(LoadingCaptionView(title: "Loading project settings…"))
    case .failed(let msg):
      let text =
        "Couldn’t load this project’s settings: \(msg). Saving is off so they aren’t overwritten."
      views.append(errorView(text, in: ctx).named("project-settings-load-error"))
    case .loaded: views += fieldViews(state)
    }
    views.append(saveError)
    form.set(views)
  }
  private func errorView(_ text: String, in env: NativeViewContext) -> NativeView {
    let color = env.tint(Theme.failure)
    let label = contentLabel(text, font: env.font(.body), color: color, selectable: true)
    return NativeStack.iconRow(
      contentIcon("exclamationmark.triangle.fill", color: color), label, spacing: 6)
  }
  private func fieldViews(_ state: ProjectSettingsViewState) -> [NativeView?] {
    let draft = NativeValue(
      { [weak self] in self?.model?.draft ?? ProjectSettingsDraft() },
      { [weak self] in self?.model?.draft = $0 })
    let dir = NativeSlot()
    func pick(
      _ title: String, _ id: String, _ choices: [ProjectSettingsChoice], _ sel: NativeValue<String?>
    ) -> NativeView { ProjectChoicePicker(title, id: id, choices, sel, in: ctx) }
    host.bind(
      { draft.value.hostID },
      update: { [weak self, weak dir] id in
        guard let self else { return }
        browser?.dismiss()
        browser = nil
        let empty = ContentPair(
          ctx.bodyLabel("Working directory"), ctx.bodyLabel("Pick a host first", secondary: true))
        dir?.content = state.hostTakesFolder ? workspace(draft) : (id == nil ? empty : nil)
      })
    let note =
      "Start each new session in a fresh worktree. Overrides Settings › Git. A blank base branch uses the current branch."
    let branch = ObservedContent(
      { draft.value.useWorktree },
      { [ctx] in
        $0
          ? ctx.projectField(
            "Base branch", "e.g. main", "project-settings-base-branch", draft.baseBranch) : nil
      })
    let worktree = SidebarOption(
      "Random worktree", value: draft.useWorktree, id: "project-settings-worktree", in: ctx)
    return [
      pick("Host", "project-settings-host", state.hosts, draft.hostID), dir,
      ctx.formDetail("Where new sessions run by default."), worktree, branch, ctx.formDetail(note),
      pick("Agent", "project-settings-agent", state.agents, draft.agentID),
      state.showsModel ? pick("Model", "project-settings-model", state.models, draft.model) : nil,
      state.showsEffort
        ? pick("Effort", "project-settings-effort", state.efforts, draft.effort) : nil,
    ]
  }
  private func workspace(_ draft: NativeValue<ProjectSettingsDraft>) -> NativeView {
    let field = ctx.projectField(
      "Working directory", "/path/to/repo", "project-settings-workspace", draft.workspace)
    let browse: NativeView? = model?.state.browsableHost.flatMap { host in
      model?.actions.browse == nil
        ? nil
        : ctx.browseButton("project-settings-workspace-browse") { [weak self] in
          guard let self, let load = model?.actions.browse else { return }
          browser = ctx.projectFolder(
            host: host.id, initialPath: draft.value.workspace, browse: load
          ) {
            if draft.value.hostID == host.id { draft.value.workspace = $0 }
          }
        }
    }
    return NativeStack.spread(field, [browse])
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
  @discardableResult func present(in ctx: NativeViewContext, presenter: ProjectFormPresenter? = nil)
    -> Bool
  {
    if let prompt {
      let creation = actions.repositoryProjects
      let repo = if case .create(nil) = prompt { creation.create != nil } else { false }
      let sheet = ProjectNameSheet(
        prompt, name: $name, actions: actions, choices: repo ? runChoices : [])
      let size = CGSize(width: repo ? 510 : 380, height: repo ? 580 : 230)
      let res = ctx.presentSheet(
        sheet.title, size: size, showsDone: false,
        onDismiss: { if self.prompt?.id == prompt.id { self.prompt = nil } },
        content: { sheet.makeView(in: $0) })
      if let res, repo {
        if let presenter { (presenter.form, presenter.presentation) = (sheet, res) }
        creation.loadChoices?()
      }
      return res != nil
    }
    let msg: (SessionProject) -> String = {
      "This deletes the project \($0.name) and archives all of its sessions. Their history is kept. You can find and restore them anytime from Settings."
    }
    return ctx.confirmItem(
      $confirmingDelete, { _ in "Delete project?" }, msg, "Delete Project", actions.deleteProject)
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
  private var (name, icon, repository, creating) = ("", "", ProjectRepositoryDraft(), false)
  private var failure: String?
  init(
    _ prompt: ProjectPrompt, name: NativeValue<String>, actions: SidebarActions,
    choices: [ProjectRunChoice]
  ) {
    (self.prompt, self.actions, self.choices) = (prompt, actions, choices)
    (editedName, self.name) = (name, name.value)
    icon = if case .rename(let project) = prompt { project.icon ?? "" } else { "" }
  }
  private var isRename: Bool { if case .rename = prompt { true } else { false } }
  var title: String { isRename ? "Rename Project" : "New Project" }
  private var trimmed: String { name.trimmed }
  private var valid: Bool { !trimmed.isEmpty && trimmed.count <= 120 && !creating }
  private var creation: ProjectCreationActions { actions.repositoryProjects }
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let root = vCol(Space.medium, insets: ContentInsets(Space.large), [])
    root.identify("project-name-sheet")
    let value = NativeValue({ [self] in name }, { [self] in (name, editedName.value) = ($0, $0) })
    let field = ContentField("Name", text: value, in: ctx)
    field.field.identify("project-name-field")
    field.onSubmit = { [self] in create(ctx.dismiss) }
    field.focusWhenShown()
    let repoSlot = ObservedContent(
      { [self] in choices },
      { [self] options in
        guard !options.isEmpty else { return nil }
        let draft = NativeValue({ [self] in repository }, { [self] in repository = $0 })
        return ProjectRepositoryFields(choices: options, draft: draft, actions: creation, ctx: ctx)
          .makeView { [self] in name }
      })
    let failSlot = ObservedContent(
      { [self] in failure },
      { $0.map { ctx.failLabel($0, style: .body, id: "project-create-failure", selectable: true) } }
    )
    let body = vCol(Space.medium, [field, iconEditor(in: ctx), repoSlot, failSlot])
    root.append(NativeScrollPane(content: body), share: 1)
    let loadSlot = ObservedContent(
      { [self] in creating }, { $0 ? LoadingCaptionView(title: "Creating project…") : nil })
    root.append(loadSlot)
    let footSlot = ObservedContent(
      { [self] in valid },
      { [self] ok in
        let cancel = SidebarDialog.button("Cancel", role: .cancel, in: ctx, action: ctx.dismiss)
        let label = isRename ? "Rename" : "Create"
        let confirm = SidebarDialog.button(
          label, role: .accept, id: "project-name-confirm", in: ctx
        ) { [self] in create(ctx.dismiss) }
        confirm.isEnabled = ok && ctx.isEnabled
        return SidebarDialog.footer([cancel, confirm])
      })
    root.append(footSlot)
    return root
  }
  private func iconEditor(in ctx: NativeViewContext) -> NativeView {
    let row = hRow()
    row.append(ctx.bodyLabel("Icon"), share: 1)
    let choice = NativeValue(
      { [self] in icon }, { [self] in icon = $0.last.map(String.init) ?? "" })
    let field = ContentField("None", text: choice, in: ctx)
    field.field.identify("project-icon-field")
    field.field.describeContent("Icon")
    row.append(field, fixed: 48)
    #if os(macOS)
      row.append(
        ContentAction("Choose…", in: ctx) { [weak field] in
          field?.focus()
          NSApp.orderFrontCharacterPalette(nil)
        })
    #endif
    let clear = ObservedContent(
      { [self] in icon.isEmpty },
      {
        $0
          ? nil
          : ContentAction("Remove icon", symbol: "xmark.circle.fill", iconOnly: true, in: ctx) {
            choice.value = ""
          }
      })
    row.append(clear)
    return row
  }
  private var repositoryProblem: String? {
    repository.url.trimmedSpaces.isEmpty
      ? "Add the repository this project starts from."
      : creation.problem?(repository.url, repository.branch)
  }
  private func create(_ dismiss: @escaping @MainActor () -> Void) {
    guard valid else { return }
    let (title, image) = (trimmed, icon.trimmed.first.map(String.init))
    let clones = repository.startsFromRepository(choices)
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
        case .failure(let err):
          (failure, creating) = (err.message, false)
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
private final class ProjectChoicePicker: NativeSlot {
  private let observation = NativeObservation()
  init(
    _ title: String, id: String, _ choices: [ProjectSettingsChoice],
    _ selection: NativeValue<String?>, optional: Bool = true, in ctx: NativeViewContext
  ) {
    super.init(frame: .zero)
    var opts = choices.map { (id: Optional($0.id), title: $0.title, enabled: !$0.isDisabled) }
    if optional { opts.insert((nil, "No default", true), at: 0) }
    let items = opts.enumerated().map {
      NativeMenuItem(title: $1.title, identifier: String($0), isEnabled: $1.enabled)
    }
    let picker = NativeChoicePicker(items: items, label: title, id: id) { chosen in
      if let idx = Int(chosen), opts.indices.contains(idx), opts[idx].enabled {
        selection.value = opts[idx].id
      }
    }
    picker.isEnabled = ctx.isEnabled && !opts.isEmpty
    observation.bind(
      { selection.value },
      update: { [weak picker] val in
        guard let picker, let idx = opts.firstIndex(where: { $0.id == val }) else { return }
        picker.selectedID = String(idx)
        picker.configureAccessibility(value: opts[idx].title)
      })
    content = ContentPair(ctx.bodyLabel(title), picker, minimumLeading: 66)
  }
}
extension NativeViewContext {
  fileprivate func failLabel(
    _ text: String, style: NativeFont.TextStyle, id: String, selectable: Bool = false
  ) -> NativeView {
    let color = tint(Theme.failure)
    return contentLabel(text, font: font(style), color: color, selectable: selectable).named(id)
  }
  fileprivate func browseButton(
    _ id: String, enabled: Bool = true, _ action: @escaping @MainActor () -> Void
  ) -> NativeView {
    let btn = ContentAction("Browse…", in: self, action: action)
    btn.isEnabled = isEnabled && enabled
    return btn.named(id)
  }
  fileprivate func projectField(
    _ label: String, _ prompt: String, _ id: String, _ value: NativeValue<String>
  ) -> NativeView {
    let field = ContentField(prompt, text: value, in: self)
    field.field.identify(id)
    field.field.describeContent(label)
    #if os(iOS)
      (field.field.autocorrectionType, field.field.autocapitalizationType) = (.no, .none)
      (field.field.smartQuotesType, field.field.smartDashesType) = (.no, .no)
    #endif
    return ContentPair(bodyLabel(label), field, minimumLeading: 110)
  }
  fileprivate func projectFolder(
    host: String, initialPath: String?,
    browse:
      @escaping @MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>,
    choose: @escaping @MainActor (String) -> Void
  ) -> NativeSheet? {
    presentSheet(
      "Choose a Folder", size: CGSize(width: 460, height: 520), showsDone: false,
      content: { sheet in
        FolderBrowserView(
          initialPath: initialPath, load: { await browse(host, $0) },
          choose: {
            choose($0)
            sheet.dismiss()
          }, cancel: sheet.dismiss
        ).makeView(in: sheet)
      })
  }
}
