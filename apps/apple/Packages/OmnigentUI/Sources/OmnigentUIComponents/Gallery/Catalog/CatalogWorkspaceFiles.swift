import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Workspace files: the file viewer's review and edit modes, and the Files tab's search.
enum WorkspaceFilesCatalog {
  static var entries: [CatalogEntry] {
    [
      .component(
        .inspector, "workspace-files", "File Viewer and Editor",
        summary: "Comments on lines, the editor's save states and conflicts, and file search.",
        systemImage: "doc.text", canvas: .fixed(width: 720, height: 460),
        keywords: ["files", "edit", "save", "comment", "search", "sort"],
        states: [
          CatalogState("review", "Review") {
            WorkspaceFileSample(stage: .review).makeView(in: $0.environment)
          },
          CatalogState("edit", "Unsaved edit") {
            WorkspaceFileSample(stage: .edit).makeView(in: $0.environment)
          },
          CatalogState("conflict", "Conflict") {
            WorkspaceFileSample(stage: .conflict).makeView(in: $0.environment)
          },
          CatalogState("comments", "Comments panel") {
            WorkspaceFileSample(stage: .comments).makeView(in: $0.environment)
          },
          CatalogState("markdown", "Markdown editor") {
            WorkspaceFileSample(stage: .markdown).makeView(in: $0.environment)
          },
          CatalogState("search", "File search") {
            WorkspaceFileSample(stage: .search).makeView(in: $0.environment)
          },
        ])
    ]
  }
}

/// One stage of the sample workspace, prepared on appear.
private struct WorkspaceFileSample {
  enum Stage { case review, edit, conflict, comments, markdown, search }

  let stage: Stage
  private let source = SampleWorkspaceDataSource()

  func makeView(in context: NativeViewContext) -> NativeView {
    ContentLoad(LoadingCaptionView(title: "Loading workspace…")) { show in
      let browser = await prepare()
      if stage == .search {
        let tree = FileTreeView(model: browser.tree, source: source, actions: .none)
        show(SizedContent(tree.makeView(in: context), width: 340))
      } else {
        let document = WorkspaceDocumentView(model: browser, actions: actions, defaults: defaults)
        show(document.makeView(in: context))
      }
    }
  }

  private var actions: WorkspaceActions {
    var actions = WorkspaceActions(mention: { _ in })
    actions.ask = { _ in }
    actions.canEdit = true
    return actions
  }

  /// The view mode the stage opens in, kept apart from the app's own setting.
  private var defaults: UserDefaults {
    let defaults =
      UserDefaults(suiteName: "gallery.workspace-files.\(stage)") ?? CatalogSettings.scratchDefaults
    let mode = [.review, .comments].contains(stage) ? "source" : "edit"
    defaults.set(mode, forKey: "workspace.fileViewMode")
    defaults.set(stage == .comments, forKey: "workspace.showsComments")
    return defaults
  }

  private func prepare() async -> WorkspaceBrowserModel {
    let browser = WorkspaceBrowserModel(source: source)
    let path = WorkspaceSamples.mainFile.path
    if let span = FileTextSpan.line(2, in: WorkspaceSamples.mainText, path: path) {
      do {
        try await source.addComment("Should this print to stderr instead?", on: span)
      } catch {
        assertionFailure("The sample source does not fail comments: \(error)")
      }
    }
    if stage == .comments { await addSentComment(on: path) }
    let shown = stage == .markdown ? WorkspaceSamples.readmeFile.path : path
    await browser.open(.file(path: shown, line: nil))
    let editor = browser.editors[shown]
    editor?.autosaveDelay = nil
    switch stage {
    case .review, .comments, .markdown:
      break
    case .edit:
      editor?.text = WorkspaceSamples.mainText + "\n// TODO: handle --verbose\n"
    case .conflict:
      editor?.text = WorkspaceSamples.mainText + "\n// mine\n"
      editor?.serverChanged(WorkspaceSamples.mainText + "\n// the agent's change\n")
    case .search:
      await browser.tree.loadRoot()
      browser.tree.sort = .size
      browser.tree.filter = ".rs"
      await browser.tree.searchNow()
    }
    return browser
  }

  /// A second comment, already sent to the agent, so the panel's Sent tab has one.
  private func addSentComment(on path: String) async {
    guard let span = FileTextSpan.line(1, in: WorkspaceSamples.mainText, path: path) else { return }
    do {
      try await source.addComment("Name the binary after the crate.", on: span)
      try await source.updateComment("c2", body: nil, open: false)
    } catch {
      assertionFailure("The sample source does not fail comments: \(error)")
    }
  }
}
