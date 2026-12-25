import CryptoKit
public import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Inline segmented or searchable sheet picker for sandbox profiles.
public struct SandboxProfilePicker {
  let state: SandboxProfilesState
  let actions: SandboxProfilesActions
  /// Creates the sandbox profile picker.
  public init(state: SandboxProfilesState, actions: SandboxProfilesActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Builds the picker chip or inline segmented control.
  public func makeView(in context: NativeViewContext) -> NativeView {
    button(in: context) { _, _ in }
  }
  func button(
    in context: NativeViewContext,
    onOpen: @escaping @MainActor (NativeView, NativeViewContext) -> Void
  ) -> NativeView {
    if let choices = inlineChoices(in: context) { return choices }
    let button = ContentAction(state.label, symbol: "shippingbox", in: context) {
      context.presentSheet("Sandbox Profile", size: CGSize(width: 380, height: 390)) { sheet in
        let view = SandboxProfileList(state: state, actions: actions, close: sheet.dismiss)
          .makeView(in: sheet)
        onOpen(view, sheet)
        return view
      }
    }
    button.explain("Sandbox profile")
    button.describeContent("Sandbox profile, \(state.label)")
    return button.named("sandbox-profile")
  }
  private func inlineChoices(in context: NativeViewContext) -> NativeView? {
    let profiles = state.profiles
    guard !state.isLoading, state.error == nil, !state.hasMore, !state.isStale,
      (2...3).contains(profiles.count), Set(profiles.map(\.name)).count == profiles.count,
      profiles.allSatisfy({ !$0.name.isEmpty && $0.name.count <= 14 }),
      let selected = state.selected,
      let index = profiles.firstIndex(where: {
        $0.id == selected.id && $0.revision == selected.revision
      })
    else { return nil }
    let selection = NativeValue(
      { index },
      { if profiles.indices.contains($0) { actions.select(profiles[$0]) } })
    let segments = ContentSegments(
      "Sandbox profile", labels: profiles.map(\.name), selection: selection, in: context)
    #if os(macOS)
      if let picker = segments.content as? NSSegmentedControl {
        picker.controlSize = .small
        for (position, profile) in profiles.enumerated() where !profile.description.isEmpty {
          picker.setToolTip(profile.description, forSegment: position)
        }
      }
    #else
      (segments.content as? UISegmentedControl)?.apportionsSegmentWidthsByContent = true
    #endif
    return segments.contentSizeThatFits().width <= 250 ? segments.named("sandbox-profile") : nil
  }
}
struct SandboxProfileList {
  let state: SandboxProfilesState
  let actions: SandboxProfilesActions
  let close: () -> Void
  func makeView(in context: NativeViewContext) -> NativeView { ProfileResults(self, in: context) }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ProfileResults)?.refresh(self, in: context)
  }
}
private final class ProfileResults: NativeSlot {
  private let (search, area) = (NativeValue.local(""), NativeSlot())
  private var model: SandboxProfileList
  private var actions: SandboxProfilesActions { model.actions }
  private var state: SandboxProfilesState { model.state }
  init(_ model: SandboxProfileList, in context: NativeViewContext) {
    self.model = model
    super.init(frame: .zero)
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    if actions.search != nil {
      let field = ContentField("Search profiles", text: search, in: context)
      field.field.identify("sandbox-profile-search")
      stack.append(field)
    }
    stack.append(area, share: 1)
    content = stack
    refresh(model, in: context)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func refresh(_ next: SandboxProfileList, in context: NativeViewContext) {
    let previous = state
    model = next
    if area.content != nil && (previous == state || !search.value.isEmpty) { return }
    area.content = ObservedContent(
      { [search] in search.value.trimmedSpaces },
      { [weak self] text in
        guard let self else { return nil }
        guard !text.isEmpty, let find = actions.search else {
          return results(state.profiles, error: state.error, searching: false, in: context)
        }
        return ContentLoad(LoadingCaptionView(title: "Loading profiles…")) { [weak self] present in
          do { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(200))) } catch { return }
          let found = await find(text)
          guard let self, !Task.isCancelled else { return }
          switch found {
          case .success(let values):
            present(results(values, error: nil, searching: true, in: context))
          case .failure(let issue):
            present(results([], error: issue.message, searching: true, in: context))
          }
        }
      })
  }
  private func results(
    _ rows: [SandboxProfileOption], error: String?, searching: Bool, in context: NativeViewContext
  ) -> NativeView {
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.medium)
    for profile in rows {
      let item = NativeStack(
        .vertical, spacing: 2, views: [contentLabel(profile.name, font: context.font(.body))])
      if !profile.description.isEmpty {
        item.append(
          contentLabel(
            profile.description, font: context.font(.caption1), color: .secondaryText, lines: 2))
      }
      stack.append(
        PressableContent(item, label: profile.name, in: context) { [weak self] in
          self?.actions.select(profile)
          self?.model.close()
        })
    }
    if let error {
      stack.append(context.formDetail(error, color: Theme.failure.resolve(in: context)))
      if let retry = actions.retry, !searching {
        stack.append(ContentAction("Try Again", in: context, action: retry))
      }
    } else if !searching && state.isLoading {
      stack.append(LoadingCaptionView(title: "Loading profiles…"))
    } else if rows.isEmpty {
      stack.append(
        context.formDetail(
          searching ? "No matching profiles." : "No sandbox profiles available for this provider."))
    } else if !searching && state.hasMore {
      stack.append(context.formDetail("Showing the first profiles. Search to find others."))
    }
    return NativeScrollPane(content: stack)
  }
}
/// Picker for repositories and branches cloned into a new sandbox workspace.
public struct SandboxRepositoriesEditor {
  let state: SandboxRepositoriesState
  let actions: SandboxRepositoriesActions
  /// Creates the sandbox repositories editor.
  public init(state: SandboxRepositoriesState, actions: SandboxRepositoriesActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Builds the list of repositories to clone into the sandbox.
  public func makeView(in context: NativeViewContext) -> NativeView {
    RepositoryEditor(self, in: context)
  }
  /// Refreshes the mounted repository picker and its actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RepositoryEditor)?.refresh(self, in: context)
  }
}
private final class RepositoryEditor: NativeSlot {
  private var state: SandboxRepositoriesState
  private var actions: SandboxRepositoriesActions
  private var context: NativeViewContext
  private var url = ""
  private let urlField: ContentField
  private let add: ContentAction
  private let validation = NativeSlot()
  private var waiting = Set<String>()
  private var branchFields: [String: ContentField] = [:]
  private var notes: [String: NativeSlot] = [:]
  private var menus: [String: NativeSlot] = [:]
  private let warning = NativeSlot()
  init(_ model: SandboxRepositoriesEditor, in context: NativeViewContext) {
    (self.context, state, actions) = (context, model.state, model.actions)
    urlField = ContentField("Repository URL", value: "", in: context) { _ in }
    add = ContentAction("Add", symbol: "plus", in: context) {}
    super.init(frame: .zero)
    identify("sandbox-repositories")
    urlField.field.identify("sandbox-repository-url")
    add.identify("sandbox-repository-add")
    add.invoke = { [weak self] in self?.addURL() }
    urlField.onSubmit = add.invoke
    bindURL()
    rebuild()
    attachmentDidChange = { [weak self] attached in if attached { self?.requestBranches() } }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func refresh(_ model: SandboxRepositoriesEditor, in context: NativeViewContext) {
    let next = model.state
    let structureChanged =
      next.repos.map(\.url) != state.repos.map(\.url) || next.maxRepos != state.maxRepos
      || next.githubRepos != state.githubRepos || next.githubError != state.githubError
      || next.githubTruncated != state.githubTruncated || self.context.isDark != context.isDark
      || self.context.isEnabled != context.isEnabled
    (self.context, state, actions) = (context, next, model.actions)
    if structureChanged { rebuild() } else { refreshValues() }
    if isAttachedToWindow { requestBranches() }
  }
  private func bindURL() {
    urlField.update(value: url) { [weak self] in
      self?.url = $0
      self?.validate()
    }
  }
  private func rebuild() {
    branchFields.removeAll()
    notes.removeAll()
    menus.removeAll()
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.small, views: [warning])
    for repo in state.repos { stack.append(row(repo)) }
    if state.repos.count < state.maxRepos {
      if !state.repos.isEmpty { stack.append(contentDivider()) }
      addControls(to: stack)
    }
    let explanation =
      state.maxRepos > 1
      ? "Repositories are cloned side by side at startup. The agent starts in their parent folder or inside a single repository."
      : "The repository is cloned at startup and becomes the working directory."
    stack.append(caption(explanation + " Leave empty for a blank workspace."))
    content = stack
    refreshValues()
  }
  private func caption(_ text: String, failure: Bool = false) -> NativeView {
    contentLabel(
      text, font: context.font(.caption1),
      color: failure ? Theme.failure.resolve(in: context) : .secondaryText)
  }
  private func github(_ repo: SandboxRepoChoice) -> GithubRepoOption? {
    state.githubRepos.first { actions.isSameRepo($0.cloneURL, repo.url) }
  }
  private func row(_ repo: SandboxRepoChoice) -> NativeView {
    let option = github(repo)
    let name = option?.fullName ?? actions.repoName(repo.url)
    let title = contentLabel(name, font: context.font(.body), lines: 1)
    title.lineBreakMode = .byTruncatingMiddle
    title.explain(repo.url)
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    line.append(title, share: 1)
    if option != nil {
      let slot = NativeSlot()
      menus[repo.url] = slot
      line.append(slot)
    } else {
      let branch = ContentField("Default branch", value: repo.branch, in: context) { _ in }
      branch.field.describeContent("Branch for \(name)")
      branchFields[repo.url] = branch
      line.append(branch, fixed: 150)
    }
    line.append(
      ContentAction("Remove \(name)", symbol: "xmark", iconOnly: true, in: context) { [weak self] in
        guard let self else { return }
        actions.setRepos(state.repos.filter { $0.url != repo.url })
      })
    let note = NativeSlot()
    notes[repo.url] = note
    return NativeStack(.vertical, spacing: 2, views: [line, note]).named("sandbox-repository-row")
  }
  private func refreshValues() {
    warning.display(
      state.repos.count > state.maxRepos
        ? state.problem.map {
          contentCaption(
            $0, symbol: "exclamationmark.triangle.fill", in: context,
            color: Theme.warning.resolve(in: context))
        } : nil)
    urlField.setEditable(context.isEnabled)
    for repo in state.repos {
      if let option = github(repo) {
        menus[repo.url]?.content = branchMenu(repo, option)
      } else {
        branchFields[repo.url]?.update(value: repo.branch) { [weak self] in
          self?.setBranch(repo.url, $0)
        }
      }
      refreshNote(repo)
    }
    validate()
  }
  private func refreshNote(_ repo: SandboxRepoChoice) {
    let problem = actions.branchProblem(repo.url, repo.branch)
    notes[repo.url]?.display(
      (problem ?? state.notes[repo.url]).map { caption($0, failure: problem != nil) })
  }
  private func requestBranches() {
    guard let load = actions.loadBranches else { return }
    let names = Set(state.repos.compactMap { github($0)?.fullName })
    waiting.formIntersection(names)
    for name in names where state.branches[name] == nil && waiting.insert(name).inserted {
      load(name)
    }
  }
  private func branchMenu(_ repo: SandboxRepoChoice, _ option: GithubRepoOption) -> NativeView {
    let label = option.defaultBranch.map { "Default (\($0))" } ?? "Default branch"
    let menu = contentMenu(
      repo.branch.isEmpty ? label : repo.branch, symbol: "arrow.triangle.branch", iconOnly: false,
      in: context
    ) { [weak self] in
      guard let self else { return [] }
      var items: [TabMenuEntry] = [
        .action(.init(title: label) { [weak self] in self?.setBranch(repo.url, "") })
      ]
      guard let branches = state.branches[option.fullName] else {
        return items + [.action(.init(title: "Loading branches…", enabled: false) {})]
      }
      for branch in branches where branch != option.defaultBranch {
        let issue = actions.branchProblem(repo.url, branch)
        items.append(
          .action(
            .init(title: branch, help: issue, enabled: issue == nil) { [weak self] in
              self?.setBranch(repo.url, branch)
            }))
      }
      return items
    }
    menu.describeContent("Branch for \(option.fullName)")
    return menu
  }
  private func addControls(to stack: NativeStack) {
    let available = state.githubRepos.filter { option in
      !state.repos.contains { actions.isSameRepo($0.url, option.cloneURL) }
    }
    if !available.isEmpty {
      stack.append(
        contentMenu("Choose a Repository…", symbol: "chevron.down", iconOnly: false, in: context) {
          [weak self] in
          available.map { option in
            .action(
              .init(title: option.fullName, symbol: option.isPrivate ? "lock" : "book.closed") {
                [weak self] in
                guard let self, state.repos.count < state.maxRepos,
                  !state.repos.contains(where: { actions.isSameRepo($0.url, option.cloneURL) })
                else { return }
                actions.setRepos(state.repos + [SandboxRepoChoice(url: option.cloneURL)])
              })
          }
        }.named("sandbox-github-repos"))
      if state.githubTruncated {
        stack.append(
          caption("Showing your most recently pushed repositories. Paste a URL for another."))
      }
    }
    if let error = state.githubError {
      stack.append(
        caption(
          "Couldn't load your GitHub repositories (\(error)). Paste a repository URL below.",
          failure: true))
    }
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    line.append(urlField, share: 1)
    line.append(add)
    stack.append(line)
    stack.append(validation)
  }
  private var canAdd: Bool {
    context.isEnabled && !url.trimmedSpaces.isEmpty
      && actions.urlProblem(url, state.repos) == nil && state.repos.count < state.maxRepos
  }
  private func validate() {
    add.isEnabled = canAdd
    validation.display(actions.urlProblem(url, state.repos).map { caption($0, failure: true) })
  }
  private func addURL() {
    guard canAdd else { return }
    let next = state.repos + [SandboxRepoChoice(url: url.trimmedSpaces)]
    url = ""
    bindURL()
    validate()
    actions.setRepos(next)
  }
  private func setBranch(_ repository: String, _ branch: String) {
    guard let index = state.repos.firstIndex(where: { $0.url == repository }),
      state.repos[index].branch != branch
    else { return }
    state.repos[index].branch = branch
    refreshNote(state.repos[index])
    actions.setRepos(state.repos)
  }
}
/// MCP server row in the create-agent form.
nonisolated public struct AgentMCPServerForm: Hashable, Sendable, Identifiable {
  /// Transport used by the MCP server.
  public enum Transport: String, Hashable, Sendable, CaseIterable {
    case stdio, http
  }
  /// Stable row identifier.
  public var id = UUID()
  /// Server display name.
  public var name = ""
  /// Transport mode.
  public var transport = Transport.stdio
  /// Executable path or command (stdio).
  public var command = ""
  /// Space-separated arguments (stdio).
  public var arguments = ""
  /// `KEY=VALUE` lines (stdio).
  public var environment = ""
  /// Endpoint URL (http).
  public var url = ""
  /// `Name: value` header lines (http).
  public var headers = ""
  /// Creates an empty MCP server form row.
  public init() {}
}
/// Editable custom-agent form state.
nonisolated public struct AgentForm: Hashable, Sendable {
  /// Agent identifier using letters, numbers, hyphens, and underscores.
  public var name = ""
  /// Optional description.
  public var description = ""
  /// Agent instructions (`AGENTS.md`).
  public var instructions = ""
  /// Target harness identifier.
  public var harness: String
  /// Optional model override.
  public var model = ""
  /// Configured MCP servers.
  public var mcpServers: [AgentMCPServerForm] = []
  /// Creates an empty form targeting `harness`.
  public init(harness: String) { self.harness = harness }
}
/// Harness option available for custom agents.
nonisolated public struct AgentHarnessOption: Hashable, Sendable, Identifiable {
  /// Harness identifier.
  public let id: String
  /// Display label.
  public let label: String
  /// Creates a harness option.
  public init(id: String, label: String) { (self.id, self.label) = (id, label) }
}
/// Custom-agent creation and edit sheet supporting MCP servers and bundle import.
public struct CreateAgentSheet {
  private let harnesses: [AgentHarnessOption]
  private let title: String
  private let saveLabel: String
  private let notice: String?
  private let isSaving: Bool
  private let errorMessage: String?
  private let problem: @MainActor (AgentForm) -> String?
  private let save: @MainActor (AgentForm) -> Void
  private let importBundle: (@MainActor () -> Void)?
  private let cancel: @MainActor () -> Void
  /// Creates a custom-agent editor sheet with validation, save, and optional bundle import.
  public init(
    harnesses: [AgentHarnessOption], title: String = "Create Custom Agent",
    saveLabel: String = "Create", notice: String? = nil, isSaving: Bool = false,
    errorMessage: String? = nil, problem: @escaping @MainActor (AgentForm) -> String?,
    save: @escaping @MainActor (AgentForm) -> Void,
    importBundle: (@MainActor () -> Void)? = nil, cancel: @escaping @MainActor () -> Void
  ) {
    (self.harnesses, self.title, self.saveLabel, self.notice, self.isSaving) = (
      harnesses, title, saveLabel, notice, isSaving
    )
    (self.errorMessage, self.problem, self.save, self.importBundle, self.cancel) = (
      errorMessage, problem, save, importBundle, cancel
    )
  }
  /// Mounts the editor for this agent.
  public func makeView(in context: NativeViewContext) -> NativeView {
    ContentFormHost(self) { input in
      let form = NativeValue.local(AgentForm(harness: harnesses.first?.id ?? ""))
      let page = PageSheet(
        title, action: saveLabel, identifier: "create-agent-submit", in: context,
        cancel: { input.value.cancel() },
        submit: {
          let current = input.value
          guard !current.isSaving, current.problem(form.value) == nil else { return }
          current.save(form.value)
        })
      page.validate {
        let current = input.value
        let problem = current.problem(form.value)
        return .init(
          enabled: problem == nil, busy: current.isSaving, canCancelWhileBusy: true, reason: problem
        )
      }
      page.fields.setViews([
        ObservedContent { input.value.notice.map { context.formDetail($0) } },
        ObservedContent(
          { input.value.isSaving },
          { saving in
            Self.fields(
              input, form: form, in: context.setting(\.isEnabled, context.isEnabled && !saving))
          }),
        ObservedContent {
          let current = input.value
          let problem = form.value.name.isEmpty ? nil : current.problem(form.value)
          guard let message = current.errorMessage ?? problem else { return nil }
          let tint = current.errorMessage == nil ? Theme.warning : Theme.failure
          return contentCaption(
            message, symbol: "exclamationmark.triangle.fill", in: context,
            color: tint.resolve(in: context), selectable: true
          ).named("create-agent-error")
        },
      ])
      return page.named("create-agent-sheet")
    }
  }
  /// Updates the saving state without clearing the form on a recoverable error.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ContentFormHost<Self>)?.input.value = self
  }
  private static func fields(
    _ input: NativeValue<Self>, form: NativeValue<AgentForm>, in ctx: NativeViewContext
  ) -> NativeView {
    vCol(
      Theme.Spacing.medium,
      [
        ctx.formSection(views: [
          ContentField("Name", text: form.name, in: ctx).named("create-agent-name"),
          ContentField("Description (optional)", text: form.description, in: ctx),
          ObservedContent(
            { input.value.harnesses },
            {
              ctx.formChoice(
                "Harness", selection: form.harness, options: $0.map { ($0.id, $0.label) },
                identifier: "create-agent-harness")
            }), ContentField("Model", text: form.model, in: ctx).named("create-agent-model"),
        ]),
        ctx.formSection(
          "Instructions",
          views: [
            ContentField("Instructions", text: form.instructions, lines: 4...12, in: ctx)
              .named("create-agent-instructions")
          ]),
        ctx.formSection(
          "MCP Servers",
          views: [
            ObservedContent(
              { form.value.mcpServers.map(\.id) },
              { ids in
                vCol(
                  Theme.Spacing.medium,
                  ids.compactMap { id in
                    form.value.mcpServers.first(where: { $0.id == id }).map {
                      serverRow($0, form: form, in: ctx)
                    }
                  })
              }),
            ContentAction("Add MCP Server", symbol: "plus", in: ctx) {
              form.value.mcpServers.append(AgentMCPServerForm())
            }.named("create-agent-add-mcp"),
          ]),
        ObservedContent(
          { input.value.importBundle != nil },
          {
            $0
              ? ContentAction("Import Bundle\u{2026}", symbol: "square.and.arrow.down", in: ctx) {
                input.value.importBundle?()
              }.named("create-agent-import") : nil
          }),
      ])
  }
  private static func serverRow(
    _ initial: AgentMCPServerForm, form: NativeValue<AgentForm>, in ctx: NativeViewContext
  ) -> NativeView {
    let id = initial.id
    let server = NativeValue(
      { form.value.mcpServers.first { $0.id == id } ?? initial },
      { value in
        if let index = form.value.mcpServers.firstIndex(where: { $0.id == id }) {
          form.value.mcpServers[index] = value
        }
      })
    let row = NativeStack.spread(
      ContentField("Server name", text: server.name, in: ctx),
      [
        ContentAction("Remove", symbol: "trash", iconOnly: true, in: ctx) {
          form.value.mcpServers.removeAll { $0.id == id }
        }.named("create-agent-remove-mcp")
      ], alignment: .fill)
    let transport = ctx.formChoice(
      "Transport", selection: server.transport,
      options: [(.stdio, "Local (stdio)"), (.http, "HTTP")], identifier: "create-agent-transport")
    let details = ObservedContent(
      { server.value.transport },
      {
        switch $0 {
        case .stdio:
          vCol(
            Theme.Spacing.small,
            [
              ContentField("Command", text: server.command, in: ctx),
              ContentField("Arguments", text: server.arguments, in: ctx),
              ContentField(
                "KEY=value, one per line", text: server.environment, lines: 1...5, in: ctx),
            ])
        case .http:
          vCol(
            Theme.Spacing.small,
            [
              ContentField("https://example.com/mcp", text: server.url, in: ctx),
              ContentField(
                "Authorization: Bearer …, one per line", text: server.headers, lines: 1...5, in: ctx
              ),
            ])
        }
      })
    return vCol(Theme.Spacing.small, [row, transport, details])
  }
}
/// Live inventory and tools from a locally installed compute provider.
public struct RemoteHostInventory: Sendable {
  /// Tool action available for a specific host.
  public struct Tool: Identifiable, Sendable {
    /// Identifier understood by the launcher.
    public let id: String
    let title: String
    let confirmation: String?
    /// Creates a tool menu item with an optional confirmation prompt.
    public init(id: String, title: String, confirmation: String? = nil) {
      (self.id, self.title, self.confirmation) = (id, title, confirmation)
    }
  }
  /// Latest status report from the instance provider.
  nonisolated public struct Status: Equatable, Sendable {
    let state: String
    let hostname: String?
    let region: String?
    let type: String?
    let launched: String?
    let shutdown: String?
    /// Creates a status report using the provider's state and timestamps.
    public init(
      state: String, hostname: String? = nil, region: String? = nil, type: String? = nil,
      launched: String? = nil, shutdown: String? = nil
    ) {
      (self.state, self.hostname, self.region, self.type, self.launched, self.shutdown) = (
        state, hostname, region, type, launched, shutdown
      )
    }
  }
  /// Independent sources for configured aliases and SSH config file timestamps.
  nonisolated public struct AliasDiscovery: Sendable {
    let configured: @Sendable () async throws -> Set<String>
    let sshFiles: @Sendable () async throws -> [String: Date]
    /// Creates an alias discovery source.
    public init(
      configured: @escaping @Sendable () async throws -> Set<String>,
      sshFiles: @escaping @Sendable () async throws -> [String: Date]
    ) { (self.configured, self.sshFiles) = (configured, sshFiles) }
  }
  /// Saved local-to-remote port mapping.
  nonisolated public struct PortMapping: Identifiable, Sendable {
    /// Remote service port.
    public let id: UInt16
    let local: UInt16
    /// Creates a saved port mapping.
    public init(local: UInt16, remote: UInt16) { (id, self.local) = (remote, local) }
  }
  /// Settings shared across provider instances on this machine.
  public struct Preferences: Sendable {
    let fields: [String: String]
    let access: @Sendable (String, String?) async throws -> String
    /// Creates provider preferences backed by a read/write accessor (`nil` reads).
    public init(
      fields: [String: String], access: @escaping @Sendable (String, String?) async throws -> String
    ) { (self.fields, self.access) = (fields, access) }
  }
  /// Live resource gauge reading (CPU percentage or memory bytes).
  nonisolated public struct Resource: Identifiable, Sendable {
    /// Displayed resource label.
    public let id: String
    let used: Double
    let total: Double
    /// Creates a resource reading.
    public init(name: String, used: Double, total: Double) {
      (id, self.used, self.total) = (name, used, total)
    }
    var display: String {
      if id == "CPU" { return (used / 100).formatted(.percent.precision(.fractionLength(0))) }
      let bytes: (Double) -> String = {
        Int64(clamping: UInt64(min(max($0, 0), Double(Int64.max))))
          .formatted(.byteCount(style: .memory))
      }
      return "\(bytes(used)) / \(bytes(total))"
    }
  }
  let aliases: AliasDiscovery?
  let discover: @Sendable () async throws -> [String: String]
  let status: @Sendable (String) async throws -> Status
  let portHistory: (@Sendable (String) async throws -> [PortMapping])?
  let resources: (@Sendable (String) async throws -> [Resource])?
  let preferences: Preferences?
  let tools: [Tool]
  /// Creates an inventory that discovers instance selectors and queries them independently.
  public init(
    tools: [Tool], preferences: Preferences? = nil, aliases: AliasDiscovery? = nil,
    portHistory: (@Sendable (String) async throws -> [PortMapping])? = nil,
    resources: (@Sendable (String) async throws -> [Resource])? = nil,
    discover: @escaping @Sendable () async throws -> [String: String],
    status: @escaping @Sendable (String) async throws -> Status
  ) {
    (self.aliases, self.portHistory, self.resources, self.preferences) = (
      aliases, portHistory, resources, preferences
    )
    (self.tools, self.discover, self.status) = (tools, discover, status)
  }
}
@Observable final class RemoteHostReadings {
  let aliases = RemoteHostAliasReadings()
  var discovered: [String: String]
  @ObservationIgnored private var readings: [String: RemoteHostReading] = [:]
  var reports: [String: RemoteHostInventory.Status] { readings.compactMapValues(\.report) }
  var failures: [String: String] { readings.compactMapValues(\.failure) }
  private(set) var discoveryError: String?
  private(set) var updated: Date?
  private(set) var refreshing = false
  init(known: [String: String]) { discovered = known }
  func reading(for name: String) -> RemoteHostReading {
    if let current = readings[name] { return current }
    let current = RemoteHostReading()
    readings[name] = current
    return current
  }
  func refresh(_ inventory: RemoteHostInventory, historical: Set<String>) async {
    guard !refreshing, !Task.isCancelled else { return }
    refreshing = true
    defer { refreshing = false }
    do {
      let names = try await inventory.discover()
      guard !Task.isCancelled else { return }
      if discovered != names { discovered = names }
      discoveryError = nil
    } catch { discoveryError = error.localizedDescription }
    if let sources = inventory.aliases { await aliases.refresh(sources) }
    guard !Task.isCancelled else { return }
    let candidates = historical.union(discovered.keys)
    readings = readings.filter { candidates.contains($0.key) }
    aliases.match(reports: reports, failures: failures)
    await withTaskGroup(of: Void.self) { group in
      for (index, name) in candidates.sorted().enumerated() {
        if index >= 2 { await group.next() }
        guard !Task.isCancelled else {
          group.cancelAll()
          return
        }
        let row = reading(for: name)
        group.addTask {
          let result: Result<RemoteHostInventory.Status, any Error>
          do { result = .success(try await inventory.status(name)) } catch {
            result = .failure(error)
          }
          await row.receive(result)
        }
      }
    }
    if !Task.isCancelled {
      aliases.match(reports: reports, failures: failures)
      updated = .now
    }
  }
}
@Observable final class RemoteHostReading {
  private(set) var report: RemoteHostInventory.Status?
  private(set) var failure: String?
  func receive(_ result: Result<RemoteHostInventory.Status, any Error>) {
    guard !Task.isCancelled else { return }
    switch result {
    case .success(let next):
      if report != next { report = next }
      if failure != nil { failure = nil }
    case .failure(let error):
      let message = error.localizedDescription
      if failure != message { failure = message }
    }
  }
}
struct RemoteHostAlias: Identifiable, Equatable {
  enum SSHState: Equatable {
    case available, archived, missing, unknown
  }
  let id: String
  let state: SSHState
}
@Observable final class RemoteHostAliasReadings {
  private var configured: Set<String> = []
  private var files: [String: Date] = [:]
  private(set) var configError: String?
  private(set) var sshError: String?
  private(set) var byHost: [String: RemoteHostAlias] = [:]
  private(set) var unmatched: [RemoteHostAlias] = []
  func matching(_ term: String) -> [RemoteHostAlias] {
    term.isEmpty ? unmatched : unmatched.filter { $0.id.localizedCaseInsensitiveContains(term) }
  }
  func refresh(_ sources: RemoteHostInventory.AliasDiscovery) async {
    do {
      let labels = try await sources.configured()
      guard !Task.isCancelled else { return }
      (configured, configError) = (labels, nil)
    } catch { configError = error.localizedDescription }
    do {
      let dates = try await sources.sshFiles()
      guard !Task.isCancelled else { return }
      (files, sshError) = (dates, nil)
    } catch { sshError = error.localizedDescription }
  }
  func match(
    reports: [String: RemoteHostInventory.Status], failures: [String: String], now: Date = .now
  ) {
    var selectors: [String: [String]] = [:]
    for (name, report) in reports {
      if let host = report.hostname { selectors[host, default: []].append(name) }
    }
    var matched: [String: RemoteHostAlias] = [:]
    var remaining: [RemoteHostAlias] = []
    for name in configured.union(files.keys).sorted() {
      let state: RemoteHostAlias.SSHState =
        if let modified = files[name] {
          now.timeIntervalSince(modified) > 10 * 24 * 3600 ? .archived : .available
        } else { sshError == nil ? .missing : .unknown }
      let alias = RemoteHostAlias(id: name, state: state)
      if let candidates = selectors[name], candidates.count == 1, let selector = candidates.first,
        failures[selector] == nil
      {
        matched[selector] = alias
      } else {
        remaining.append(alias)
      }
    }
    if byHost != matched { byHost = matched }
    if unmatched != remaining { unmatched = remaining }
  }
}
/// Operation executed on a specific provider instance.
public enum RemoteHostOperation: Codable, Equatable, Sendable {
  /// Starts an instance of this type and connects Omni.
  case launch(String)
  /// Restarts the instance, preserving its known type when available.
  case restart(String?)
  /// Applies a provider extension period.
  case extend(String)
  /// Stops the provider machine gracefully.
  case stop
  /// Starts the existing machine and connects Omni.
  case start(String?)
  /// Starts the machine without registering Omni.
  case powerOn(String?)
  /// Opens a loopback-only SSH port forward while Omni runs.
  case forward(local: UInt16, remote: UInt16, reverse: Bool)
  /// Connects Omni to an already running machine.
  case connect
  /// Runs one installed provider tool.
  case tool(id: String, title: String)
  var label: String {
    switch self {
    case .launch: "Launch"
    case .restart: "Restart"
    case .extend: "Extend"
    case .start: "Start and connect"
    case .powerOn: "Start"
    case .forward: "Forward port"
    case .connect: "Connect Omni"
    case .stop: "Stop"
    case .tool(_, let title): title
    }
  }
  var instanceType: String? {
    switch self {
    case .launch(let size): size
    case .start(let size), .powerOn(let size), .restart(let size): size
    default: nil
    }
  }
  var detail: String? {
    switch self {
    case .launch(let size), .extend(let size): size
    case .restart(let size), .powerOn(let size), .start(let size): size
    case .forward(let local, let remote, let reverse):
      reverse ? "Host \(remote) → Mac \(local)" : "Mac \(local) → host \(remote)"
    case .stop, .tool, .connect: nil
    }
  }
}
/// Metadata reported by a local host CLI terminal.
public enum RemoteHostEvent: Sendable {
  /// SSH reached this hostname.
  case hostname(String)
  /// Local command exited with this status code.
  case exited(UInt32?)
}
struct RemoteHostRecord: Identifiable, Codable {
  let id: UUID
  let serverKey: String
  let provider: String
  let name: String
  let operation: RemoteHostOperation
  let date: Date
  var hostname: String?
  var exitCode: UInt32?
  var couldNotStart = false
  var displayName: String { name.isEmpty ? "Default instance" : name }
  func status(active: Bool) -> String {
    if couldNotStart { return "Couldn’t start" }
    if let exitCode { return exitCode == 0 ? "Completed" : "Failed (exit \(exitCode))" }
    if active { return hostname == nil ? "In progress" : "SSH connected" }
    return "Terminal ended"
  }
}
@Observable final class RemoteHostTerminal: Identifiable {
  let id: UUID
  let content: NativeView
  var presentedBy: UUID?
  init(id: UUID, content: NativeView) { (self.id, self.content) = (id, content) }
}
/// Tracks recently launched remote hosts per server.
@Observable public final class RemoteHostLaunchHistory {
  /// Shared history across the Mac app's server windows.
  public static let shared = RemoteHostLaunchHistory()
  private let defaults: UserDefaults
  private let key = "omnigent.remoteHostOperations.v1"
  private var records: [RemoteHostRecord] = []
  private(set) var terminals: [UUID: RemoteHostTerminal] = [:]
  private(set) var storageError: String?
  /// Reads previously recorded operations from `defaults`.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let data = defaults.data(forKey: key) {
      do { records = try PropertyListDecoder().decode([RemoteHostRecord].self, from: data) } catch {
        storageError = "Couldn’t read host history. \(error.localizedDescription)"
      }
    }
  }
  func records(for server: URL) -> [RemoteHostRecord] {
    let key = Self.serverKey(server)
    return records.filter { $0.serverKey == key }
  }
  func start(
    _ operation: RemoteHostOperation, name: String, server: URL, provider: RemoteHostProvider
  ) throws -> RemoteHostTerminal {
    if records.contains(where: { record in
      guard record.provider == provider.name, record.name == name,
        record.exitCode == nil, terminals[record.id] != nil
      else { return false }
      switch (record.operation, operation) {
      case (
        .forward(let local, let remote, let reverse),
        .forward(let otherLocal, let otherRemote, let otherReverse)
      ):
        return reverse == otherReverse && (reverse ? remote == otherRemote : local == otherLocal)
      case (.forward, _), (_, .forward), (.tool, _), (_, .tool): return false
      case (.extend, .extend): return true
      case (.extend, _), (_, .extend): return false
      default: return record.hostname == nil
      }
    }) {
      throw BusyInstance()
    }
    let record = RemoteHostRecord(
      id: UUID(), serverKey: Self.serverKey(server), provider: provider.name, name: name,
      operation: operation, date: .now)
    records.insert(record, at: 0)
    save()
    do {
      let view = try provider.run(operation, name, server) { [weak self] in
        self?.received($0, id: record.id)
      }
      let terminal = RemoteHostTerminal(id: record.id, content: view)
      if records.first(where: { $0.id == record.id })?.exitCode == nil {
        terminals[record.id] = terminal
      }
      return terminal
    } catch {
      if let index = records.firstIndex(where: { $0.id == record.id }) {
        records[index].couldNotStart = true
        save()
      }
      throw error
    }
  }
  func end(_ id: UUID) { terminals.removeValue(forKey: id) }
  private func received(_ event: RemoteHostEvent, id: UUID) {
    guard let index = records.firstIndex(where: { $0.id == id }) else { return }
    switch event {
    case .hostname(let value): records[index].hostname = value
    case .exited(let code):
      records[index].exitCode = code
      Task { @MainActor in self.end(id) }
    }
    save()
  }
  private struct BusyInstance: LocalizedError {
    var errorDescription: String? { "An operation is already in progress on this instance." }
  }
  private func save() {
    guard storageError == nil else { return }
    do { defaults.set(try PropertyListEncoder().encode(records), forKey: key) } catch {
      storageError = "Couldn’t save host history. \(error.localizedDescription)"
    }
  }
  private static func serverKey(_ server: URL) -> String {
    Data(SHA256.hash(data: Data(server.absoluteString.utf8))).base64EncodedString()
  }
}
