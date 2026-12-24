import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

// MARK: - Document Click

/// The right panel as a conversation builds it: the app's slots over a workspace, in the
/// component's panel.
@MainActor
private final class DocumentPanel: NativeSlot {
  private let tab = NativeValue.local(InspectorTab.files)
  private let changes = NativeObservation()

  init(workspace: WorkspaceBrowserModel, composer: ComposerStore?) {
    super.init(frame: .zero)
    let slots = WorkspacePanelSlots(
      workspace: workspace, panel: nil, terminals: nil, tabRoutes: nil,
      terminalNames: .names([]), permissionLevel: 4, composer: composer)
    changes.observe { [weak self] in
      guard let self else { return }
      let panel = WorkspaceInspector(
        state: ConversationViewState(
          header: OmnigentUIComponents.SessionHeader(id: "conv", title: "")),
        actions: ConversationActions(), slots: slots.slots, tab: tab)
      var context = NativeViewContext()
      context.presentationAnchor = self
      if let content {
        panel.update(content, in: context)
      } else {
        content = panel.makeView(in: context)
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}

/// The open files' tabs and the file's review actions, pressed in the hosted panel, reach the
/// workspace and the composer through the closures the app supplies.
@MainActor
@Suite("The right panel's open files, clicked", .serialized)
struct WorkspacePanelDocumentClickTests {
  init() {
    SystemSideEffects.install()
    SystemSideEffects.reset()
    UserDefaults.standard.removeObject(forKey: "workspace.fileViewMode")
    UserDefaults.standard.removeObject(forKey: "workspace.showsComments")
  }

  /// A workspace with `src/main.rs` open under the diff of `src/lib.rs`, which is shown.
  private func workspace() async -> WorkspaceBrowserModel {
    let workspace = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await workspace.open(.file(path: "src/main.rs", line: nil))
    await workspace.open(.diff(path: "src/lib.rs"))
    return workspace
  }

  @Test("the document tab menu keeps the named file or closes every document back to Files")
  func bulkDocumentMenu() async throws {
    let workspace = await workspace()
    let screen = OffscreenWindow(
      DocumentPanel(workspace: workspace, composer: nil), width: 760, height: 520)
    defer { screen.close() }
    try await pause(screen)
    let file = "inspector-document-file:src/main.rs"
    func choose(_ title: String) throws {
      let point = try center(of: file, in: screen)
      let candidate = try screen.contextMenu(at: point)
      let menu = try #require(candidate)
      try screen.choose(title, in: menu)
    }
    try choose("Close Other Tabs")
    try await eventually("the kept file tab to show") {
      workspace.openDocuments.count == 1 && workspace.document?.path == "src/main.rs"
    }
    try await pause(screen)
    try choose("Close All Tabs")
    try await eventually("all documents to close") {
      workspace.openDocuments.isEmpty && workspace.document == nil
    }
  }

  @Test("a canceled or failed bulk save keeps the file and diff tabs and their edits")
  func bulkDocumentEdits() async throws {
    let source = SampleWorkspaceDataSource()
    let workspace = WorkspaceBrowserModel(source: source)
    let paths = [WorkspaceSamples.mainFile.path, WorkspaceSamples.libFile.path]
    for path in paths {
      await workspace.open(.file(path: path, line: nil))
      let editor = try #require(workspace.editors[path])
      editor.autosaveDelay = nil
      editor.text += "\nEdited"
    }
    let keep = WorkspaceDocument.diff(path: WorkspaceSamples.mainDiff.path)
    await workspace.open(keep)
    await workspace.closeDocuments(except: keep.tabID)
    #expect(workspace.pendingClose != nil && workspace.openDocuments.count == 3)
    workspace.pendingClose = nil
    #expect(Set(workspace.unsavedPaths) == Set(paths) && workspace.document == keep)
    source.failures["#save"] = WorkspaceFailure(.forbidden, message: "Read only")
    await workspace.closeDocuments(except: keep.tabID)
    await workspace.finishPendingClose(saving: true)
    #expect(workspace.openDocuments.count == 3 && Set(workspace.unsavedPaths) == Set(paths))
    await workspace.closeDocuments(except: keep.tabID)
    await workspace.finishPendingClose(saving: false)
    #expect(workspace.openDocuments == [keep] && workspace.document == keep)
    #expect(workspace.unsavedPaths.isEmpty)
  }

  @Test("a click on an open file's tab shows it, its close button closes it, and Files hides it")
  func tabs() async throws {
    let workspace = await workspace()
    let screen = OffscreenWindow(
      DocumentPanel(workspace: workspace, composer: nil), width: 760, height: 520)
    defer { screen.close() }
    try await pause(screen)
    #expect(workspace.document?.tabID == "diff:src/lib.rs")
    try screen.click(center(of: "inspector-document-file:src/main.rs", in: screen))
    try await eventually("the file's tab to show") {
      workspace.document?.tabID == "file:src/main.rs"
    }
    try await pause(screen)
    try screen.click(center(of: "inspector-close-document-diff:src/lib.rs", in: screen))
    try await eventually("the diff to close") { workspace.openDocuments.count == 1 }
    #expect(workspace.openDocuments.map(\.tabID) == ["file:src/main.rs"])
    #expect(workspace.document?.tabID == "file:src/main.rs")
    try await pause(screen)
    try screen.click(center(of: "inspector-tab-files", in: screen))
    try await eventually("the panel to show") { workspace.document == nil }
    #expect(workspace.openDocuments.count == 1, "hidden, not closed")
    #expect(try screen.shows("Files"))
  }

  @Test("Ask About This in a line's menu quotes the line in the composer and attaches its place")
  func ask() async throws {
    let store = try await ConversationFixtures.store()
    let workspace = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await workspace.open(.file(path: "src/main.rs", line: nil))
    let screen = OffscreenWindow(
      DocumentPanel(workspace: workspace, composer: store.composer), width: 760, height: 520)
    defer { screen.close() }
    try await pause(screen)
    #expect(store.composer.quotes.isEmpty)
    let linePoint = try center(of: "workspace.code.line.1", in: screen)
    let event = try #require(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: screen.host.convert(linePoint, to: nil), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: screen.window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    let menu = try #require(
      screen.drawnViews.reversed().lazy.compactMap { view -> NSMenu? in
        guard view.convert(view.bounds, to: screen.host).contains(linePoint),
          let candidate = view.menu(for: event), menuTitles(candidate).contains("Ask About This")
        else { return nil }
        return candidate
      }.first, "The source line's context menu at \(linePoint)")
    try screen.choose("Ask About This", in: menu)
    #expect(store.composer.quotes.map(\.text) == ["fn main() {"])
    #expect(store.composer.mentions == ["src/main.rs:1-1"])
  }
}

// MARK: - Download

#if os(macOS)
  /// The Mac's Download: a save panel, then the whole file, wherever the session runs.
  @MainActor
  @Suite("Workspace download", .serialized, .timeLimit(.minutes(1)))
  struct WorkspaceDownloadTests {
    private final class Reports {
      var messages: [String] = []
    }

    private func folder() throws -> URL {
      let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder
    }

    @Test("Download saves the file where the save panel points")
    func savesWhereChosen() async throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let destination = try folder().appending(path: "picked.rs")
      SystemSideEffects.answer(panel: .OK, panelURL: destination)
      let reports = Reports()
      let source = SampleWorkspaceDataSource()
      let path = WorkspaceSamples.mainFile.path
      await WorkspaceFileSaver.save(path, from: source) { reports.messages.append($0) }
      #expect(reports.messages.isEmpty)
      #expect(SystemSideEffects.record.panelCount == 1)
      let expected = try await source.download(path).data
      #expect(FileManager.default.contents(atPath: destination.path) == expected)
      SystemSideEffects.reset()
    }

    @Test("Cancel saves nothing, and a failed download says which file")
    func cancelAndFailure() async throws {
      SystemSideEffects.install()
      SystemSideEffects.reset()
      let destination = try folder().appending(path: "never.rs")
      SystemSideEffects.answer(panel: .cancel, panelURL: destination)
      let reports = Reports()
      await WorkspaceFileSaver.save("a/file", from: EndlessDirectory()) {
        reports.messages.append($0)
      }
      #expect(!FileManager.default.fileExists(atPath: destination.path))
      #expect(reports.messages.isEmpty, "a cancelled panel downloads nothing")

      await WorkspaceFileSaver.download("a/file", from: EndlessDirectory(), to: destination) {
        reports.messages.append($0)
      }
      #expect(reports.messages.count == 1)
      #expect(reports.messages.first?.hasPrefix("file could not be downloaded") == true)
      #expect(!FileManager.default.fileExists(atPath: destination.path))
      SystemSideEffects.reset()
    }

    @Test("Download is offered for a session on another machine, as for this Mac's")
    func offeredForRemoteHosts() {
      let source = EndlessDirectory()
      source.root = "/not/on/this/mac"
      let remote = WorkspaceActionsAdapter.actions(
        WorkspaceBrowserModel(source: source), mention: nil, report: { _ in })
      #expect(remote.download != nil)
      #expect(remote.reveal == nil)
    }
  }
#endif

// MARK: - File Export

/// Workspace files copied locally for the share sheet and Quick Look (iPhone and iPad).
@MainActor
struct WorkspaceFileExportTests {
  private let export = WorkspaceFileExport(
    directory: FileManager.default.temporaryDirectory.appending(
      path: "WorkspaceFileExportTests-\(UUID().uuidString)", directoryHint: .isDirectory))

  @Test func aCopyKeepsTheFileNameAndBytes() throws {
    defer { removeDirectory() }
    let bytes = Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF])
    let file = try export.write(WorkspaceFileContents(path: "docs/report.pdf", data: bytes))

    #expect(file.lastPathComponent == "report.pdf")
    #expect(try Data(contentsOf: file) == bytes)
  }

  @Test func eachCopyReplacesTheLastOne() throws {
    defer { removeDirectory() }
    let first = try export.write(WorkspaceFileContents(path: "a.txt", data: Data("a".utf8)))
    let second = try export.write(WorkspaceFileContents(path: "a.txt", data: Data("b".utf8)))

    #expect(first != second)
    #expect(!FileManager.default.fileExists(atPath: first.path(percentEncoded: false)))
    #expect(try String(contentsOf: second, encoding: .utf8) == "b")
  }

  @Test func aTruncatedFileIsNotSharedAsIfWhole() {
    defer { removeDirectory() }
    let contents = WorkspaceFileContents(path: "big.bin", data: Data([1]), truncated: true)

    #expect(throws: WorkspaceFileExport.Failure.truncated(name: "big.bin")) {
      try export.write(contents)
    }
  }

  @Test func pathsWithoutAUsableNameGetAStandIn() {
    #expect(WorkspaceFileExport.fileName(of: "src/main.rs") == "main.rs")
    #expect(WorkspaceFileExport.fileName(of: "") == "file")
  }

  private func removeDirectory() {
    do {
      try FileManager.default.removeItem(at: export.directory)
    } catch CocoaError.fileNoSuchFile {
      // Nothing was written.
    } catch {
      Issue.record("cleaning up failed: \(error)")
    }
  }
}

// MARK: - Panel Slots

@MainActor
struct WorkspacePanelSlotsTests {
  @Test func openedFilesBecomeTabsAndShowingAPanelKeepsThem() async {
    let workspace = WorkspaceBrowserModel(source: SampleWorkspaceDataSource())
    await workspace.open(.file(path: "README.md", line: nil))
    await workspace.open(.diff(path: "src/lib.rs"))
    let documents = WorkspacePanelSlots.documents(workspace, actions: .none)
    #expect(documents.tabs.map(\.id) == ["file:README.md", "diff:src/lib.rs"])
    #expect(documents.selected == "diff:src/lib.rs")
    documents.showPanel()
    #expect(workspace.document == nil)
    #expect(workspace.openDocuments.count == 2)
  }
}
