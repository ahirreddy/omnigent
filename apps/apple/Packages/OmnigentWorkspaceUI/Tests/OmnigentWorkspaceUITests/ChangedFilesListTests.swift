#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentWorkspaceUI

  /// The changes tab: its states, the summary, and opening a file's diff.
  @MainActor
  @Suite("Changed files list", .serialized)
  struct ChangedFilesListTests {
    private func hosted(
      _ model: ChangesModel, source: any WorkspaceDataSource, actions: WorkspaceActions = .none,
      onOpen: @escaping (ChangedFile) -> Void = { _ in }
    ) -> OffscreenWindow<ChangedFilesList> {
      OffscreenWindow(
        ChangedFilesList(model: model, source: source, actions: actions, onOpen: onOpen),
        width: 360, height: 400)
    }

    @Test("workspace lists wait for launch, load on ready and keep cached files during a wake")
    func sandboxLifecycle() async throws {
      let source = ListedSource(["": FileTreeViewTests.files])
      let model = ChangesModel(source: source)
      let tree = FileTreeModel(source: source)
      func panel(_ phase: WorkspaceListSandbox) -> some View {
        VStack {
          FileTreeView(model: tree, source: source, actions: .none, sandbox: phase)
          ChangedFilesList(model: model, source: source, actions: .none, sandbox: phase) { _ in }
        }
      }
      let screen = OffscreenWindow(panel(.starting), width: 460, height: 580)
      defer { screen.close() }
      await flush(screen)
      #expect(try shownString(screen).contains("Starting sandbox"))
      #expect(source.requests.isEmpty)
      #expect(model.state.value == nil)

      screen.host.rootView = panel(.available)
      #expect(await settle(screen) { tree.hasLoadedRoot && model.state.value != nil })
      screen.host.rootView = panel(.asleep)
      await flush(screen)
      #expect(
        screen.allViews.compactMap { $0 as? MacFileTreeCell }
          .contains { $0.row?.entry?.path == "a.txt" })
      #expect(try !shownString(screen).contains("Sandbox Is Asleep"))

      let denied = WorkspaceFailure(.forbidden, message: "Access denied")
      #expect(!WorkspaceListSandbox.starting.showsHint(loaded: false, failure: denied))
    }

    @Test("the list loads itself, and shows each file's name and folder")
    func loads() async throws {
      let source = SampleWorkspaceDataSource()
      let model = ChangesModel(source: source)
      let screen = hosted(model, source: source)
      defer { screen.close() }
      #expect(await settle(screen) { model.state.value != nil })
      await flush(screen)
      let list = try #require(model.state.value)
      let read = try shownString(screen)
      #expect(read.contains("\(list.totals.files) changed"), "read: \(read)")
      let cells = screen.allViews.compactMap { $0 as? MacChangedFileCell }
      for file in list.files {
        let cell = try #require(cells.first { $0.file?.path == file.path })
        let labels = cell.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains(WorkspacePaths.name(of: file.path)))
        #expect(labels.contains(WorkspacePaths.directory(of: file.path)))
        #expect(cell.accessibilityLabel() == "\(file.status.label) \(file.path)")
      }
    }

    @Test("selecting a row opens its diff")
    func selectionOpens() async throws {
      let source = SampleWorkspaceDataSource()
      let model = ChangesModel(source: source)
      var opened: [String] = []
      let screen = hosted(model, source: source) { opened.append($0.path) }
      defer { screen.close() }
      #expect(await settle(screen) { model.state.value != nil })
      await flush(screen)
      let file = try #require(model.state.value?.files.first)
      model.selection = file.path
      #expect(await settle(screen) { opened == [file.path] })
    }

    @Test("clicking a row selects it and opens its diff, and another row opens that one")
    func rowClickOpens() async throws {
      let source = SampleWorkspaceDataSource()
      let model = ChangesModel(source: source)
      var opened: [String] = []
      let screen = hosted(model, source: source) { opened.append($0.path) }
      defer { screen.close() }
      #expect(await settle(screen) { model.state.value != nil })
      await flush(screen)
      let files = try #require(model.state.value?.files)
      try #require(files.count >= 2)
      let rows = screen.listRowPoints
      try #require(rows.count == files.count, "\(rows.count) rows for \(files.count) files")
      #expect(model.selection == nil)
      try screen.click(rows[1])
      #expect(await settle(screen) { opened == [files[1].path] })
      #expect(model.selection == files[1].path)
      try screen.click(rows[0])
      #expect(await settle(screen) { opened == [files[1].path, files[0].path] })
      #expect(model.selection == files[0].path)
    }

    @Test("a row's menu copies its path, relative or absolute, and reveals it in Finder")
    func rowMenu() async throws {
      SystemSideEffects.reset()
      let source = SampleWorkspaceDataSource()
      let model = ChangesModel(source: source)
      var revealed: [String] = []
      var opened: [String] = []
      var downloaded: [String] = []
      var actions = WorkspaceActions(reveal: { revealed.append($0) })
      actions.download = { downloaded.append($0) }
      let screen = hosted(model, source: source, actions: actions) { opened.append($0.path) }
      defer { screen.close() }
      #expect(await settle(screen) { model.state.value != nil })
      await flush(screen)
      let files = try #require(model.state.value?.files)
      let rows = screen.listRowPoints
      try #require(rows.count == files.count && files.count >= 2)
      let absolute = try #require(source.absoluteLocation(of: files[1].path))
      let menu = try #require(try screen.contextMenu(at: rows[1]))
      try screen.choose("Copy Path", in: menu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == files[1].path)
      try screen.choose("Copy Absolute Path", in: menu)
      #expect(SystemSideEffects.pasteboard.string(forType: .string) == absolute)
      try screen.choose("Reveal in Finder", in: menu)
      #expect(revealed == [absolute])
      let current = try #require(files.firstIndex { $0.status != .deleted })
      let deleted = try #require(files.firstIndex { $0.status == .deleted })
      let downloadButton = try #require(
        screen.appKitButtons.first {
          $0.accessibilityIdentifier() == "workspace.row.download." + files[current].path
        })
      try screen.click(downloadButton)
      #expect(downloaded == [files[current].path])
      let currentMenu = try #require(try screen.contextMenu(at: rows[current]))
      try screen.choose("Download\u{2026}", in: currentMenu)
      #expect(downloaded == [files[current].path, files[current].path])
      let deletedMenu = try #require(try screen.contextMenu(at: rows[deleted]))
      #expect(!deletedMenu.items.map(\.title).contains("Download\u{2026}"))
      #expect(opened.isEmpty, "the menu opens no diff")
    }

    @Test("a file already open under a diff opens again after another document showed")
    func reopensAfterAnotherDocument() async throws {
      let source = SampleWorkspaceDataSource()
      let browser = WorkspaceBrowserModel(source: source)
      await browser.changes.reload()
      let path = try #require(browser.changes.state.value?.files.first?.path)
      var opened: [String] = []
      let screen = hosted(browser.changes, source: source) { opened.append($0.path) }
      defer { screen.close() }
      browser.changes.selection = path
      #expect(await settle(screen) { opened == [path] })
      await browser.open(.diff(path: path))
      #expect(browser.changes.selection == path, "its own diff keeps the row selected")
      await browser.open(.file(path: "readme.md", line: nil))
      #expect(browser.changes.selection == nil, "another document releases the row")
      await flush(screen)
      browser.changes.selection = path
      #expect(await settle(screen) { opened == [path, path] })
      browser.hideDocument()
      #expect(browser.changes.selection == nil, "going back to the panel releases it too")
    }

    @Test("a failed read offers Try Again, which reads again")
    func failure() async throws {
      let source = ListedSource([:])
      let failing = FailingChanges(source: source)
      let model = ChangesModel(source: failing)
      let screen = hosted(model, source: failing)
      defer { screen.close() }
      #expect(await settle(screen) { model.state.failure != nil })
      await flush(screen)
      #expect(try screen.shows("The server broke"))
      let requests = failing.reads
      failing.fails = false
      let retry = try #require(screen.controlFrames.last)
      #expect(retry.height < 40)
      try screen.click(CGPoint(x: retry.midX, y: retry.midY))
      #expect(await settle(screen) { failing.reads > requests && model.state.failure == nil })
    }

    @Test(
      "the comparison menu changes the reader, persists the choice and reopens the visible diff")
    func comparisons() async throws {
      let source = FailingChanges(source: ListedSource([:]))
      let key = "test.workspace.comparison." + UUID().uuidString
      source.comparisonPreferenceKey = key
      defer { UserDefaults.standard.removeObject(forKey: key) }
      source.features = .init(branchPoint: true, revisions: true, refs: true)
      source.fails = false
      let browser = WorkspaceBrowserModel(source: source)
      let model = browser.changes
      let screen = hosted(model, source: source)
      defer { screen.close() }
      #expect(await settle(screen) { model.snapshot != nil })
      let menu = try screen.menu(ofPopUp: 0)
      #expect(menu.items.contains { $0.title == "Custom Comparison…" })
      try screen.choose("Last Commit", in: menu)
      let chosen = WorkspaceComparisonChoice.revisions(base: "HEAD~1", head: "HEAD")
      #expect(await settle(screen) { source.choice == chosen })
      await browser.open(.diff(path: "a.txt"))
      #expect(browser.diff.value == WorkspaceSamples.mainDiff)
      #expect(source.comparedPaths == ["a.txt"])
      let reloaded = ChangesModel(source: source)
      await reloaded.reload()
      #expect(reloaded.choice == chosen)
      source.comparisonFailure = .init(.server, message: "No common history")
      await model.choose(.revisions(base: "other", head: "topic"))
      #expect(model.state.failure?.message == "No common history")
      #expect(browser.diff.failure?.message == "No common history")
      #expect(source.reads == 0)
    }

    @Test(
      "Automatic identifies its fallback while a denied comparison cannot read ordinary changes")
    func comparisonFallback() async {
      let source = FailingChanges(source: ListedSource([:]))
      source.features = .init(branchPoint: true)
      source.fails = false
      source.comparisonFailure = .init(.unavailable, message: "No branch point")
      let model = ChangesModel(source: source)
      await model.reload()
      #expect(model.state.value == source.list)
      #expect(model.fallback == "No branch point")
      source.comparisonFailure = .init(.forbidden, message: "No file access")
      await model.reload()
      #expect(model.state.failure?.kind == .forbidden)
      #expect(source.reads == 1)
    }

    @Test("no changes says so; a long list says it's cut")
    func emptyAndCut() async throws {
      let source = ListedSource([:])
      let empty = FailingChanges(source: source)
      empty.fails = false
      empty.list = ChangesList(files: [], totals: ChangeTotals())
      let model = ChangesModel(source: empty)
      let screen = hosted(model, source: empty)
      defer { screen.close() }
      #expect(await settle(screen) { model.state.value != nil })
      await flush(screen)
      #expect(try screen.shows("No Changes"))
      let cut = FailingChanges(source: source)
      cut.fails = false
      var list = WorkspaceSamples.changes
      list.hasMore = true
      cut.list = list
      let cutModel = ChangesModel(source: cut)
      let cutScreen = hosted(cutModel, source: cut)
      defer { cutScreen.close() }
      #expect(await settle(cutScreen) { cutModel.state.value != nil })
      await flush(cutScreen)
      #expect(try cutScreen.shows("The server listed the first \(list.files.count)."))
    }
  }

  extension ChangedFilesListTests {
    @Test("keyboard selection survives refreshed counts and reordered paths")
    func keyboardAndRefresh() async throws {
      let source = FailingChanges(source: ListedSource([:]))
      source.fails = false
      let model = ChangesModel(source: source)
      var opened: [String] = []
      let screen = hosted(model, source: source) { opened.append($0.path) }
      defer { screen.close() }
      #expect(await settle(screen) { model.state.value != nil })
      await flush(screen)
      let table = try #require(screen.allViews.compactMap { $0 as? WorkspacePathTableView }.first)
      let files = source.list.files
      try #require(files.count >= 2)
      model.selection = files[0].path
      await flush(screen)
      #expect(screen.activeWindow.makeFirstResponder(table))
      try screen.press(keyCode: 125, characters: "\u{F701}", modifiers: [.numericPad, .function])
      #expect(await settle(screen) { model.selection == files[1].path })
      let cell = try #require(
        table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? MacChangedFileCell)
      source.list.files[1].linesAdded = 482
      await model.reload()
      await flush(screen)
      #expect(table.view(atColumn: 0, row: 1, makeIfNecessary: false) === cell)
      let expectedCounts = "+482" + (files[1].linesRemoved.map { " -\($0)" } ?? "")
      #expect(cell.accessibilityValue() as? String == expectedCounts)
      source.list.files.swapAt(0, 1)
      await model.reload()
      await flush(screen)
      #expect(table.selectedRow == 0)
      #expect(opened == [files[0].path, files[1].path])
    }
  }

  // swiftlint:disable async_without_await
  /// A source whose changes fail until told otherwise.
  @MainActor
  final class FailingChanges: WorkspaceDataSource {
    private let source: ListedSource
    var features = WorkspaceComparisonFeatures()
    var comparisonFailure: WorkspaceFailure?
    var comparedPaths: [String] = []
    var choice: WorkspaceComparisonChoice?
    var comparisonPreferenceKey: String?
    var fails = true
    var reads = 0
    var list = WorkspaceSamples.changes

    init(source: ListedSource) { self.source = source }

    func comparisonCapabilities() async throws(WorkspaceFailure) -> WorkspaceComparisonFeatures {
      features
    }
    func comparison(_ choice: WorkspaceComparisonChoice) async throws(WorkspaceFailure)
      -> WorkspaceComparisonResult
    {
      if let comparisonFailure { throw comparisonFailure }
      self.choice = choice
      return .init(files: list, title: "main → topic", workingCopy: false) { path in
        self.comparedPaths.append(path)
        return WorkspaceSamples.mainDiff
      }
    }

    func changes() async throws(WorkspaceFailure) -> ChangesList {
      reads += 1
      if fails { throw WorkspaceFailure(.server, message: "The server broke") }
      return list
    }

    func listDirectory(_ path: String, after cursor: String?) async throws(WorkspaceFailure)
      -> DirectoryPage
    { try await source.listDirectory(path, after: cursor) }
    func readFile(_ path: String) async throws(WorkspaceFailure) -> WorkspaceFile {
      try await source.readFile(path)
    }
    func searchPaths(_ query: String, under folder: String, include: String, exclude: String)
      async throws(WorkspaceFailure) -> PathSearchResult
    { try await source.searchPaths(query, under: folder, include: include, exclude: exclude) }
    func searchContent(_ query: ContentSearchQuery) async throws(WorkspaceFailure)
      -> ContentSearchResult
    { try await source.searchContent(query) }
    func diff(_ path: String) async throws(WorkspaceFailure) -> FileDiff {
      try await source.diff(path)
    }
    func absoluteLocation(of path: String) -> String? { nil }
    func save(_ path: String, text: String, base: String?) async throws(WorkspaceFailure)
      -> FileSaveResult
    { try await source.save(path, text: text, base: base) }
    func comments(on path: String, text: String) async throws(WorkspaceFailure)
      -> [FileCommentLine]
    { try await source.comments(on: path, text: text) }
    func addComment(_ body: String, on span: FileTextSpan) async throws(WorkspaceFailure) {}
    // swiftlint:disable:next discouraged_optional_boolean
    func updateComment(_ id: String, body: String?, open: Bool?) async throws(WorkspaceFailure) {}
    func deleteComment(_ id: String) async throws(WorkspaceFailure) {}
    func sendCommentsToAgent(_ ids: [String]) async throws(WorkspaceFailure) {}
  }
// swiftlint:enable async_without_await
#endif
