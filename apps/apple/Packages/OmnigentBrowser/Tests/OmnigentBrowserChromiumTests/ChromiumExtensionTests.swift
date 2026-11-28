#if os(macOS)
  import Foundation
  import OmnigentBrowser
  import Testing

  @testable import OmnigentBrowserChromium
  @testable import OmnigentWebLayer

  /// The Chromium engine's side of extensions: what it loads at start-up, the agent setting, and
  /// commands, which need the DevTools pipe.
  @MainActor
  @Suite("Chromium extensions")
  struct ChromiumExtensionTests {
    private func temporary() throws -> URL {
      let url = FileManager.default.temporaryDirectory.appending(
        path: "chromium-extensions-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }

    @Test func startUpLoadsTheStoresEnabledExtensionsAndAgentChoice() throws {
      let browser = try temporary()
      let folder = try temporary().appending(path: "generic", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let manifest: [String: Any] = ["manifest_version": 3, "name": "Generic", "version": "1"]
      try JSONSerialization.data(withJSONObject: manifest)
        .write(to: folder.appending(path: "manifest.json"))
      let store = BrowserExtensionStore(directory: browser)
      try store.install(try store.inspect(folder: folder, source: .unpacked))
      store.agentsMayUseExtensions = true
      try store.flush()

      let fixture = try ChromiumTabFixture()
      let configuration = ChromiumConfiguration(session: fixture.session.configuration)
        .withExtensions(from: browser)
      ChromiumBrowserEngine.applyExtensionSettings(configuration, to: fixture.session)
      #expect(fixture.engine.loadedExtensionFolders == [folder.resolvingSymlinksInPath()])
      #expect(fixture.session.agentsMayUseExtensions)

      fixture.engine.setAgentsMayUseExtensions(false)
      #expect(!fixture.session.agentsMayUseExtensions)
    }

    @Test func noStoreLoadsNothing() throws {
      let fixture = try ChromiumTabFixture()
      ChromiumBrowserEngine.applyExtensionSettings(
        ChromiumConfiguration(session: fixture.session.configuration), to: fixture.session)
      #expect(fixture.engine.loadedExtensionFolders.isEmpty)
    }

    @Test func commandsNeedTheDevToolsPipe() async throws {
      let fixture = try ChromiumTabFixture()
      await #expect(throws: BrowserError.self) {
        try await fixture.engine.runExtensionCommand(
          "probe", extensionID: String(repeating: "a", count: 32), in: fixture.tab)
      }
      #expect(Session.isExtensionID(String(repeating: "p", count: 32)))
      #expect(!Session.isExtensionID("not-an-extension"))
    }
  }
#endif
