import OmnigentWorkspaceUI
import Testing

@testable import OmnigentUIComponents

#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import UIKit
#endif

@Suite("Changed-file outline rows")
struct MobilePullRequestFileOutlineTests {
  private func file(_ path: String) -> PullRequestTreeFile {
    .init(path: path, kind: .modified, added: nil, removed: nil)
  }

  @Test("Folding inserts and removes just the visible descendants, preserving nested folds")
  func nestedFolders() throws {
    let files = ["src/a/alpha", "src/b/beta", "src/root", "docs/guides/intro", "README"].map(file)
    var outline = PullRequestOutlineRows()
    let loaded = outline.update(files: files, collapsed: [])
    #expect(loaded)
    #expect(outline.rows.map(\.depth) == [0, 1, 2, 1, 2, 1, 0, 1, 0])
    #expect(outline.rows[6].node.id == "d:docs/guides")
    let fileToggle = outline.toggle(row: 2)
    #expect(fileToggle == nil)
    let nestedChange = outline.toggle(row: 1)
    let nested = try #require(nestedChange)
    #expect(!nested.expanded && nested.changedRows == 2..<3)
    let closing = outline.toggle(row: 0)
    let closed = try #require(closing)
    #expect(!closed.expanded && closed.changedRows == 1..<5)
    #expect(outline.collapsed == ["src", "src/a"])
    let opening = outline.toggle(row: 0)
    let opened = try #require(opening)
    #expect(opened.expanded && opened.changedRows == 1..<5)
    #expect(!outline.rows.contains { $0.node.id == "f:src/a/alpha" })
    #expect(outline.rows.contains { $0.node.id == "f:src/b/beta" })
  }

  @Test("External filters and file stats update rows without discarding folded paths")
  func pathFilter() throws {
    let first = file("src/core/File.swift")
    var second = file("README")
    var outline = PullRequestOutlineRows()
    let loaded = outline.update(files: [first, second], collapsed: ["src/core"])
    #expect(loaded)
    #expect(outline.rows.map(\.node.id) == ["d:src/core", "f:README"])
    let filtered = outline.update(files: [second], collapsed: ["src/core"])
    #expect(filtered)
    second.added = 0
    let changedIDs = outline.update(files: [second], collapsed: ["src/core"])
    #expect(!changedIDs)
    guard case .file(_, let current) = try #require(outline.rows.first).node else {
      Issue.record("Expected a changed file")
      return
    }
    #expect(current.added == 0)
    let restored = outline.update(files: [first, second], collapsed: ["src/core"])
    #expect(restored)
    let missing = outline.toggle(row: -1)
    #expect(outline.rows.count == 2 && missing == nil)
  }

  #if os(iOS)
    @Test(
      "The changes sidebar reuses its active file and jumps through the current folder",
      arguments: [false, true])
    @MainActor func nativeFiles(regular: Bool) async throws {
      var state = PullRequestChangesState()
      state.treeFiles = (0..<250).map { file("src/File\($0)") }
      state.treeFiles[0].added = 1
      state.treeFiles[0].removed = 0
      state.activePath = state.treeFiles[0].path
      var jumps: [String] = []
      var actions = PullRequestChangesActions()
      actions.jumpToFile = { jumps.append($0) }
      func sidebar() -> PullRequestChangesSidebar {
        PullRequestChangesSidebar(state: state, actions: actions, width: .constant(230))
      }
      var context = NativeViewContext()
      context.layoutWidth = regular ? .regular : .compact
      let host = sidebar().makeView(in: context)
      let window = try InProcessWindow(
        view: host, width: regular ? 800 : 320, height: 320,
        horizontalSizeClass: regular ? .regular : .compact)
      defer { window.close() }
      await window.settle()
      let table = try #require(
        window.views(UITableView.self).first { $0.delegate is MobilePullRequestOutlineController })
      let folderPath = IndexPath(row: 0, section: 0)
      let filePath = IndexPath(row: 1, section: 0)
      let folder = try #require(table.cellForRow(at: folderPath))
      let cell = try #require(table.cellForRow(at: filePath) as? MobilePullRequestOutlineCell)
      #expect(table.numberOfRows(inSection: 0) == 251 && table.visibleCells.count < 40)
      #expect(cell.accessibilityIdentifier == "pr-tree-file-src/File0")
      #expect(cell.accessibilityTraits.contains(.selected) && cell.accessibilityValue == "+1 −0")
      state.activePath = state.treeFiles[1].path
      state.viewedPaths = [state.treeFiles[0].path]
      sidebar().update(host, in: context)
      await window.settle()
      #expect(
        table.cellForRow(at: filePath) === cell && !cell.accessibilityTraits.contains(.selected))
      #expect(cell.accessibilityLabel == "Viewed, src/File0" && cell.accessibilityActivate())
      #expect(jumps == ["src/File0"])
      table.delegate?.tableView?(table, didSelectRowAt: folderPath)
      await window.settle()
      #expect(table.numberOfRows(inSection: 0) == 1)
      #expect(folder.accessibilityValue == "Collapsed" && folder.accessibilityActivate())
      await window.settle()
      #expect(table.numberOfRows(inSection: 0) == 251)
    }
  #endif
}
