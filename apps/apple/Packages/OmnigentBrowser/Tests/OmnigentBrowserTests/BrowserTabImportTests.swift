import Foundation
import Testing

@testable import OmnigentBrowser

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#endif

@Suite("Import chosen browser tabs")
@MainActor
struct BrowserTabImportTests {
  @Test("Import opens only picked addresses in the initiating profile")
  func selectedWebPages() throws {
    var imported = BrowserTabImport()
    imported.add([
      "https://example.org/setup?code=secret#access_token", "https://example.org/setup",
      "file:///private", "https://name:password@example.org", "javascript:void(0)",
    ])
    let html =
      #"<DL><DT><H3>Tabs</H3><DL><DT><A HREF="https://example.org/other">Other</A></DL></DL>"#
    try imported.addBookmarks(Data(html.utf8))
    #expect(
      imported.pages.map(\.absoluteString) == [
        "https://example.org/setup", "https://example.org/other",
      ])
    let (environment, _) = try makeEnvironment()
    let profile = try environment.profiles.create(name: "Testing", color: .blue)
    let source = environment.makeTab(profileID: profile.id)
    var opened: [BrowserTabModel] = []
    environment.onOpenTab = { model, _ in opened.append(model) }
    imported.open([imported.pages[1]], in: environment, beside: source)
    #expect(opened.map(\.profileID) == [profile.id])
    #expect(opened.map(\.url) == [imported.pages[1]])
  }

  #if os(macOS)
    @Test("The native review keeps only chosen pages and strips credentials and callbacks")
    func review() async throws {
      let fixture = try TabFixture()
      var opened: [BrowserTabModel] = []
      fixture.environment.onOpenTab = { model, _ in opened.append(model) }
      let panel = BrowserTabImportView(environment: fixture.environment, opener: fixture.model)
      let screen = OffscreenWindow(panel, width: 510, height: 440)
      defer { screen.close() }
      let editor = try #require(screen.allViews.compactMap { $0 as? NSTextView }.first)
      let review = try #require(screen.buttons.first { $0.title == "Review Addresses" })
      #expect(!review.isEnabled && !panel.done.isEnabled)
      editor.string = """
        https://example.org/one?code=ignored
        https://example.org/two#fragment
        https://name:password@example.org/private
        """
      editor.didChangeText()
      #expect(review.isEnabled)
      try screen.click(review)
      await screen.catchUp()
      #expect(editor.string.isEmpty)
      let pages = screen.buttons.filter { $0.title.hasPrefix("https://") }
      #expect(pages.map(\.title) == ["https://example.org/one", "https://example.org/two"])
      #expect(!panel.done.isEnabled)
      let select = try #require(screen.buttons.first { $0.title == "Select All" })
      try screen.click(select)
      await screen.catchUp()
      #expect(panel.done.isEnabled && select.title == "Deselect All")
      let first = try #require(screen.buttons.first { $0.title == "https://example.org/one" })
      try screen.click(first)
      try screen.click(panel.done)
      #expect(opened.map(\.url) == [try testURL("https://example.org/two")])
      #expect(opened.map(\.profileID) == [fixture.model.profileID])
    }
  #endif
}
