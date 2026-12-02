#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Suite("Mac inspector resource disclosures", .serialized)
  struct MacInspectorResourceTests {
    @Test("The keyboard opens, updates and closes the same resource after a refresh")
    func keyboardRefresh() async throws {
      let detail = DetailSection(id: "folder", title: "Path", text: "Sources/Package")
      let model = EditedValue([
        EventSection(id: "sandbox", title: "Sandbox", summary: "Mounted", details: [detail]),
        EventSection(
          id: "resource-doc", title: "Documentation", summary: "Connected", details: [detail]),
      ])
      struct Contents: View {
        let model: EditedValue<[EventSection]>
        var body: some View { MacInspectorResourceList(sections: model.value) }
      }
      let screen = OffscreenWindow(Contents(model: model), width: 300, height: 240)
      defer { screen.close() }
      await screen.settleTasks()
      func disclosure() throws -> MacInspectorResourceButton {
        try #require(
          screen.allViews.compactMap { $0 as? MacInspectorResourceButton }.first {
            $0.accessibilityIdentifier() == "inspector-section-sandbox"
          })
      }
      let button = try disclosure()
      #expect(screen.window.makeFirstResponder(button))
      try screen.press(keyCode: 124, characters: "\u{F703}")
      await screen.settleTasks()
      #expect(button.accessibilityValue() as? String == "Expanded")
      #expect(try screen.shows("Sources/Package"))
      model.value[0].summary = "Ready"
      model.value[0].details[0].text = "Sources/UpdatedPackage"
      await screen.settleTasks()
      #expect(try disclosure() === button && screen.window.firstResponder === button)
      #expect(button.accessibilityLabel() == "Sandbox, Ready")
      #expect(try screen.shows("Sources/UpdatedPackage"))
      try screen.press(keyCode: 123, characters: "\u{F702}")
      await screen.settleTasks()
      #expect(button.accessibilityValue() as? String == "Collapsed")
      #expect(try !screen.shows("Sources/UpdatedPackage"))
      #expect(button.accessibilityPerformPress())
      await screen.settleTasks()
      #expect(try screen.shows("Sources/UpdatedPackage"))
      let previous = button.bounds.width
      screen.window.setContentSize(NSSize(width: 190, height: 240))
      await screen.settleTasks()
      #expect(try disclosure() === button && button.bounds.width < previous)
      try screen.withAccessibilityTree {
        _ = try screen.accessibilityElement("inspector-section-sandbox")
      }
      // The open detail has one copy control.
      try screen.clickControl(at: 0)
      #expect(copiedText() == "Sources/UpdatedPackage")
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
      #expect(narrow.height > wide.height)
      #expect(mirrored.height == narrow.height)
      #expect(mirrored.title.minX == 160 - narrow.title.maxX)
      #expect(mirrored.summary.maxX <= mirrored.title.minX)
      #expect(mirrored.disclosure.minX > mirrored.title.minX)
    }
  }
#endif
