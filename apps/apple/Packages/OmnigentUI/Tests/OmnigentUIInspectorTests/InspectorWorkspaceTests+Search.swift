#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentWorkspaceUI
  import OmnigentPlatform
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension InspectorWorkspaceTests {
    @Test(
      "The workspace Search tab mounts directly and keeps the active query while its results change"
    )
    func nativeSearchRoute() async throws {
      let source = SampleWorkspaceDataSource()
      let model = ContentSearchModel(source: source)
      let host = WorkspaceHost()
      let screen = workspacePanel(host) { _ in
        var slots = WorkspaceSlots.filled
        slots.setContentSearch(
          ContentSearchPanel(model: model, source: source, actions: .none, onOpen: { _ in }))
        return slots
      }
      defer { screen.close() }
      let tab = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == "inspector-tab-search"
        })
      try screen.click(tab)
      await screen.settleTasks()
      let panel = try #require(screen.allViews.compactMap { $0 as? MacContentSearchView }.first)
      #expect(unsafe panel.superview is InspectorPanelView)
      let query = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first { $0.isEditable })
      try screen.click(query)
      try screen.type("needle")
      let editor = try #require(query.currentEditor() as? NSTextView)
      editor.setSelectedRange(NSRange(location: 1, length: 3))
      model.showsFilters = true
      model.restore(.init(files: []))
      screen.window.setContentSize(CGSize(width: 280, height: 470))
      await screen.settleTasks()
      #expect(
        screen.window.firstResponder === editor
          && editor.selectedRange() == NSRange(location: 1, length: 3))
      #expect(try screen.shows("No Matches"))
      host.tab = .files
      await screen.settleTasks()
      #expect(unsafe panel.window == nil)
      host.tab = .search
      await screen.settleTasks()
      #expect(model.query.query == "needle")
      #expect(try screen.shows("No Matches"))
    }

    @Test("Replacing workspace Search with an extension slot presents the replacement")
    func replacesNativeSearch() throws {
      var slots = WorkspaceSlots.filled
      let source = SampleWorkspaceDataSource()
      slots.setContentSearch(
        ContentSearchPanel(
          model: ContentSearchModel(source: source),
          source: source, actions: .none, onOpen: { _ in }))
      slots.search = contentLabel("Custom search destination", font: .systemFont(ofSize: 14))
      let host = WorkspaceHost()
      host.tab = .search
      let screen = workspacePanel(host) { _ in slots }
      defer { screen.close() }
      #expect(try screen.shows("Custom search destination"))
      #expect(!screen.allViews.contains { $0 is MacContentSearchView })
    }
  }
#endif
