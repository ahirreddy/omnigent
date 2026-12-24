public import Foundation
public import Observation

/// One back/forward entry.
nonisolated public struct BrowserNavigationEntry: Codable, Hashable, Sendable {
  /// The entry's URL.
  public var url: URL
  /// The entry's title, empty when unknown.
  public var title: String

  /// Creates an entry.
  public init(url: URL, title: String) {
    self.url = url
    self.title = title
  }
}

/// A tab's back/forward list, engine-neutral.
nonisolated public struct BrowserNavigationHistory: Codable, Hashable, Sendable {
  /// Entries, oldest first.
  public var entries: [BrowserNavigationEntry]
  /// The current entry's index.
  public var currentIndex: Int

  /// No entries.
  public static let empty = Self(entries: [], currentIndex: 0)
  /// Entries kept per tab when saving, around the current one (Chrome keeps 50).
  public static let maximumSavedEntries = 50

  /// Creates a list; `currentIndex` is clamped to the entries.
  public init(entries: [BrowserNavigationEntry], currentIndex: Int) {
    self.entries = entries
    self.currentIndex = entries.isEmpty ? 0 : min(max(0, currentIndex), entries.count - 1)
  }

  /// The current entry.
  public var current: BrowserNavigationEntry? {
    entries.indices.contains(currentIndex) ? entries[currentIndex] : nil
  }

  /// The list as it should be saved: restore placeholders mapped back to their pages, blank
  /// entries dropped, and at most `maximumSavedEntries` entries around the current one.
  public func normalizedForSaving() -> Self {
    var kept: [BrowserNavigationEntry] = []
    var current = 0
    for (index, entry) in entries.enumerated() {
      let resolved = BrowserRestorePlaceholder.entry(from: entry.url) ?? entry
      guard BrowserRestorePlaceholder.isRestorable(resolved.url) else { continue }
      if index <= currentIndex { current = kept.count }
      kept.append(resolved)
    }
    guard kept.count > Self.maximumSavedEntries else {
      return Self(entries: kept, currentIndex: current)
    }
    let start = max(
      0, min(current - Self.maximumSavedEntries / 2, kept.count - Self.maximumSavedEntries))
    let window = Array(kept[start..<(start + Self.maximumSavedEntries)])
    return Self(entries: window, currentIndex: current - start)
  }
}

/// Rebuilds a back/forward list in an engine that cannot restore one natively (Chromium through
/// CEF, or WebKit without `interactionState`).
///
/// The tab loads `startURL` (an `about:blank` page), then `rebuildScript` adds one same-document
/// entry per saved page with `history.pushState`, each an `about:blank#omnigent-restore&u=…&t=…`
/// placeholder, moves to the current one and replaces it with the real page. When the user later
/// goes back or forward onto a placeholder, the engine loads `about:blank` with that fragment and
/// `replaceScript` swaps in the real page, so each entry loads only when it is visited. The
/// scripts run with a user gesture (Chromium's `Runtime.evaluate` sets one, WebKit's evaluation
/// is user-initiated), so Chromium's history-manipulation intervention does not skip the entries.
nonisolated public enum BrowserRestorePlaceholder {
  static let marker = "omnigent-restore"

  /// The page a rebuild starts from.
  public static let startURL = makeStartURL()

  /// The literal always parses; the fallback is unreachable.
  private static func makeStartURL() -> URL {
    URL(string: "about:blank#\(marker)") ?? URL(fileURLWithPath: "/")
  }

  /// Whether `url` is a placeholder or the start page.
  public static func isPlaceholder(_ url: URL?) -> Bool {
    guard let url, url.scheme == "about" else { return false }
    return url.fragment(percentEncoded: true)?.hasPrefix(marker) == true
  }

  /// The saved entry a placeholder stands for, or nil when `url` is not one.
  public static func entry(from url: URL) -> BrowserNavigationEntry? {
    guard isPlaceholder(url), let fragment = url.fragment(percentEncoded: true) else { return nil }
    var values: [String: String] = [:]
    for pair in fragment.dropFirst(marker.count).split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2, let value = String(parts[1]).removingPercentEncoding else { continue }
      values[String(parts[0])] = value
    }
    guard let raw = values["u"], let target = URL(string: raw) else { return nil }
    return BrowserNavigationEntry(url: target, title: values["t"] ?? "")
  }

  /// Whether a saved entry is worth restoring (not blank pages or placeholders).
  public static func isRestorable(_ url: URL) -> Bool {
    !isPlaceholder(url) && url.absoluteString != "about:blank"
  }

  private static let unreserved = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

  /// The fragment (`#omnigent-restore&u=…&t=…`) for one entry, relative to `about:blank`.
  static func fragment(for entry: BrowserNavigationEntry) -> String {
    "#\(marker)&u=\(escape(entry.url.absoluteString))&t=\(escape(entry.title))"
  }

  /// Percent-encodes everything but unreserved characters, so values survive both
  /// `URLSearchParams` (which reads `+` as a space) and `removingPercentEncoding`.
  static func escape(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }

  /// Script that rebuilds `history` on the start page. Returns true.
  public static func rebuildScript(for history: BrowserNavigationHistory) throws(BrowserError)
    -> String
  {
    let json = try AgentBrowserScripts.jsonText(
      history.entries.map(fragment(for:)), of: "the history to restore")
    return """
      (() => {
        const entries = \(json);
        if (entries.length === 0) return false;
        const target = \(history.currentIndex);
        const finish = () => {
          const params = new URLSearchParams(location.hash.slice(\(marker.count + 2)));
          location.replace(params.get('u'));
        };
        history.replaceState(null, '', entries[0]);
        for (let i = 1; i < entries.length; i++) history.pushState(null, '', entries[i]);
        const delta = target - (entries.length - 1);
        if (delta === 0) { finish(); } else {
          addEventListener('popstate', finish, { once: true });
          history.go(delta);
        }
        return true;
      })()
      """
  }

  /// Script that replaces the placeholder the tab is on with its page. Returns whether it did.
  public static let replaceScript = """
    (() => {
      if (location.protocol !== 'about:' || !location.hash.startsWith('#\(marker)&')) return false;
      const target = new URLSearchParams(location.hash.slice(\(marker.count + 2))).get('u');
      if (!target) return false;
      location.replace(target);
      return true;
    })()
    """
}

/// Everything needed to bring a browser tab back after a relaunch, a crash or "reopen closed
/// tab". Codable, so the tab system stores it with its other tab kinds.
nonisolated public struct BrowserTabRestoreState: Codable, Hashable, Sendable, Identifiable {
  /// The version this build writes. Newer versions fail to decode with
  /// `BrowserError.restoreStateUnsupported`.
  public static let currentVersion = 1

  /// Format version.
  public var version: Int
  /// The tab's stable ID.
  public var id: UUID
  /// The tab's profile.
  public var profileID: UUID
  /// The current page.
  public var url: URL?
  /// The current page's title.
  public var title: String
  /// The page icon, as a 32-pixel PNG.
  public var faviconPNG: Data?
  /// The back/forward list.
  public var history: BrowserNavigationHistory
  /// WebKit's `interactionState` (history plus scroll positions); used when restoring into
  /// WebKit.
  public var webKitInteractionState: Data?
  /// Whether the tab is pinned (owned by the tab strip).
  public var isPinned: Bool
  /// Whether the tab is muted.
  public var isMuted: Bool
  /// The engine the tab keeps whatever the preference (an agent's tab stays on Chromium);
  /// `nil` follows the preference.
  public var engine: BrowserEngineKind?

  /// Creates a state.
  public init(
    id: UUID = UUID(), profileID: UUID, url: URL?, title: String = "", faviconPNG: Data? = nil,
    history: BrowserNavigationHistory = .empty, webKitInteractionState: Data? = nil,
    isPinned: Bool = false, isMuted: Bool = false, engine: BrowserEngineKind? = nil
  ) {
    version = Self.currentVersion
    self.id = id
    self.profileID = profileID
    self.url = url
    self.title = title
    self.faviconPNG = faviconPNG
    self.history = history
    self.webKitInteractionState = webKitInteractionState
    self.isPinned = isPinned
    self.isMuted = isMuted
    self.engine = engine
  }

  enum CodingKeys: String, CodingKey {
    case version, id, profileID, url, title, faviconPNG, history, webKitInteractionState,
      isPinned, isMuted, engine
  }

  /// Decodes a state, rejecting versions newer than this build understands.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    version = try container.decode(Int.self, forKey: .version)
    guard version <= Self.currentVersion else {
      throw BrowserError.restoreStateUnsupported(version: version)
    }
    id = try container.decode(UUID.self, forKey: .id)
    profileID = try container.decode(UUID.self, forKey: .profileID)
    url = try container.decodeIfPresent(URL.self, forKey: .url)
    title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
    faviconPNG = try container.decodeIfPresent(Data.self, forKey: .faviconPNG)
    history =
      try container.decodeIfPresent(BrowserNavigationHistory.self, forKey: .history) ?? .empty
    webKitInteractionState = try container.decodeIfPresent(
      Data.self, forKey: .webKitInteractionState)
    isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
    engine = try container.decodeIfPresent(BrowserEngineKind.self, forKey: .engine)
  }

  /// The history to rebuild: the saved list, or just the current page.
  var effectiveHistory: BrowserNavigationHistory {
    let saved = history.normalizedForSaving()
    if !saved.entries.isEmpty { return saved }
    guard let url, BrowserRestorePlaceholder.isRestorable(url) else { return .empty }
    return BrowserNavigationHistory(
      entries: [BrowserNavigationEntry(url: url, title: title)], currentIndex: 0)
  }
}

/// A window's browser tabs, for apps (and the proof app) that persist browser tabs on their own.
nonisolated public struct BrowserSessionSnapshot: Codable, Hashable, Sendable {
  /// The tabs, in strip order.
  public var tabs: [BrowserTabRestoreState]
  /// The selected tab.
  public var selectedTabID: UUID?

  /// Creates a snapshot.
  public init(tabs: [BrowserTabRestoreState], selectedTabID: UUID?) {
    self.tabs = tabs
    self.selectedTabID = selectedTabID
  }
}

/// Recently closed browser tabs, newest last, for "Reopen Closed Tab". Persisted (debounced)
/// so the list survives relaunch.
@Observable
public final class BrowserRecentlyClosedStore {
  /// Tabs kept.
  public static let capacity = 25

  /// Closed tabs, oldest first.
  public private(set) var states: [BrowserTabRestoreState]
  /// The most recent load or save failure.
  public private(set) var lastError: BrowserError?
  @ObservationIgnored private let file: BrowserPersistentFile<[BrowserTabRestoreState]>?

  /// Loads from `fileURL`, or keeps the list in memory when nil.
  public init(fileURL: URL?) {
    file = fileURL.map {
      BrowserPersistentFile(url: $0, version: BrowserTabRestoreState.currentVersion)
    }
    let (loaded, error) = file?.loadMovingAsideIfDamaged() ?? (nil, nil)
    states = loaded ?? []
    lastError = error
    file?.onError = { [weak self] error in self?.lastError = error }
  }

  /// Remembers a closed tab.
  public func push(_ state: BrowserTabRestoreState) {
    states.removeAll { $0.id == state.id }
    states.append(state)
    if states.count > Self.capacity { states.removeFirst(states.count - Self.capacity) }
    file?.schedule(states)
  }

  /// Takes the most recently closed tab.
  public func popLast() -> BrowserTabRestoreState? {
    guard let state = states.popLast() else { return nil }
    file?.schedule(states)
    return state
  }

  /// Drops closed tabs of a profile (when it is deleted).
  public func removeAll(profileID: UUID) {
    states.removeAll { $0.profileID == profileID }
    file?.schedule(states)
  }

  /// Writes pending changes.
  public func flush() throws(BrowserError) {
    try file?.flush()
  }
}
