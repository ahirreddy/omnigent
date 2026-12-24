import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@Observable final class HostMoveSheet {
  let kind: HostMoveKind
  let actions: HostMoveActions
  let close: @MainActor () -> Void

  /// Empty until the hosts load.
  private var hosts: [HostMoveTarget] = []
  private var hostsLoaded = false
  private var loadError: String?
  private var hostID: String?
  private var workspace = ""
  private var home: String?
  private var edited = false
  private var branch = ""
  private var baseBranch = ""
  private var isSubmitting = false
  private var error: String?
  /// A switch released the old host and did not start on the new one.
  private var stranded = false
  /// The sandbox request after the release failed, so the move isn't confirmed.
  private var unconfirmed = false
  private var repository = ""
  private var sandboxBranch = ""

  private var isSwitch: Bool {
    if case .switchHost = kind { return true }
    return false
  }

  private var targets: [HostMoveTarget] {
    HostMoveRules.targets(hosts, kind: kind, stranded: stranded)
  }

  private var resolved: String? { HostMoveRules.resolvedWorkspace(workspace, home: home) }

  /// The chosen new sandbox's provider; `nil` for a host.
  private var sandboxProvider: String? {
    targets.first { $0.id == hostID }?.sandboxProvider
  }

  private var sandboxProblem: HostMoveRepoProblem? {
    actions.sandboxProblem(repository, sandboxBranch)
  }

  init(kind: HostMoveKind, actions: HostMoveActions, close: @escaping @MainActor () -> Void) {
    self.kind = kind
    self.actions = actions
    self.close = close
  }

  private static func title(_ kind: HostMoveKind) -> String {
    if case .switchHost = kind { return "Switch Host" }
    return "Resume on a Machine"
  }

  static func present(_ kind: HostMoveKind, actions: HostMoveActions, in context: NativeViewContext)
  {
    context.presentSheet(
      title(kind), size: .init(width: 540, height: 540), showsDone: false,
      content: { sheet in
        HostMoveSheet(kind: kind, actions: actions, close: sheet.dismiss).makeView(in: sheet)
      })
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let page = PageSheet(
      Self.title(kind), action: isSwitch ? "Switch Host" : "Start Session",
      identifier: isSwitch ? "switch-host-button" : "resume-dir-bind-button", in: context,
      cancel: close
    ) {
      Task { await self.submit() }
    }
    page.fields.append(
      ContentLoad(LoadingCaptionView(title: "Loading your machines…")) { [self] present in
        if !hostsLoaded { await loadHosts() }
        guard !Task.isCancelled else { return }
        if let loadError {
          present(
            contentCaption(
              loadError, symbol: "exclamationmark.triangle.fill", in: context,
              color: Theme.failure.resolve(in: context)))
          return
        }
        present(
          ObservedContent(
            reading: { self.isSubmitting },
            render: { busy in
              self.fields(in: context.setting(\.isEnabled, !busy))
            }))
      })
    page.validate { [self] in
      .init(
        enabled: hostID != nil && !targets.isEmpty
          && (sandboxProvider == nil ? resolved != nil : sandboxProblem == nil), busy: isSubmitting)
    }
    return page.named(isSwitch ? "switch-host-sheet" : "resume-dir-sheet")
  }

  private func fields(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.large)
    stack.append(
      context.formDetail(
        HostMoveRules.description(
          kind, offersSandbox: targets.contains { $0.sandboxProvider != nil })))
    if targets.isEmpty {
      stack.append(
        context.formDetail(HostMoveRules.noTargets(kind))
          .named(isSwitch ? "switch-host-no-targets" : "resume-dir-no-hosts"))
      return stack
    }
    let selection = NativeValue(get: { self.hostID }, set: { self.selectHost($0) })
    let ordered =
      targets.filter { $0.sandboxProvider != nil } + targets.filter { $0.sandboxProvider == nil }
    stack.append(
      context.formChoice(
        "Host", selection: selection,
        options: ordered.map { (Optional($0.id), $0.name) },
        identifier: isSwitch ? "switch-host-select" : "resume-dir-host-select"))
    stack.append(
      ObservedContent(
        reading: { self.sandboxProvider != nil },
        render: { sandbox in
          if sandbox {
            return HostMoveSandboxSection(
              repository: self.binding(\.repository),
              branch: self.binding(\.sandboxBranch), problem: { self.sandboxProblem }
            ).makeView(in: context)
          }
          return self.directory(in: context)
        }))
    if !isSwitch {
      stack.append(
        HostMoveWorktreeSection(branch: binding(\.branch), baseBranch: binding(\.baseBranch))
          .makeView(in: context))
    }
    stack.append(
      ObservedContent { [self] in
        guard let error else { return nil }
        return HostMoveErrorSection(error: error, stranded: stranded, unconfirmed: unconfirmed)
          .makeView(in: context)
      })
    return stack
  }

  private func binding(_ path: ReferenceWritableKeyPath<HostMoveSheet, String>) -> NativeValue<
    String
  > {
    NativeValue(get: { self[keyPath: path] }, set: { self[keyPath: path] = $0 })
  }

  private func directory(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    let text = NativeValue(
      get: { self.workspace },
      set: { value in
        guard value != self.workspace else { return }
        self.edited = true
        self.workspace = value
      })
    row.append(
      hostMoveField("/path/on/the/host", text: text, in: context)
        .named("host-move-directory"), share: 1)
    row.append(
      ObservedContent(
        reading: { self.hostID },
        render: { id in
          ContentAction(
            "Browse Folders…", symbol: "folder", iconOnly: true,
            in: context.setting(\.isEnabled, context.isEnabled && id != nil)
          ) {
            guard let id else { return }
            context.presentSheet(
              "Browse Folders", size: .init(width: 520, height: 520), showsDone: false
            ) { sheet in
              FolderBrowserView(
                initialPath: self.resolved,
                load: { path in await self.actions.browse(id, path) },
                choose: { path in
                  self.edited = true
                  self.workspace = path
                  sheet.dismiss()
                }, cancel: sheet.dismiss
              ).makeView(in: sheet)
            }
          }.named("host-move-browse")
        }))
    let section = context.formSection("Working directory", views: [row])
    if isSwitch {
      section.append(
        contentCaption(
          "Files don’t move across hosts. Anything uncommitted stays on the old machine, "
            + "and the agent picks up in this directory instead.",
          symbol: "exclamationmark.triangle",
          in: context, color: Theme.warning.resolve(in: context)
        ).named("switch-host-warning"))
    }
    return section
  }

}

extension HostMoveSheet {
  private func selectHost(_ next: String?) {
    guard hostID != next else { return }
    let previous = hostID
    hostID = next
    hostChanged(from: previous)
  }

  private func loadHosts() async {
    let result = await actions.loadHosts()
    guard !Task.isCancelled else { return }
    loadError = nil
    switch result {
    case .success(let loaded):
      hosts = loaded
      hostsLoaded = true
      if case .resume(_, let prefill?) = kind, !prefill.isEmpty, workspace.isEmpty {
        workspace = prefill
        edited = true
      }
      selectHost(HostMoveRules.defaultHost(targets, kind: kind))
    case .failure(let failure):
      loadError = failure.message
    }
  }

  /// A path means nothing on another machine: Switch Host clears it and defaults to the new
  /// host's home; Resume keeps the session's own directory.
  private func hostChanged(from previous: String?) {
    home = nil
    if isSwitch, previous != nil {
      workspace = ""
      edited = false
    }
    // A new sandbox has no folders to default to.
    guard let hostID, sandboxProvider == nil else { return }
    Task {
      let found = await actions.home(hostID)
      guard self.hostID == hostID else { return }
      home = found
      if !edited, workspace.isEmpty, let found { workspace = found }
    }
  }

  private func submit() async {
    guard !isSubmitting, let hostID, targets.contains(where: { $0.id == hostID }),
      sandboxProvider == nil || sandboxProblem == nil
    else { return }
    var choice: HostMoveChoice
    if let sandboxProvider {
      choice = HostMoveChoice(hostID: hostID, workspace: "")
      choice.sandbox = HostMoveSandbox(
        provider: sandboxProvider, repository: repository.trimmingCharacters(in: .whitespaces),
        branch: sandboxBranch.trimmingCharacters(in: .whitespaces))
    } else {
      guard let resolved else { return }
      choice = HostMoveChoice(hostID: hostID, workspace: resolved)
      choice.branch = branch.trimmingCharacters(in: .whitespaces)
      choice.baseBranch = baseBranch.trimmingCharacters(in: .whitespaces)
    }
    isSubmitting = true
    error = nil
    let outcome = await actions.submit(choice)
    isSubmitting = false
    switch outcome {
    case .moved:
      close()
    case .failed(let message):
      error = message
    case .stranded(let message):
      stranded = true
      unconfirmed = false
      error = message
    case .unconfirmed(let message):
      stranded = true
      unconfirmed = true
      error = message
    }
  }
}

func hostMoveField(_ prompt: String, text: NativeValue<String>, in context: NativeViewContext)
  -> ContentField
{
  let field = ContentField(prompt, text: text, in: context)
  field.setFont(.monospacedSystemFont(ofSize: context.font(.body).pointSize, weight: .regular))
  field.setVerbatim()
  return field
}

struct HostMoveSandboxSection {
  let repository: NativeValue<String>
  let branch: NativeValue<String>
  let problem: @MainActor () -> HostMoveRepoProblem?

  func makeView(in context: NativeViewContext) -> NativeView {
    let repo = hostMoveField("https://github.com/org/repo", text: repository, in: context)
    #if os(iOS)
      repo.field.keyboardType = .URL
    #endif
    let name = hostMoveField("main", text: branch, in: context)
    let note =
      "Cloned into the sandbox as the session’s working directory. Leave blank to "
      + "start in an empty sandbox."
    let warning =
      "Files don’t move into the sandbox. Anything uncommitted stays on the old machine, "
      + "and the agent picks up in the new sandbox instead."
    return context.formSection(
      "Repository",
      views: [
        ContentPair(
          contentLabel("Repository (optional)", font: context.font(.body)),
          repo.named("switch-host-sandbox-repo")),
        ObservedContent(reading: problem) { issue in
          guard let issue, !issue.isBranch else { return context.formDetail(note) }
          return problemLabel(issue, in: context)
        },
        ContentPair(
          contentLabel("Branch (optional)", font: context.font(.body)),
          name.named("switch-host-sandbox-branch")),
        ObservedContent(reading: problem) { issue in
          guard let issue, issue.isBranch else { return nil }
          return problemLabel(issue, in: context)
        },
        contentCaption(
          warning, symbol: "exclamationmark.triangle", in: context,
          color: Theme.warning.resolve(in: context)
        ).named("switch-host-sandbox-warning"),
      ])
  }

  private func problemLabel(_ problem: HostMoveRepoProblem, in context: NativeViewContext)
    -> NativeView
  {
    contentCaption(
      problem.message, symbol: "exclamationmark.circle", in: context,
      color: Theme.failure.resolve(in: context)
    ).named("switch-host-sandbox-problem")
  }
}

struct HostMoveWorktreeSection {
  let branch: NativeValue<String>
  let baseBranch: NativeValue<String>

  func makeView(in context: NativeViewContext) -> NativeView {
    context.formSection(
      "Git worktree (optional)",
      views: [
        hostMoveField("feature/my-branch", text: branch, in: context).named("resume-dir-branch"),
        ObservedContent(
          reading: { !branch.value.trimmingCharacters(in: .whitespaces).isEmpty },
          render: { shows in
            guard shows else { return nil }
            return hostMoveField(
              "Base branch (defaults to the current branch)", text: baseBranch, in: context
            )
            .named("resume-dir-base-branch")
          }),
        context.formDetail(
          "Creates a git worktree for a new branch in an isolated directory. Leave blank to "
            + "start in the picked directory."),
      ])
  }
}

struct HostMoveErrorSection {
  let error: String
  let stranded: Bool
  let unconfirmed: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    let failure = Theme.failure.resolve(in: context)
    let stack = NativeStack(spacing: Theme.Spacing.small)
    if unconfirmed || stranded {
      let reason =
        unconfirmed
        ? "The session left its old host, but we could not confirm the move completed. Check its current host before retrying."
        : "The session left its old host but didn’t start on the new one, so it isn’t running anywhere."
      stack.append(
        contentLabel(
          reason + " Pick a host — including the one it came from — and try again.",
          font: context.font(.body), color: failure))
      stack.append(context.formDetail(error))
    } else {
      stack.append(contentLabel(error, font: context.font(.body), color: failure))
    }
    return stack.named("host-move-error")
  }
}
