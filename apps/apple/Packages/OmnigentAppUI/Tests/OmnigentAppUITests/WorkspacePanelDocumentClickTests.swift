import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import OmnigentWorkspaceUI
import SwiftUI
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

/// The right panel as a conversation builds it: the app's slots over a workspace, in the
/// component's panel.
private struct DocumentPanel: View {
  let workspace: WorkspaceBrowserModel
  let composer: ComposerStore?
  @State private var tab = InspectorTab.files

  var body: some View {
    let slots = WorkspacePanelSlots(
      workspace: workspace, panel: nil, terminals: nil, tabRoutes: nil,
      terminalNames: .names([]), permissionLevel: 4, composer: composer)
    WorkspaceInspector(
      state: ConversationViewState(
        header: OmnigentUIComponents.SessionHeader(id: "conv", title: "")),
      actions: ConversationActions(), slots: slots.slots, tab: $tab)
  }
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
