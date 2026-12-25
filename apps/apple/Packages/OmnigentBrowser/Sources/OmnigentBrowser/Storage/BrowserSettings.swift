public import Foundation
public import Observation
internal import os

/// Versioned JSON file store supporting atomic immediate or debounced writes.
public final class BrowserPersistentFile<Value: Codable> {
  /// Where the file lives.
  public let url: URL
  /// The version written, and the newest one read.
  public let version: Int
  /// The most recent failure of a debounced write, also passed to `onError`.
  public private(set) var lastError: BrowserError?
  /// Called when a debounced write fails.
  public var onError: ((BrowserError) -> Void)?
  private let debounce: Duration
  private var pending: Value?
  private var timer: Task<Void, Never>?
  private struct Envelope: Codable {
    let version: Int
    let value: Value
  }
  private struct VersionOnly: Decodable { let version: Int }
  /// Creates the file handle; nothing is read or written yet.
  public init(url: URL, version: Int, debounce: Duration = .milliseconds(750)) {
    (self.url, self.version, self.debounce) = (url, version, debounce)
  }
  static func open(url: URL?, version: Int, debounce: Duration = .milliseconds(750))
    -> (file: BrowserPersistentFile<Value>?, value: Value?, error: BrowserError?)
  {
    guard let url else { return (nil, nil, nil) }
    let handle = BrowserPersistentFile(url: url, version: version, debounce: debounce)
    let (value, error) = handle.loadMovingAsideIfDamaged()
    return (handle, value, error)
  }
  /// Reads the value, or nil when the file does not exist.
  public func load() throws(BrowserError) -> Value? {
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let data: Data
    do { data = try Data(contentsOf: url) } catch {
      throw .storageFailed("Could not read \(url.lastPathComponent): \(error.localizedDescription)")
    }
    let decoder = JSONDecoder()
    do {
      let found = try decoder.decode(VersionOnly.self, from: data).version
      guard found <= version else { throw BrowserError.restoreStateUnsupported(version: found) }
      return try decoder.decode(Envelope.self, from: data).value
    } catch let error as BrowserError { throw error } catch {
      throw .storageFailed("\(url.lastPathComponent) is damaged: \(error.localizedDescription)")
    }
  }
  /// Reads the stored value, quarantining corrupt files and returning any error.
  public func loadMovingAsideIfDamaged() -> (value: Value?, error: BrowserError?) {
    do { return (try load(), nil) } catch {
      let aside = url.deletingLastPathComponent().appending(
        path: "\(url.lastPathComponent).damaged-\(Int(Date().timeIntervalSince1970))")
      do { try FileManager.default.moveItem(at: url, to: aside) } catch let moveError {
        Logger.storage.error(
          "Could not move \(self.url.path, privacy: .public) aside: \(moveError.localizedDescription, privacy: .public)"
        )
      }
      Logger.storage.error(
        "\(self.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return (nil, error)
    }
  }
  /// Writes the latest value now. A failed write stays pending for the next flush.
  public func write(_ value: Value) throws(BrowserError) {
    timer?.cancel()
    (timer, pending) = (nil, nil)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(Envelope(version: version, value: value)).write(to: url, options: .atomic)
      lastError = nil
    } catch {
      pending = value
      throw .storageFailed(
        "Could not write \(url.lastPathComponent): \(error.localizedDescription)")
    }
  }
  /// Writes `value` after the debounce interval; later calls replace it.
  public func schedule(_ value: Value) {
    pending = value
    guard timer == nil else { return }
    timer = Task { [weak self, debounce] in
      do { try await Task.sleep(for: debounce) } catch { return }
      self?.timer = nil
      self?.flushReportingErrors()
    }
  }
  /// Writes a pending value now.
  public func flush() throws(BrowserError) { if let pending { try write(pending) } }
  /// Whether a value is waiting to be saved.
  public var hasPendingWrite: Bool { pending != nil }
  private func flushReportingErrors() {
    do { try flush() } catch {
      lastError = error
      Logger.storage.error(
        "Saving \(self.url.lastPathComponent, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
      )
      onError?(error)
    }
  }
}

extension Logger {
  static let storage = Logger(subsystem: "ai.omnigent.browser", category: "storage")
}

/// A search engine the omnibox sends queries to. `template` holds `%s` where the query goes.
nonisolated public struct BrowserSearchEngine: Codable, Hashable, Identifiable, Sendable {
  /// Stable identity ("google", "custom", ...).
  public let id: String
  /// Display name.
  public let name: String
  /// The search URL with `%s` for the query.
  public let template: String
  /// Creates an engine.
  public init(id: String, name: String, template: String) {
    (self.id, self.name, self.template) = (id, name, template)
  }
  /// Google.
  public static let google = Self(
    id: "google", name: "Google", template: "https://www.google.com/search?q=%s")
  /// DuckDuckGo.
  public static let duckDuckGo = Self(
    id: "duckduckgo", name: "DuckDuckGo", template: "https://duckduckgo.com/?q=%s")
  /// Bing.
  public static let bing = Self(
    id: "bing", name: "Bing", template: "https://www.bing.com/search?q=%s")
  /// Brave Search.
  public static let brave = Self(
    id: "brave", name: "Brave Search", template: "https://search.brave.com/search?q=%s")
  /// Kagi.
  public static let kagi = Self(id: "kagi", name: "Kagi", template: "https://kagi.com/search?q=%s")
  /// Ecosia.
  public static let ecosia = Self(
    id: "ecosia", name: "Ecosia", template: "https://www.ecosia.org/search?q=%s")
  /// The built-in engines, in picker order.
  public static let builtIn = [google, duckDuckGo, bing, brave, kagi, ecosia]
  /// Whether `template` is a usable search URL: http(s) with exactly one `%s`.
  public static func isValidTemplate(_ template: String) -> Bool {
    guard template.components(separatedBy: "%s").count == 2,
      let url = URL(string: template.replacingOccurrences(of: "%s", with: "q")),
      let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
    else { return false }
    return url.host() != nil
  }
  /// The results URL for `query`.
  public func url(for query: String) -> URL? {
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&+=?#/")
    let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
  }
}

/// Browser settings shared by every profile, persisted in `UserDefaults`.
@Observable
public final class BrowserSettings {
  static let searchEngineKey = "ai.omnigent.browser.searchEngine"
  static let customTemplateKey = "ai.omnigent.browser.searchEngine.customTemplate"
  static let bookmarksBarKey = "ai.omnigent.browser.showsBookmarksBar"
  static let newTabURLKey = "ai.omnigent.browser.newTabURL"
  private static let advancedAgentToolsKey = "ai.omnigent.browser.advancedAgentTools"
  /// Public so start-up code can read it before the settings exist.
  public static let agentDevToolsKey = "ai.omnigent.browser.agentDevTools"
  @ObservationIgnored private let defaults: UserDefaults
  /// The chosen engine's ID: one of `BrowserSearchEngine.builtIn`, or "custom".
  public var searchEngineID: String {
    didSet { defaults.set(searchEngineID, forKey: Self.searchEngineKey) }
  }
  /// The custom engine's template, used when `searchEngineID` is "custom".
  public var customSearchTemplate: String {
    didSet { defaults.set(customSearchTemplate, forKey: Self.customTemplateKey) }
  }
  /// Whether the bookmarks bar shows under the toolbar.
  public var showsBookmarksBar: Bool {
    didSet { defaults.set(showsBookmarksBar, forKey: Self.bookmarksBarKey) }
  }
  /// What new tabs open; nil shows an empty page with the omnibox focused.
  public var newTabURL: URL? {
    didSet { defaults.set(newTabURL?.absoluteString, forKey: Self.newTabURLKey) }
  }
  /// Whether the legacy relay may perform advanced page actions.
  public var advancedAgentTools: Bool {
    didSet { defaults.set(advancedAgentTools, forKey: Self.advancedAgentToolsKey) }
  }
  /// Whether the app offers its authenticated DevTools browser to its owner.
  public var agentDevTools: Bool {
    didSet { defaults.set(agentDevTools, forKey: Self.agentDevToolsKey) }
  }
  /// Reads settings from `defaults`.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    searchEngineID = defaults.string(forKey: Self.searchEngineKey) ?? BrowserSearchEngine.google.id
    customSearchTemplate = defaults.string(forKey: Self.customTemplateKey) ?? ""
    showsBookmarksBar = defaults.object(forKey: Self.bookmarksBarKey) as? Bool ?? true
    newTabURL = defaults.string(forKey: Self.newTabURLKey).flatMap(URL.init(string:))
    advancedAgentTools = defaults.object(forKey: Self.advancedAgentToolsKey) as? Bool ?? true
    agentDevTools = Self.agentDevToolsEnabled(defaults)
  }
  /// The ``agentDevTools`` setting, for start-up code that runs before the settings exist.
  public static func agentDevToolsEnabled(_ defaults: UserDefaults) -> Bool {
    defaults.object(forKey: agentDevToolsKey) as? Bool ?? true
  }
  /// The engine queries go to. An invalid custom template falls back to Google.
  public var searchEngine: BrowserSearchEngine {
    if searchEngineID == "custom", BrowserSearchEngine.isValidTemplate(customSearchTemplate) {
      return BrowserSearchEngine(id: "custom", name: "Custom", template: customSearchTemplate)
    }
    return BrowserSearchEngine.builtIn.first { $0.id == searchEngineID } ?? .google
  }
}

/// Per-site zoom for one profile, keyed by host, like Chrome. Persisted to `zoom.json`.
@Observable
public final class BrowserZoomStore {
  /// The zoom steps Chrome offers.
  public static let levels: [Double] = [
    0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5,
  ]
  /// Zoom by host; hosts at 100% are absent.
  public private(set) var factors: [String: Double]
  /// The most recent load or save failure.
  public private(set) var lastError: BrowserError?
  @ObservationIgnored private let file: BrowserPersistentFile<[String: Double]>?
  /// Loads from `fileURL`, or keeps zoom in memory when nil.
  public init(fileURL: URL?) {
    let opened = BrowserPersistentFile<[String: Double]>.open(url: fileURL, version: 1)
    (file, factors, lastError) = (opened.file, opened.value ?? [:], opened.error)
    file?.onError = { [weak self] in self?.lastError = $0 }
  }
  /// The zoom for `url`'s host, 1 when none is stored.
  public func factor(for url: URL?) -> Double {
    url?.host(percentEncoded: false).flatMap { factors[$0.lowercased()] } ?? 1
  }
  /// Remembers `factor` for `url`'s host.
  public func setFactor(_ factor: Double, for url: URL?) {
    guard let host = url?.host(percentEncoded: false)?.lowercased() else { return }
    factors[host] = abs(factor - 1) < 0.001 ? nil : factor
    file?.schedule(factors)
  }
  /// Forgets every site's zoom.
  public func removeAll() {
    factors = [:]
    file?.schedule(factors)
  }
  /// Writes pending changes.
  public func flush() throws(BrowserError) { try file?.flush() }
  /// The next step above (or below) `factor`.
  public static func step(from factor: Double, upward: Bool) -> Double {
    upward
      ? (levels.first { $0 > factor + 0.001 } ?? levels[levels.count - 1])
      : (levels.last { $0 < factor - 0.001 } ?? levels[0])
  }
}
