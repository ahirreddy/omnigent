#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension InspectorWorkspaceTests {
    @Test("Tab buttons retain focus, counts and accessible selection through panel resizing")
    func retainedTabButtons() async throws {
      let host = WorkspaceHost()
      host.selectedDocument = "two"
      let pullRequest = PullRequestSummary(
        id: "1", number: 1, title: "Review", repo: "project", url: "https://example.test/1",
        status: .open)
      let screen = workspacePanel(host) { host in
        var slots = slotsWithDocuments(host)
        slots.pullRequests = .loaded(host.calls.isEmpty ? [] : [pullRequest], synced: true)
        return slots
      }
      defer { screen.close() }
      let changes = try button("inspector-tab-changes", in: screen)
      let requests = try button("inspector-tab-pullRequests", in: screen)
      let document = try button("inspector-document-two", in: screen)
      let parent = unsafe changes.superview
      let bar = try #require(parent)
      #expect((bar.accessibilityChildren() as? [NSButton])?.count == 6)
      #expect(!changes.isAccessibilitySelected())
      #expect(changes.imagePosition == .imageOnly)
      try #require(screen.window.makeFirstResponder(document))
      host.calls.append("updated")
      screen.window.setContentSize(NSSize(width: 240, height: 500))
      await screen.settleTasks()
      #expect(bar.isHidden)
      #expect(try button("inspector-tab-changes", in: screen) === changes)
      #expect(requests.accessibilityLabel() == "Pull Requests (1)")
      #expect(requests.toolTip == requests.accessibilityLabel())
      #expect(screen.window.firstResponder === document)
      #expect(host.selectedDocument == "two")
      screen.window.setContentSize(NSSize(width: 700, height: 500))
      await screen.settleTasks()
      #expect(!bar.isHidden)
      try #require(screen.window.makeFirstResponder(changes))
      screen.window.setContentSize(NSSize(width: 600, height: 500))
      await screen.settleTasks()
      #expect(screen.window.firstResponder === changes)
      try screen.press(keyCode: 49, characters: " ")
      await screen.settleTasks()
      #expect(host.tab == .changes)
      #expect(host.selectedDocument == nil)
      #expect(changes.isAccessibilitySelected())
      try pressTab("inspector-tab-pullRequests", named: "Pull Requests (1)", in: screen)
      await screen.settleTasks()
      #expect(host.tab == .pullRequests)
      #expect(requests.isAccessibilitySelected())
      #expect(!changes.isAccessibilitySelected())
      try #require(screen.window.makeFirstResponder(requests))
      screen.window.setContentSize(NSSize(width: 240, height: 500))
      await screen.settleTasks()
      #expect(screen.window.firstResponder === (try button("inspector-select-panel", in: screen)))
    }

    private func button(_ identifier: String, in screen: OffscreenWindow<NSView>) throws -> NSButton
    {
      try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == identifier
        })
    }

    private func pressTab(
      _ identifier: String, named title: String, in screen: OffscreenWindow<NSView>
    ) throws {
      try screen.withAccessibilityTree {
        let control = try #require(
          try screen.accessibilityElement(identifier)
            as? any NSAccessibilityProtocol)
        #expect(control.accessibilityRole() == .button)
        #expect(control.accessibilityLabel() == title)
        #expect(control.accessibilityPerformPress())
      }
    }

    @Test(
      "Right-to-left inspector tabs keep their order and focus a permitted tab when one disappears")
    func rightToLeftTabPermissions() async throws {
      let host = WorkspaceHost()
      host.tab = .search
      var context = NativeViewContext()
      context.isRightToLeft = true
      let screen = OffscreenWindow(
        WorkspacePanelHarness(host: host, state: .inspectorSample) { host in
          var slots = WorkspaceSlots.filled
          if !host.calls.isEmpty { slots.search = nil }
          return slots
        }
        .makeView(in: context), width: 240, height: 500)
      defer { screen.close() }
      let buttons = screen.allViews.compactMap { $0 as? NSButton }
      let files = try #require(
        buttons.first { $0.accessibilityIdentifier() == "inspector-tab-files" })
      let search = try #require(
        buttons.first { $0.accessibilityIdentifier() == "inspector-tab-search" })
      #expect(files.frame.minX > search.frame.minX)
      #expect(search.isAccessibilitySelected())
      try #require(screen.window.makeFirstResponder(search))
      host.calls.append("search unavailable")
      await screen.settleTasks()
      #expect(unsafe search.superview == nil)
      #expect(screen.window.firstResponder === files)
      #expect(files.isAccessibilitySelected())
      #expect(try screen.shows("files slot"))
    }
  }
#endif
