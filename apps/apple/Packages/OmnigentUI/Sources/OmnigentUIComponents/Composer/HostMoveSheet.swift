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
  private var hosts: [HostMoveTarget] = []
  private var (hostsLoaded, edited, isSubmitting, stranded, unconfirmed) = (
    false, false, false, false, false
  )
  private var (loadError, hostID): (String?, String?) = (nil, nil)
  private var (home, error): (String?, String?) = (nil, nil)
  private var (workspace, branch, baseBranch, repository, sandboxBranch) = ("", "", "", "", "")
  private var isSwitch: Bool { if case .switchHost = kind { true } else { false } }
  private var targets: [HostMoveTarget] {
    HostMoveRules.targets(hosts, kind: kind, stranded: stranded)
  }
  private var resolved: String? { HostMoveRules.resolvedWorkspace(workspace, home: home) }
  private var sandboxProvider: String? { targets.first { $0.id == hostID }?.sandboxProvider }
  private var sandboxProblem: HostMoveRepoProblem? {
    actions.sandboxProblem(repository, sandboxBranch)
  }
  init(kind: HostMoveKind, actions: HostMoveActions, close: @escaping @MainActor () -> Void) {
    (self.kind, self.actions, self.close) = (kind, actions, close)
  }
  private static func title(_ kind: HostMoveKind) -> String {
    if case .switchHost = kind { "Switch Host" } else { "Resume on a Machine" }
  }
  static func present(_ kind: HostMoveKind, actions: HostMoveActions, in ctx: NativeViewContext) {
    ctx.presentSheet(title(kind), size: .init(width: 540, height: 540), showsDone: false) { sheet in
      HostMoveSheet(kind: kind, actions: actions, close: sheet.dismiss).makeView(in: sheet)
    }
  }
  func makeView(in ctx: NativeViewContext) -> NativeView {
    let page = PageSheet(
      Self.title(kind), action: isSwitch ? "Switch Host" : "Start Session",
      identifier: isSwitch ? "switch-host-button" : "resume-dir-bind-button", in: ctx,
      cancel: close
    ) { Task { await self.submit() } }
    page.fields.append(
      ContentLoad(LoadingCaptionView(title: "Loading your machines…")) { [self] present in
        if !hostsLoaded { await loadHosts() }
        guard !Task.isCancelled else { return }
        if let loadError {
          present(
            ctx.note(loadError, "exclamationmark.triangle.fill", color: ctx.tint(Theme.failure)))
          return
        }
        present(
          observing({ self.isSubmitting }, { self.fields(in: ctx.setting(\.isEnabled, !$0)) }))
      })
    page.validate { [self] in
      let valid =
        hostID != nil && !targets.isEmpty
        && (sandboxProvider == nil ? resolved != nil : sandboxProblem == nil)
      return .init(enabled: valid, busy: isSubmitting)
    }
    return page.named(isSwitch ? "switch-host-sheet" : "resume-dir-sheet")
  }
  private func fields(in ctx: NativeViewContext) -> NativeView {
    let offersSandbox = targets.contains { $0.sandboxProvider != nil }
    let stack = vCol(
      Gap.large, [ctx.formDetail(HostMoveRules.description(kind, offersSandbox: offersSandbox))])
    guard !targets.isEmpty else {
      let id = isSwitch ? "switch-host-no-targets" : "resume-dir-no-hosts"
      stack.append(ctx.formDetail(HostMoveRules.noTargets(kind)).named(id))
      return stack
    }
    let selection = NativeValue({ self.hostID }, { self.selectHost($0) })
    let ordered =
      targets.filter { $0.sandboxProvider != nil } + targets.filter { $0.sandboxProvider == nil }
    let pickerID = isSwitch ? "switch-host-select" : "resume-dir-host-select"
    let options = ordered.map { (Optional($0.id), $0.name) }
    stack.append(
      ctx.formChoice("Host", selection: selection, options: options, identifier: pickerID))
    stack.append(
      observing(
        { self.sandboxProvider != nil },
        { $0 ? self.sandboxSection(in: ctx) : self.directorySection(in: ctx) }))
    if !isSwitch { stack.append(worktreeSection(in: ctx)) }
    stack.append(ObservedContent { [self] in error.map { errorSection($0, in: ctx) } })
    return stack
  }
  private func binding(_ path: ReferenceWritableKeyPath<HostMoveSheet, String>)
    -> NativeValue<String>
  { NativeValue({ self[keyPath: path] }, { self[keyPath: path] = $0 }) }
  private func monoField(_ prompt: String, text: NativeValue<String>, in ctx: NativeViewContext)
    -> ContentField
  {
    let field = ContentField(prompt, text: text, in: ctx)
    field.setFont(monoFont(ctx.font(.body).pointSize))
    field.setVerbatim()
    return field
  }
  private func directorySection(in ctx: NativeViewContext) -> NativeView {
    let text = NativeValue(
      { self.workspace },
      { val in
        guard val != self.workspace else { return }
        (self.edited, self.workspace) = (true, val)
      })
    let browse = observing(
      { self.hostID },
      { id in
        let btnCtx = ctx.setting(\.isEnabled, ctx.isEnabled && id != nil)
        return btnCtx.actionButton(
          "Browse Folders…", symbol: "folder", iconOnly: true, id: "host-move-browse"
        ) {
          guard let id else { return }
          ctx.presentSheet("Browse Folders", size: .init(width: 520, height: 520), showsDone: false)
          { sheet in
            FolderBrowserView(
              initialPath: self.resolved, load: { await self.actions.browse(id, $0) },
              choose: { path in
                (self.edited, self.workspace) = (true, path)
                sheet.dismiss()
              }, cancel: sheet.dismiss
            ).makeView(in: sheet)
          }
        }
      })
    let dir = monoField("/path/on/the/host", text: text, in: ctx).named("host-move-directory")
    let section = ctx.cardSection("Working directory", [NativeStack.spread(dir, [browse])])
    if isSwitch {
      let warn =
        "Files don’t move across hosts. Anything uncommitted stays on the old machine, and the agent picks up in this directory instead."
      section.append(
        ctx.note(
          warn, "exclamationmark.triangle", color: ctx.tint(Theme.warning),
          id: "switch-host-warning"))
    }
    return section
  }
  private func sandboxSection(in ctx: NativeViewContext) -> NativeView {
    let repo = monoField("https://github.com/org/repo", text: binding(\.repository), in: ctx)
    repo.setComposerKeyboard(url: true)
    let name = monoField("main", text: binding(\.sandboxBranch), in: ctx)
    let note =
      "Cloned into the sandbox as the session’s working directory. Leave blank to start in an empty sandbox."
    let warn =
      "Files don’t move into the sandbox. Anything uncommitted stays on the old machine, and the agent picks up in the new sandbox instead."
    func problem(_ issue: HostMoveRepoProblem) -> NativeView {
      ctx.note(
        issue.message, "exclamationmark.circle", color: ctx.tint(Theme.failure),
        id: "switch-host-sandbox-problem")
    }
    return ctx.cardSection(
      "Repository",
      [
        ContentPair(ctx.text("Repository (optional)"), repo.named("switch-host-sandbox-repo")),
        observing(
          { self.sandboxProblem },
          { issue in issue.flatMap { $0.isBranch ? nil : problem($0) } ?? ctx.formDetail(note) }),
        ContentPair(ctx.text("Branch (optional)"), name.named("switch-host-sandbox-branch")),
        observing(
          { self.sandboxProblem }, { issue in issue.flatMap { $0.isBranch ? problem($0) : nil } }),
        ctx.note(
          warn, "exclamationmark.triangle", color: ctx.tint(Theme.warning),
          id: "switch-host-sandbox-warning"),
      ])
  }
  private func worktreeSection(in ctx: NativeViewContext) -> NativeView {
    let (branch, base) = (binding(\.branch), binding(\.baseBranch))
    let note =
      "Creates a git worktree for a new branch in an isolated directory. Leave blank to start in the picked directory."
    return ctx.cardSection(
      "Git worktree (optional)",
      [
        monoField("feature/my-branch", text: branch, in: ctx).named("resume-dir-branch"),
        observing(
          { !branch.value.trimmedSpaces.isEmpty },
          {
            $0
              ? self.monoField("Base branch (defaults to the current branch)", text: base, in: ctx)
                .named("resume-dir-base-branch") : nil
          }), ctx.formDetail(note),
      ])
  }
  private func errorSection(_ message: String, in ctx: NativeViewContext) -> NativeView {
    let fail = ctx.tint(Theme.failure)
    let stack = vCol()
    if unconfirmed || stranded {
      let reason =
        unconfirmed
        ? "The session left its old host, but we could not confirm the move completed. Check its current host before retrying."
        : "The session left its old host but didn’t start on the new one, so it isn’t running anywhere."
      let full = reason + " Pick a host — including the one it came from — and try again."
      stack.append(ctx.text(full, color: fail))
      stack.append(ctx.formDetail(message))
    } else {
      stack.append(ctx.text(message, color: fail))
    }
    return stack.named("host-move-error")
  }
  private func selectHost(_ next: String?) {
    guard hostID != next else { return }
    let prev = hostID
    (hostID, home) = (next, nil)
    if isSwitch, prev != nil { (workspace, edited) = ("", false) }
    // A new sandbox has no folders to default to.
    guard let hostID, sandboxProvider == nil else { return }
    Task {
      let found = await actions.home(hostID)
      guard self.hostID == hostID else { return }
      home = found
      if !edited, workspace.isEmpty, let found { workspace = found }
    }
  }
  private func loadHosts() async {
    let result = await actions.loadHosts()
    guard !Task.isCancelled else { return }
    loadError = nil
    switch result {
    case .success(let loaded):
      (hosts, hostsLoaded) = (loaded, true)
      if case .resume(_, let prefill?) = kind, !prefill.isEmpty, workspace.isEmpty {
        (workspace, edited) = (prefill, true)
      }
      selectHost(HostMoveRules.defaultHost(targets, kind: kind))
    case .failure(let failure): loadError = failure.message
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
        provider: sandboxProvider, repository: repository.trimmedSpaces,
        branch: sandboxBranch.trimmedSpaces)
    } else {
      guard let resolved else { return }
      choice = HostMoveChoice(hostID: hostID, workspace: resolved)
      (choice.branch, choice.baseBranch) = (branch.trimmedSpaces, baseBranch.trimmedSpaces)
    }
    (isSubmitting, error) = (true, nil)
    let outcome = await actions.submit(choice)
    isSubmitting = false
    switch outcome {
    case .moved: close()
    case .failed(let message): error = message
    case .stranded(let message): (stranded, unconfirmed, error) = (true, false, message)
    case .unconfirmed(let message): (stranded, unconfirmed, error) = (true, true, message)
    }
  }
}
