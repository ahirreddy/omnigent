import SwiftUI

struct WorkspacePaneDividers {
  let layout: WorkspaceDividerLayout
  let source: WorkspaceDividerLayout
  let drag: ([Int], Double) -> Void
  let commit: ([Int], Double) -> Void
}

@MainActor func workspaceDividerOverlay(
  _ layout: WorkspaceDividerLayout, source: WorkspaceDividerLayout,
  drag: @escaping ([Int], Double) -> Void, commit: @escaping ([Int], Double) -> Void,
  cancel: @escaping () -> Void
) -> some View {
  Group {
    #if os(macOS)
      MacWorkspaceDividers(layout: layout, source: source, drag: drag, commit: commit)
    #else
      MobileWorkspaceDividers(
        layout: layout, source: source, drag: drag, commit: commit, cancel: cancel)
    #endif
  }
  .onChange(of: source) { _, _ in cancel() }
  .onDisappear(perform: cancel)
}
