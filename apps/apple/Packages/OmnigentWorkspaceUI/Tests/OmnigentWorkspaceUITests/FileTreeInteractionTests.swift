#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentWorkspaceUI
  import Testing

  /// Core FileTreeView interactions: hidden/refresh, sort, search globs, disclosure, pagination,
  /// root retry, and owner host-folder navigation.
  @MainActor
  @Suite("File tree interactions", .serialized)
  struct FileTreeInteractionTests {
    static let files = [
      WorkspaceEntry(path: "a.txt", kind: .file, size: 12),
      WorkspaceEntry(path: "a-rather-longer-name.txt", kind: .file, size: 12_000),
      WorkspaceEntry(path: "mid.rs", kind: .file, size: 4_096),
      WorkspaceEntry(path: "z.md", kind: .file, size: 1_048_576),
    ]

    static let tree: [String: [WorkspaceEntry]] = [
      "": [
        WorkspaceEntry(path: "src", kind: .directory),
        WorkspaceEntry(path: ".env", kind: .file, size: 10),
        WorkspaceEntry(path: "readme.md", kind: .file, size: 2_000),
      ],
      "src": [
        WorkspaceEntry(path: "src/.hidden", kind: .file, size: 1),
        WorkspaceEntry(path: "src/main.rs", kind: .file, size: 40),
      ],
      "empty": [],
    ]

    private func loadedTree(_ source: ListedSource) async -> FileTreeModel {
      let model = FileTreeModel(source: source)
      await model.loadRoot()
      return model
    }

    private func hosted(
      _ model: FileTreeModel, _ source: ListedSource, actions: WorkspaceActions = .none
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        FileTreeView(model: model, source: source, actions: actions).makeView(), width: 320,
        height: 360)
    }

    private func editableFields(_ screen: OffscreenWindow<NSView>) -> [NSTextField] {
      screen.allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        .sorted {
          $0.convert($0.bounds, to: screen.host).minY < $1.convert($1.bounds, to: screen.host).minY
        }
    }

    @Test("toggling hidden files, refreshing, and sorting update the tree")
    func toolbarActions() async throws {
      let source = ListedSource(Self.tree)
      let model = await loadedTree(source)
      let screen = hosted(model, source)
      defer { screen.close() }
      #expect(!model.rows.contains { $0.id == ".env" })
      try screen.click(screen.appKitButtons[1])
      #expect(model.showsHidden && model.rows.contains { $0.id == ".env" })
      source.requests = []
      try screen.click(screen.appKitButtons[2])
      #expect(await settle(screen) { source.requests == ["list "] })
      let menu = try screen.menu(ofPopUp: 0)
      try screen.choose("Size", in: menu)
      #expect(model.sort == .size)
    }

    @Test("chevron toggles expansion and Load more reads the next page")
    func chevronAndPagination() async throws {
      let source = ListedSource(Self.tree)
      let model = await loadedTree(source)
      let screen = hosted(model, source)
      defer { screen.close() }
      let button = try #require(
        screen.allViews.compactMap { $0 as? MacFileTreeCell }
          .first { $0.row?.id == "src" }?.disclosure)
      let frame = button.convert(button.bounds, to: screen.host)
      try screen.click(CGPoint(x: frame.midX, y: frame.midY))
      #expect(await settle(screen) { model.rows.contains { $0.id == "src/main.rs" } })

      let paged = ListedSource(["": Self.files])
      paged.nextCursors[""] = "next"
      let pagedModel = await loadedTree(paged)
      paged.entries[""] = [WorkspaceEntry(path: "zz.txt", kind: .file)]
      let pagedScreen = hosted(pagedModel, paged)
      defer { pagedScreen.close() }
      try pagedScreen.click(try #require(pagedScreen.appKitButtons.last))
      #expect(await settle(pagedScreen) { pagedModel.rows.contains { $0.id == "zz.txt" } })
    }

    @Test("a failed root offers Try Again and late stale failures cannot overwrite a loaded root")
    func rootFailureAndWakeRace() async throws {
      let source = ListedSource(Self.tree)
      source.failure = WorkspaceFailure(.runnerOffline, message: "The agent is asleep")
      let model = await loadedTree(source)
      let screen = hosted(model, source)
      defer { screen.close() }
      #expect(try shownString(screen).contains("Agent Is Asleep"))
      source.failure = nil
      let retry = try #require(screen.controlFrames.last)
      try screen.click(CGPoint(x: retry.midX, y: retry.midY))
      #expect(await settle(screen) { model.rows.contains { $0.id == "readme.md" } })

      let raceSource = ListedSource(["": Self.files])
      let raceModel = FileTreeModel(source: raceSource)
      raceSource.failure = WorkspaceFailure(.runnerOffline, message: "Runner is connecting")
      var release: CheckedContinuation<Void, Never>?
      raceSource.beforeDirectoryRead = { await withCheckedContinuation { release = $0 } }
      let stale = Task { await raceModel.loadRoot() }
      while release == nil { await Task.yield() }
      raceSource.beforeDirectoryRead = nil
      raceSource.failure = nil
      await raceModel.retry(raceModel.root)
      release?.resume()
      await stale.value
      #expect(raceModel.hasLoadedRoot && raceModel.rootFailure == nil)
    }

    @Test("typing query and include/exclude globs runs a filtered path search")
    func globsReachTheSearch() async throws {
      let source = ListedSource(Self.tree)
      source.matches = PathSearchResult(
        entries: [WorkspaceEntry(path: "src/main.rs", kind: .file)], truncated: true)
      let model = await loadedTree(source)
      model.searchDelay = .milliseconds(10)
      let screen = hosted(model, source)
      defer { screen.close() }
      try screen.click(try #require(editableFields(screen).first))
      try screen.type("mai")
      #expect(await settle(screen) { source.pathSearches.last == ["mai", "", ""] })
      try screen.click(try #require(screen.appKitButtons.first))
      #expect(await settle(screen) { editableFields(screen).count == 3 })
      try screen.click(editableFields(screen)[1])
      try screen.type("src/**")
      #expect(await settle(screen) { source.pathSearches.last == ["mai", "src/**", ""] })
      try screen.click(editableFields(screen)[2])
      try screen.type("*.md")
      #expect(await settle(screen) { source.pathSearches.last == ["mai", "src/**", "*.md"] })
      #expect(await settle(screen) { model.rows.contains { $0.id == "src/main.rs" } })
    }

    @Test("owner can browse above workspace, reveal active files, and dismiss host folders")
    func ownerFolder() async throws {
      let folder = WorkspaceEntry(path: "/work/repo", kind: .directory)
      let notes = WorkspaceEntry(path: "/work/repo/notes.md", kind: .file)
      let source = ListedSource(
        ["": [], "/": [], "/work": [folder], folder.path: [notes]],
        absoluteRoot: "/work/repo")
      let model = FileTreeModel(source: source)
      await model.loadRoot()
      #expect(model.parentFolder == nil)
      source.canBrowseHost = true
      #expect(model.parentFolder == "/work")
      let screen = hosted(model, source)
      defer { screen.close() }
      let menu = try screen.menu(ofPopUp: 1)
      try screen.choose("Go to Parent Folder", in: menu)
      #expect(await settle(screen) { model.root == "/work" && model.parentFolder == "/" })
      await model.reveal("notes.md")
      #expect(model.root == "/work" && model.selection == notes.path)
      var opened = ""
      await model.activateSelection { opened = $0.path }
      #expect(opened == "notes.md")
      source.canBrowseHost = false
      await model.dismissHostFolders()
      #expect(model.root.isEmpty)
    }
  }
#endif
