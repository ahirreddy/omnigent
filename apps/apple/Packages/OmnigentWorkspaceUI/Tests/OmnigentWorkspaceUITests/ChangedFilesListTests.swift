#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentWorkspaceUI

  /// The changes tab: its states, the summary, and opening a file's diff.
  @MainActor
  @Suite("Changed files list", .serialized)
  struct ChangedFilesListTests {
    private func hosted(
      _ model: ChangesModel, source: any WorkspaceDataSource, actions: WorkspaceActions = .none,
      onOpen: @escaping (ChangedFile) -> Void = { _ in }
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        ChangedFilesList(model: model, source: source, actions: actions, onOpen: onOpen).makeView(),
        width: 360, height: 400)
    }

    @Test("workspace lists wait for launch, load on ready and keep cached files during a wake")
    func sandboxLifecycle() async throws {
      let source = ListedSource(["": FileTreeViewTests.files])
      let model = ChangesModel(source: source)
      let tree = FileTreeModel(source: source)
      func files(_ phase: WorkspaceListSandbox) -> FileTreeView {
        FileTreeView(model: tree, source: source, actions: .none, sandbox: phase)
      }
      func changes(_ phase: WorkspaceListSandbox) -> ChangedFilesList {
        ChangedFilesList(model: model, source: source, actions: .none, sandbox: phase) { _ in }
      }
      let fileView = files(.asleep).makeView()
      let changeView = changes(.asleep).makeView()
      let panel = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 580))
      fileView.frame = NSRect(x: 0, y: 290, width: 460, height: 290)
      changeView.frame = NSRect(x: 0, y: 0, width: 460, height: 290)
      panel.addSubview(fileView)
      panel.addSubview(changeView)
      let screen = OffscreenWindow(panel, width: 460, height: 580)
      defer { screen.close() }
      await flush(screen)
      let hints = screen.drawnViews.compactMap { $0 as? NSTextField }.filter {
        $0.stringValue == "Sandbox is offline"
      }
      #expect(hints.count == 2)
      for hint in hints {
        let status = try #require(unsafe hint.superview)
        #expect(hint.convert(hint.bounds, to: status).maxY < 48)
      }
      files(.starting).update(fileView)
      changes(.starting).update(changeView)
      await flush(screen)
      #expect(try shownString(screen).contains("Starting sandbox"))
      #expect(try !shownString(screen).contains("Sandbox is offline"))
      #expect(source.requests.isEmpty)
      #expect(model.state.value == nil)

      files(.available).update(fileView)
      changes(.available).update(changeView)
      #expect(await settle(screen) { tree.hasLoadedRoot && model.state.value != nil })
      files(.asleep).update(fileView)
      changes(.asleep).update(changeView)
      await flush(screen)
      #expect(
        screen.allViews.compactMap { $0 as? MacFileTreeCell }
          .contains { $0.row?.entry?.path == "a.txt" })
      #expect(try !shownString(screen).contains("Sandbox is offline"))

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
      let summary = try #require(screen.allViews.compactMap { $0 as? ChangeSummary }.first)
      let totals = summary.subviews.compactMap { $0 as? NSTextField }
      let counts = cells.flatMap(\.subviews).compactMap { $0 as? NSTextField }
        .filter { $0.stringValue.hasPrefix("+") }
      for field in totals + counts where !field.isHidden {
        let cell = try #require(field.cell)
        #expect(field.bounds.width >= cell.cellSize.width, "Truncated \(field.stringValue)")
      }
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
      try #require(await settle(screen) { model.snapshot != nil && !screen.popUps.isEmpty })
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

  }

  extension ChangedFilesListTests {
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

    @Test("Custom comparisons accept a full commit and a branch, and reject a blank base")
    func customComparison() async throws {
      let source = FailingChanges(source: ListedSource([:]))
      source.features = .init(branchPoint: true, revisions: true, refs: true, commits: true)
      source.branches = [.init(revision: "topic", subject: "")]
      source.commits = [.init(revision: "12345678abcdef", subject: "Add a test")]
      let model = ChangesModel(source: source)
      await model.reload()
      var closed = 0
      let form = RevisionForm(model: model) { closed += 1 }
      let screen = OffscreenWindow(form, width: 390, height: 200)
      defer { screen.close() }
      try #require(await settle(screen) { screen.popUps.count == 2 })
      let compare = try #require(screen.appKitButtons.first { $0.title == "Compare" })
      let base = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.accessibilityIdentifier() == "workspace.revision.base"
        })
      try screen.click(base)
      try screen.type("   ")
      #expect(!compare.isEnabled)
      let menu = try screen.menu(ofPopUp: 0)
      #expect(menu.item(withTitle: "Working Copy") == nil)
      try screen.choose("12345678  Add a test", in: menu)
      #expect(compare.isEnabled)
      #expect(base.stringValue == "12345678abcdef")
      let head = try screen.menu(ofPopUp: 1)
      #expect(head.item(withTitle: "Working Copy") != nil)
      try screen.choose("topic", in: head)
      try screen.click(compare)
      #expect(closed == 1)
      #expect(
        await settle(screen) {
          source.choice == .revisions(base: "12345678abcdef", head: "topic")
        })
    }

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
      let outgoing = table.numberOfRows - 1
      source.list.files.removeLast()
      await model.reload()
      await flush(screen)
      #expect(table.numberOfRows == outgoing)
      #expect(table.delegate?.tableView?(table, heightOfRow: outgoing) == table.rowHeight)
    }
  }
#endif
