#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Inspector: the right panel's chips and menus", .serialized)
  @MainActor
  struct InspectorChromeTests {
    @Test("A file chip shows that file, and its X closes it without showing it")
    func chips() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, slots: slotsWithDocuments)
      defer { screen.close() }
      try documentButton("inspector-document-two", on: screen).performClick(nil)
      await screen.settleTasks()
      #expect(host.calls == ["select two"])
      #expect(try screen.shows("viewer of two"))
      try documentButton("inspector-close-document-one", on: screen).performClick(nil)
      await screen.settleTasks()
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
      #expect(strip.layer?.mask != nil)
      let button = try documentButton("inspector-document-file-39", on: screen)
      #expect(strip.documentVisibleRect.contains(button.convert(button.bounds, to: collection)))
      #expect(button.isAccessibilitySelected())
      #expect(button.accessibilityLabel() == "Source39.swift")
      try #require(screen.window.makeFirstResponder(button))
      screen.window.setContentSize(NSSize(width: 200, height: 500))
      await screen.settleTasks()
      #expect(screen.window.firstResponder === button)
      #expect(strip.documentVisibleRect.contains(button.convert(button.bounds, to: collection)))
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
      try await verifyScrollingAndRemoval(strip, collection: collection, host: host, on: screen)
    }

    private func verifyScrollingAndRemoval(
      _ strip: MacInspectorDocumentsScrollView, collection: NSCollectionView,
      host: WorkspaceHost, on screen: OffscreenWindow<NSView>
    ) async throws {
      let wheel = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -240,
          wheel3: 0))
      let event = try #require(NSEvent(cgEvent: wheel))
      strip.scrollWheel(with: event)
      await screen.settleTasks()
      #expect(strip.documentVisibleRect.minX > 0)
      #expect(!strip.hasHorizontalScroller)
      let layout = try #require(collection.collectionViewLayout)
      let outgoing = IndexPath(item: 39, section: 0)
      strip.show(host.documents, environment: .init())
      #expect(strip.collectionView(collection, layout: layout, sizeForItemAt: outgoing) == .zero)
    }

    @Test(
      "A narrow inspector keeps documents and controls in one row with all panels in the picker")
    func narrowWithDocuments() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, width: 180) { host in
        var slots = slotsWithDocuments(host)
        slots.documents?.tabs[1].title = "WorkspaceConfiguration.swift"
        slots.openNew = {
          [
            InspectorMenuSection(
              id: "tools", title: nil,
              items: [
                InspectorMenuItem(id: "terminal", title: "Terminal", systemImage: "terminal") {}
              ])
          ]
        }
        return slots
      }
      defer { screen.close() }
      let picker = try #require(
        screen.inspectorMenus.first { $0.accessibilityIdentifier() == "inspector-select-panel" })
      let menu = try screen.openMenu(picker)
      #expect(menu.item(named: "Files")?.state == .on)
      try screen.choose("Changes", in: menu)
      await screen.settleTasks()
      #expect(try screen.shows("changes slot"))
      host.selectedDocument = "two"
      await screen.settleTasks()
      let strip = try #require(
        screen.allViews.compactMap { $0 as? MacInspectorDocumentsScrollView }.first)
      let zoom = try #require(screen.inspectorFullScreen)
      for width: CGFloat in [180, 260, 400, 700, 180] {
        screen.window.setContentSize(NSSize(width: width, height: 500))
        await screen.settleTasks()
        let file = try documentButton("inspector-document-two", on: screen)
        let close = try documentButton("inspector-close-document-two", on: screen)
        #expect((file.imagePosition == .imageOnly) == (width == 180))
        #expect(strip.layer?.mask == nil)
        let viewport = strip.convert(strip.bounds, to: screen.host)
        #expect(viewport.contains(file.convert(file.bounds, to: screen.host)))
        #expect(viewport.contains(close.convert(close.bounds, to: screen.host)))
        let tools = screen.drawnViews.filter {
          $0.accessibilityIdentifier().hasPrefix("inspector-tab-")
        }
        #expect(tools.count == (width < 400 ? 0 : 6))
        let controls = (tools + screen.inspectorMenus + [zoom]).map {
          $0.convert($0.bounds, to: screen.host)
        }
        #expect(controls.allSatisfy { $0.midY == viewport.midY && !viewport.intersects($0) })
        #expect(controls.allSatisfy { $0.minX >= 0 && $0.maxX <= width && $0.width >= 22 })
      }
    }

    private func documentButton(_ identifier: String, on screen: OffscreenWindow<NSView>) throws
      -> NSButton
    {
      let button = try #require(
        screen.drawnViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == identifier
        })
      let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
      let hit = unsafe screen.host.hitTest(button.convert(center, to: screen.host.superview))
      #expect(hit === button)
      return button
    }

  }

  extension InspectorChromeTests {
    @Test("With no files the picker keeps hidden panels available at the narrowest width")
    func noDocuments() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host)
      defer { screen.close() }
      let picker = try #require(screen.inspectorMenus.first)
      #expect(picker.accessibilityLabel() == "Select panel")
      let menu = try screen.openMenu(picker)
      #expect(!menu.titles.contains("Open Files"))
      #expect(menu.item(named: "Files")?.state == .on)
      #expect(screen.inspectorControlFrames.count == 7)
      let search = try #require(
        screen.drawnViews.first { $0.accessibilityIdentifier() == "inspector-tab-search" })
      try #require(screen.window.makeFirstResponder(search))
      screen.window.setContentSize(NSSize(width: 180, height: 500))
      await screen.settleTasks()
      #expect(search.isHidden)
      #expect(
        (screen.window.firstResponder as? NSButton)?.accessibilityIdentifier()
          == "inspector-tab-files")
      try screen.choose("Search", in: screen.openMenu(picker))
      await screen.settleTasks()
      #expect(host.tab == .search)
      #expect(!search.isHidden && search.isAccessibilitySelected())
      #expect(screen.inspectorControlFrames.count == 5)
      screen.window.setContentSize(NSSize(width: 700, height: 500))
      await screen.settleTasks()
      #expect(screen.inspectorControlFrames.count == 7)
      #expect(search.isAccessibilitySelected())
    }

    @Test("Open new lists its sections and runs what's chosen; a disabled item can't be chosen")
    func openNew() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host) { host in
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
                  id: "browser", title: "Browser", systemImage: "safari",
                  isEnabled: host.maximized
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
      }
      defer { screen.close() }
      let popUp = try #require(screen.inspectorMenus.first)
      let menu = try screen.openMenu(popUp)
      #expect(menu.titles.contains("Heading"))
      #expect(menu.item(named: "Browser")?.isEnabled == false)
      #expect(menu.item(named: "Terminal")?.isEnabled == true)
      #expect(menu.item(named: "Side chat")?.isEnabled == true)
      try screen.choose("Terminal", in: menu)
      #expect(host.calls == ["terminal"])
      #expect(popUp.accessibilityLabel() == "Open new")
      try #require(screen.window.makeFirstResponder(popUp))
      host.maximized = true
      await screen.settleTasks()
      #expect(screen.inspectorMenus.first === popUp)
      #expect(screen.window.firstResponder === popUp)
      let updated = try #require(
        try screen.menuOpened {
          try screen.press(keyCode: 49, characters: " ")
        })
      #expect(updated.item(named: "Browser")?.isEnabled == true)
      try screen.choose("Browser", in: updated)
      #expect(host.calls == ["terminal", "browser"])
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
      #expect(
        screen.inspectorMenus.map { $0.accessibilityIdentifier() } == ["inspector-select-panel"])
    }

    @Test("The panel picker lists tabs with counts and open files, and goes to the chosen one")
    func panelPicker() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host, slots: slotsWithDocuments)
      defer { screen.close() }
      let menu = try screen.openMenu(#require(screen.inspectorMenus.first))
      #expect(menu.item(named: "Pull Requests") != nil)
      #expect(menu.item(named: "/repo/one.swift")?.state == .off)
      try screen.choose("/repo/two.swift", in: menu)
      await screen.settleTasks()
      #expect(host.calls == ["select two"])
      #expect(try screen.shows("viewer of two"))

      let reopened = try screen.withAccessibilityTree {
        let picker = try #require(
          try screen.accessibilityElement("inspector-select-panel") as? any NSAccessibilityProtocol)
        #expect(picker.accessibilityLabel() == "Select panel")
        return try #require(screen.menuOpened { _ = picker.accessibilityPerformPress() })
      }
      #expect(reopened.item(named: "/repo/two.swift")?.state == .on)
      try screen.choose("Agents", in: reopened)
      await screen.settleTasks()
      #expect(host.tab == .agents)
      #expect(host.selectedDocument == nil)
      #expect(try screen.shows("agents slot"))
    }

    @Test("The full screen button toggles and names what it will do next")
    func fullScreenButton() async throws {
      let host = WorkspaceHost()
      let screen = workspacePanel(host)
      defer { screen.close() }
      let button = try #require(screen.inspectorFullScreen)
      #expect(button.accessibilityLabel() == "Full screen")
      try screen.click(button)
      await screen.settleTasks()
      #expect(host.maximized)
      #expect(screen.inspectorFullScreen === button)
      #expect(button.accessibilityLabel() == "Exit full screen")
      try #require(screen.window.makeFirstResponder(button))
      try screen.press(keyCode: 49, characters: " ")
      #expect(!host.maximized)
      try screen.withAccessibilityTree {
        let control = try #require(
          try screen.accessibilityElement("inspector-full-screen") as? any NSAccessibilityProtocol)
        #expect(control.accessibilityRole() == .button)
        _ = control.accessibilityPerformPress()
      }
      #expect(host.maximized)
    }

    @Test("A panel that can't fill the conversation has no full screen button")
    func noFullScreen() throws {
      let host = WorkspaceHost()
      let screen = OffscreenWindow(
        WorkspacePanelHarness(
          host: host, state: .inspectorSample, slots: { _ in .filled }, hasMaximize: false
        ).makeView(in: .init()),
        width: 700, height: 500)
      defer { screen.close() }
      #expect(screen.inspectorFullScreen == nil)
      #expect(screen.inspectorControlFrames.count == 6)
    }
  }

  extension OffscreenWindow {
    var inspectorMenus: [NSPopUpButton] {
      allViews.compactMap { $0 as? NSPopUpButton }.filter {
        ["inspector-select-panel", "inspector-open-new"].contains($0.accessibilityIdentifier())
      }
    }

    var inspectorFullScreen: NSButton? {
      allViews.compactMap { $0 as? NSButton }.first {
        $0.accessibilityIdentifier() == "inspector-full-screen"
      }
    }
  }

#endif
