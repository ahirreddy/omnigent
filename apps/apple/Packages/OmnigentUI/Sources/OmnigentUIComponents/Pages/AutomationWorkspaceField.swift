import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A folder on the pinned host, typed or chosen with Browse.
struct AutomationWorkspaceField {
  @NativeValue var draft: AutomationDraftState
  let browse: (@MainActor (String?) async -> Result<FolderListing, FolderBrowseError>)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let field = ContentField("No workspace", text: $draft.workspace, in: context)
    field.field.identify("automation-workspace")
    field.setVerbatim()
    field.field.describeContent("Workspace")
    field.field.explain("An absolute path on the host. Empty runs in the host’s home directory.")
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    line.append(field, share: 1)
    if let browse {
      let choose = ContentAction("Browse…", in: context) {
        context.presentSheet("Workspace", showsDone: false) { sheet in
          FolderBrowserView(
            initialPath: draft.workspace.isEmpty ? nil : draft.workspace, load: browse,
            choose: { path in
              draft.workspace = path
              sheet.dismiss()
            }, cancel: sheet.dismiss
          ).makeView(in: sheet)
        }
      }
      choose.isEnabled = context.isEnabled && !draft.hostID.isEmpty
      choose.explain(draft.hostID.isEmpty ? "Pick a host before pinning a workspace." : nil)
      line.append(choose.pageButton().named("automation-workspace-browse"))
    }
    return WorkspaceSelection(line, field: field, draft: $draft, in: context)
  }
}

/// A changed host or folder needs its own repository check.
private final class WorkspaceSelection: NativeSlot {
  private let folder = NativeObservation()
  private let enabled = NativeObservation()

  init(
    _ content: NativeView, field: ContentField, draft: NativeValue<AutomationDraftState>,
    in context: NativeViewContext
  ) {
    super.init(frame: .zero)
    self.content = content
    var previous = [draft.value.hostID, draft.value.workspace]
    folder.bind {
      [draft.value.hostID, draft.value.workspace]
    } update: { path in
      guard previous != path else { return }
      previous = path
      if draft.value.baseBranch != nil { draft.value.baseBranch = nil }
    }
    enabled.bind {
      !draft.value.hostID.isEmpty || !draft.value.workspace.isEmpty
    } update: { ready in
      field.setEditable(context.isEnabled && ready)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
