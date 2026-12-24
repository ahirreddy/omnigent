import Foundation
public import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// One existing git worktree offered on a new session (the core's `HostWorktree`).
public typealias NewSessionWorktreeOption = OmnigentCoreFFI.HostWorktree

nonisolated extension HostWorktree: @retroactive Identifiable {
  /// The path.
  public var id: String { path }

  /// Creates an existing linked worktree option.
  public init(path: String, branch: String?) {
    self.init(path: path, branch: branch, isMain: false)
  }
}

/// Where a new session works in its folder's repository.
nonisolated public enum NewSessionWorktreeChoice: Hashable, Sendable {
  /// In the folder itself.
  case none
  /// A new worktree on a new branch, from `base` (empty for the repository default).
  case new(branch: String, base: String)
  /// An existing worktree.
  case existing(NewSessionWorktreeOption)
}

/// The new-session page's start options under the composer, as on the web: the folder (with
/// recents, a host folder browser and a typed path), the worktree, and a sandbox's repositories.
nonisolated public struct NewSessionOptions: Hashable, Sendable {
  /// The chosen folder; `nil` shows "Choose folder".
  public var folder: String?
  /// Folders offered as recents.
  public var recentFolders: [String]
  /// The recents the menu lists: dot folders only once the session's folder is inside one.
  var offeredFolders: [String] {
    if let folder, FolderListing.isInDotFolder(folder) { return recentFolders }
    return recentFolders.filter { !FolderListing.isInDotFolder($0) }
  }
  /// The session starts on a new sandbox: repositories replace the folder.
  public var isSandbox: Bool
  /// Repositories to clone into the sandbox.
  public var repositories: SandboxRepositoriesState
  /// The sandbox's profile, when its provider launches with one.
  public var profiles: SandboxProfilesState?
  /// The folder is a git repository, so worktrees are offered.
  public var offersWorktrees: Bool
  /// Existing worktrees, main excluded.
  public var worktrees: [NewSessionWorktreeOption]
  /// The worktree choice.
  public var worktree: NewSessionWorktreeChoice
  /// The selected agent is not ready on the host (`"<agent> isn't ready on <host>."`), or may
  /// need a sign-in there before it starts.
  public var harnessNotice: String?
  /// The Set Up button's agent name.
  public var setUpName: String?
  /// No host is online, so offer to connect one.
  public var needsHost = false
  /// Plan mode is armed for the launch.
  public var isPlanMode: Bool
  /// Settings › Git's default base branch, pre-filled when naming a new worktree branch.
  public var defaultBaseBranch: String
  /// The project the session is filed in; `nil` for none.
  public var project: String?
  /// The caller's projects, by name.
  public var projects: [String] = []
  /// The name the session starts with; empty leaves it to its first message.
  public var name = ""
  /// The server-configured MCP services it can start with; `nil` where the server has none.
  public var mcpServices: McpLaunchServices?

  /// Creates options.
  /// - Parameters:
  ///   - folder: Folder.
  ///   - recentFolders: Recents.
  ///   - isSandbox: New sandbox.
  ///   - repositories: Sandbox repositories.
  ///   - profiles: The sandbox profile picker.
  ///   - offersWorktrees: Git repository.
  ///   - worktrees: Existing worktrees.
  ///   - worktree: Worktree choice.
  ///   - harnessNotice: The not-ready or sign-in notice.
  ///   - setUpName: The Set Up button's agent name.
  ///   - isPlanMode: Plan mode is armed.
  ///   - defaultBaseBranch: The base pre-filled for a new branch.
  public init(
    folder: String? = nil, recentFolders: [String] = [], isSandbox: Bool = false,
    repositories: SandboxRepositoriesState = SandboxRepositoriesState(),
    profiles: SandboxProfilesState? = nil, offersWorktrees: Bool = false,
    worktrees: [NewSessionWorktreeOption] = [], worktree: NewSessionWorktreeChoice = .none,
    harnessNotice: String? = nil, setUpName: String? = nil, isPlanMode: Bool = false,
    defaultBaseBranch: String = ""
  ) {
    self.folder = folder
    self.recentFolders = recentFolders
    self.isSandbox = isSandbox
    self.repositories = repositories
    self.profiles = profiles
    self.offersWorktrees = offersWorktrees
    self.worktrees = worktrees
    self.worktree = worktree
    self.harnessNotice = harnessNotice
    self.setUpName = setUpName
    self.isPlanMode = isPlanMode
    self.defaultBaseBranch = defaultBaseBranch
  }

  /// The worktree chip's title.
  public var worktreeTitle: String {
    switch worktree {
    case .none: "No worktree"
    case .new(let branch, _): "New branch: \(branch)"
    case .existing(let option): "Worktree: \(option.branch ?? option.path)"
    }
  }
}

struct NewSessionOptionsBar {
  let options: NewSessionOptions
  let actions: NewSessionOptionActions
  var integrated = false

  func makeView(in context: NativeViewContext) -> NativeView { LaunchOptions(self, in: context) }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? LaunchOptions)?.refresh(self, in: context)
  }
}

/// Retains the name field and any open picker while catalog changes arrive.
private final class LaunchOptions: NativeSlot {
  private var options: NewSessionOptions
  private var actions: NewSessionOptionActions
  private var context: NativeViewContext
  private let notices = NativeSlot(frame: .zero)
  private let chips = FlowLayout(spacing: Theme.Spacing.small)
  private let name: ContentField
  private var integrated = false
  private var showsName = false
  private let branch = NativeValue.local("")
  private let base = NativeValue.local("")
  private weak var repositories: NativeView?
  private weak var profiles: NativeView?
  private var pickerContext: NativeViewContext?
  #if os(macOS)
    private weak var traySurface: NewSessionSurface?
  #endif

  init(_ value: NewSessionOptionsBar, in context: NativeViewContext) {
    self.context = context
    options = value.options
    actions = value.actions
    name = ContentField("Name (optional)", value: options.name, in: context) { _ in }
    super.init(frame: .zero)
    name.field.identify("new-session-name")
    name.field.describeContent("Session name, optional")
    identify("new-session-options")
    refresh(value, in: context, initial: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func layoutChoices() {
    name.removeFromSuperview()
    let choices: NativeView
    #if os(macOS)
      name.field.isBordered = !integrated
      name.field.isBezeled = !integrated
      name.field.drawsBackground = !integrated
      name.field.font = context.font(integrated ? .callout : .body)
    #endif
    if integrated {
      let row: NativeView
      if showsName {
        let label = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
        label.append(contentIcon("pencil", size: 13))
        label.append(SizedContent(name, width: 120, height: 18))
        row = ContentPair(chips, label, minimumLeading: 240, spacing: Theme.Spacing.small)
      } else {
        row = chips
      }
      let tray = NativeStack(
        insets: .init(
          top: 8, leading: Theme.Spacing.medium, bottom: 7, trailing: Theme.Spacing.medium),
        views: [row])
      #if os(macOS)
        let surface = NewSessionSurface(.workspace, in: context)
        tray.backdrop = surface
        traySurface = surface
      #endif
      choices = tray
    } else {
      let flow = FlowLayout(spacing: Theme.Spacing.small, views: [chips])
      if showsName { flow.addSubview(SizedContent(name, width: 170)) }
      choices = flow
    }
    content = NativeStack(.vertical, spacing: Theme.Spacing.small, views: [notices, choices])
  }

  func refresh(_ next: NewSessionOptionsBar, in context: NativeViewContext, initial: Bool = false) {
    let previous = options
    actions = next.actions
    options = next.options
    self.context = context
    self.context.presentationAnchor = self
    if initial || integrated != next.integrated || showsName != (actions.setName != nil) {
      integrated = next.integrated
      showsName = actions.setName != nil
      layoutChoices()
    }
    name.update(value: options.name) { [weak self] value in self?.actions.setName?(value) }
    name.setEditable(context.isEnabled)
    #if os(macOS)
      traySurface?.configure(in: context)
    #endif
    if let pickerContext {
      if let repositories, let changes = actions.repositories {
        SandboxRepositoriesEditor(state: options.repositories, actions: changes).update(
          repositories, in: pickerContext)
      }
      if let profiles, let state = options.profiles, let changes = actions.profiles {
        SandboxProfileList(state: state, actions: changes, close: pickerContext.dismiss).update(
          profiles, in: pickerContext)
      }
    }
    var prior = previous
    prior.name = options.name
    if initial || prior != options || chips.subviews.isEmpty || previous.name == options.name {
      updateChips()
      updateNotices()
      invalidateMeasurement()
    }
  }

  private func updateChips() {
    for view in chips.subviews { view.removeFromSuperview() }
    if options.isSandbox {
      addSandboxChoices()
    } else {
      chips.addSubview(folderMenu())
      if options.offersWorktrees, actions.selectWorktree != nil { chips.addSubview(worktreeMenu()) }
    }
    if actions.selectProject != nil, !options.projects.isEmpty || options.project != nil {
      let menu = NewSessionProjectMenu(
        project: options.project, projects: options.projects,
        select: { [weak self] in
          self?.actions.selectProject?($0)
        })
      chips.addSubview(menu.makeView(in: context))
    }
    if options.mcpServices != nil, actions.mcpServices != nil {
      chips.addSubview(
        McpLaunchMenu(state: options.mcpServices, actions: actions.mcpServices).makeView(
          in: context))
    }
    if options.isPlanMode {
      chips.addSubview(
        contentCaption("Plan mode", symbol: "doc.text", in: context).named("new-session-plan-mode"))
    }
    #if os(macOS)
      if integrated {
        for case let button as NSButton in chips.subviews {
          button.font = context.font(.callout)
          if let icon = button.image?.withSymbolConfiguration(
            .init(pointSize: 13, weight: .regular))
          {
            button.image = icon
          }
          if button.accessibilityIdentifier() != "new-session-repositories"
            || options.repositories.problem == nil
          {
            button.contentTintColor = .secondaryText
          }
          button.cell?.lineBreakMode = .byTruncatingTail
        }
      }
    #endif
  }

  private func addSandboxChoices() {
    if let repositories = actions.repositories {
      let label = options.repositories.label(name: repositories.repoName)
      let button = ContentAction(
        label, symbol: "arrow.triangle.branch", in: context,
        action: { [weak self] in self?.openRepositories() })
      button.explain(options.repositories.problem ?? "Repositories cloned into the sandbox")
      button.describeContent("Sandbox repositories, \(label)")
      if options.repositories.problem != nil {
        #if os(macOS)
          button.contentTintColor = Theme.warning.resolve(in: context)
        #else
          button.tintColor = Theme.warning.resolve(in: context)
        #endif
      }
      chips.addSubview(button.named("new-session-repositories"))
    }
    if let profiles = options.profiles, let changes = actions.profiles {
      let picker = SandboxProfilePicker(state: profiles, actions: changes)
      chips.addSubview(
        picker.button(in: context) { [weak self] view, sheet in
          self?.profiles = view
          self?.pickerContext = sheet
        })
    }
  }

  private func updateNotices() {
    let messages = NativeStack(.vertical, spacing: Theme.Spacing.small)
    if options.needsHost {
      messages.append(
        notice(
          "No host is connected, so agents can't run yet.", title: "Connect a Host…",
          identifier: "new-session-connect-host", action: actions.connectHost
        ).named("new-session-host-notice"))
    }
    if let text = options.harnessNotice {
      messages.append(
        notice(
          text, title: "Set Up \(options.setUpName ?? "Agent")…",
          identifier: "new-session-harness-setup",
          action: actions.setUpHarness
        ).named("new-session-harness-notice"))
    }
    notices.isHidden = messages.subviews.isEmpty
    notices.content = messages
  }

  private func notice(
    _ text: String, title: String, identifier: String, action: (@MainActor () -> Void)?
  ) -> NativeView {
    let label = contentCaption(
      text, symbol: "exclamationmark.triangle.fill", in: context,
      color: Theme.warning.resolve(in: context))
    if let action {
      return ContentPair(label, ContentAction(title, in: context, action: action).named(identifier))
    }
    return label
  }

}

extension LaunchOptions {
  private func folderMenu() -> NativeView {
    let title = options.folder.map { URL(filePath: $0).lastPathComponent } ?? "Choose folder"
    let menu = contentMenu(
      title, symbol: "folder", iconOnly: false, sectionTitle: "Folders", in: context
    ) { [weak self] in
      guard let self else { return [] }
      var items: [TabMenuEntry] = []
      if let browse = actions.browse {
        items.append(
          .action(
            .init(
              title: "Browse Folders…", symbol: "folder.badge.gearshape",
              identifier: "new-session-browse-folders"
            ) { [weak self] in
              guard let self else { return }
              context.presentSheet("Choose a Folder", showsDone: false) { sheet in
                FolderBrowserView(
                  initialPath: options.folder, load: browse,
                  choose: { [weak self] path in
                    self?.actions.selectFolder?(path)
                    sheet.dismiss()
                  }, cancel: sheet.dismiss
                ).makeView(in: sheet)
              }
            }))
      }
      if !items.isEmpty && !options.offeredFolders.isEmpty { items.append(.divider) }
      for folder in options.offeredFolders {
        items.append(
          .action(.init(title: folder) { [weak self] in self?.actions.selectFolder?(folder) }))
      }
      return items
    }
    menu.explain(options.folder ?? "Choose the folder the session works in")
    menu.describeContent("Folder, \(options.folder ?? "none")")
    return menu.named("new-session-folder")
  }

  private func worktreeMenu() -> NativeView {
    let menu = contentMenu(
      options.worktreeTitle, symbol: "arrow.triangle.branch", iconOnly: false,
      sectionTitle: "Existing worktrees", in: context
    ) { [weak self] in
      guard let self else { return [] }
      var items: [TabMenuEntry] = [
        .action(
          .init(title: "No worktree") { [weak self] in self?.actions.selectWorktree?(.none) }),
        .action(
          .init(title: "New Worktree…", symbol: "plus") { [weak self] in self?.openBranch() }),
      ]
      if !options.worktrees.isEmpty { items.append(.divider) }
      for tree in options.worktrees {
        let label = tree.branch ?? URL(filePath: tree.path).lastPathComponent
        items.append(
          .action(
            .init(title: label) { [weak self] in self?.actions.selectWorktree?(.existing(tree)) }))
      }
      return items
    }
    menu.explain("Work in the folder, a new worktree branch, or an existing worktree")
    return menu.named("new-session-worktree")
  }

  private func openBranch() {
    if case .new(let current, let initial) = options.worktree {
      branch.value = current
      base.value = initial
    } else if base.value.isEmpty {
      base.value = options.defaultBaseBranch.trimmingCharacters(in: .whitespaces)
    }
    context.presentSheet(
      "New Worktree", size: CGSize(width: 380, height: 320), showsDone: false,
      content: { sheet in
        NewWorktreeBranchForm(
          branch: branch, base: base, isValidBranch: actions.isValidBranch,
          use: { [weak self] choice in
            self?.actions.selectWorktree?(choice)
            sheet.dismiss()
          }, cancel: sheet.dismiss
        )
        .makeView(in: sheet)
      })
  }

  private func openRepositories() {
    guard let changes = actions.repositories else { return }
    context.presentSheet(
      "Repositories (optional)", size: CGSize(width: 460, height: 420),
      content: { sheet in
        pickerContext = sheet
        let editor = SandboxRepositoriesEditor(state: options.repositories, actions: changes)
          .makeView(in: sheet)
        repositories = editor
        return NativeScrollPane(
          content: NativeStack(.vertical, insets: .init(Theme.Spacing.large), views: [editor]))
      })
  }
}

/// Names a new worktree's branch and what it starts from.
struct NewWorktreeBranchForm {
  @NativeValue var branch: String
  @NativeValue var base: String
  let isValidBranch: (@MainActor (String) -> Bool)?
  let use: @MainActor (NewSessionWorktreeChoice) -> Void
  let cancel: @MainActor () -> Void

  private var isBranchValid: Bool {
    let name = branch.trimmingCharacters(in: .whitespaces)
    return isValidBranch?(name) ?? !name.isEmpty
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let page = PageSheet(
      "New Branch", action: "Use Branch", identifier: "new-session-use-branch",
      in: context, cancel: cancel
    ) {
      guard isBranchValid else { return }
      use(
        .new(
          branch: branch.trimmingCharacters(in: .whitespaces),
          base: base.trimmingCharacters(in: .whitespaces)))
    }
    let name = ContentField("feature/my-change", text: $branch, in: context)
    let parent = ContentField("Default branch", text: $base, in: context)
    name.field.identify("new-session-branch")
    parent.field.identify("new-session-base-branch")
    name.focusWhenShown()
    page.fields.append(context.formHeading("Branch"))
    page.fields.append(name)
    page.fields.append(context.formHeading("From"))
    page.fields.append(parent)
    page.validate { .init(enabled: isBranchValid) }
    return page
  }
}

/// Whether the viewer can use an MCP service.
nonisolated public enum McpServiceConnection: Hashable, Sendable {
  /// The viewer's account is connected (or the service needs none).
  case connected
  /// A personal token connects it, in Settings.
  case needsToken
  /// The viewer signs in to it through the browser.
  case needsSignIn
}

/// The MCPs menu's actions.
public struct McpLaunchActions {
  /// Turns a service on or off for the launch.
  public var toggle: @MainActor (String, Bool) -> Void
  /// Reads the services again after a failure.
  public var reload: @MainActor () -> Void
  /// Opens the server's MCP settings on the web, where OAuth and provider sign-ins finish with
  /// the browser's own session; `nil` offers none.
  public var signIn: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - toggle: Turn a service on or off.
  ///   - reload: Read the services again.
  public init(
    toggle: @escaping @MainActor (String, Bool) -> Void, reload: @escaping @MainActor () -> Void
  ) {
    self.toggle = toggle
    self.reload = reload
  }
}

/// The server-configured MCP services a new session can start with (the web's
/// `McpRegistryLaunchPicker`). Credentials stay on the server.
nonisolated public struct McpLaunchServices: Hashable, Sendable {
  /// One service.
  public struct Service: Hashable, Sendable, Identifiable {
    /// The service id sent at launch.
    public var id: String
    /// Its name.
    public var title: String
    /// One line about it.
    public var description: String?
    /// Whether the viewer can use it.
    public var connection: McpServiceConnection
    /// It goes with the session.
    public var isSelected: Bool

    /// Creates a service.
    /// - Parameters:
    ///   - id: Service id.
    ///   - title: Name.
    ///   - description: About it.
    ///   - connection: Whether the viewer can use it.
    ///   - isSelected: It goes with the session.
    public init(
      id: String, title: String, description: String? = nil, connection: McpServiceConnection,
      isSelected: Bool
    ) {
      self.id = id
      self.title = title
      self.description = description
      self.connection = connection
      self.isSelected = isSelected
    }

    /// The line under its name, in the web's words.
    public var status: String {
      switch connection {
      case .connected: "Connected"
      case .needsToken: "Connect your account in settings"
      case .needsSignIn: "Needs sign-in"
      }
    }

    /// Turning it on is allowed: only a connected service; one already on can always go off.
    public var canToggle: Bool { isSelected || connection == .connected }

    /// The viewer still has to connect an account before it can be turned on.
    public var needsAccount: Bool { connection != .connected }
  }

  /// Reading the registry.
  public enum Phase: Hashable, Sendable {
    /// Being read.
    case loading
    /// Listed.
    case loaded
    /// It could not be read.
    case failed(String)
  }

  /// The registry read.
  public var phase: Phase
  /// The services, in the server's order.
  public var services: [Service]
  /// How many are selected: the remembered count while the list is unknown.
  public var selectedCount: Int

  /// Creates the state.
  /// - Parameters:
  ///   - phase: The read.
  ///   - services: Services.
  ///   - selectedCount: Selected, as the chip counts them.
  public init(phase: Phase, services: [Service], selectedCount: Int) {
    self.phase = phase
    self.services = services
    self.selectedCount = selectedCount
  }

  /// Selected services the viewer still has to connect.
  public var needsSignInCount: Int {
    services.filter { $0.isSelected && $0.connection != .connected }.count
  }

  /// The chip's text: `MCPs`, or `MCPs · 2`.
  public var chipTitle: String {
    selectedCount > 0 ? "MCPs \u{00B7} \(selectedCount)" : "MCPs"
  }
}

/// The MCPs chip and its menu of services under the new-session composer; nothing where the
/// server has no registry or the page offers no toggles.
struct McpLaunchMenu {
  let state: McpLaunchServices?
  let actions: McpLaunchActions?

  func makeView(in context: NativeViewContext) -> NativeView {
    guard let state, let actions else { return NativeSlot(frame: .zero) }
    let needs = state.needsSignInCount
    let title = needs > 0 ? "\(state.chipTitle) · \(needs) needs sign-in" : state.chipTitle
    let menu = contentMenu(
      title, symbol: needs > 0 ? "exclamationmark.triangle.fill" : "powerplug", iconOnly: false,
      in: context
    ) {
      Self.entries(state, actions: actions)
    }
    menu.explain(needs > 0 ? "\(needs) MCP services need sign-in" : "MCP services")
    menu.describeContent(Self.accessibilityLabel(state))
    return menu.named("new-session-mcp-services")
  }

  static func entries(_ state: McpLaunchServices, actions: McpLaunchActions) -> [TabMenuEntry] {
    var items: [TabMenuEntry] = [.action(.init(title: "Tools for this session", enabled: false) {})]
    switch state.phase {
    case .loading:
      items.append(.action(.init(title: "Loading MCP services…", enabled: false) {}))
    case .failed(let message):
      items.append(.action(.init(title: message, enabled: false) {}))
      items.append(.action(.init(title: "Retry", run: actions.reload)))
    case .loaded where state.services.isEmpty:
      items.append(
        .action(
          .init(title: "No managed services are available for your account.", enabled: false) {}))
    case .loaded:
      for service in state.services {
        items.append(
          .action(
            .init(
              title: "\(service.title) · \(service.status)",
              symbol: service.isSelected ? "checkmark" : nil,
              identifier: "new-session-mcp-\(service.id)",
              help: service.description ?? service.title, enabled: service.canToggle
            ) {
              actions.toggle(service.id, !service.isSelected)
            }))
      }
      if let signIn = actions.signIn, state.services.contains(where: \.needsAccount) {
        items.append(.divider)
        items.append(
          .action(
            .init(
              title: "Sign In on the Web…", symbol: "safari", identifier: "new-session-mcp-sign-in",
              run: signIn)))
      }
    }
    return items
  }

  static func accessibilityLabel(_ state: McpLaunchServices) -> String {
    let needs = state.needsSignInCount
    return "MCP services: \(state.selectedCount) selected"
      + (needs > 0 ? ", \(needs) needs sign-in" : "")
  }
}
