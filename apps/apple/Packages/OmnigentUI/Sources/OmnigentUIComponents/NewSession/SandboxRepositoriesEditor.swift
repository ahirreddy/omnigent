import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The web's sandbox repository picker: each chosen repository with its branch (a menu of the
/// GitHub branches, or a field) and a remove button, then the caller's GitHub repositories and
/// a URL field to add another, up to the provider's limit.
public struct SandboxRepositoriesEditor {
  let state: SandboxRepositoriesState
  let actions: SandboxRepositoriesActions

  /// Creates the editor.
  public init(state: SandboxRepositoriesState, actions: SandboxRepositoriesActions) {
    self.state = state
    self.actions = actions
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
  private let validation = NativeSlot(frame: .zero)
  private var waiting = Set<String>()
  private var branchFields: [String: ContentField] = [:]
  private var notes: [String: NativeSlot] = [:]
  private var menus: [String: NativeSlot] = [:]
  private let warning = NativeSlot(frame: .zero)

  init(_ model: SandboxRepositoriesEditor, in context: NativeViewContext) {
    self.context = context
    state = model.state
    actions = model.actions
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
      next.repos.map(\.url) != state.repos.map(\.url)
      || next.maxRepos != state.maxRepos || next.githubRepos != state.githubRepos
      || next.githubError != state.githubError || next.githubTruncated != state.githubTruncated
      || self.context.isDark != context.isDark || self.context.isEnabled != context.isEnabled
    self.context = context
    state = next
    actions = model.actions
    if structureChanged { rebuild() } else { refreshValues() }
    if contentIsAttached { requestBranches() }
  }

  private func bindURL() {
    urlField.update(value: url) { [weak self] value in
      self?.url = value
      self?.validate()
    }
  }

  private func rebuild() {
    branchFields.removeAll()
    notes.removeAll()
    menus.removeAll()
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.small)
    stack.append(warning)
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
      let slot = NativeSlot(frame: .zero)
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
    let note = NativeSlot(frame: .zero)
    notes[repo.url] = note
    return NativeStack(.vertical, spacing: 2, views: [line, note]).named("sandbox-repository-row")
  }

  private func refreshValues() {
    warning.content =
      state.repos.count > state.maxRepos
      ? state.problem.map {
        contentCaption(
          $0, symbol: "exclamationmark.triangle.fill", in: context,
          color: Theme.warning.resolve(in: context))
      } : nil
    warning.isHidden = warning.content == nil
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
    let message = problem ?? state.notes[repo.url]
    notes[repo.url]?.content = message.map { caption($0, failure: problem != nil) }
    notes[repo.url]?.isHidden = message == nil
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
        contentMenu(
          "Choose a Repository…", symbol: "chevron.down", iconOnly: false, in: context,
          entries: { [weak self] in
            available.map { option in
              .action(
                .init(
                  title: option.fullName, symbol: option.isPrivate ? "lock" : "book.closed",
                  run: { [weak self] in
                    guard let self, state.repos.count < state.maxRepos,
                      !state.repos.contains(where: { actions.isSameRepo($0.url, option.cloneURL) })
                    else { return }
                    actions.setRepos(state.repos + [SandboxRepoChoice(url: option.cloneURL)])
                  }))
            }
          }
        ).named("sandbox-github-repos"))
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
    context.isEnabled && !url.trimmingCharacters(in: .whitespaces).isEmpty
      && actions.urlProblem(url, state.repos) == nil && state.repos.count < state.maxRepos
  }

  private func validate() {
    add.isEnabled = canAdd
    validation.content = actions.urlProblem(url, state.repos).map { caption($0, failure: true) }
    validation.isHidden = validation.content == nil
  }

  private func addURL() {
    guard canAdd else { return }
    let next = state.repos + [SandboxRepoChoice(url: url.trimmingCharacters(in: .whitespaces))]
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
