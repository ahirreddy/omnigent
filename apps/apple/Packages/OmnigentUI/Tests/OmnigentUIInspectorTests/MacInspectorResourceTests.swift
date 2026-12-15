#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite("Mac inspector resource disclosures", .serialized)
  struct MacInspectorResourceTests {
    private func inspector(_ sections: [EventSection]) -> SessionInspectorView {
      SessionInspectorView(
        state: ConversationViewState(
          header: SessionHeader(id: "parent", title: "Parent"), rows: [], sections: sections))
    }

    @Test("The keyboard opens, updates and closes the same resource after a refresh")
    func keyboardRefresh() async throws {
      let detail = DetailSection(id: "folder", title: "Path", text: "Sources/Package")
      let model = EditedValue([
        EventSection(id: "sandbox", title: "Sandbox", summary: "Mounted", details: [detail]),
        EventSection(
          id: "resource-doc", title: "Documentation", summary: "Connected", details: [detail]),
      ])

      let view = inspector(model.value).makeView()
      let screen = OffscreenWindow(view, width: 300, height: 560)
      defer { screen.close() }
      await screen.settleTasks()
      func disclosure() -> MacInspectorResourceButton? {
        screen.allViews.compactMap { $0 as? MacInspectorResourceButton }.first {
          $0.accessibilityIdentifier() == "inspector-section-sandbox"
        }
      }
      let button = try #require(disclosure())
      #expect(screen.window.makeFirstResponder(button))
      try screen.press(keyCode: 124, characters: "\u{F703}")
      await screen.settleTasks()
      #expect(button.accessibilityValue() as? String == "Expanded")
      #expect(try screen.shows("Sources/Package"))
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == "Sources/Package"
        })
      #expect(field.isSelectable)
      model.value[0].summary = "Ready"
      model.value[0].details[0].text = "Sources/UpdatedPackage"
      inspector(model.value).update(view, in: .init())
      await screen.settleTasks()
      #expect(disclosure() === button && screen.window.firstResponder === button)
      #expect(button.accessibilityLabel() == "Sandbox, Ready")
      #expect(field.stringValue == "Sources/UpdatedPackage")
      #expect(try screen.shows("Sources/UpdatedPackage"))
      try screen.press(keyCode: 123, characters: "\u{F702}")
      await screen.settleTasks()
      #expect(button.accessibilityValue() as? String == "Collapsed")
      #expect(try !screen.shows("Sources/UpdatedPackage"))
      #expect(button.accessibilityPerformPress())
      await screen.settleTasks()
      #expect(try screen.shows("Sources/UpdatedPackage"))
      let previous = button.bounds.width
      screen.window.setContentSize(NSSize(width: 190, height: 560))
      await screen.settleTasks()
      #expect(disclosure() === button && button.bounds.width < previous)
      try screen.withAccessibilityTree {
        _ = try screen.accessibilityElement("inspector-section-sandbox")
      }
      try copyDetail(in: screen)
      #expect(copiedText() == "Sources/UpdatedPackage")
    }

    private func copyDetail(in screen: OffscreenWindow<NSView>) throws {
      let details = try #require(screen.allViews.compactMap { $0 as? MacToolRawSections }.first)
      let copy = try #require(
        screen.allViews.compactMap { $0 as? MacToolCopyButton }.first {
          $0.isDescendant(of: details)
        })
      try screen.click(copy)
    }

    @Test("RTL mirrors the header and a narrow inspector wraps its title and value")
    func sizing() {
      let header = MacInspectorResourceHeader(
        id: "server", title: "Documentation service",
        summary: "Connected to this project with read-only access",
        action: .disclosure(expanded: false))
      let narrow = MacInspectorResourceGeometry(header, width: 160, rtl: false)
      let wide = MacInspectorResourceGeometry(header, width: 400, rtl: false)
      let mirrored = MacInspectorResourceGeometry(header, width: 160, rtl: true)
      var scaled = header
      scaled.font = .systemFont(ofSize: header.font.pointSize * 1.5)
      #expect(MacInspectorResourceGeometry(scaled, width: 160, rtl: false).height > narrow.height)
      #expect(narrow.height > wide.height)
      #expect(mirrored.height == narrow.height)
      #expect(mirrored.title.minX == 160 - narrow.title.maxX)
      #expect(mirrored.summary.maxX <= mirrored.title.minX)
      #expect(mirrored.disclosure.minX > mirrored.title.minX)
    }
  }
#endif
