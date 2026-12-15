import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
