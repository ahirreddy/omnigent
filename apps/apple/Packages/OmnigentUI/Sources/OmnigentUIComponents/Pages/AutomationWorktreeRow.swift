import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The editor's Random worktree switch under the Workspace row (the web's): each run starts in
/// a randomly named worktree from the repository's current HEAD. It shows only for a Git folder;
/// a saved one whose folder can't be confirmed says why, with a way to turn it off.
struct AutomationWorktreeRow {
  @NativeValue var draft: AutomationDraftState
  let check: AutomationWorktreeCheck

  /// The ref a random worktree branches from (the web's `RANDOM_WORKTREE_BASE_REF`).
  static let baseRef = "HEAD"

  /// Whether the row shows: a folder on a host that is a repository, or a saved worktree.
  static func shows(_ draft: AutomationDraftState, check: AutomationWorktreeCheck) -> Bool {
    guard !draft.runsInSandbox, !draft.workspace.isEmpty else { return false }
    return check == .repository || draft.baseBranch != nil
  }

  /// What the switch does, which depends on whether runs share a session.
  static func help(continuesSession: Bool) -> String {
    continuesSession
      ? "Creates a randomly named worktree from the repository\u{2019}s current HEAD when starting a session. Later runs reuse it."
      : "Creates a fresh randomly named worktree from the repository\u{2019}s current HEAD for each run."
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let body = NativeStack(spacing: Theme.Spacing.extraSmall)
    if check == .repository {
      body.append(
        ContentToggle(
          "Random worktree", isOn: isOn, identifier: "automation-random-worktree", in: context))
      body.append(context.formDetail(Self.help(continuesSession: draft.continuesSession)))
    } else {
      body.append(context.formDetail("Random worktree is enabled. \(check.status)"))
      let disable = ContentAction("Turn Off Random Worktree", in: context) {
        draft.baseBranch = nil
      }
      body.append(disable.named("automation-random-worktree-off"))
    }
    return body
  }

  private var isOn: NativeValue<Bool> {
    NativeValue(
      get: { draft.baseBranch != nil },
      set: { draft.baseBranch = $0 ? Self.baseRef : nil })
  }
}
