import Foundation
public import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Existing git worktree option offered on a new session.
public typealias NewSessionWorktreeOption = OmnigentCoreFFI.HostWorktree

nonisolated extension HostWorktree: @retroactive Identifiable {
  /// Worktree filesystem path.
  public var id: String { path }

  /// Creates an existing linked worktree option.
  public init(path: String, branch: String?) {
    self.init(path: path, branch: branch, isMain: false)
  }
}

/// Worktree mode for a new session inside a repository folder.
nonisolated public enum NewSessionWorktreeChoice: Hashable, Sendable {
  /// Work directly in the chosen folder.
  case none
  /// Create a new worktree on `branch`, optionally branching from `base`.
  case new(branch: String, base: String)
  /// Reuse an existing linked worktree.
  case existing(NewSessionWorktreeOption)
}

/// Start options shown with the new-session composer.
nonisolated public struct NewSessionOptions: Hashable, Sendable {
  /// Chosen workspace folder, or `nil` for none.
  public var folder: String?
  /// Recent folders offered in the folder picker.
  public var recentFolders: [String]
  /// Whether the session targets a sandbox instead of a local folder.
  public var isSandbox: Bool
  /// Repositories to clone into the sandbox.
  public var repositories: SandboxRepositoriesState
  /// Optional sandbox profile picker state.
  public var profiles: SandboxProfilesState?
  /// Whether the chosen folder is a git repository supporting worktrees.
  public var offersWorktrees: Bool
  /// Existing linked worktrees excluding main.
  public var worktrees: [NewSessionWorktreeOption]
  /// Selected worktree mode.
  public var worktree: NewSessionWorktreeChoice
  /// Optional notice when the chosen agent is not ready on the host.
  public var harnessNotice: String?
  /// Agent name displayed on the Set Up action.
  public var setUpName: String?
  /// Whether no host is currently online.
  public var needsHost = false
  /// Whether plan mode is armed for launch.
  public var isPlanMode: Bool
  /// Default base branch pre-filled for new worktrees.
  public var defaultBaseBranch: String
  /// Selected project name, or `nil` for none.
  public var project: String?
  /// Available project names.
  public var projects: [String] = []
  /// Optional initial session title.
  public var name = ""
  /// Optional server-managed MCP launch services.
  public var mcpServices: McpLaunchServices?

  var offeredFolders: [String] {
    if let folder, FolderListing.isInDotFolder(folder) { return recentFolders }
    return recentFolders.filter { !FolderListing.isInDotFolder($0) }
  }

  /// Creates the start options displayed alongside the new-session composer.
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

  /// Display title for the worktree chip.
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
    stylePlatformNameField()
    let choices: NativeView
    if integrated {
      let row: NativeView
      if showsName {
        let label = NativeStack(
          .horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center,
          views: [contentIcon("pencil", size: 13), SizedContent(name, width: 120, height: 18)])
        row = ContentPair(chips, label, minimumLeading: 240, spacing: Theme.Spacing.small)
      } else {
        row = chips
      }
      let tray = NativeStack(
        insets: .init(
          top: 8, leading: Theme.Spacing.medium, bottom: 7, trailing: Theme.Spacing.medium),
        views: [row])
      installPlatformTray(on: tray)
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
    refreshPlatformTray()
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
      chips.addSubview(
        NewSessionProjectMenu(
          project: options.project, projects: options.projects,
          select: { [weak self] in self?.actions.selectProject?($0) }
        ).makeView(in: context))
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
    stylePlatformChips()
  }

  #if os(macOS)
    private weak var traySurface: NewSessionSurface?
    private func stylePlatformNameField() {
      name.field.isBordered = !integrated
      name.field.isBezeled = !integrated
      name.field.drawsBackground = !integrated
      name.field.font = context.font(integrated ? .callout : .body)
    }
    private func installPlatformTray(on tray: NativeStack) {
      let surface = NewSessionSurface(.workspace, in: context)
      tray.backdrop = surface
      traySurface = surface
    }
    private func refreshPlatformTray() { traySurface?.configure(in: context) }
    private func stylePlatformChips() {
      guard integrated else { return }
      for case let button as NSButton in chips.subviews {
        button.font = context.font(.callout)
        if let icon = button.image?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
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
  #else
    private func stylePlatformNameField() {}
    private func installPlatformTray(on tray: NativeStack) {}
    private func refreshPlatformTray() {}
    private func stylePlatformChips() {}
  #endif

  private func addSandboxChoices() {
    if let repositories = actions.repositories {
      let label = options.repositories.label(name: repositories.repoName)
      let button = ContentAction(label, symbol: "arrow.triangle.branch", in: context) {
        [weak self] in self?.openRepositories()
      }
      button.explain(options.repositories.problem ?? "Repositories cloned into the sandbox")
      button.describeContent("Sandbox repositories, \(label)")
      if options.repositories.problem != nil {
        button.setTintColor(Theme.warning.resolve(in: context))
      }
      chips.addSubview(button.named("new-session-repositories"))
    }
    if let profiles = options.profiles, let changes = actions.profiles {
      chips.addSubview(
        SandboxProfilePicker(state: profiles, actions: changes).button(in: context) {
          [weak self] view, sheet in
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
          identifier: "new-session-harness-setup", action: actions.setUpHarness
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
    return action.map {
      ContentPair(label, ContentAction(title, in: context, action: $0).named(identifier))
    } ?? label
  }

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
      items += options.offeredFolders.map { folder in
        .action(.init(title: folder) { [weak self] in self?.actions.selectFolder?(folder) })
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
      items += options.worktrees.map { tree in
        let label = tree.branch ?? URL(filePath: tree.path).lastPathComponent
        return .action(
          .init(title: label) { [weak self] in self?.actions.selectWorktree?(.existing(tree)) })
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
    context.presentSheet("New Worktree", size: CGSize(width: 380, height: 320), showsDone: false) {
      sheet in
      NewWorktreeBranchForm(
        branch: branch, base: base, isValidBranch: actions.isValidBranch,
        use: { [weak self] choice in
          self?.actions.selectWorktree?(choice)
          sheet.dismiss()
        }, cancel: sheet.dismiss
      ).makeView(in: sheet)
    }
  }

  private func openRepositories() {
    guard let changes = actions.repositories else { return }
    context.presentSheet("Repositories (optional)", size: CGSize(width: 460, height: 420)) {
      sheet in
      pickerContext = sheet
      let editor = SandboxRepositoriesEditor(state: options.repositories, actions: changes)
        .makeView(in: sheet)
      repositories = editor
      return NativeScrollPane(
        content: NativeStack(.vertical, insets: .init(Theme.Spacing.large), views: [editor]))
    }
  }
}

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
      "New Branch", action: "Use Branch", identifier: "new-session-use-branch", in: context,
      cancel: cancel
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
    page.fields.setViews([context.formHeading("Branch"), name, context.formHeading("From"), parent])
    page.validate { .init(enabled: isBranchValid) }
    return page
  }
}

/// Account connection state for an MCP launch service.
nonisolated public enum McpServiceConnection: Hashable, Sendable {
  /// Account is connected or the service requires no account.
  case connected
  /// Requires configuring a personal token in Settings.
  case needsToken
  /// Requires signing in via the browser.
  case needsSignIn
}

/// Callbacks for toggling, reloading, and signing in to MCP launch services.
public struct McpLaunchActions {
  /// Toggles a service on or off for launch.
  public var toggle: @MainActor (String, Bool) -> Void
  /// Reloads the MCP service list after a failure.
  public var reload: @MainActor () -> Void
  /// Optional callback opening the server's web MCP settings.
  public var signIn: (@MainActor () -> Void)?

  /// Creates the MCP launch toggle and reload callbacks.
  public init(
    toggle: @escaping @MainActor (String, Bool) -> Void, reload: @escaping @MainActor () -> Void
  ) {
    self.toggle = toggle
    self.reload = reload
  }
}

/// Server-configured MCP services available when launching a new session.
nonisolated public struct McpLaunchServices: Hashable, Sendable {
  /// Single MCP launch service entry.
  public struct Service: Hashable, Sendable, Identifiable {
    /// Service identifier sent at launch.
    public var id: String
    /// Display title.
    public var title: String
    /// Optional short description.
    public var description: String?
    /// Viewer's connection state for this service.
    public var connection: McpServiceConnection
    /// Whether the service is selected for launch.
    public var isSelected: Bool

    /// Creates an MCP launch service entry.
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

    /// Status caption matching the web client.
    public var status: String {
      switch connection {
      case .connected: "Connected"
      case .needsToken: "Connect your account in settings"
      case .needsSignIn: "Needs sign-in"
      }
    }

    /// Whether the service can be toggled in the launch menu.
    public var canToggle: Bool { isSelected || connection == .connected }
    /// Whether the viewer must connect an account before enabling this service.
    public var needsAccount: Bool { connection != .connected }
  }

  /// Registry load phase.
  public enum Phase: Hashable, Sendable {
    /// Currently loading.
    case loading
    /// Loaded successfully.
    case loaded
    /// Failed with an error message.
    case failed(String)
  }

  /// Current registry load phase.
  public var phase: Phase
  /// Services in server order.
  public var services: [Service]
  /// Count of selected services.
  public var selectedCount: Int

  /// Creates the launch services registry snapshot.
  public init(phase: Phase, services: [Service], selectedCount: Int) {
    self.phase = phase
    self.services = services
    self.selectedCount = selectedCount
  }

  /// Count of selected services still requiring account sign-in.
  public var needsSignInCount: Int {
    services.count { $0.isSelected && $0.connection != .connected }
  }

  /// Chip title summarizing selected count.
  public var chipTitle: String {
    selectedCount > 0 ? "MCPs \u{00B7} \(selectedCount)" : "MCPs"
  }
}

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
    ) { Self.entries(state, actions: actions) }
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
            ) { actions.toggle(service.id, !service.isSelected) }))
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
