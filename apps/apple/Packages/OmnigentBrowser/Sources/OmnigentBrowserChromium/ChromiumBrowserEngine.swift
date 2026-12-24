// Chromium engine. A separate product from `OmnigentBrowser` so builds that must not contain
// Chromium (the Mac App Store edition, iOS) never link it. Chromium itself runs out of process in
// `Omnigent Web Host.app`; this file adapts the OmnigentWebLayer client to `BrowserEngine`.
// Register it with `DefaultBrowserEngineProvider.withChromium()`.

#if os(macOS)
  public import Foundation
  public import OmnigentBrowser
  public import OmnigentWebLayer

  /// Starts Chromium for `DefaultBrowserEngineProvider`.
  public final class ChromiumEngineFactory: BrowserEngineFactory {
    /// Always `.chromium`.
    public let kind = BrowserEngineKind.chromium
    private let configuration: ChromiumConfiguration

    /// Creates a factory.
    /// - Parameter configuration: Chromium start-up settings.
    public init(configuration: ChromiumConfiguration = .standard()) {
      self.configuration = configuration
    }

    /// See `BrowserEngineFactory.availability()`.
    public func availability() -> BrowserEngineAvailability {
      ChromiumBrowserEngine.availability(configuration: configuration)
    }

    /// See `BrowserEngineFactory.start()`.
    public func start() throws(BrowserError) -> any BrowserEngine {
      try ChromiumBrowserEngine.start(configuration: configuration)
    }
  }

  extension DefaultBrowserEngineProvider {
    /// A provider offering Chromium and the system engine.
    /// - Parameter configuration: Chromium start-up settings.
    /// - Returns: The provider.
    public static func withChromium(configuration: ChromiumConfiguration = .standard())
      -> DefaultBrowserEngineProvider
    {
      DefaultBrowserEngineProvider(
        additionalEngines: [ChromiumEngineFactory(configuration: configuration)])
    }
  }

  /// Start-up settings for the Chromium engine.
  nonisolated public struct ChromiumConfiguration: Hashable, Sendable {
    /// The web host session settings.
    public var session: SessionConfiguration
    /// The browser folder whose extension store is read at start-up; nil loads none.
    public var extensionsDirectory: URL?

    /// Creates a configuration.
    public init(session: SessionConfiguration) {
      self.session = session
    }

    /// Defaults derived from `bundle`; see `SessionConfiguration.standard(bundle:)`.
    public static func standard(bundle: Bundle = .main) -> Self {
      Self(session: .standard(bundle: bundle))
    }

    /// The configuration with agents' DevTools pipe on. The host gets a pipe only the app
    /// holds; nothing listens until an agent's endpoint is asked for.
    public func withAgentDevTools() -> Self {
      var copy = self
      copy.session.agentDevTools = true
      return copy
    }

    /// The configuration that loads the extensions `BrowserExtensionStore` keeps in
    /// `directory`, read when the engine starts.
    /// - Parameter directory: The browser's folder (`BrowserEnvironment.directory`).
    /// - Returns: The configuration.
    public func withExtensions(from directory: URL) -> Self {
      var copy = self
      copy.extensionsDirectory = directory
      return copy
    }
  }

  /// Chromium in the out-of-process web host. One engine owns one host `Session`; the host boots
  /// asynchronously, so tabs show progress until it is ready, and a host crash or hang leaves
  /// the app running with a recoverable error.
  public final class ChromiumBrowserEngine: BrowserEngine {
    /// Always `.chromium`.
    public let kind = BrowserEngineKind.chromium
    /// The host session behind every tab.
    public let session: Session

    /// Mirrors web-layer downloads into the engine-neutral records the tabs handed out.
    private var downloads: [UInt32: BrowserDownload] = [:]

    private init(session: Session) {
      self.session = session
      session.downloads.onChange = { [weak self] download in self?.downloadChanged(download) }
    }

    /// The CEF version of the running host, once it is ready.
    public var hostVersion: String? { session.hostInfo?.cefVersion }

    /// Checks the app bundle without launching anything.
    public static func availability(configuration: ChromiumConfiguration)
      -> BrowserEngineAvailability
    {
      let host = configuration.session.hostAppURL
      let executable = host.appending(
        path: "Contents/MacOS/\(SessionConfiguration.hostAppName)", directoryHint: .notDirectory)
      guard FileManager.default.isExecutableFile(atPath: executable.path) else {
        return .unavailable(
          .engineNotBundled(
            .chromium, reason: "\(host.lastPathComponent) is not in the app bundle."))
      }
      // The host inherits the app's sandbox, and stock CEF's helper sandbox cannot nest in it.
      if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil,
        !configuration.session.disableSandbox
      {
        return .unavailable(
          .engineFailedToStart(
            .chromium,
            reason: "The app runs inside App Sandbox, which stock CEF builds do not support."))
      }
      return .available
    }

    /// Starts the host and returns immediately; tabs created now appear once it is ready.
    /// - Throws: `.engineNotBundled` or `.engineFailedToStart` when the host cannot be used.
    public static func start(configuration: ChromiumConfiguration) throws(BrowserError) -> Self {
      if case .unavailable(let error) = availability(configuration: configuration) {
        throw error
      }
      let session = Session(configuration: configuration.session)
      applyExtensionSettings(configuration, to: session)
      session.start()
      return Self(session: session)
    }

    /// An engine over a session the caller already started, so the app and its browser tabs
    /// share one web host.
    public static func attach(to session: Session) -> Self {
      session.start()
      return Self(session: session)
    }

    /// See `BrowserEngine.makeTab(profile:initialURL:)`.
    public func makeTab(profile: BrowserProfile, initialURL: URL?) -> any BrowserTab {
      let webProfile = session.profile(
        identifier: profile.identifier,
        persistence: profile.persistence == .persistent ? .persistent : .ephemeral)
      return ChromiumBrowserTab(
        profile: profile, webView: webProfile.makeWebView(initialURL: initialURL), engine: self)
    }

    func track(_ download: BrowserDownload, as webDownload: WebDownload) {
      downloads[webDownload.id] = download
      downloadChanged(webDownload)
    }

    private func downloadChanged(_ webDownload: WebDownload) {
      guard let download = downloads[webDownload.id] else { return }
      download.receivedBytes = webDownload.receivedBytes
      download.totalBytes = webDownload.totalBytes
      switch webDownload.state {
      case .inProgress: download.state = .inProgress
      case .paused: download.state = .paused
      case .complete: download.state = .complete
      case .cancelled: download.state = .cancelled
      case .interrupted: download.state = .failed("Chromium interrupted the download.")
      }
      if webDownload.state.isFinal {
        downloads[webDownload.id] = nil
      }
    }
  }

  extension ChromiumBrowserEngine: BrowserAgentDevToolsGate {
    /// How long a host that is still starting may take before the endpoint fails.
    private static let readyWait = Duration.seconds(30)

    /// See `BrowserAgentDevToolsGate.agentDevToolsEndpoint(scope:)`.
    public func agentDevToolsEndpoint(scope: String) async throws(BrowserError)
      -> BrowserAgentDevToolsEndpoint
    {
      do throws(WebLayerError) {
        try await session.waitUntilReady(timeout: Self.readyWait)
        let endpoint = try await session.agentDevToolsEndpoint(scope: scope)
        return BrowserAgentDevToolsEndpoint(port: endpoint.port, path: endpoint.path)
      } catch {
        throw ChromiumBrowserTab.convert(error)
      }
    }

    /// See `BrowserAgentDevToolsGate.setAgentDevToolsScope(_:targets:)`.
    public func setAgentDevToolsScope(_ scope: String, targets: Set<String>) {
      session.setAgentDevToolsScope(scope, targets: targets)
    }

    /// See `BrowserAgentDevToolsGate.addAgentDevToolsTarget(_:scope:)`.
    public func addAgentDevToolsTarget(_ target: String, scope: String) {
      session.addAgentDevToolsTarget(target, scope: scope)
    }

    /// See `BrowserAgentDevToolsGate.closeAgentDevToolsEndpoint()`.
    public func closeAgentDevToolsEndpoint() {
      session.closeAgentDevToolsEndpoint()
    }
  }

  /// Clearing and deleting profile data on Chromium. Cookies, cache and site storage are cleared
  /// over DevTools in a view of the profile (a hidden one if none is open); a deleted profile's
  /// request context is closed and its directory removed.
  extension ChromiumBrowserEngine {
    /// See `BrowserEngine.removeData(_:for:since:origins:)`. Chromium's DevTools clear cookies
    /// and cache for all time; `since` is not applied to them.
    public func removeData(
      _ types: BrowserDataTypes, for profile: BrowserProfile, since: Date?, origins: [URL]
    ) async throws(BrowserError) {
      let engineTypes = types.intersection(.engineData)
      guard !engineTypes.isEmpty else { return }
      let webProfile = session.profile(
        identifier: profile.identifier,
        persistence: profile.persistence == .persistent ? .persistent : .ephemeral)
      let existing = webProfile.views.first { $0.status == .live }
      let view = existing ?? webProfile.makeWebView(initialURL: URL(string: "about:blank"))
      defer { if existing == nil { view.close() } }
      do throws(WebLayerError) {
        try await waitUntilLive(view)
        try await clear(engineTypes, origins: origins, in: view)
      } catch {
        throw ChromiumBrowserTab.convert(error)
      }
    }

    private func waitUntilLive(_ view: WebView) async throws(WebLayerError) {
      try await session.waitUntilReady()
      let deadline = ContinuousClock.now + .seconds(20)
      while view.status != .live {
        if case .unavailable(let error) = view.status { throw error }
        guard ContinuousClock.now < deadline else { throw .notReady }
        do {
          try await Task.sleep(for: .milliseconds(50))
        } catch {
          throw .notReady
        }
      }
    }

    private func clear(_ types: BrowserDataTypes, origins: [URL], in view: WebView)
      async throws(WebLayerError)
    {
      if types.contains(.cookies) {
        _ = try await view.callDevToolsMethod("Network.clearBrowserCookies")
      }
      if types.contains(.cache) {
        _ = try await view.callDevToolsMethod("Network.clearBrowserCache")
      }
      guard types.contains(.siteData) else { return }
      for origin in Set(origins.compactMap(Self.origin)) {
        let params = try Self.json([
          "origin": origin,
          "storageTypes":
            "local_storage,indexeddb,websql,service_workers,cache_storage,file_systems,shader_cache",
        ])
        _ = try await view.callDevToolsMethod("Storage.clearDataForOrigin", paramsJSON: params)
      }
    }

    /// See `BrowserEngine.deleteProfileData(_:)`.
    public func deleteProfileData(_ profile: BrowserProfile) async throws(BrowserError) {
      switch profile.persistence {
      case .ephemeral:
        session.existingProfile(identifier: profile.identifier, persistence: .ephemeral)?.close()
      case .persistent:
        try await deletePersistentStorage(profile.identifier)
      }
    }

    /// The host lets go of the context shortly after it is closed; until then Chromium may still
    /// write into the directory. Whatever is left goes before the next host starts.
    func deletePersistentStorage(_ identifier: String, retryDelay: Duration = .milliseconds(200))
      async throws(BrowserError)
    {
      do {
        for attempt in 0..<5 {
          if try session.deletePersistentStorage(identifier: identifier) { return }
          try await Task.sleep(for: retryDelay * (attempt + 1))
        }
      } catch {
        throw .storageFailed(error.localizedDescription)
      }
    }

    private static func origin(_ url: URL) -> String? {
      guard let scheme = url.scheme, scheme == "http" || scheme == "https",
        let host = url.host(percentEncoded: false)
      else {
        return nil
      }
      return "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")"
    }

    static func json(_ object: some Encodable) throws(WebLayerError) -> String {
      let data: Data
      do {
        data = try JSONEncoder().encode(object)
      } catch {
        throw .invalidArgument(error.localizedDescription)
      }
      return try utf8Text(data)
    }

    static func utf8Text(_ data: Data) throws(WebLayerError) -> String {
      guard let text = String(bytes: data, encoding: .utf8) else {
        throw .invalidArgument("DevTools parameters are not UTF-8.")
      }
      return text
    }
  }

  extension ChromiumBrowserEngine: BrowserExtensionEngine {
    /// Applies the store's choices to a session about to start.
    static func applyExtensionSettings(_ configuration: ChromiumConfiguration, to session: Session)
    {
      guard let directory = configuration.extensionsDirectory else { return }
      let settings = BrowserExtensionStore.launchSettings(directory: directory)
      session.extensionDirectories = settings.folders
      session.agentsMayUseExtensions = settings.agentsMayUse
    }

    /// See `BrowserExtensionEngine.loadedExtensionFolders`.
    public var loadedExtensionFolders: [URL] { session.extensionDirectories }

    /// See `BrowserExtensionEngine.restart(loadingExtensions:)`.
    public func restart(loadingExtensions folders: [URL]) {
      session.extensionDirectories = folders
      session.restart()
    }

    /// See `BrowserExtensionEngine.setAgentsMayUseExtensions(_:)`.
    public func setAgentsMayUseExtensions(_ allowed: Bool) {
      session.agentsMayUseExtensions = allowed
    }

    /// See `BrowserExtensionEngine.runExtensionCommand(_:extensionID:in:)`.
    public func runExtensionCommand(
      _ command: String, extensionID: String, in tab: any BrowserTab
    ) async throws(BrowserError) {
      guard let chromiumTab = tab as? ChromiumBrowserTab else {
        throw .featureUnsupported(feature: "extension commands", engine: tab.engineKind)
      }
      do throws(WebLayerError) {
        try await session.dispatchExtensionCommand(
          command, extensionID: extensionID, in: chromiumTab.webView)
      } catch {
        throw ChromiumBrowserTab.convert(error)
      }
    }
  }
#endif
