import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// What the project name prompt is for.
enum ProjectPrompt: Identifiable {
  /// A new project, moving the session into it when one is given.
  case create(moving: SessionSummary?)
  /// Renaming a project.
  case rename(SessionProject)

  var id: String {
    switch self {
    case .create(let session): "create-\(session?.id ?? "")"
    case .rename(let project): "rename-\(project.id)"
    }
  }
}

/// The project name and icon sheet (New project, Rename project) and the Delete project
/// confirmation.
struct ProjectDialogs {
  @NativeValue var prompt: ProjectPrompt?
  @NativeValue var name: String
  @NativeValue var confirmingDelete: SessionProject?
  let actions: SidebarActions
  /// Where a new project from a repository can run; empty offers none.
  var runChoices: [ProjectRunChoice] = []
  @discardableResult
  func present(in context: NativeViewContext, presenter: ProjectFormPresenter? = nil) -> Bool {
    if let prompt {
      let creation = actions.repositoryProjects
      let offersRepository: Bool
      if case .create(nil) = prompt {
        offersRepository = creation.create != nil
      } else {
        offersRepository = false
      }
      let sheet = ProjectNameSheet(
        prompt, name: $name, actions: actions,
        choices: offersRepository ? runChoices : [])
      let size = CGSize(width: offersRepository ? 510 : 380, height: offersRepository ? 580 : 230)
      let result = context.presentSheet(
        sheet.title, size: size, showsDone: false,
        onDismiss: {
          if self.prompt?.id == prompt.id { self.prompt = nil }
        }, content: { sheet.makeView(in: $0) })
      if let result, offersRepository {
        presenter?.form = sheet
        presenter?.presentation = result
        creation.loadChoices?()
      }
      return result != nil
    }
    guard let project = confirmingDelete else { return false }
    return context.confirm(
      "Delete project?",
      message: "This deletes the project \(project.name) and archives all of its sessions. Their "
        + "history is kept. You can find and restore them anytime from Settings.",
      accept: "Delete Project", destructive: true, onCancel: { confirmingDelete = nil },
      action: {
        confirmingDelete = nil
        actions.deleteProject?(project)
      })
  }
}

/// The host list can finish loading after the project sheet appears.
final class ProjectFormPresenter {
  fileprivate weak var form: ProjectNameSheet?
  fileprivate weak var presentation: NativeSheet?

  func update(_ choices: [ProjectRunChoice]) {
    if presentation != nil, form?.choices != choices { form?.choices = choices }
  }
}

@Observable
private final class ProjectNameSheet {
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
    self.prompt = prompt
    self.actions = actions
    self.choices = choices
    editedName = name
    self.name = name.value
    if case .rename(let project) = prompt { icon = project.icon ?? "" } else { icon = "" }
  }

  private var isRename: Bool {
    if case .rename = prompt { return true }
    return false
  }

  var title: String { isRename ? "Rename Project" : "New Project" }
  private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var valid: Bool { !trimmed.isEmpty && trimmed.count <= 120 && !creating }
  private var creation: ProjectCreationActions { actions.repositoryProjects }

  func makeView(in context: NativeViewContext) -> NativeView {
    let root = NativeStack(
      .vertical, spacing: Theme.Spacing.medium,
      insets: ContentInsets(Theme.Spacing.large))
    root.identify("project-name-sheet")
    let form = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    let value = NativeValue(
      get: { [self] in name },
      set: { [self] text in
        name = text
        editedName.value = text
      })
    let field = ContentField("Name", text: value, in: context)
    field.field.identify("project-name-field")
    field.onSubmit = { [self] in create(context.dismiss) }
    field.attachmentDidChange = { [weak field] attached in
      if attached { Task { @MainActor [weak field] in field?.focus() } }
    }
    form.append(field)
    form.append(iconEditor(in: context))
    form.append(
      ObservedContent(
        reading: { [self] in choices },
        render: { [self] options in
          guard !options.isEmpty else { return nil }
          let draft = NativeValue(get: { [self] in repository }, set: { [self] in repository = $0 })
          let fields = ProjectRepositoryFields(
            choices: options, draft: draft,
            actions: creation, projectName: name)
          return fields.makeView(name: { [self] in name }, in: context)
        }))
    form.append(
      ObservedContent(
        reading: { [self] in failure },
        render: { message in
          guard let message else { return nil }
          return contentLabel(
            message, font: context.font(.body), color: Theme.failure.resolve(in: context),
            selectable: true
          ).named("project-create-failure")
        }))
    let progress = ObservedContent(
      reading: { [self] in creating },
      render: { busy in
        busy ? LoadingCaptionView(title: "Creating project…") : nil
      })
    root.append(NativeScrollPane(content: form), share: 1)
    root.append(progress)
    root.append(footer(in: context))
    return root
  }

  private func footer(in context: NativeViewContext) -> NativeView {
    ObservedContent(
      reading: { [self] in valid },
      render: { [self] valid in
        let cancel = SidebarDialog.button(
          "Cancel", role: .cancel, in: context, action: context.dismiss)
        let confirm = SidebarDialog.button(
          isRename ? "Rename" : "Create", role: .accept,
          id: "project-name-confirm", in: context
        ) { [self] in create(context.dismiss) }
        confirm.isEnabled = valid && context.isEnabled
        return SidebarDialog.footer([cancel, confirm])
      })
  }

  private func iconEditor(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    row.append(contentLabel("Icon", font: context.font(.body)), share: 1)
    let choice = NativeValue(
      get: { [self] in icon },
      set: { [self] in
        icon = $0.last.map(String.init) ?? ""
      })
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
      ObservedContent(
        reading: { [self] in icon.isEmpty },
        render: { empty in
          guard !empty else { return nil }
          return ContentAction(
            "Remove icon", symbol: "xmark.circle.fill", iconOnly: true, in: context
          ) {
            choice.value = ""
          }
        }))
    return row
  }

  private var repositoryProblem: String? {
    if repository.url.trimmingCharacters(in: .whitespaces).isEmpty {
      return "Add the repository this project starts from."
    }
    return creation.problem?(repository.url, repository.branch)
  }

  private func create(_ dismiss: @escaping @MainActor () -> Void) {
    guard valid else { return }
    let title = trimmed
    let image = icon.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init)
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
    failure = nil
    creating = true
    Task { [repository] in
      var input = repository
      if !clones, input.createsFolder {
        switch await folder(for: input, name: title) {
        case .success(let path): input.workspace = path
        case .failure(let error):
          failure = error.message
          creating = false
          return
        }
      }
      failure = await action(title, image, input)
      creating = false
      if failure == nil { dismiss() }
    }
  }

  private func folder(for draft: ProjectRepositoryDraft, name: String) async -> Result<
    String, FolderBrowseError
  > {
    guard let host = draft.targetID, let create = creation.createFolder else {
      return .failure(
        FolderBrowseError(message: "Connect a host before creating a working directory."))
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

// MARK: - ProjectChoicePicker

/// A single-choice project field. Disabled agents remain visible with the reason in their title.
final class ProjectChoicePicker: NativeSlot {
  private let observation = NativeObservation()

  init(
    _ title: String, id: String, choices: [ProjectSettingsChoice], selection: NativeValue<String?>,
    optional: Bool = true, in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    var options = choices.map { (id: Optional($0.id), title: $0.title, enabled: !$0.isDisabled) }
    if optional { options.insert((nil, "No default", true), at: 0) }
    #if os(macOS)
      let button = NSPopUpButton(frame: .zero, pullsDown: false)
      button.autoenablesItems = false
      let menu = NSMenu.sidebarMenu(title)
      for option in options {
        menu.sidebarAction(option.title, enabled: option.enabled) { selection.value = option.id }
      }
      button.menu = menu
      button.setAccessibilityLabel(title)
      observation.bind {
        selection.value
      } update: { [weak button] value in
        if let index = options.firstIndex(where: { $0.id == value }) {
          button?.selectItem(at: index)
        }
      }
    #else
      let button = UIButton(type: .system)
      button.configuration = .plain()
      button.showsMenuAsPrimaryAction = true
      button.changesSelectionAsPrimaryAction = true
      button.accessibilityLabel = title
      observation.bind {
        selection.value
      } update: { [weak button] value in
        let actions = options.map { option in
          UIAction(
            title: option.title, attributes: option.enabled ? [] : .disabled,
            state: value == option.id ? .on : .off
          ) { _ in selection.value = option.id }
        }
        button?.menu = UIMenu(children: actions)
        button?.accessibilityValue = options.first { $0.id == value }?.title
      }
    #endif
    button.identify(id)
    button.isEnabled = context.isEnabled && !options.isEmpty
    content = ContentPair(
      contentLabel(title, font: context.font(.body)), button, minimumLeading: 66)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

extension NativeViewContext {
  func projectField(_ label: String, prompt: String? = nil, id: String, value: NativeValue<String>)
    -> NativeView
  {
    let field = ContentField(prompt ?? label, text: value, in: self)
    field.field.identify(id)
    field.field.describeContent(label)
    #if os(iOS)
      field.field.autocorrectionType = .no
      field.field.autocapitalizationType = .none
      field.field.smartQuotesType = .no
      field.field.smartDashesType = .no
    #endif
    guard prompt != nil else { return field }
    return ContentPair(contentLabel(label, font: font(.body)), field, minimumLeading: 110)
  }

  func projectFolder(
    host: String, initialPath: String?,
    browse:
      @escaping @MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>,
    choose: @escaping @MainActor (String) -> Void
  ) -> NativeSheet? {
    presentSheet(
      "Choose a Folder", size: CGSize(width: 460, height: 520), showsDone: false
    ) { sheet in
      FolderBrowserView(
        initialPath: initialPath, load: { await browse(host, $0) },
        choose: { path in
          choose(path)
          sheet.dismiss()
        }, cancel: sheet.dismiss
      ).makeView(in: sheet)
    }
  }
}
