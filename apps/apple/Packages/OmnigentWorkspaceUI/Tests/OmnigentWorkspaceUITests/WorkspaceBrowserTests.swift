#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentWorkspaceUI
  import Testing

  /// Workspace browser navigation, load error recovery, dirty-close prompts, and invalidation.
  @MainActor
  @Suite("Workspace browser", .serialized)
  struct WorkspaceBrowserTests {
    init() {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      UserDefaults.standard.removeObject(forKey: "workspace.fileViewMode")
      UserDefaults.standard.removeObject(forKey: "workspace.showsComments")
    }

    private func document(
      _ model: WorkspaceBrowserModel, actions: WorkspaceActions = .none
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        WorkspaceDocumentView(model: model, actions: actions).makeView(), width: 760, height: 480)
    }

    @Test("compact width pushes the document over the panel and Back restores the panel")
    func compact() async throws {
      let model = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
      let screen = OffscreenWindow(
        WorkspaceBrowserView(model: model).makeView(), width: 390, height: 500)
      defer { screen.close() }
      await flush(screen)
      await model.open(.file(path: WorkspaceSamples.readmeFile.path, line: nil))
      await flush(screen)
      #expect(model.document != nil)
      let back = try #require(
        screen.appKitButtons.first { $0.accessibilityIdentifier() == "workspace.panel.back" })
      try screen.click(back)
      #expect(await settle(screen) { model.document == nil && !screen.segmentedPickers.isEmpty })
    }

    @Test("failed file and diff loads offer Try Again and recover")
    func loadFailuresAndRetry() async throws {
      let filePath = WorkspaceSamples.mainFile.path
      let fileSource = SampleWorkspaceDataSource(
        failures: [filePath: WorkspaceFailure(.notFound, message: "It went away")])
      let fileModel = WorkspaceBrowserModel(source: fileSource)
      await fileModel.open(.file(path: filePath, line: nil))
      let fileScreen = document(fileModel)
      defer { fileScreen.close() }
      #expect(try fileScreen.shows("It went away"))
      fileSource.failures = [:]
      let fileRetry = try #require(fileScreen.controlFrames.last)
      try fileScreen.click(CGPoint(x: fileRetry.midX, y: fileRetry.midY))
      #expect(await settle(fileScreen) { fileModel.file.value != nil })

      let diffPath = WorkspaceSamples.mainDiff.path
      let diffSource = SampleWorkspaceDataSource(
        failures: [diffPath: WorkspaceFailure(.server, message: "Bad diff")])
      let diffModel = WorkspaceBrowserModel(source: diffSource)
      await diffModel.open(.diff(path: diffPath))
      let diffScreen = document(diffModel)
      defer { diffScreen.close() }
      #expect(try diffScreen.shows("Bad diff"))
      diffSource.failures = [:]
      let diffRetry = try #require(diffScreen.controlFrames.last)
      try diffScreen.click(CGPoint(x: diffRetry.midX, y: diffRetry.midY))
      #expect(await settle(diffScreen) { diffModel.diff.value != nil })
    }

    private func askingToClose() async throws -> (WorkspaceBrowserModel, FileEditor) {
      let model = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
      let opened = WorkspaceDocument.file(path: WorkspaceSamples.mainFile.path, line: nil)
      await model.open(opened)
      let editor = try #require(model.editors[WorkspaceSamples.mainFile.path])
      editor.autosaveDelay = nil
      editor.text = "edited\n"
      await model.close(opened)
      #expect(model.pendingClose == opened)
      return (model, editor)
    }

    @Test("closing a dirty file handles Save, Don't Save, and Cancel")
    func dirtyClosePrompt() async throws {
      let (saveModel, _) = try await askingToClose()
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      let saveScreen = document(saveModel)
      defer { saveScreen.close() }
      #expect(await settle(saveScreen) { saveModel.openDocuments.isEmpty })
      #expect(saveModel.pendingClose == nil)

      let (discardModel, discardEditor) = try await askingToClose()
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      let discardScreen = document(discardModel)
      defer { discardScreen.close() }
      #expect(await settle(discardScreen) { discardModel.openDocuments.isEmpty })
      #expect(!discardEditor.isDirty)

      let (cancelModel, cancelEditor) = try await askingToClose()
      SystemSideEffects.answer(alert: .alertThirdButtonReturn)
      let cancelScreen = document(cancelModel)
      defer { cancelScreen.close() }
      #expect(await settle(cancelScreen) { cancelModel.pendingClose == nil })
      #expect(cancelModel.openDocuments.count == 1 && cancelEditor.isDirty)
    }

    @Test("changedFilesInvalidated reloads tree, changes, and open file; comment errors do not block opening")
    func invalidationAndCommentFailure() async {
      let path = WorkspaceSamples.mainFile.path
      let source = SampleWorkspaceDataSource()
      let model = WorkspaceBrowserModel(source: source)
      await model.tree.loadRoot()
      await model.open(.file(path: path, line: nil))
      let before = source.requests.count
      await model.changedFilesInvalidated()
      let requests = source.requests.dropFirst(before)
      #expect(requests.contains { $0.hasPrefix("list") })
      #expect(requests.contains { $0.contains("changes") })
      #expect(requests.contains { $0.contains(path) })

      let failingComments = ListedSource([:])
      failingComments.commentsFailure = WorkspaceFailure(.server, message: "No comments for you")
      let browser = WorkspaceBrowserModel(source: failingComments)
      await browser.open(.file(path: path, line: nil))
      #expect(browser.file.value?.path == path)
      guard case .failed(let failure) = browser.comments[path] else {
        Issue.record("expected comments failure")
        return
      }
      #expect(failure.message == "No comments for you")
    }
  }
#endif
