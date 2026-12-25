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
    (self.folder, self.recentFolders, self.isSandbox, self.repositories, self.profiles) = (
      folder, recentFolders, isSandbox, repositories, profiles
    )
    (self.offersWorktrees, self.worktrees, self.worktree, self.harnessNotice, self.setUpName) = (
      offersWorktrees, worktrees, worktree, harnessNotice, setUpName
    )
    (self.isPlanMode, self.defaultBaseBranch) = (isPlanMode, defaultBaseBranch)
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
  private let notices = NativeSlot()
  private let chips = FlowLayout(spacing: Theme.Spacing.small)
  private let name: ContentField
  private var (integrated, showsName) = (false, false)
  private let (branch, base) = (NativeValue.local(""), NativeValue.local(""))
  private weak var repositories: NativeView?
  private weak var profiles: NativeView?
  private var pickerContext: NativeViewContext?
  init(_ value: NewSessionOptionsBar, in context: NativeViewContext) {
    (self.context, options, actions) = (context, value.options, value.actions)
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
      let row: NativeView =
        showsName
        ? ContentPair(
          chips,
          hRow(
            Theme.Spacing.extraSmall,
            [contentIcon("pencil", size: 13), SizedContent(name, width: 120, height: 18)]),
          minimumLeading: 240, spacing: Theme.Spacing.small) : chips
      let tray = vCol(
        0,
        insets: .init(
          top: 8, leading: Theme.Spacing.medium, bottom: 7, trailing: Theme.Spacing.medium), [row])
      installPlatformTray(on: tray)
      choices = tray
    } else {
      let flow = FlowLayout(spacing: Theme.Spacing.small, views: [chips])
      if showsName { flow.addSubview(SizedContent(name, width: 170)) }
      choices = flow
    }
    content = vCol(Theme.Spacing.small, [notices, choices])
  }
  func refresh(_ next: NewSessionOptionsBar, in context: NativeViewContext, initial: Bool = false) {
    let previous = options
    (actions, options, self.context) = (next.actions, next.options, context)
    self.context.presentationAnchor = self
    if initial || integrated != next.integrated || showsName != (actions.setName != nil) {
      (integrated, showsName) = (next.integrated, actions.setName != nil)
      layoutChoices()
    }
    name.update(value: options.name) { [weak self] in self?.actions.setName?($0) }
    name.setEditable(context.isEnabled)
    refreshPlatformTray()
    if let pickerContext {
      if let repositories, let changes = actions.repositories {
        SandboxRepositoriesEditor(state: options.repositories, actions: changes)
          .update(repositories, in: pickerContext)
      }
      if let profiles, let state = options.profiles, let changes = actions.profiles {
        SandboxProfileList(state: state, actions: changes, close: pickerContext.dismiss)
          .update(profiles, in: pickerContext)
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
        newSessionProjectMenu(
          project: options.project, projects: options.projects,
          select: { [weak self] in self?.actions.selectProject?($0) }, in: context))
    }
    if let mcp = options.mcpServices, let mcpActions = actions.mcpServices {
      chips.addSubview(mcpLaunchMenu(mcp, actions: mcpActions, in: context))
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
      (name.field.isBordered, name.field.isBezeled, name.field.drawsBackground, name.field.font) = (
        !integrated, !integrated, !integrated, context.font(integrated ? .callout : .body)
      )
    }
    private func installPlatformTray(on tray: NativeStack) {
      let surface = NewSessionSurface(.workspace, in: context)
      (tray.backdrop, traySurface) = (surface, surface)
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
    (notices.isHidden, notices.content) = (messages.subviews.isEmpty, messages)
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
      return items
        + options.offeredFolders.map { folder in
          .action(.init(title: folder) { [weak self] in self?.actions.selectFolder?(folder) })
        }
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
      return items
        + options.worktrees.map { tree in
          let label = tree.branch ?? URL(filePath: tree.path).lastPathComponent
          return .action(
            .init(title: label) { [weak self] in self?.actions.selectWorktree?(.existing(tree)) })
        }
    }
    menu.explain("Work in the folder, a new worktree branch, or an existing worktree")
    return menu.named("new-session-worktree")
  }
  private func openBranch() {
    if case .new(let current, let initial) = options.worktree {
      (branch.value, base.value) = (current, initial)
    } else if base.value.isEmpty {
      base.value = options.defaultBaseBranch.trimmedSpaces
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
      let editor = SandboxRepositoriesEditor(state: options.repositories, actions: changes)
        .makeView(in: sheet)
      (pickerContext, repositories) = (sheet, editor)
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
    let name = branch.trimmedSpaces
    return isValidBranch?(name) ?? !name.isEmpty
  }
  func makeView(in context: NativeViewContext) -> NativeView {
    let page = PageSheet(
      "New Branch", action: "Use Branch", identifier: "new-session-use-branch", in: context,
      cancel: cancel
    ) {
      guard isBranchValid else { return }
      use(.new(branch: branch.trimmedSpaces, base: base.trimmedSpaces))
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
  ) { (self.toggle, self.reload) = (toggle, reload) }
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
      (self.id, self.title, self.description, self.connection, self.isSelected) = (
        id, title, description, connection, isSelected
      )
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
    (self.phase, self.services, self.selectedCount) = (phase, services, selectedCount)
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
private func mcpLaunchMenu(
  _ state: McpLaunchServices, actions: McpLaunchActions, in context: NativeViewContext
) -> NativeView {
  let needs = state.needsSignInCount
  let title = needs > 0 ? "\(state.chipTitle) · \(needs) needs sign-in" : state.chipTitle
  let menu = contentMenu(
    title, symbol: needs > 0 ? "exclamationmark.triangle.fill" : "powerplug", iconOnly: false,
    in: context
  ) {
    var items: [TabMenuEntry] = [.action(.init(title: "Tools for this session", enabled: false) {})]
    switch state.phase {
    case .loading: items.append(.action(.init(title: "Loading MCP services…", enabled: false) {}))
    case .failed(let message):
      items += [
        .action(.init(title: message, enabled: false) {}),
        .action(.init(title: "Retry", run: actions.reload)),
      ]
    case .loaded where state.services.isEmpty:
      items.append(
        .action(
          .init(title: "No managed services are available for your account.", enabled: false) {}))
    case .loaded:
      items += state.services.map { service in
        .action(
          .init(
            title: "\(service.title) · \(service.status)",
            symbol: service.isSelected ? "checkmark" : nil,
            identifier: "new-session-mcp-\(service.id)",
            help: service.description ?? service.title, enabled: service.canToggle
          ) { actions.toggle(service.id, !service.isSelected) })
      }
      if let signIn = actions.signIn, state.services.contains(where: \.needsAccount) {
        items += [
          .divider,
          .action(
            .init(
              title: "Sign In on the Web…", symbol: "safari", identifier: "new-session-mcp-sign-in",
              run: signIn)),
        ]
      }
    }
    return items
  }
  menu.explain(needs > 0 ? "\(needs) MCP services need sign-in" : "MCP services")
  menu.describeContent(
    "MCP services: \(state.selectedCount) selected" + (needs > 0 ? ", \(needs) needs sign-in" : ""))
  return menu.named("new-session-mcp-services")
}
/// Host directory listing alias backed by `HostDirectoryListing`.
public typealias FolderListing = OmnigentCoreFFI.HostDirectoryListing
nonisolated extension HostDirectoryListing {
  /// Single directory entry alias.
  public typealias Entry = CreationWorkspace
  /// Subfolders contained in this directory.
  public var folders: [CreationWorkspace] {
    get { directories }
    set { directories = newValue }
  }
  /// Creates a directory listing with path, parent, and folders.
  public init(path: String?, parent: String?, folders: [CreationWorkspace]) {
    self.init(path: path, parent: parent, directories: folders)
  }
  var visibleFolders: [Entry] {
    if let path, Self.isInDotFolder(path) { return folders }
    return folders.filter { !$0.name.hasPrefix(".") }
  }
  static func isInDotFolder(_ path: String) -> Bool {
    path.split(separator: "/").contains { $0.hasPrefix(".") && $0 != "." && $0 != ".." }
  }
}
/// Error returned when reading a host folder fails.
nonisolated public struct FolderBrowseError: Error, Hashable, Sendable {
  /// Displayable failure message.
  public var message: String
  /// Creates a browse error with the display message.
  public init(message: String) { self.message = message }
}
struct FolderBrowserView {
  let initialPath: String?
  let load: @MainActor (String?) async -> Result<FolderListing, FolderBrowseError>
  let choose: @MainActor (String) -> Void
  let cancel: @MainActor () -> Void
  func makeView(in context: NativeViewContext) -> NativeView {
    HostFolderBrowser(self, in: context)
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? HostFolderBrowser)?.update(self, in: context)
  }
}
private final class HostFolderBrowser: NativeSlot {
  private var source: FolderBrowserView
  private var context: NativeViewContext
  private var (listing, selection, error): (FolderListing?, String?, String?) = (nil, nil, nil)
  private var pending: Task<Void, Never>?
  private let list = NativeSlot()
  private let enclosingFolder: ContentAction
  private let openPath: ContentAction
  private let choose: ContentAction
  private let path: ContentField
  private let current: ContentLabel
  private var typedPath = ""
  private var chosenPath: String? { selection ?? listing?.path }
  init(_ source: FolderBrowserView, in context: NativeViewContext) {
    (self.context, self.source) = (context, source)
    (enclosingFolder, openPath, choose) = (
      ContentAction("Up", symbol: "chevron.up", iconOnly: true, in: context) {},
      ContentAction("Go", in: context) {}, ContentAction("Choose", in: context) {}
    )
    path = ContentField("/path/on/the/host", value: "", in: context) { _ in }
    current = contentLabel("", font: context.font(.caption1), color: .secondaryText, lines: 1)
    super.init(frame: .zero)
    let stack = vCol(
      Theme.Spacing.medium, insets: .init(Theme.Spacing.extraLarge),
      [
        contentLabel("Choose a Folder", font: context.font(.title2, weight: .semibold)),
        pathHeader(),
      ])
    stack.append(list, share: 1)
    let cancel = ContentAction("Cancel", in: context) { [weak self] in self?.source.cancel() }
    choose.invoke = { [weak self] in
      guard let self, let chosenPath, pending == nil, error == nil else { return }
      self.source.choose(chosenPath)
    }
    cancel.setKeyEquivalent("\u{1b}")
    choose.setKeyEquivalent("\r")
    current.lineBreakMode = .byTruncatingMiddle
    stack.append(NativeStack.spread(current, [cancel, choose.named("folder-browser-choose")]))
    content = stack
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        if listing == nil, pending == nil { open(self.source.initialPath) }
      } else {
        pending?.cancel()
        pending = nil
      }
    }
    refreshActions()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  private func pathHeader() -> NativeView {
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    enclosingFolder.invoke = { [weak self] in
      if let parent = self?.listing?.parent { self?.open(parent) }
    }
    enclosingFolder.explain("Enclosing folder")
    header.append(enclosingFolder.named("folder-browser-up"))
    path.field.identify("folder-browser-path")
    path.field.describeContent("Path")
    path.update(value: "") { [weak self] in
      self?.typedPath = $0
      self?.refreshActions()
    }
    openPath.invoke = { [weak self] in self?.openTypedPath() }
    path.onSubmit = openPath.invoke
    header.append(path, share: 1)
    header.append(openPath)
    return header
  }
  func update(_ next: FolderBrowserView, in context: NativeViewContext) {
    let changed = source.initialPath != next.initialPath
    (source, self.context) = (next, context)
    if changed { open(next.initialPath) }
  }
  private func refreshActions() {
    current.setContent(chosenPath ?? "")
    (choose.isEnabled, enclosingFolder.isEnabled, openPath.isEnabled) = (
      chosenPath != nil && pending == nil && error == nil,
      listing?.parent != nil && pending == nil, typedPath.hasPrefix("/") && pending == nil
    )
  }
  private func openTypedPath() {
    let target = typedPath.trimmed
    if target.hasPrefix("/") { open(target) }
  }
  private func open(_ path: String?) {
    pending?.cancel()
    let trimmed = path?.trimmed
    let target = trimmed?.isEmpty == true ? nil : trimmed
    (list.content, error) = (LoadingCaptionView(title: "Reading folder…"), nil)
    pending = Task { [weak self, load = source.load] in
      let result = await load(target)
      guard let self, !Task.isCancelled else { return }
      pending = nil
      switch result {
      case .success(let value):
        let folders = value.visibleFolders
        (listing, selection, typedPath) = (value, nil, value.path ?? "")
        self.path.update(value: typedPath) { [weak self] in
          self?.typedPath = $0
          self?.refreshActions()
        }
        list.content =
          folders.isEmpty
          ? contentCaption("No Folders", symbol: "folder", in: context)
          : HostFolderListView(
            folders: folders,
            select: { [weak self] in
              self?.selection = $0
              self?.refreshActions()
            }, open: { [weak self] in self?.open($0) })
      case .failure(let failure):
        error = failure.message
        list.content = contentCaption(
          "Cannot Read Folder\n\(failure.message)", symbol: "exclamationmark.triangle",
          in: context, color: Theme.failure.resolve(in: context))
      }
      refreshActions()
    }
    refreshActions()
  }
}
private final class HostFolderListView: NativeLayoutView {
  let list: NativeListView<Int, String>
  private let entriesByPath: [String: FolderListing.Entry]
  init(
    folders: [FolderListing.Entry], select: @escaping (String?) -> Void,
    open: @escaping (String) -> Void
  ) {
    list = NativeListView(
      style: platformValue(mac: .inset, ios: .plain), scrolls: true,
      rowHeight: .fixed(platformValue(mac: 24, ios: 44)))
    entriesByPath = Dictionary(
      folders.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    super.init(frame: .zero)
    (list.selectionMode, list.activationPolicy, list.activatesOnReturn) = (
      .single(allowsEmpty: true), .doubleClick, true
    )
    list.onSelectionChanged = { select($0.first) }
    list.onActivate = { path, _ in open(path) }
    list.tableView.configureAccessibility(label: "Folders")
    list.makeRow = { _ in FolderRowView(frame: .zero) }
    list.configureRow = { [weak self] view, path, _ in
      if let cell = view as? FolderRowView, let entry = self?.entriesByPath[path] {
        cell.show(entry)
      }
    }
    addSubview(list)
    list.apply(rows: folders.map(\.path), forceReload: true)
    list.scrollToTop()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
private final class FolderRowView: NativeLayoutView {
  private let row = NativeStack(
    .horizontal, spacing: Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.small, vertical: 0), alignment: .center)
  private let label = NativeLabel("", lines: 1)
  override init(frame: CGRect) {
    super.init(frame: frame)
    row.append(NativeIcon(symbol: "folder", pointSize: 15, tintColor: .controlAccent))
    row.append(label, share: 1)
    row.append(NativeIcon(symbol: "chevron.right", pointSize: 11, tintColor: .tertiaryLabel))
    addSubview(row)
  }
  func show(_ entry: FolderListing.Entry) {
    label.value = entry.name
    identify("folder-browser-row-\(entry.name)")
  }
}
