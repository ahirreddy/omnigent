#if os(macOS)
  import Foundation
  import OWLProtocol
  import OmnigentBrowser
  import Testing

  @testable import OmnigentBrowserChromium
  @testable import OmnigentWebLayer

  @MainActor
  @Suite("Chromium provider and mapping")
  struct ChromiumProviderTests {
    private func configuration() -> ChromiumConfiguration {
      ChromiumConfiguration(
        session: SessionConfiguration(
          hostAppURL: URL(fileURLWithPath: "/nonexistent/Omnigent Web Host.app"),
          rootCacheURL: FileManager.default.temporaryDirectory.appending(path: "owl-test")))
    }

    @Test func providerReportsUnavailableAndStandardConfigUsesBundledHost() {
      let provider = DefaultBrowserEngineProvider.withChromium(configuration: configuration())
      #expect(provider.offeredEngines == [.chromium, .system])
      guard
        case .unavailable(.engineNotBundled(.chromium, let reason)) =
          provider.availability(of: .chromium)
      else {
        Issue.record("expected engineNotBundled")
        return
      }
      #expect(reason.contains("Omnigent Web Host.app"))
      #expect(throws: BrowserError.self) { try provider.engine(for: .chromium) }
      #expect(provider.availability(of: .system) == .available)

      let standard = ChromiumConfiguration.standard()
      #expect(standard.session.hostAppURL.path.hasSuffix("Contents/Helpers/Omnigent Web Host.app"))
      #expect(standard.session.renderMode == .remoteLayer)
      #expect(standard.session.remoteDebuggingPort == 0)
    }

    @Test func errorsScriptValuesAndPoliciesConvert() {
      for error: WebLayerError in [.launchFailed("a"), .handshakeFailed("a"), .hostTimedOut(phase: "p", seconds: 1)] {
        #expect(
          ChromiumBrowserTab.convert(error)
            == .engineFailedToStart(.chromium, reason: error.localizedDescription))
      }
      let exited = WebLayerError.hostExited(status: 9, reason: "killed")
      #expect(
        ChromiumBrowserTab.convert(exited)
          == .engineStopped(.chromium, reason: exited.localizedDescription))
      #expect(ChromiumBrowserTab.convert(.notReady) == .tabNotReady)
      #expect(ChromiumBrowserTab.convert(.viewClosed) == .tabClosed)
      #expect(ChromiumBrowserTab.convert(.navigationCancelled(url: nil)).isCancellation)
      #expect(ChromiumBrowserTab.convert(.scriptFailed("boom")) == .scriptFailed(message: "boom"))
      let url = URL(string: "https://example.test/")
      #expect(
        ChromiumBrowserTab.convert(.navigationBlocked(url: url, reason: "r"))
          == .navigationBlocked(url: url, reason: "r"))
      #expect(
        ChromiumBrowserTab.convert(.rendererTerminated("r"))
          == .contentProcessTerminated(reason: "r"))
      #expect(
        ChromiumBrowserTab.convert(.devToolsFailed(method: "m", message: "e"))
          == .devToolsFailed(method: "m", message: "e"))
      #expect(
        ChromiumBrowserTab.convert(.featureBlocked(feature: "f", detail: "d"))
          == .featureUnsupported(feature: "f (d)", engine: .chromium))

      let value = WebScriptValue.object(["a": .array([.number(1), .null, .bool(true), .undefined])])
      #expect(
        ChromiumBrowserTab.convert(value)
          == .object(["a": .array([.number(1), .null, .bool(true), .undefined])]))
      #expect(ChromiumBrowserTab.webPolicy(.block) == .block)
      let rules = BrowserURLRules(allow: ["example.test"], deny: ["bad.example.test"], allowLoopback: true)
      let converted = ChromiumBrowserTab.webRules(rules)
      #expect(converted.allow == rules.allow && converted.deny == rules.deny && converted.allowLoopback)
    }
  }

  @MainActor
  @Suite("Chromium engine availability", .serialized)
  struct ChromiumAvailabilityTests {
    private func configuration(_ host: URL) -> ChromiumConfiguration {
      ChromiumConfiguration(
        session: SessionConfiguration(
          hostAppURL: host, rootCacheURL: FileManager.default.temporaryDirectory))
    }

    private func fakeHost() throws -> URL {
      let app = FileManager.default.temporaryDirectory
        .appending(path: "owl-chromium-tests-\(UUID().uuidString)")
        .appending(path: "\(SessionConfiguration.hostAppName).app")
      let directory = app.appending(path: "Contents/MacOS")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let executable = directory.appending(path: SessionConfiguration.hostAppName)
      try "#!/bin/sh\nexit 1\n".write(to: executable, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
      return app
    }

    @Test func availabilityChecksExecutableAndAppSandbox() throws {
      let app = try fakeHost()
      defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
      let executable = app.appending(path: "Contents/MacOS/\(SessionConfiguration.hostAppName)")
      #expect(ChromiumBrowserEngine.availability(configuration: configuration(app)) == .available)

      setenv("APP_SANDBOX_CONTAINER_ID", "test", 1)
      defer { unsetenv("APP_SANDBOX_CONTAINER_ID") }
      var settings = configuration(app)
      guard
        case .unavailable(.engineFailedToStart(.chromium, _)) =
          ChromiumBrowserEngine.availability(configuration: settings)
      else {
        Issue.record("expected engineFailedToStart inside app sandbox")
        return
      }
      settings.session.disableSandbox = true
      #expect(ChromiumBrowserEngine.availability(configuration: settings) == .available)

      try FileManager.default.setAttributes(
        [.posixPermissions: 0o644], ofItemAtPath: executable.path)
      guard
        case .unavailable(.engineNotBundled(.chromium, _)) =
          ChromiumBrowserEngine.availability(configuration: configuration(app))
      else {
        Issue.record("expected engineNotBundled for non-executable host")
        return
      }
    }

    @Test func startsBundledHostAndReportsHostVersion() throws {
      let app = try fakeHost()
      defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
      let started = try ChromiumEngineFactory(configuration: configuration(app)).start()
      let engine = try #require(started as? ChromiumBrowserEngine)
      defer { engine.session.shutdown() }
      #expect(engine.kind == .chromium)
      #expect(engine.session.configuration.hostAppURL == app)

      let fixture = try ChromiumTabFixture()
      #expect(fixture.engine.hostVersion == "cef-test")
      fixture.session.state = .idle
      #expect(fixture.engine.hostVersion == nil)
    }
  }

  @MainActor
  @Suite("Chromium profile data and extensions", .serialized)
  struct ChromiumDataAndExtensionTests {
    private let profile = BrowserProfile(identifier: "tests", persistence: .ephemeral)

    private func answeredCalls(
      _ fixture: ChromiumTabFixture, types: BrowserDataTypes, origins: [URL]
    ) async throws -> Int {
      let engine = fixture.engine
      let profile = self.profile
      var finished = false
      let removal = Task {
        defer { finished = true }
        try await engine.removeData(types, for: profile, since: nil, origins: origins)
      }
      var answered = 0
      let deadline = ContinuousClock.now + .seconds(30)
      while !finished, ContinuousClock.now < deadline {
        if fixture.session.replies.isEmpty { await Task.yield() } else {
          try await fixture.answer(WireEncoder().bool(.success, true).string(.JSON, "{}"))
          answered += 1
        }
      }
      try await removal.value
      return answered
    }

    @Test func removeDataDispatchesDevToolsAndPropagatesFailures() async throws {
      let fixture = try ChromiumTabFixture()
      try await fixture.engine.removeData([], for: profile, since: nil, origins: [])
      #expect(fixture.sent.isEmpty)

      try fixture.connect()
      defer { fixture.session.tearDownConnection() }
      let origins = try [
        "https://a.test/path", "https://a.test/other", "http://b.test:8080/", "file:///etc/passwd",
      ].map { try #require(URL(string: $0)) }
      #expect(
        try await answeredCalls(fixture, types: [.cookies, .cache, .siteData], origins: origins)
          == 4)
      #expect(try await answeredCalls(fixture, types: [.siteData], origins: []) == 0)

      let engine = fixture.engine
      let profile = self.profile
      let failing = Task {
        try await engine.removeData(.cookies, for: profile, since: nil, origins: [])
      }
      try await fixture.answer(WireEncoder().string(.JSON, #"{"message":"nope"}"#))
      await #expect(
        throws: BrowserError.devToolsFailed(
          method: "Network.clearBrowserCookies", message: "nope")
      ) {
        try await failing.value
      }

      fixture.session.state = .failed(.hostExited(status: 1, reason: "gone"))
      await #expect(throws: BrowserError.self) {
        try await fixture.engine.removeData(.cookies, for: profile, since: nil, origins: [])
      }
    }

    @Test func deletingProfilesHandlesEphemeralPersistentAndDamagedQueue() async throws {
      let fixture = try ChromiumTabFixture()
      try await fixture.engine.deleteProfileData(profile)
      #expect(fixture.webView.status == .closed)

      let sibling = fixture.root.appending(path: "keep-me")
      let manager = FileManager.default
      try manager.createDirectory(at: sibling, withIntermediateDirectories: true)
      for identifier in ["persistent", "../keep-me"] {
        try await fixture.engine.deleteProfileData(
          BrowserProfile(identifier: identifier, persistence: .persistent))
      }
      #expect(manager.fileExists(atPath: sibling.path))

      try Data("not json".utf8).write(to: fixture.session.pendingDeletionsURL)
      await #expect(throws: BrowserError.self) {
        try await fixture.engine.deleteProfileData(
          BrowserProfile(identifier: "any", persistence: .persistent))
      }
    }

    @Test func extensionsLoadAtStartupAndCommandsRequireDevTools() async throws {
      let browser = FileManager.default.temporaryDirectory.appending(
        path: "chromium-extensions-\(UUID().uuidString)", directoryHint: .isDirectory)
      let folder = browser.appending(path: "generic", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: browser) }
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

      await #expect(throws: BrowserError.self) {
        try await fixture.engine.runExtensionCommand(
          "probe", extensionID: String(repeating: "a", count: 32), in: fixture.tab)
      }
      #expect(Session.isExtensionID(String(repeating: "p", count: 32)))
      #expect(!Session.isExtensionID("not-an-extension"))
    }
  }
#endif
