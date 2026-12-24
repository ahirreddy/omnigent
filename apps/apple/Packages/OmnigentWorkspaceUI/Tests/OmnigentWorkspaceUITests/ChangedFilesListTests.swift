#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentWorkspaceUI
  import Testing

  /// Changed files list: opening diffs, failure recovery, comparisons, and custom revisions.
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

    @Test("clicking rows selects them and opens their diffs")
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
      try #require(rows.count == files.count)
      try screen.click(rows[1])
      #expect(await settle(screen) { opened == [files[1].path] })
      #expect(model.selection == files[1].path)
      try screen.click(rows[0])
      #expect(await settle(screen) { opened == [files[1].path, files[0].path] })
      #expect(model.selection == files[0].path)
    }

    @Test("switching to another document releases the selected change so it can reopen")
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
      #expect(browser.changes.selection == path)
      await browser.open(.file(path: "readme.md", line: nil))
      #expect(browser.changes.selection == nil)
      await flush(screen)
      browser.changes.selection = path
      #expect(await settle(screen) { opened == [path, path] })
    }

    @Test("a failed changes read offers Try Again and recovers")
    func failure() async throws {
      let failing = FailingChanges(source: ListedSource([:]))
      let model = ChangesModel(source: failing)
      let screen = hosted(model, source: failing)
      defer { screen.close() }
      #expect(await settle(screen) { model.state.failure != nil })
      await flush(screen)
      #expect(try screen.shows("The server broke"))
      let requests = failing.reads
      failing.fails = false
      let retry = try #require(screen.controlFrames.last)
      try screen.click(CGPoint(x: retry.midX, y: retry.midY))
      #expect(await settle(screen) { failing.reads > requests && model.state.failure == nil })
    }

    @Test("the comparison menu switches readers, persists the choice, and handles errors")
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
      try screen.choose("Last Commit", in: menu)
      let chosen = WorkspaceComparisonChoice.revisions(base: "HEAD~1", head: "HEAD")
      #expect(await settle(screen) { source.choice == chosen })
      await browser.open(.diff(path: "a.txt"))
      #expect(browser.diff.value == WorkspaceSamples.mainDiff && source.comparedPaths == ["a.txt"])
      let reloaded = ChangesModel(source: source)
      await reloaded.reload()
      #expect(reloaded.choice == chosen)
      source.comparisonFailure = .init(.server, message: "No common history")
      await model.choose(.revisions(base: "other", head: "topic"))
      #expect(model.state.failure?.message == "No common history")
      #expect(browser.diff.failure?.message == "No common history")
    }

    @Test("automatic comparison falls back on unavailable branch point, but propagates forbidden")
    func comparisonFallback() async {
      let source = FailingChanges(source: ListedSource([:]))
      source.features = .init(branchPoint: true)
      source.fails = false
      source.comparisonFailure = .init(.unavailable, message: "No branch point")
      let model = ChangesModel(source: source)
      await model.reload()
      #expect(model.state.value == source.list && model.fallback == "No branch point")
      source.comparisonFailure = .init(.forbidden, message: "No file access")
      await model.reload()
      #expect(model.state.failure?.kind == .forbidden && source.reads == 1)
    }

    @Test("custom comparison picks commit and branch revisions and rejects a blank base")
    func customComparison() async throws {
      let source = FailingChanges(source: ListedSource([:]))
      source.features = .init(branchPoint: true, revisions: true, refs: true, commits: true)
      source.branches = [.init(revision: "topic", subject: "")]
      source.commits = [.init(revision: "12345678abcdef", subject: "Add a test")]
      let model = ChangesModel(source: source)
      await model.reload()
      var closed = 0
      let screen = OffscreenWindow(RevisionForm(model: model) { closed += 1 }, width: 390, height: 200)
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
      try screen.choose("12345678  Add a test", in: try screen.menu(ofPopUp: 0))
      #expect(compare.isEnabled && base.stringValue == "12345678abcdef")
      try screen.choose("topic", in: try screen.menu(ofPopUp: 1))
      try screen.click(compare)
      #expect(closed == 1)
      #expect(
        await settle(screen) {
          source.choice == .revisions(base: "12345678abcdef", head: "topic")
        })
    }
  }
#endif
