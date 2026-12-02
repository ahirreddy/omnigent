#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Inspector: the right panel's chips and menus", .serialized)
  @MainActor
  struct InspectorChromeTests {
    @Test("A file chip shows that file, and its X closes it without showing it")
    func chips() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, slots: slotsWithDocuments)
      defer { screen.close() }
      try documentButton("inspector-document-two", on: screen).performClick(nil)
      screen.settle()
      #expect(host.calls == ["select two"])
      #expect(try screen.shows("viewer of two"))
      try documentButton("inspector-close-document-one", on: screen).performClick(nil)
      screen.settle()
      #expect(host.calls == ["select two", "close one"])
      #expect(host.selectedDocument == "two")
    }

    @Test("A file chip's context menu closes it")
    func chipMenu() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, slots: slotsWithDocuments)
      defer { screen.close() }
      let button = try documentButton("inspector-document-one", on: screen)
      let chip = button.convert(button.bounds, to: screen.host)
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: chip.midX, y: chip.midY)))
      #expect(menu.titles == ["Close Tab"])
      try screen.choose("Close Tab", in: menu)
      #expect(host.calls == ["close one"])
    }

    @Test("Opening a distant diff reveals its controls and keeps only nearby chips mounted")
    func revealAndCloseGroup() async throws {
      let host = WorkspaceHost()
      host.selectedDocument = "file-39"
      let screen = workspacePanel(host, width: 360) { host in
        var slots = slotsWithDocuments(host)
        slots.documents?.tabs = (0..<40).map { index in
          InspectorDocumentTab(
            id: "file-\(index)", title: "Source\(index).swift",
            detail: "/Sources/Source\(index).swift",
            systemImage: index.isMultiple(of: 2) ? "doc" : "plus.forwardslash.minus")
        }
        slots.documents?.closeGroup = { host.calls.append("keep \($0 ?? "none")") }
        return slots
      }
      defer { screen.close() }
      await screen.settleTasks()
      let strip = try #require(
        screen.allViews.compactMap { $0 as? MacInspectorDocumentsScrollView }.first)
      let collection = try #require(strip.documentView as? NSCollectionView)
      #expect(collection.numberOfItems(inSection: 0) == 40)
      #expect(collection.visibleItems().count < 10)
      let button = try documentButton("inspector-document-file-39", on: screen)
      #expect(strip.documentVisibleRect.contains(button.convert(button.bounds, to: collection)))
      #expect(button.isAccessibilitySelected())
      #expect(button.accessibilityLabel() == "Source39.swift")
      let center = button.convert(
        CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: screen.host)
      let menu = try #require(try screen.contextMenu(at: center))
      #expect(menu.titles == ["Close Tab", "Close Other Tabs", "Close All Tabs"])
      try screen.choose("Close Other Tabs", in: menu)
      #expect(host.calls == ["keep file-39"])
      host.selectedDocument = nil
      await screen.settleTasks()
      #expect(!button.isAccessibilitySelected())
      #expect(strip.documentVisibleRect.minX > 0)
      host.selectedDocument = "file-0"
      await screen.settleTasks()
      let first = try documentButton("inspector-document-file-0", on: screen)
      #expect(first.isAccessibilitySelected())
      #expect(strip.documentVisibleRect.contains(first.convert(first.bounds, to: collection)))
      let wheel = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -240,
          wheel3: 0))
      let event = try #require(NSEvent(cgEvent: wheel))
      strip.scrollWheel(with: event)
      await screen.settleTasks()
      #expect(strip.documentVisibleRect.minX > 0)
      #expect(!strip.hasHorizontalScroller)
    }

    private func documentButton(_ identifier: String, on screen: OffscreenWindow<AnyView>) throws
      -> NSButton
    {
      let button = try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == identifier
        })
      let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
      let hit = unsafe screen.host.hitTest(button.convert(center, to: screen.host.superview))
      #expect(hit === button)
      return button
    }

    @Test("No open files: no chips and no panel picker")
    func noDocuments() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host)
      defer { screen.close() }
      #expect(screen.popUps.isEmpty)
      #expect(screen.inspectorControlFrames.count == 7)
    }

    @Test("Open new lists its sections and runs what's chosen; a disabled item can't be chosen")
    func openNew() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(
        host,
        slots: { host in
          var slots = WorkspaceSlots.filled
          slots.openNew = {
            [
              InspectorMenuSection(
                id: "open", title: "Heading",
                items: [
                  InspectorMenuItem(id: "terminal", title: "Terminal", systemImage: "terminal") {
                    host.calls.append("terminal")
                  },
                  InspectorMenuItem(
                    id: "browser", title: "Browser", systemImage: "safari", isEnabled: false
                  ) { host.calls.append("browser") },
                ]),
              InspectorMenuSection(
                id: "plain",
                items: [
                  InspectorMenuItem(id: "chat", title: "Side chat", systemImage: "bubble") {
                    host.calls.append("chat")
                  }
                ]),
            ]
          }
          return slots
        })
      defer { screen.close() }
      let popUp = try #require(screen.popUps.first)
      let menu = try screen.openMenu(popUp)
      #expect(menu.titles.contains("Heading"))
      #expect(menu.item(named: "Browser")?.isEnabled == false)
      #expect(menu.item(named: "Terminal")?.isEnabled == true)
      #expect(menu.item(named: "Side chat")?.isEnabled == true)
      try screen.choose("Terminal", in: menu)
      #expect(host.calls == ["terminal"])
    }

    @Test("An empty Open new list hides the menu")
    func openNewEmpty() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(
        host,
        slots: { _ in
          var slots = WorkspaceSlots.filled
          slots.openNew = { [] }
          return slots
        })
      defer { screen.close() }
      #expect(screen.popUps.isEmpty)
    }

    @Test("The panel picker lists tabs with counts and open files, and goes to the chosen one")
    func panelPicker() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, slots: slotsWithDocuments)
      defer { screen.close() }
      let menu = try screen.openMenu(#require(screen.popUps.first))
      #expect(menu.item(named: "Pull Requests") != nil)
      #expect(menu.item(named: "/repo/one.swift")?.state == .off)
      try screen.choose("/repo/two.swift", in: menu)
      #expect(host.calls == ["select two"])
      #expect(try screen.shows("viewer of two"))

      let reopened = try screen.openMenu(#require(screen.popUps.first))
      #expect(reopened.item(named: "/repo/two.swift")?.state == .on)
      try screen.choose("Agents", in: reopened)
      #expect(host.tab == .agents)
      #expect(host.selectedDocument == nil)
      #expect(try screen.shows("agents slot"))
    }

    @Test("The full screen button toggles and names what it will do next")
    func fullScreenButton() throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host)
      defer { screen.close() }
      #expect(try screen.shows("Full screen"))
      try screen.clickInspectorControl(at: Chips.fullScreenWithoutMenus)
      #expect(host.maximized)
      #expect(try screen.shows("Exit full screen"))
      try screen.clickInspectorControl(at: Chips.fullScreenWithoutMenus)
      #expect(!host.maximized)
    }

    @Test("A panel that can't fill the conversation has no full screen button")
    func noFullScreen() throws {
      let host = WorkspaceHost()
      let screen = OffscreenWindow(
        AnyView(
          WorkspacePanelHarness(
            host: host, state: .inspectorSample, slots: { _ in .filled }, hasMaximize: false)),
        width: 700, height: 500)
      defer { screen.close() }
      #expect(try !screen.shows("Full screen"))
      #expect(screen.inspectorControlFrames.count == 6)
    }
  }

  /// Positions in the panel's controls, after the six tabs.
  private enum Chips {
    static let fullScreenWithoutMenus = 6
  }
#endif
