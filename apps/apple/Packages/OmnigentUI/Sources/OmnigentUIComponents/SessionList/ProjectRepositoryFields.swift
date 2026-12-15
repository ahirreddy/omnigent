import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Where a new project's sessions can run: one of the caller's online hosts, or a new sandbox.
nonisolated public struct ProjectRunChoice: Hashable, Sendable, Identifiable {
  /// The host id, or the sandbox's own id from the adapter.
  public var id: String
  /// The name it shows: the host's, or "Modal Sandbox".
  public var title: String
  /// A new sandbox for each session, which always starts from a repository.
  public var isSandbox: Bool

  /// Creates a choice.
  public init(id: String, title: String, isSandbox: Bool = false) {
    self.id = id
    self.title = title
    self.isSandbox = isSandbox
  }
}

/// What New project's repository fields hold, as the web's dialog.
nonisolated public struct ProjectRepositoryDraft: Hashable, Sendable {
  /// The chosen ``ProjectRunChoice``.
  public var targetID: String?
  /// Repository, rather than Folder, for a host.
  public var fromRepository = false
  /// The repository's URL.
  public var url = ""
  /// Its branch; blank for the default.
  public var branch = ""
  /// Where a host clones it.
  public var destination = ""
  /// The user typed the destination, so the URL no longer names it.
  public var destinationEdited = false
  /// The folder a host clones into, from Browse; the repository's name follows it.
  public var cloneParent = "~"
  /// The user picked Run on, so the project keeps that host even without a folder.
  public var targetChosen = false
  /// A folder project's working directory on its host, from Browse.
  public var workspace = ""
  /// Create `~/<project name>` on the host as the working directory.
  public var createsFolder = false
  /// The folder an earlier attempt created, so a retry doesn't create it again.
  public var createdFolder: CreatedFolder?

  /// A folder made on a host for a project.
  public struct CreatedFolder: Hashable, Sendable {
    /// The host.
    public var hostID: String
    /// The project name it was made for.
    public var name: String
    /// Its absolute path.
    public var path: String

    /// Creates a record of a made folder.
    public init(hostID: String, name: String, path: String) {
      self.hostID = hostID
      self.name = name
      self.path = path
    }
  }

  /// Creates an empty draft.
  public init() {}

  /// Whether the project starts from a repository: always on a sandbox, by choice on a host.
  public func startsFromRepository(_ choices: [ProjectRunChoice]) -> Bool {
    fromRepository || choices.first { $0.id == targetID }?.isSandbox == true
  }

  /// Whether a Folder project names its host (the web saves the host only when the user picked
  /// it or a working directory).
  public var namesHost: Bool { targetChosen || createsFolder || !workspace.isEmpty }

  /// `parent` joined with a repository name, as the web's `joinPath`.
  public static func join(_ parent: String, _ name: String) -> String {
    let base = parent.hasSuffix("/") ? String(parent.dropLast()) : parent
    return base.isEmpty ? name : "\(base)/\(name)"
  }
}

/// What New project from a repository reads and does.
public struct ProjectCreationActions {
  /// Makes the project (name, icon, the draft); returns the words to show when it fails.
  public var create: (@MainActor (String, String?, ProjectRepositoryDraft) async -> String?)?
  /// Why a repository and branch can't be used, or `nil`.
  public var problem: (@MainActor (String, String) -> String?)?
  /// Where a host clones a repository unless the user says otherwise.
  public var cloneDestination: (@MainActor (String) -> String?)?
  /// Reads the hosts and sandboxes a project can run on.
  public var loadChoices: (@MainActor () -> Void)?
  /// Makes a Folder project (name, icon, the draft); returns the words to show when it fails.
  public var createFolderProject:
    (@MainActor (String, String?, ProjectRepositoryDraft) async -> String?)?
  /// Creates `~/<name>` on a host: its path, or the words to show.
  public var createFolder: (@MainActor (String, String) async -> Result<String, FolderBrowseError>)?
  /// Lists a host's folders, for Browse.
  public var browse:
    (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// The repository picker's state for the chosen repository: the caller's GitHub
  /// repositories and their branches. `nil` keeps the URL and branch fields.
  public var repositoryPicker: (@MainActor ([SandboxRepoChoice]) -> SandboxRepositoriesState)?
  /// The picker's actions; the closure stores the chosen repository.
  public var repositoryPickerActions:
    (@MainActor (@escaping @MainActor ([SandboxRepoChoice]) -> Void) -> SandboxRepositoriesActions)?

  /// Creates actions; every one is optional.
  public init() {}
}

/// New project's "Run on", Folder or Repository: a Folder project's optional working directory,
/// or the repository, its branch and where a host clones it (`project_repository_creation`).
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
    let hosts = choices.map { ProjectSettingsChoice(id: $0.id, title: $0.title) }
    let runOn = NativeValue(
      get: { draft.targetID },
      set: {
        draft.targetID = $0
        draft.targetChosen = true
      })
    form.append(
      ProjectChoicePicker(
        "Run on", id: "project-run-on", choices: hosts,
        selection: runOn, optional: false, in: context))
    form.append(
      ObservedContent(
        reading: { choice?.isSandbox == false },
        render: { visible in
          guard visible else { return nil }
          let selection = NativeValue<Int>(
            get: { draft.fromRepository ? 1 : 0 },
            set: { draft.fromRepository = $0 == 1 })
          let source = ContentSegments(
            "Source", labels: ["Folder", "Repository"],
            selection: selection, in: context)
          source.content?.identify("project-source")
          return source
        }))
    form.append(
      ObservedContent(
        reading: { mode },
        render: { mode in
          switch mode {
          case .none: return nil
          case .folder: return workingDirectory(name: name, in: context)
          case .repository: return repository(in: context)
          }
        }))
    return form
  }

  private enum Mode: Equatable {
    case none, folder
    case repository(ProjectRunChoice?)
  }

  private var choice: ProjectRunChoice? { choices.first { $0.id == draft.targetID } }
  private var mode: Mode {
    if draft.startsFromRepository(choices) { return .repository(choice) }
    return choice == nil ? .none : .folder
  }

  private func workingDirectory(
    name: @escaping @MainActor () -> String, in context: NativeViewContext
  )
    -> NativeView
  {
    let directory = NativeStack(.vertical, spacing: Theme.Spacing.small)
    directory.append(contentLabel("Working Directory", font: context.font(.headline)))
    directory.append(
      SidebarOption(
        "Create a folder using the project name", value: $draft.createsFolder,
        id: "project-create-folder", in: context))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(contentLabel("Folder", font: context.font(.body)))
    row.append(
      ObservedContent(
        reading: { folderShown(name()) },
        render: { path in
          let label = contentLabel(path, font: context.font(.body), color: .secondaryText, lines: 1)
          label.lineBreakMode = .byTruncatingMiddle
          label.explain(path)
          return label
        }), share: 1)
    row.append(
      ObservedContent(
        reading: { draft.createsFolder },
        render: { creates in
          let browse = ContentAction("Browse…", in: context) {
            browseFolder(working: true, in: context)
          }
          browse.isEnabled = !creates && actions.browse != nil && context.isEnabled
          browse.identify("project-workspace-browse")
          return browse
        }))
    directory.append(row)
    directory.append(
      contentLabel(
        "Optional. Sessions in this project start here.",
        font: context.font(.caption1), color: .secondaryText))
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
      host: host, initialPath: working ? workspace : draft.cloneParent,
      browse: browse
    ) { path in
      guard host == draft.targetID else { return }
      if working {
        draft.workspace = path
      } else {
        draft.cloneParent = path
        draft.destinationEdited = false
        draft.destination = cloneDestination(draft.url)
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

  private func chooseRepository(_ section: NativeStack, in context: NativeViewContext) {
    if let picker = actions.repositoryPicker, let change = actions.repositoryPickerActions {
      let editor = RepositoryPickerSlot(frame: .zero)
      let events = change { repositories in
        location.value = repositories.first?.url ?? ""
        draft.branch = repositories.first?.branch ?? ""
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
          "Repository URL", prompt: "https://github.com/org/repo",
          id: "project-repository-url", value: location))
      section.append(
        context.projectField(
          "Branch", prompt: "Default branch",
          id: "project-repository-branch", value: $draft.branch))
    }
  }

  private func repository(in context: NativeViewContext) -> NativeView {
    let section = NativeStack(.vertical, spacing: Theme.Spacing.small)
    section.append(contentLabel("Repository", font: context.font(.headline)))
    chooseRepository(section, in: context)
    let sandbox = choice?.isSandbox == true
    if !sandbox {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      let value = NativeValue(
        get: { draft.destination },
        set: {
          draft.destination = $0
          draft.destinationEdited = true
        })
      row.append(
        context.projectField(
          "Clone into", prompt: "~/repository",
          id: "project-clone-into", value: value), share: 1)
      let browse = ContentAction("Browse…", in: context) {
        browseFolder(working: false, in: context)
      }
      browse.isEnabled = context.isEnabled && actions.browse != nil
      browse.identify("project-clone-browse")
      row.append(browse)
      section.append(row)
    }
    section.append(
      ObservedContent(
        reading: { actions.problem?(draft.url, draft.branch) },
        render: { message in
          guard let message else { return nil }
          return contentLabel(
            message, font: context.font(.callout), color: Theme.failure.resolve(in: context)
          )
          .named("project-repository-problem")
        }))
    let note =
      sandbox
      ? "Saved with this project. The repository will be prepared when you start a session."
      : "Cloned onto \(choice?.title ?? "the host") before the project is saved."
    section.append(contentLabel(note, font: context.font(.caption1), color: .secondaryText))
    return section
  }
}

/// A branch list or a late provider response updates the existing picker and its active text field.
private final class RepositoryPickerSlot: NativeSlot {
  private let observation = NativeObservation()

  func observe(
    in context: NativeViewContext, model: @escaping @MainActor () -> SandboxRepositoriesEditor
  ) {
    observation.observe { [weak self] in
      guard let self else { return }
      let editor = model()
      if let content {
        editor.update(content, in: context)
      } else {
        content = editor.makeView(in: context)
      }
    }
  }
}
