#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentWorkspaceUI

  /// The tree's controls: search, sort, folders, retry and row menus.
  @MainActor
  @Suite("File tree interactions", .serialized)
  struct FileTreeInteractionTests {
    private static let tree = FileTreeViewTests.tree
    private static let files = FileTreeViewTests.files

    func tree(_ source: ListedSource) async -> FileTreeModel {
      let model = FileTreeModel(source: source)
      await model.loadRoot()
      return model
    }

    func hosted(
      _ model: FileTreeModel, _ source: ListedSource, actions: WorkspaceActions = .none,
      height: CGFloat = 320
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        FileTreeView(model: model, source: source, actions: actions).makeView(), width: 320,
        height: height)
    }

    @Test("the filter button shows the include and exclude fields and hides them again")
    func searchFilters() async throws {
      let source = ListedSource(Self.tree)
      let model = await tree(source)
      let screen = hosted(model, source)
      defer { screen.close() }
      let before = screen.controls.count
      try screen.click(try #require(screen.appKitButtons.first))
      #expect(model.showsSearchFilters)
      #expect(await settle(screen) { screen.controls.count == before + 2 })
      try screen.click(try #require(screen.appKitButtons.first))
      #expect(!model.showsSearchFilters)
      #expect(await settle(screen) { screen.controls.count == before })
    }

    @Test("the eye button shows hidden files, and refresh reads the tree again")
    func hiddenAndRefresh() async throws {
      let source = ListedSource(Self.tree)
      let model = await tree(source)
      let screen = hosted(model, source)
      defer { screen.close() }
      #expect(!model.rows.contains { $0.id == ".env" })
      let buttons = screen.appKitButtons
      try #require(buttons.count >= 3)
      try screen.click(buttons[1])
      #expect(model.showsHidden)
      #expect(model.rows.contains { $0.id == ".env" })
      try screen.click(screen.appKitButtons[1])
      #expect(!model.showsHidden)
      source.requests = []
      try screen.click(screen.appKitButtons[2])
      #expect(await settle(screen) { source.requests == ["list "] })
    }

    @Test("the sort menu lists every order and choosing one sorts the tree")
    func sortMenu() async throws {
      let source = ListedSource(["": Self.files])
      let model = await tree(source)
      let screen = hosted(model, source)
      defer { screen.close() }
      let menu = try screen.menu(ofPopUp: 0)
      for sort in FileTreeSort.allCases {
        try screen.choose(sort.title, in: menu)
        #expect(model.sort == sort)
      }
      try screen.choose("Size", in: menu)
      #expect(model.rows.compactMap(\.entry).first?.name == "z.md", "largest first")
    }

    @Test("the folder menu copies, reveals and opens the working folder")
    func folderMenu() async throws {
      SystemSideEffects.reset()
      var revealed: [String] = []
      var opened: [String] = []
      let source = ListedSource(Self.tree, absoluteRoot: "/work")
      let model = await tree(source)
      let screen = hosted(
        model, source,
        actions: WorkspaceActions(
          reveal: { revealed.append($0) }, openExternally: { opened.append($0) }))
      defer { screen.close() }
      let menu = try screen.menu(ofPopUp: 1)
      #expect(
        menu.items.map(\.title).filter { !$0.isEmpty } == [
          "Copy Folder Path", "Reveal in Finder", "Open in Editor",
        ])
      try screen.choose("Copy Folder Path", in: menu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "/work")
      try screen.choose("Reveal in Finder", in: menu)
      try screen.choose("Open in Editor", in: menu)
      #expect(revealed == ["/work"])
      #expect(opened == ["/work"])
    }

    @Test("without a known root there is no folder menu")
    func noFolderMenu() async {
      let source = ListedSource(Self.tree)
      let model = await tree(source)
      let screen = hosted(model, source)
      defer { screen.close() }
      #expect(screen.popUps.count == 1, "only the sort menu")
    }

    @Test("typing in the filter searches on return and lists matches with their folders")
    func filterSearch() async throws {
      let source = ListedSource(Self.tree)
      source.matches = PathSearchResult(
        entries: [
          WorkspaceEntry(path: "src/main.rs", kind: .file),
          WorkspaceEntry(path: "src/util", kind: .directory),
        ], truncated: true)
      let model = await tree(source)
      model.searchDelay = .seconds(60)
      let screen = hosted(model, source)
      defer { screen.close() }
      try screen.clickAny(0)
      try screen.type("mai")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(model.filter == "mai")
      #expect(await settle(screen) { source.requests.contains("search mai") })
      #expect(await settle(screen) { model.rows.count == 3 })
      #expect(model.rows.last?.content == .note("More files match. Refine the search to see them."))
      // The rows change before the list draws them.
      _ = await settle(screen) { (try? shownString(screen))?.contains("More files match") == true }
      let text = try shownString(screen)
      let entry = screen.allViews.compactMap { $0 as? MacFileTreeCell }
        .first { $0.row?.id == "src/main.rs" }
      #expect(entry?.accessibilityLabel() == "main.rs")
      #expect(text.contains("More files match"), "read: \(text)")
    }

    /// The first row's chevron: the first control at a row's leading edge, under the search field.
    private func firstChevron(
      _ screen: OffscreenWindow<NSView>
    ) throws -> CGRect {
      let button = try #require(
        screen.allViews.compactMap { $0 as? MacFileTreeCell }
          .first { $0.row?.id == "src" }?.disclosure)
      return button.convert(button.bounds, to: screen.host)
    }

    @Test("a chevron expands and collapses its folder")
    func chevron() async throws {
      let source = ListedSource(Self.tree)
      let model = await tree(source)
      let screen = hosted(model, source)
      defer { screen.close() }
      let chevron = try firstChevron(screen)
      try screen.click(CGPoint(x: chevron.midX, y: chevron.midY))
      #expect(await settle(screen) { model.expanded.contains("src") })
      #expect(await settle(screen) { model.rows.contains { $0.id == "src/main.rs" } })
      let again = try firstChevron(screen)
      try screen.click(CGPoint(x: again.midX, y: again.midY))
      #expect(await settle(screen) { !model.expanded.contains("src") })
    }

    @Test("Load more reads the next page")
    func loadMore() async throws {
      let source = ListedSource(["": Self.files])
      source.nextCursors[""] = "next"
      let model = await tree(source)
      #expect(model.rows.last?.content == .loadMore)
      source.entries[""] = [WorkspaceEntry(path: "zz.txt", kind: .file)]
      let screen = hosted(model, source)
      defer { screen.close() }
      try screen.click(try #require(screen.appKitButtons.last))
      #expect(await settle(screen) { model.rows.contains { $0.id == "zz.txt" } })
      #expect(model.rows.last?.content != .loadMore)
    }

    @Test("a root that can't be read offers Try Again, and it recovers")
    func rootFailure() async throws {
      let source = ListedSource(Self.tree)
      source.failure = WorkspaceFailure(.runnerOffline, message: "The agent is asleep")
      let model = await tree(source)
      let screen = hosted(model, source)
      defer { screen.close() }
      #expect(try shownString(screen).contains("Agent Is Asleep"))
      source.failure = nil
      let retry = try #require(screen.controlFrames.last)
      try screen.click(CGPoint(x: retry.midX, y: retry.midY))
      #expect(await settle(screen) { model.rootFailure == nil })
      #expect(await settle(screen) { model.rows.contains { $0.id == "readme.md" } })
    }

    @Test("a folder that can't be read shows in place with Retry; an empty one says so")
    func folderStates() async throws {
      let source = ListedSource(Self.tree)
      let model = await tree(source)
      source.failure = WorkspaceFailure(.forbidden, message: "No access")
      await model.expand("src")
      source.failure = nil
      let screen = hosted(model, source)
      defer { screen.close() }
      #expect(try shownString(screen).contains("No access"))
      try screen.click(try #require(screen.appKitButtons.last))
      #expect(await settle(screen) { model.rows.contains { $0.id == "src/main.rs" } })
      await model.expand("empty")
      model.collapse("src")
      let emptyRow = FileTreeModel.Row(id: "x", directory: "x", depth: 0, content: .empty)
      #expect(emptyRow.entry == nil)
    }

    @Test("a row's context menu copies paths; a folder has no Quick Look or Share")
    func contextMenus() async throws {
      SystemSideEffects.reset()
      var shared: [String] = []
      var looked: [String] = []
      var downloaded: [String] = []
      let source = ListedSource(Self.tree, absoluteRoot: "/work")
      let model = await tree(source)
      var actions = WorkspaceActions(share: { shared.append($0) }, quickLook: { looked.append($0) })
      actions.download = { downloaded.append($0) }
      let screen = hosted(model, source, actions: actions)
      defer { screen.close() }
      let chevron = try firstChevron(screen)
      let folderRow = CGPoint(x: 160, y: chevron.midY)
      let folderMenu = try #require(try screen.contextMenuUnder(folderRow))
      #expect(!folderMenu.items.map(\.title).contains("Quick Look"))
      #expect(!folderMenu.items.map(\.title).contains("Share\u{2026}"))
      #expect(!folderMenu.items.map(\.title).contains("Download\u{2026}"))
      let fileRow = CGPoint(x: 160, y: chevron.midY + 22)
      try screen.click(CGPoint(x: screen.host.bounds.maxX - 11, y: fileRow.y))
      #expect(downloaded == ["future"])
      #expect(model.selection == nil)
      let fileMenu = try #require(try screen.contextMenuUnder(fileRow))
      try screen.choose("Download\u{2026}", in: fileMenu)
      #expect(downloaded == ["future", "future"])
      try screen.choose("Quick Look", in: fileMenu)
      try screen.choose("Share\u{2026}", in: fileMenu)
      try screen.choose("Copy Path", in: fileMenu)
      // Sorted by name, the row after the folder is "future".
      #expect(looked == ["future"])
      #expect(shared == ["future"])
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == "future")
    }

    @Test("the arrow keys and return move through the tree once it has focus")
    func keyboard() async throws {
      let source = ListedSource(Self.tree)
      let model = await tree(source)
      var opened: [String] = []
      model.onOpen = { opened.append($0.path) }
      let screen = hosted(model, source)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? FileTreeTableView }.first)
      let scroll = try #require(table.enclosingScrollView)
      let scrollArea = scroll.convert(scroll.bounds, to: screen.host)
      try screen.click(CGPoint(x: scrollArea.midX, y: scrollArea.maxY - 8))
      let (down, upKey, right, left) = (125 as UInt16, 126 as UInt16, 124 as UInt16, 123 as UInt16)
      try screen.press(keyCode: down, characters: "\u{F701}")
      #expect(model.selection == "src")
      try screen.press(keyCode: right, characters: "\u{F703}")
      #expect(await settle(screen) { model.expanded.contains("src") })
      try screen.press(keyCode: down, characters: "\u{F701}")
      #expect(model.selection == "src/main.rs")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(await settle(screen) { opened == ["src/main.rs"] })
      try screen.press(keyCode: left, characters: "\u{F702}")
      #expect(model.selection == "src")
      try screen.press(keyCode: upKey, characters: "\u{F700}")
      #expect(model.selection == "src")
    }
  }
  extension FileTreeInteractionTests {
    @Test("a reused file row switches its size, folder and accessible actions")
    func reusedPresentation() {
      let cell = MacFileTreeCell()
      let folder = WorkspaceEntry(path: "Source", kind: .directory)
      let file = WorkspaceEntry(path: "Source/Main.swift", kind: .file, size: 4096)
      let listing = FileTreeModel.Row(
        id: file.path, directory: "Source", depth: 1, content: .entry(file, isExpanded: false))
      var row = listing
      cell.show(file, row: row, download: nil)
      #expect(cell.disclosure == nil && cell.downloadButton == nil)
      cell.show(file, row: row, download: { _ in })
      let downloadButton = cell.downloadButton
      #expect(cell.disclosure == nil && downloadButton != nil)
      #expect(cell.accessibilityValue() as? String == listing.sizeLabel)
      #expect(cell.accessibilityCustomActions()?.map(\.name) == ["Download"])
      row.content = .match(file)
      cell.show(file, row: row, download: nil)
      #expect(cell.accessibilityValue() as? String == "Source")
      #expect(cell.accessibilityCustomActions()?.isEmpty == true)
      cell.show(
        folder,
        row: .init(
          id: folder.path, directory: "", depth: 0,
          content: .entry(folder, isExpanded: true)), download: nil)
      #expect(cell.accessibilityValue() as? String == "Expanded")
      #expect(cell.accessibilityCustomActions()?.map(\.name) == ["Collapse Source"])
      cell.show(file, row: listing, download: { _ in })
      #expect(cell.accessibilityValue() as? String == listing.sizeLabel)
      #expect(cell.disclosure?.isHidden == true)
      #expect(cell.downloadButton === downloadButton)
      #expect(cell.downloadButton?.accessibilityLabel() == "Download Main.swift")
    }

    @Test("reused rows open their current file by click and accessibility press")
    func reusedEntry() async throws {
      let source = ListedSource(["": Self.files])
      let model = await tree(source)
      var opened: [String] = []
      model.onOpen = { opened.append($0.path) }
      let screen = hosted(model, source)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? FileTreeTableView }.first)
      let cell = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? MacFileTreeCell)
      let first = try #require(cell.row?.entry)
      try screen.click(cell)
      #expect(await settle(screen) { opened == [first.path] })
      model.sort = .size
      await flush(screen)
      let changed = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? MacFileTreeCell)
      #expect(changed === cell)
      let current = try #require(changed.row?.entry)
      #expect(current.path != first.path)
      #expect(changed.accessibilityIdentifier() == "workspace.tree.row." + current.path)
      #expect(changed.accessibilityPerformPress())
      #expect(await settle(screen) { opened == [first.path, current.path] })
    }

    @Test(
      "an owner can navigate above the workspace and reveal the active relative file from there")
    func ownerFolder() async throws {
      let folder = WorkspaceEntry(path: "/work/repo", kind: .directory)
      let notes = WorkspaceEntry(path: "/work/repo/notes.md", kind: .file)
      let docs = WorkspaceEntry(path: "/work/repo/docs", kind: .directory)
      let source = ListedSource(
        ["": [], "/": [], "/work": [folder], folder.path: [notes, docs], docs.path: []],
        absoluteRoot: "/work/repo")
      let model = FileTreeModel(source: source)
      await model.loadRoot()
      #expect(model.parentFolder == nil)
      await model.showFolder("/work")
      #expect(model.root.isEmpty)
      source.canBrowseHost = true
      #expect(model.parentFolder == "/work")
      let screen = hosted(model, source)
      defer { screen.close() }
      let menu = try screen.menu(ofPopUp: 1)
      #expect(menu.items.contains { $0.title == "Go to Folder…" })
      try screen.choose("Go to Parent Folder", in: menu)
      #expect(await settle(screen) { model.root == "/work" && model.parentFolder == "/" })
      await model.reveal("notes.md")
      #expect(model.root == "/work" && model.selection == notes.path)
      var opened = ""
      await model.activateSelection { opened = $0.path }
      #expect(opened == "notes.md")
      await model.reveal("docs", expandingFolder: true)
      #expect(model.selection == docs.path && model.expanded.contains(docs.path))
      #expect(!model.expanded.contains("docs"))
      #expect(
        WorkspaceFileBreadcrumbs.segments("/other/notes.md") == ["/other", "/other/notes.md"])
      await model.showFolder("/")
      #expect(model.parentFolder == nil)
      await model.showFolder("/work/repo/./")
      #expect(model.root.isEmpty)
      await model.showFolder("/work")
      source.canBrowseHost = false
      await model.dismissHostFolders()
      #expect(model.root.isEmpty && !model.expanded.contains(folder.path))
    }

  }
#endif
