#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI
  import SwiftUI
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension InspectorWorkspaceTests {
    @Test("Independent workspace windows keep their own Files table and selection")
    func separateFilesWindows() async throws {
      let source = SampleWorkspaceDataSource()
      let firstTree = FileTreeModel(source: source)
      let otherTree = FileTreeModel(source: source)
      await firstTree.loadRoot()
      await otherTree.loadRoot()
      func make(_ host: WorkspaceHost, tree: FileTreeModel) -> OffscreenWindow<AnyView> {
        workspacePanel(host) { _ in
          var slots = WorkspaceSlots.filled
          slots.files = AnyView(FileTreeView(model: tree, source: source, actions: .none))
          return slots
        }
      }
      let firstHost = WorkspaceHost()
      let otherHost = WorkspaceHost()
      let first = make(firstHost, tree: firstTree)
      let other = make(otherHost, tree: otherTree)
      defer {
        first.close()
        other.close()
      }
      await first.settleTasks()
      await other.settleTasks()
      let left = try #require(first.workspaceFilesTable)
      let right = try #require(other.workspaceFilesTable)
      #expect(left !== right)
      left.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
      right.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
      let firstID = try #require(firstTree.selection)
      let otherID = try #require(otherTree.selection)
      #expect(firstID != otherID)
      firstHost.tab = .agents
      await first.settleTasks()
      #expect(other.workspaceFilesTable === right && otherTree.selection == otherID)
      firstHost.tab = .files
      await first.settleTasks()
      #expect(first.workspaceFilesTable === left && firstTree.selection == firstID)
    }
    @Test("A retained Files host receives fresh slot content and independent environment changes")
    func filesEnvironment() throws {
      let host = WorkspaceHost()
      let slots: (WorkspaceHost) -> WorkspaceSlots = { host in
        var slots = WorkspaceSlots.filled
        slots.files = AnyView(PanelLocaleLabel(revision: host.calls.count))
        return slots
      }
      func panel(_ locale: String) -> AnyView {
        AnyView(
          WorkspacePanelHarness(host: host, state: .inspectorSample, slots: slots)
            .environment(\.locale, Locale(identifier: locale)))
      }
      let screen = OffscreenWindow(panel("en_US"), width: 430, height: 500)
      defer { screen.close() }
      #expect(try screen.shows("en_US-0"))
      host.calls.append("fresh")
      screen.settle()
      #expect(try screen.shows("en_US-1"))
      screen.host.rootView = panel("fr_CA")
      screen.settle()
      #expect(try screen.shows("fr_CA-1"))
    }

    @Test(
      "Files keeps its table through header updates and tab changes, and clears it when access changes"
    )
    func retainedFiles() async throws {
      let source = SampleWorkspaceDataSource()
      let tree = FileTreeModel(source: source)
      await tree.loadRoot()
      let host = WorkspaceHost()
      let slots: (WorkspaceHost) -> WorkspaceSlots = { host in
        var slots = WorkspaceSlots.filled
        slots.showsWorkspaceFiles = !host.calls.contains("hide files")
        slots.files = AnyView(FileTreeView(model: tree, source: source, actions: .none))
        return slots
      }
      let screen = workspacePanel(host, slots: slots)
      defer { screen.close() }
      let first = try #require(screen.workspaceFilesTable)
      first.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
      let selection = try #require(tree.selection)
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
      try #require(screen.window.makeFirstResponder(field))
      let editor = screen.window.firstResponder
      host.calls.append("refresh")
      screen.window.setContentSize(NSSize(width: 310, height: 500))
      await screen.settleTasks()
      #expect(screen.workspaceFilesTable === first)
      #expect(screen.window.firstResponder === editor)
      host.tab = .agents
      await screen.settleTasks()
      #expect(screen.workspaceFilesTable == nil)
      _ = try screen.withAccessibilityTree {
        #expect(throws: OffscreenWindowError.self) {
          try screen.accessibilityElement("workspace.tree")
        }
      }
      host.tab = .files
      await screen.settleTasks()
      #expect(screen.workspaceFilesTable === first)
      #expect(first.selectedRow == 1)
      #expect(tree.selection == selection)
      host.calls.append("hide files")
      await screen.settleTasks()
      #expect(unsafe first.window == nil)
      #expect(screen.workspaceFilesTable == nil)
      host.calls.removeAll()
      await screen.settleTasks()
      let replacement = try #require(screen.workspaceFilesTable)
      #expect(replacement !== first)
    }

    @Test("A different session receives a fresh Files subtree and current content")
    func filesSessionIdentity() async throws {
      let source = SampleWorkspaceDataSource()
      let tree = FileTreeModel(source: source)
      await tree.loadRoot()
      let host = WorkspaceHost()
      let slots: (WorkspaceHost) -> WorkspaceSlots = { _ in
        var slots = WorkspaceSlots.filled
        slots.files = AnyView(FileTreeView(model: tree, source: source, actions: .none))
        return slots
      }
      let screen = workspacePanel(host, slots: slots)
      defer { screen.close() }
      let first = try #require(screen.workspaceFilesTable)
      host.tab = .agents
      await screen.settleTasks()
      let next = ConversationViewState(
        header: SessionHeader(id: "next", title: "Another session", status: .idle), rows: [],
        decisions: [], sections: [])
      screen.host.rootView = AnyView(WorkspacePanelHarness(host: host, state: next, slots: slots))
      host.tab = .files
      await screen.settleTasks()
      let replacement = try #require(screen.workspaceFilesTable)
      #expect(replacement !== first)
      #expect(unsafe first.window == nil)
    }
  }

  extension OffscreenWindow {
    fileprivate var workspaceFilesTable: NSTableView? {
      allViews.compactMap { $0 as? NSTableView }.first {
        $0.accessibilityIdentifier() == "workspace.tree" && !$0.isHiddenOrHasHiddenAncestor
      }
    }
  }
  private struct PanelLocaleLabel: View {
    @Environment(\.locale) var locale
    let revision: Int
    var body: some View { Text(verbatim: "\(locale.identifier)-\(revision)") }
  }
#endif
