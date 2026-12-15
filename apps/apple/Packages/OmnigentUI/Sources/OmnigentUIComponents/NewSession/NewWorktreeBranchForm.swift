import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
