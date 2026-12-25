import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Destination navigated to when picking a Settings search result.
nonisolated public enum SettingsSearchTarget: Hashable, Sendable {
  case category(String)
  case serverPane(ServerSettingsPane)
  case shortcut
}

/// One searchable Settings row, pane, or keyboard shortcut.
nonisolated public struct SettingsSearchEntry: Hashable, Sendable, Identifiable {
  /// Stable identity.
  public let id: String
  /// Visible row title.
  public let title: String
  /// Breadcrumb location shown on the second line.
  public let location: String
  /// Additional search keywords.
  public let keywords: [String]
  /// Formatted shortcut chord when representing a keyboard shortcut.
  public let keys: String?
  /// Destination navigated to when chosen.
  public let target: SettingsSearchTarget
  /// Optional row accessibility identifier scrolled to and highlighted.
  public let anchor: String?
  /// Creates a Settings search entry.
  public init(
    id: String, title: String, location: String, keywords: [String] = [], keys: String? = nil,
    target: SettingsSearchTarget, anchor: String? = nil
  ) {
    (self.id, self.title, self.location, self.keywords) = (id, title, location, keywords)
    (self.keys, self.target, self.anchor) = (keys, target, anchor)
  }
}

/// Scope of visible categories and server panes available to Settings search.
nonisolated public struct SettingsSearchScope: Hashable, Sendable {
  /// Visible categories in display order.
  public var categories: [String]
  /// Visible server settings panes.
  public var serverPanes: [ServerSettingsPane]
  /// Title of the parent Servers category on macOS, if any.
  public var serversCategory: String?
  /// Whether macOS-only rows are included.
  public var isMac: Bool
  /// Creates a Settings search scope.
  public init(
    categories: [String], serverPanes: [ServerSettingsPane], serversCategory: String? = nil,
    isMac: Bool
  ) {
    (self.categories, self.serverPanes, self.serversCategory, self.isMac) = (
      categories, serverPanes, serversCategory, isMac
    )
  }
}

/// Catalog and ranking logic for Settings search results.
public enum SettingsSearchIndex {
  private static let catalog = """
    #General|Composer
    Send with Command-Return|submit-with-command-return|return,enter,newline,submit
    Always steer|always-steer|queue,follow-up
    General|Projects|Kanban board views|project-kanban-board|board,project
    General|Sessions|Automatically name new sessions|background-session-titles|title,rename
    #General|Links and Sub-agents
    Open links in the in-app browser|open-links-in-app|browser,url
    Open sub-agents in a new window|open-subagents-in-panel|subagent,window
    *General|Browser|Browser engine|browserEngine|chromium,webkit
    *General|Browsing|Search engine|browser.searchEngine|google
    *Notifications|Notifications|Play sound|notifications.play-sound|sound,alert
    *Local Server|Menu Bar|Show Omnigent in the menu bar|local-server.menu-bar|status item
    #Appearance|Theme
    Mode|appearance|dark,light,system
    Terminal theme|terminal-theme|dark,light
    Theme palette|theme|color,colour
    Use system accent|system-accent|color,accent
    #Appearance|Transcript
    Transcript style|transcript-style|chat,cli
    Output rendering|output-rendering|markdown
    Content width|content-width|wide,narrow
    #Appearance|Chat defaults
    Hide unconfigured harnesses|hide-unconfigured-harnesses|picker,agents
    Default transcript view|default-transcript-view|terminal,chat
    #Appearance|Session list
    Harness icons|harness-icon|sidebar,icon
    *Show Pin and Archive buttons on session rows|session-row-quick-actions|sidebar,pin,archive
    Appearance|Tabs|Use tiling manager|tab-tiling|split,panes,side by side,layout
    #Appearance|Workspace
    Workspace panel|workspace-panel|right panel,inspector
    *Widen the window when opening the workspace panel|widen-workspace-window|\
    right panel,inspector,resize
    Default tab|workspace-tab|right panel,files
    #Appearance|Code typography
    Code font size|code-font-size|monospace,text size
    Code font family|code-font-family|monospace,typeface
    Heavier code font|code-font-weight|bold,weight
    #Appearance|Settings data
    Export settings|data.export|backup,file
    Import settings|data.import|restore,file
    Reset to defaults|data.reset|restore
    Terminal|Appearance|Terminal preset|terminal-preset|palette,colors,iTerm2,Nord,Ghostty
    #Terminal|Font
    Terminal font size|terminal-font-size|text,points,zoom
    Terminal font family|terminal-font-family|monospace,typeface
    Terminal|Behavior|Copying from terminals|terminal-clipboard|clipboard,copy
    """

  private static let paneRows: [(ServerSettingsPane, Substring)] = [
    (.sessions, "Session title instructions|session-title-instructions|title"),
    (.advisor, "Omni Advisor|advisor-switch|proactive,suggestions"),
    (.archived, "Mark as expired after|archived.retention|retention,delete"),
    (.importSessions, "Import|import.mode|claude,codex,history"),
  ]

  /// Builds searchable entries for all categories, server panes, rows, and shortcuts in `scope`.
  public static func entries(_ scope: SettingsSearchScope) -> [SettingsSearchEntry] {
    let categories = Set(scope.categories)
    var entries = scope.categories.map {
      SettingsSearchEntry(
        id: "category:\($0)", title: $0, location: "Settings", target: .category($0))
    }
    func make(
      _ parts: ArraySlice<Substring>, location: String, target: SettingsSearchTarget
    ) -> SettingsSearchEntry {
      let anchor = "settings." + parts[parts.startIndex + 1]
      return SettingsSearchEntry(
        id: anchor, title: String(parts[parts.startIndex]), location: location,
        keywords: parts[parts.startIndex + 2].split(separator: ",").map(String.init),
        target: target, anchor: anchor)
    }
    var (cat, sec) = ("", "")
    for line in catalog.split(separator: "\n") {
      if line.hasPrefix("#") {
        let parts = line.dropFirst().split(separator: "|")
        (cat, sec) = (String(parts[0]), String(parts[1]))
        continue
      }
      let macOnly = line.hasPrefix("*")
      guard scope.isMac || !macOnly else { continue }
      let parts = (macOnly ? line.dropFirst() : line).split(separator: "|")
      let (rowCat, rowSec, offset) =
        parts.count == 5 ? (String(parts[0]), String(parts[1]), 2) : (cat, sec, 0)
      if categories.contains(rowCat), parts.count == offset + 3 {
        entries.append(
          make(parts[offset...], location: "\(rowCat) › \(rowSec)", target: .category(rowCat)))
      }
    }
    let paneParent = scope.serversCategory.map { "\($0) › " } ?? ""
    for pane in scope.serverPanes {
      entries.append(
        SettingsSearchEntry(
          id: "pane:\(pane.rawValue)", title: pane.title,
          location: scope.serversCategory ?? "Server", target: .serverPane(pane)))
      for (_, spec) in paneRows where spec == paneRows.first(where: { $0.0 == pane })?.1 {
        entries.append(
          make(
            spec.split(separator: "|")[...], location: "\(paneParent)\(pane.title)",
            target: .serverPane(pane)))
      }
    }
    for group in ShortcutGuide.groups(
      submitWithCommandReturn: ComposerPreferences.commandReturnSends, isMac: scope.isMac)
    {
      entries += group.rows.map {
        SettingsSearchEntry(
          id: "shortcut:\(group.title):\($0.title)", title: $0.title,
          location: "Keyboard Shortcuts › \(group.title)", keywords: ["shortcut", "keys"],
          keys: $0.keys, target: .shortcut)
      }
    }
    return entries
  }

  /// Ranks matching entries for `query` (supporting shortcut chords and text prefixes).
  public static func results(_ query: String, in entries: [SettingsSearchEntry])
    -> [SettingsSearchEntry]
  {
    let trimmed = query.trimmed
    guard !trimmed.isEmpty else { return [] }
    if let chord = SettingsSearchChord(query: trimmed) {
      let bound = entries.filter {
        $0.keys.map(SettingsSearchChord.chords(in:))?.contains(chord) == true
      }
      if !bound.isEmpty { return bound }
    }
    let phrase = trimmed.lowercased()
    let words = phrase.split(whereSeparator: \.isWhitespace).map(String.init)
    var ranked: [[SettingsSearchEntry]] = Array(repeating: [], count: 4)
    for entry in entries {
      if let bucket = rank(entry, words: words, phrase: phrase) { ranked[bucket].append(entry) }
    }
    return ranked.flatMap(\.self)
  }

  private static func rank(_ entry: SettingsSearchEntry, words: [String], phrase: String) -> Int? {
    let title = entry.title.lowercased()
    if title.hasPrefix(phrase) { return 0 }
    if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
      .contains(where: { $0.hasPrefix(phrase) })
    {
      return 1
    }
    if title.contains(phrase) { return 2 }
    let haystack = ([entry.title, entry.location, entry.keys ?? ""] + entry.keywords)
      .joined(separator: " ").lowercased()
    return words.allSatisfy(haystack.contains) ? 3 : nil
  }
}

nonisolated struct SettingsSearchChord: Hashable {
  let modifiers: String
  let key: String
  private static let order: [Character] = ["⌃", "⌥", "⇧", "⌘"]
  private static let modifierWords: [String: Character] = [
    "cmd": "⌘", "command": "⌘", "⌘": "⌘", "opt": "⌥", "option": "⌥", "alt": "⌥", "⌥": "⌥",
    "ctrl": "⌃", "control": "⌃", "⌃": "⌃", "shift": "⇧", "⇧": "⇧",
  ]
  private static let keyWords: [String: String] = [
    "return": "RETURN", "enter": "RETURN", "esc": "ESC", "escape": "ESC", "tab": "TAB",
    "space": "SPACE", "up": "↑", "down": "↓", "left": "←", "right": "→",
  ]

  init?(query: String) {
    var (modifiers, keys) = (Set<Character>(), [String]())
    for part in query.lowercased().split(whereSeparator: { $0 == " " || $0 == "+" }) {
      var rest = Substring(part)
      while let first = rest.first, Self.order.contains(first) {
        modifiers.insert(first)
        rest = rest.dropFirst()
      }
      if !rest.isEmpty {
        let token = String(rest)
        if let mod = Self.modifierWords[token] { modifiers.insert(mod) } else { keys.append(token) }
      }
    }
    guard !modifiers.isEmpty, keys.count == 1, let key = keys.first,
      let normalized = Self.key(key)
    else { return nil }
    (self.modifiers, self.key) = (String(Self.order.filter(modifiers.contains)), normalized)
  }
  private init(modifiers: String, key: String) { (self.modifiers, self.key) = (modifiers, key) }
  private static func key(_ token: String) -> String? {
    keyWords[token] ?? (token.count == 1 ? token.uppercased() : nil)
  }
  static func chords(in keys: String) -> [Self] {
    let parts = [" / ", " or ", "–"].reduce([keys]) { cur, sep in
      cur.flatMap { $0.components(separatedBy: sep) }
    }
    return parts.compactMap { part in
      let text = part.trimmedSpaces
      let mods = String(text.prefix { order.contains($0) })
      let key = String(text.dropFirst(mods.count))
      guard !mods.isEmpty, let norm = Self.key(key.lowercased()) else { return nil }
      return Self(modifiers: String(order.filter(mods.contains)), key: norm)
    }
  }
}

/// Search inputs and navigation hooks supplied by the Settings page host.
public struct SettingsSearchConfiguration {
  /// Searchable entries for the current scope.
  public var entries: [SettingsSearchEntry] {
    get { readEntries() }
    set { readEntries = { newValue } }
  }
  private var readEntries: @MainActor () -> [SettingsSearchEntry]
  /// Focuses the search field while true; cleared once focused.
  public var focusRequest: NativeValue<Bool>
  /// Loads server pane permissions when a search begins.
  public var loadServerPanes: @MainActor () async -> Void
  /// Navigates to the requested server settings pane.
  public var openServerPane: @MainActor (ServerSettingsPane) -> Void
  /// Creates a Settings search configuration.
  public init(
    entries: @autoclosure @escaping @MainActor () -> [SettingsSearchEntry],
    focusRequest: NativeValue<Bool>, loadServerPanes: @escaping @MainActor () async -> Void = {},
    openServerPane: @escaping @MainActor (ServerSettingsPane) -> Void
  ) {
    (readEntries, self.focusRequest) = (entries, focusRequest)
    (self.loadServerPanes, self.openServerPane) = (loadServerPanes, openServerPane)
  }
}

/// Settings search row reveal request.
public typealias SettingsReveal = SettingsRowRequest

extension NativeViewContext {
  private enum RevealKey: NativeContextKey {
    static let defaultValue: NativeValue<SettingsReveal?>? = nil
  }
  /// Pending search reveal request forwarded to pushed settings panes.
  public var settingsRevealRequest: NativeValue<SettingsReveal?>? {
    get { self[RevealKey.self] }
    set { self[RevealKey.self] = newValue }
  }
}

/// Coordinates scrolling to and briefly highlighting a matched Settings search row.
public final class NativeSettingsReveal {
  private let request: NativeValue<SettingsReveal?>
  private let observer = NativeObservation()
  private var pending: SettingsReveal?
  private var marked: SettingsReveal?
  private var clear: Task<Void, Never>?
  private var lookup: Task<Void, Never>?
  /// Invoked when highlight state changes so the owner can reapply context.
  public var changed: (@MainActor () -> Void)?

  /// Tracks search reveal requests from `request`.
  public init(request: NativeValue<SettingsReveal?>) {
    self.request = request
    observer.bind(
      { request.value }, update: { [weak self] next in if let self, pending != next { changed?() } }
    )
  }

  /// Writes active request and highlight metadata into `context`.
  public func update(_ context: inout NativeViewContext) {
    let next = request.value
    if pending != next {
      pending = next
      lookup?.cancel()
      if next != nil {
        marked = nil
        clear?.cancel()
      }
    }
    (context.requestedSettingsRow, context.markedSettingsRow, context.settingsRevealRequest) = (
      next, marked, request
    )
    context.foundSettingsRow = NativeValue(
      { [weak self] in self?.marked }, { [weak self] in if let pick = $0 { self?.found(pick) } })
  }

  private func found(_ pick: SettingsReveal) {
    guard request.value == pick else { return }
    (marked, request.value) = (pick, nil)
    changed?()
    clear?.cancel()
    clear = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1.3))
      guard !Task.isCancelled, let self, marked == pick else { return }
      marked = nil
      changed?()
    }
  }

  /// Scrolls to and focuses the matching control inside `root` once mounted.
  public func reveal(in root: NativeView) {
    guard let pick = request.value else { return }
    lookup?.cancel()
    lookup = Task { [weak self, weak root] in
      guard let self, !Task.isCancelled, request.value == pick, let root,
        let row = find(pick.anchor, in: root), row.isAttachedToWindow
      else { return }
      root.layoutNow()
      #if os(macOS)
        row.scrollToVisible(row.bounds)
        if let control = row as? NSControl, control.isEnabled { control.focusKeyboard() }
      #else
        var ancestor = row.superview
        while let view = ancestor {
          if let scroll = view as? UIScrollView {
            unsafe scroll.scrollRectToVisible(
              row.convert(row.bounds, to: scroll).insetBy(dx: 0, dy: -12),
              animated: !UIAccessibility.isReduceMotionEnabled)
          }
          ancestor = view.superview
        }
        if row is UITextField || row is UITextView { row.focusKeyboard() }
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: row)
      #endif
      found(pick)
    }
  }

  private func find(_ anchor: String, in view: NativeView) -> NativeView? {
    guard !view.isHidden else { return nil }
    if view.matchesAnchor(anchor) { return view }
    for child in view.subviews { if let row = find(anchor, in: child) { return row } }
    return nil
  }
}
