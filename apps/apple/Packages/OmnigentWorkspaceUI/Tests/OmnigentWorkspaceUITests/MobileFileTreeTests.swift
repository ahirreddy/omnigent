#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentWorkspaceUI

  @MainActor
  @Suite("Mobile file tree", .serialized)
  struct MobileFileTreeTests {
    @Test(
      "a folder opens from the keyboard, while menu and VoiceOver actions target the selected entry"
    )
    func folderActions() async throws {
      let folder = WorkspaceEntry(path: "src", kind: .directory)
      let file = WorkspaceEntry(path: "src/main.swift", kind: .file)
      let source = ListedSource(["": [folder], "src": [file]])
      let model = FileTreeModel(source: source)
      await model.loadRoot()
      var opened: [String] = []
      var downloads: [String] = []
      var actions = WorkspaceActions.none
      actions.download = { downloads.append($0) }
      let view = FileTreeView(
        model: model, source: source, actions: actions, openFile: { opened.append($0.path) }
      ).makeView()
      let screen = try InProcessWindow(view: view, width: 393, height: 420)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      #expect(table.becomeFirstResponder())
      func key(_ input: String) throws {
        let command = try #require(
          table.keyCommands?.first { $0.input == input && $0.modifierFlags.isEmpty })
        let action = try #require(command.action)
        #expect(UIApplication.shared.sendAction(action, to: nil, from: command, for: nil))
      }
      try key(UIKeyCommand.inputDownArrow)
      await screen.settle()
      #expect(model.selection == "src")
      let directory = try #require(table.cellForRow(at: IndexPath(row: 0, section: 0)))
      let names = directory.accessibilityCustomActions?.map(\.name) ?? []
      #expect(names.contains("Expand src") && names.contains("Show Folder as Tree Root"))
      #expect(!names.contains("Download…"))
      try key(UIKeyCommand.inputRightArrow)
      await screen.settle()
      #expect(model.expanded.contains("src"))
      try key(UIKeyCommand.inputRightArrow)
      await screen.settle()
      let child = try #require(table.cellForRow(at: IndexPath(row: 1, section: 0)))
      #expect(model.selection == file.path && child.accessibilityTraits.contains(.selected))
      #expect(child.accessibilityActivate())
      await screen.settle()
      #expect(opened == [file.path])
      let download = try #require(
        child.accessibilityCustomActions?.first { $0.name == "Download…" })
      #expect(download.actionHandler?(download) == true)
      #expect(downloads == [file.path])
      try key(UIKeyCommand.inputLeftArrow)
      await screen.settle()
      #expect(model.selection == folder.path)
      try key("\r")
      await screen.settle()
      #expect(!model.expanded.contains(folder.path))
    }

    @Test("Retry and Load more act on the expanded directory")
    func folderStatus() async throws {
      let source = ListedSource(["": [WorkspaceEntry(path: "src", kind: .directory)]])
      let model = FileTreeModel(source: source)
      await model.loadRoot()
      source.failure = WorkspaceFailure(.forbidden, message: "Access denied")
      await model.expand("src")
      let view = FileTreeView(model: model, source: source, actions: .none).makeView()
      let screen = try InProcessWindow(view: view)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      let retry = try #require(
        table.visibleCells.first { $0.accessibilityLabel?.contains("Retry") == true })
      source.failure = nil
      source.nextCursors["src"] = "next"
      source.entries["src"] = [WorkspaceEntry(path: "src/one", kind: .file)]
      source.requests = []
      #expect(retry.accessibilityActivate())
      await screen.settle()
      let more = try #require(table.visibleCells.first { $0.accessibilityLabel == "Load more" })
      #expect(more.accessibilityTraits.contains(.button))
      source.entries["src"] = [WorkspaceEntry(path: "src/two", kind: .file)]
      #expect(more.accessibilityActivate())
      await screen.settle()
      #expect(source.requests == ["list src", "list src"])
      #expect(
        table.visibleCells.contains { $0.accessibilityIdentifier == "workspace.tree.row.src/two" })
    }

    @Test(
      "scrolling retains a file when earlier rows are inserted and honors an external selection",
      arguments: [393, 930])
    func anchor(width: Int) async throws {
      let files = (0..<160).map {
        WorkspaceEntry(path: "file-" + "00\($0)".suffix(3), kind: .file)
      }
      let source = ListedSource(["": files])
      let model = FileTreeModel(source: source)
      await model.loadRoot()
      let view = FileTreeView(model: model, source: source, actions: .none).makeView()
      let screen = try InProcessWindow(
        view: view, width: CGFloat(width), height: 420,
        horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(UITableView.self).first)
      table.setContentOffset(CGPoint(x: 0, y: 1800), animated: false)
      await screen.settle()
      func top() throws -> (String, CGFloat) {
        let path = try #require(table.indexPathsForVisibleRows?.first)
        let cell = try #require(table.cellForRow(at: path))
        return (
          try #require(cell.accessibilityIdentifier),
          table.rectForRow(at: path).minY - table.contentOffset.y
        )
      }
      let before = try top()
      source.entries[""] = [WorkspaceEntry(path: "added", kind: .file)] + files
      await model.refresh()
      await screen.settle()
      let after = try top()
      #expect(before.0 == after.0 && abs(before.1 - after.1) < 1)
      model.selection = files.last?.path
      await screen.settle()
      let selected = try #require(table.indexPathForSelectedRow)
      let cell = try #require(table.cellForRow(at: selected))
      #expect(cell.accessibilityIdentifier == "workspace.tree.row.file-159")
      #expect(cell.accessibilityTraits.contains(.selected))
      #expect(table.visibleCells.count < 30)
    }

    @Test("compact navigation pushes a file and popping back restores the tree")
    func compactBrowser() async throws {
      let model = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
      let browser = WorkspaceBrowserView(model: model)
      let root = browser.makeView()
      let screen = try InProcessWindow(view: root)
      defer { screen.close() }
      await screen.settle()
      let navigation = try #require(
        screen.window.rootViewController?.children.compactMap { $0 as? UINavigationController }
          .first)
      let panel = try #require(navigation.topViewController)
      await model.open(.file(path: WorkspaceSamples.mainFile.path, line: 4))
      await screen.settle(.milliseconds(450))
      #expect(navigation.viewControllers.count == 2)
      let source = try #require(screen.views(MobileSourceList.self).first)
      browser.update(root)
      await screen.settle()
      #expect(screen.views(MobileSourceList.self).first === source)
      _ = navigation.popViewController(animated: false)
      await screen.settle()
      #expect(model.document == nil)
      #expect(navigation.topViewController === panel)
    }

    @Test("a regular-width browser keeps the list and file side by side")
    func regularBrowser() async throws {
      let model = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
      await model.open(.file(path: WorkspaceSamples.mainFile.path, line: 4))
      let screen = try InProcessWindow(
        view: WorkspaceBrowserView(model: model).makeView(),
        width: 1_100, height: 760, horizontalSizeClass: .regular)
      defer { screen.close() }
      await screen.settle()
      let tabs = try #require(
        screen.views(UISegmentedControl.self).first {
          $0.accessibilityIdentifier == "workspace.panel.tabs"
        })
      let source = try #require(screen.views(MobileSourceList.self).first)
      let left = source.convert(source.bounds, to: screen.window)
      let right = tabs.convert(tabs.bounds, to: screen.window)
      #expect(left.width > 280 && left.maxX <= right.minX)
      tabs.selectedSegmentIndex = 1
      tabs.sendActions(for: .valueChanged)
      await screen.settle()
      #expect(model.tab == .search)
      #expect(screen.views(MobileSourceList.self).first === source)
    }
  }
#endif
