#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit
  @testable import OmnigentWorkspaceUI

  @MainActor
  @Suite("Mobile changed files", .serialized)
  struct MobileChangedFilesTests {
    @Test(
      "Activating a reused row opens the current diff and offers the current actions",
      arguments: [393, 930])
    func activation(width: Int) async throws {
      let source = FailingChanges(source: ListedSource([:]))
      source.fails = false
      let file = ChangedFile(
        path: "src/First.swift", status: .modified, linesAdded: 3, linesRemoved: 2)
      source.list = .init(files: [file], totals: .init(modified: 1))
      let model = ChangesModel(source: source)
      await model.reload()
      var opened: [String] = []
      var downloads: [String] = []
      var actions = WorkspaceActions.none
      actions.download = { downloads.append($0) }
      let screen = try InProcessWindow(
        view: ChangedFilesList(model: model, source: source, actions: actions) {
          opened.append($0.path)
        }.makeView(),
        width: CGFloat(width), height: 400, horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      let index = IndexPath(row: 0, section: 0)
      let cell = try #require(table.cellForRow(at: index) as? MobileChangedFileCell)
      let nestedHeight = table.rectForRow(at: index).height
      #expect(cell.accessibilityValue == "+3 -2")
      #expect(cell.accessibilityActivate())
      await screen.settle()
      #expect(opened == [file.path])
      #expect(cell.accessibilityTraits.contains(.selected))
      let download = try #require(cell.accessibilityCustomActions?.first { $0.name == "Download…" })
      let replacement = ChangedFile(path: "Gone.swift", status: .deleted)
      source.list = .init(files: [replacement], totals: .init(deleted: 1))
      await model.reload()
      await screen.settle()
      #expect(table.cellForRow(at: index) === cell)
      #expect(cell.accessibilityLabel == "\(replacement.status.label) \(replacement.path)")
      #expect((cell.accessibilityValue ?? "").isEmpty)
      #expect(table.rectForRow(at: index).height < nestedHeight)
      #expect(!cell.accessibilityTraits.contains(.selected))
      #expect(cell.accessibilityCustomActions?.contains { $0.name == "Download…" } == false)
      #expect(download.actionHandler?(download) == true)
      #expect(downloads == [file.path])
      let controller = try #require(table.delegate as? MobileChangedFilesController)
      let menu = try #require(
        controller.tableView(table, contextMenuConfigurationForRowAt: index, point: .zero))
      #expect(menu.identifier as? String == replacement.path)
      controller.tableView(table, didSelectRowAt: index)
      await screen.settle()
      #expect(opened == [file.path, replacement.path])
    }

    @Test("Refreshing above the viewport preserves the top file, and arrow keys open the next diff")
    func viewport() async throws {
      let source = FailingChanges(source: ListedSource([:]))
      source.fails = false
      let files = (0..<160).map { ChangedFile(path: "folder/file-\($0).swift", status: .modified) }
      source.list = .init(files: files, totals: .init(modified: 160))
      let model = ChangesModel(source: source)
      await model.reload()
      model.selection = files[120].path
      var opened: [String] = []
      let screen = try InProcessWindow(
        view: ChangedFilesList(model: model, source: source, actions: .none) {
          opened.append($0.path)
        }.makeView())
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      #expect(table.indexPathsForVisibleRows?.contains(IndexPath(row: 120, section: 0)) == true)
      table.setContentOffset(CGPoint(x: 0, y: 1807), animated: false)
      table.layoutIfNeeded()
      let first = try #require(table.indexPathsForVisibleRows?.first)
      let offset = table.rectForRow(at: first).minY - table.contentOffset.y
      let insertion = ChangedFile(path: "new", status: .created)
      source.list = .init(files: [insertion] + files, totals: .init(created: 1, modified: 160))
      await model.reload()
      await screen.settle()
      let next = try #require(table.indexPathsForVisibleRows?.first)
      #expect(next.row == first.row + 1)
      #expect(abs(table.rectForRow(at: next).minY - table.contentOffset.y - offset) < 1)
      #expect(table.indexPathForSelectedRow?.row == 121)
      #expect(opened.isEmpty)
      let controller = try #require(table.delegate as? MobileChangedFilesController)
      #expect(controller.indexPathForPreferredFocusedView(in: table) == next)
      #expect(controller.tableView(table, canFocusRowAt: IndexPath(row: 122, section: 0)))
      #expect(controller.becomeFirstResponder())
      let key = try #require(
        controller.keyCommands.first { $0.input == UIKeyCommand.inputDownArrow })
      let action = try #require(key.action)
      #expect(UIApplication.shared.sendAction(action, to: nil, from: key, for: nil))
      await screen.settle()
      #expect(model.selection == files[121].path)
      #expect(opened == [files[121].path])
      #expect(table.indexPathsForVisibleRows?.contains(IndexPath(row: 122, section: 0)) == true)
      #expect(controller.indexPathForPreferredFocusedView(in: table)?.row == 122)
    }
  }
#endif
