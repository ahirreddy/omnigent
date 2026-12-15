#if os(iOS)
  import OmnigentViewTesting
  import Testing
  import UIKit
  @testable import OmnigentWorkspaceUI

  @MainActor
  @Suite("Mobile Files toolbar", .serialized)
  struct MobileFileTreeToolbarTests {
    private func command(_ title: String, on button: UIButton) throws {
      let action = try #require(button.accessibilityCustomActions?.first { $0.name == title })
      #expect(action.actionHandler?(action) == true)
    }

    @Test(
      "Resizing and expanding filters preserve selection, marked text and keyboard focus",
      arguments: [393, 930])
    func edit(width: Int) async throws {
      let source = ListedSource(["": []])
      let model = FileTreeModel(source: source)
      model.searchDelay = .seconds(60)
      let view = FileTreeView(model: model, source: source, actions: .none).makeView()
      view.semanticContentAttribute = width < 600 ? .forceLeftToRight : .forceRightToLeft
      let screen = try InProcessWindow(
        view: view, width: CGFloat(width), height: 600,
        horizontalSizeClass: width < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let toolbar = try #require(screen.views(MobileFileTreeControls.self).first)
      let field = toolbar.search
      #expect((field.frame.midX < toolbar.filters.frame.midX) == (width < 600))
      let table = try #require(screen.views(UITableView.self).first)
      let oldTop = table.convert(table.bounds, to: screen.window).minY
      #expect(field.becomeFirstResponder())
      field.insertText("sources")
      await screen.settle()
      #expect(model.filter == "sources")
      let point = try #require(field.position(from: field.beginningOfDocument, offset: 3))
      field.selectedTextRange = field.textRange(from: point, to: point)
      try await screen.activate("workspace.tree.searchFilters")
      screen.window.frame.size.width -= 40
      await screen.settle()
      #expect(!toolbar.include.isHidden && !toolbar.exclude.isHidden)
      #expect(table.convert(table.bounds, to: screen.window).minY > oldTop)
      #expect(field.isFirstResponder)
      let selection = try #require(field.selectedTextRange)
      #expect(field.offset(from: field.beginningOfDocument, to: selection.start) == 3)
      field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
      model.showsHidden.toggle()
      await screen.settle()
      #expect(field.markedTextRange != nil)
      field.unmarkText()
      #expect(screen.views(UITextField.self).contains(where: { $0 === field }))
      #expect(toolbar.include.becomeFirstResponder())
      toolbar.include.insertText("src/**")
      #expect(toolbar.exclude.becomeFirstResponder())
      toolbar.exclude.insertText("ignored/**")
      #expect(model.include == "src/**" && model.exclude == "ignored/**")
      _ = toolbar.textFieldShouldReturn(field)
      await screen.settle()
      #expect(source.pathSearches.last == [model.filter, model.include, model.exclude])
    }

    @Test("Folder entry focuses on request, cancels cleanly and opens the current draft")
    func chooseFolder() async throws {
      let source = ListedSource(["": [], "sub": []], absoluteRoot: "/workspace")
      source.canBrowseHost = true
      let model = FileTreeModel(source: source)
      let view = FileTreeView(model: model, source: source, actions: .none).makeView()
      let screen = try InProcessWindow(view: view)
      defer { screen.close() }
      await screen.settle()
      let toolbar = try #require(screen.views(MobileFileTreeControls.self).first)
      try command("Go to Folder…", on: toolbar.folder)
      await screen.settle()
      #expect(toolbar.path.isFirstResponder)
      #expect(toolbar.path.text == "/workspace")
      toolbar.path.text = "discarded"
      toolbar.cancel.performPrimaryAction()
      await screen.settle()
      #expect(toolbar.path.isHidden && !toolbar.path.isFirstResponder && model.root.isEmpty)
      try command("Go to Folder…", on: toolbar.folder)
      await screen.settle()
      #expect(toolbar.path.text == "/workspace")
      toolbar.path.text = "sub"
      _ = toolbar.textFieldShouldReturn(toolbar.path)
      await screen.settle()
      #expect(model.root == "sub" && toolbar.rootLabel.text == "sub")
      #expect(toolbar.path.isHidden)
      try command("Back to Working Folder", on: toolbar.folder)
      await screen.settle()
      #expect(model.root.isEmpty)
    }

    @Test("VoiceOver can open the native sort menu from the file tree")
    func openSortMenu() async throws {
      let source = ListedSource(["": []])
      let model = FileTreeModel(source: source)
      let view = FileTreeView(model: model, source: source, actions: .none).makeView()
      let screen = try InProcessWindow(view: view)
      defer { screen.close() }
      await screen.settle()
      let toolbar = try #require(screen.views(MobileFileTreeControls.self).first)
      #expect(toolbar.order.accessibilityActivate())
      await screen.settle(.milliseconds(180))
      #expect(screen.shows("Size") && screen.shows("Last edited"))
      screen.controller.presentedViewController?.dismiss(animated: false)
      await screen.settle()
    }

    @Test("Ordering, hidden files and refresh operate on the displayed tree")
    func buttons() async throws {
      let source = ListedSource(["": [WorkspaceEntry(path: ".hidden", kind: .file)]])
      let model = FileTreeModel(source: source)
      let view = FileTreeView(model: model, source: source, actions: .none).makeView()
      let screen = try InProcessWindow(view: view)
      defer { screen.close() }
      await screen.settle()
      let toolbar = try #require(screen.views(MobileFileTreeControls.self).first)
      #expect(toolbar.folder.isHidden)
      #expect(toolbar.order.showsMenuAsPrimaryAction && toolbar.order.menu != nil)
      let sortAction = try #require(toolbar.order.menuActions().first { $0.title == "Size" })
      let menuItem = UIButton(primaryAction: sortAction)
      menuItem.sendActions(for: .primaryActionTriggered)
      await screen.settle()
      #expect(model.sort == .size)
      #expect(toolbar.order.accessibilityLabel == "Sort files: Size")
      #expect(toolbar.order.menuActions().first { $0.title == "Size" }?.state == .on)
      try await screen.activate("workspace.tree.hidden")
      await screen.settle()
      #expect(model.rows.first?.entry?.path == ".hidden")
      #expect(toolbar.hiddenFiles.accessibilityLabel == "Hide hidden files")
      source.requests.removeAll()
      toolbar.refresh.performPrimaryAction()
      toolbar.refresh.performPrimaryAction()
      #expect(!toolbar.refresh.isEnabled)
      await screen.settle()
      #expect(source.requests == ["list "])
      #expect(toolbar.refresh.isEnabled)
    }
  }
#endif
