import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentWorkspaceUI

/// Tree selection, folder scoping, file visit history, and search state transitions.
@Suite("File tree selection")
struct FileTreeSelectionTests {
  private static let entries: [String: [WorkspaceEntry]] = [
    "": [
      WorkspaceEntry(path: "src", kind: .directory),
      WorkspaceEntry(path: "z.txt", kind: .file, size: 3),
    ],
    "src": [
      WorkspaceEntry(path: "src/.hidden", kind: .file, size: 1),
      WorkspaceEntry(path: "src/zeta.rs", kind: .file, size: 1),
      WorkspaceEntry(path: "src/alpha.rs", kind: .file, size: 9),
    ],
  ]

  private func model() async -> FileTreeModel {
    let model = FileTreeModel(source: ListedSource(Self.entries))
    await model.loadRoot()
    return model
  }

  @Test("activating a file opens it; activating a folder toggles expansion")
  func singleClick() async {
    let tree = await model()
    var opened: [String] = []
    tree.onOpen = { opened.append($0.path) }
    tree.selection = "z.txt"
    await tree.activateSelection()
    #expect(opened == ["z.txt"])
    tree.selection = "src"
    await tree.activateSelection()
    #expect(tree.expanded == ["src"] && opened == ["z.txt"])
    await tree.activateSelection()
    #expect(tree.expanded.isEmpty)
  }

  @Test("a folder becomes the search and browsing root until an outside file is revealed")
  func scopedTree() async {
    let source = ListedSource(Self.entries)
    let tree = FileTreeModel(source: source)
    await tree.showFolder("src")
    #expect(tree.rows.compactMap(\.entry).map(\.path) == ["src/alpha.rs", "src/zeta.rs"])
    tree.selection = "src/alpha.rs"
    tree.stepOut()
    #expect(tree.selection == "src/alpha.rs")
    tree.filter = "alpha"
    await tree.searchNow()
    #expect(source.searchedFolders == ["src"])
    await tree.reveal("src/.hidden")
    #expect(tree.root == "src" && tree.selection == "src/.hidden" && !tree.isSearching)
    await tree.reveal("z.txt")
    #expect(tree.root.isEmpty && tree.selection == "z.txt")
  }

  @Test("a file tab navigates history and guards unsaved edits")
  func fileVisits() async throws {
    let browser = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    let first = WorkspaceDocument.file(path: "README.md", line: 4)
    let other = WorkspaceDocument.file(path: "src/main.rs", line: nil)
    #expect(
      WorkspaceFileBreadcrumbs.segments("src/util/mod.rs") == [
        "src", "src/util", "src/util/mod.rs",
      ])
    await browser.open(first)
    let editor = try #require(browser.editors[first.path])
    editor.autosaveDelay = nil
    editor.text += " changed"
    await browser.chooseFile(other.path)
    #expect(browser.document == first && browser.openDocuments == [first])
    let visit = try #require(browser.pendingFileVisit)
    await browser.finishVisit(visit, save: false)
    #expect(!editor.isDirty && browser.openDocuments == [other])
    await browser.moveFileHistory(forward: false)
    #expect(browser.openDocuments == [first])
    await browser.moveFileHistory(forward: true)
    #expect(browser.openDocuments == [other])
  }

  @Test("activating a searched folder clears the filter and expands it")
  func searchedFolder() async {
    let source = ListedSource(Self.entries)
    source.matches = PathSearchResult(entries: [WorkspaceEntry(path: "src", kind: .directory)])
    let tree = FileTreeModel(source: source)
    await tree.loadRoot()
    tree.searchDelay = .seconds(60)
    tree.filter = "sr"
    await tree.searchNow()
    tree.selection = "src"
    await tree.activateSelection()
    #expect(tree.filter.isEmpty && tree.expanded == ["src"])
    #expect(tree.rows.contains { $0.id == "src/alpha.rs" })
  }

  @Test("step-in skips hidden rows and collapsing moves selection to the folder")
  func stepInAndCollapse() async {
    let tree = await model()
    tree.selection = "src"
    await tree.stepIn()
    await tree.stepIn()
    #expect(tree.selection == "src/alpha.rs")
    await tree.toggle("src")
    #expect(tree.selection == "src")

    let dots = FileTreeModel(
      source: ListedSource([
        "": [WorkspaceEntry(path: "dots", kind: .directory)],
        "dots": [WorkspaceEntry(path: "dots/.a", kind: .file)],
      ]))
    await dots.loadRoot()
    dots.selection = "dots"
    await dots.stepIn()
    await dots.stepIn()
    #expect(dots.selection == "dots")
  }

  @Test("search failure, empty match, clear, and debounced search transitions")
  func searchStatesAndDebounce() async throws {
    let source = ListedSource(Self.entries)
    let tree = FileTreeModel(source: source)
    await tree.loadRoot()
    tree.searchDelay = .seconds(60)
    tree.filter = "x"
    source.failure = WorkspaceFailure(.searchFailed, message: "Boom")
    await tree.searchNow()
    #expect(tree.rows.map(\.id) == ["#search-failure"])
    source.failure = nil
    await tree.searchNow()
    #expect(tree.rows.map(\.content) == [.note("No matching files")])
    tree.filter = "  "
    await tree.searchNow()
    #expect(tree.search == .idle)

    tree.searchDelay = .milliseconds(1)
    tree.filter = "z"
    tree.filter = "zz"
    tree.include = "*.txt"
    tree.exclude = "b"
    for _ in 0..<500 where !source.requests.contains("search zz") {
      try await Task.sleep(for: .milliseconds(2))
    }
    #expect(source.requests.contains("search zz") && !source.requests.contains("search z"))
  }
}
