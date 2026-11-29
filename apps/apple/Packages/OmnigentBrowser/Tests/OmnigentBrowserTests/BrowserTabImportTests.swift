import Foundation
import Testing

@testable import OmnigentBrowser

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
}
