import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Destination navigated to when picking a Settings search result.
nonisolated public enum SettingsSearchTarget: Hashable, Sendable {
  /// Settings category by title.
  case category(String)
  /// Pane inside server settings.
  case serverPane(ServerSettingsPane)
  /// Keyboard Shortcuts sheet.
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
    self.id = id
    self.title = title
    self.location = location
    self.keywords = keywords
    self.keys = keys
    self.target = target
    self.anchor = anchor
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
    self.categories = categories
    self.serverPanes = serverPanes
    self.serversCategory = serversCategory
    self.isMac = isMac
  }
}

/// Catalog and ranking logic for Settings search results.
public enum SettingsSearchIndex {
  struct Row {
    let category: String
    let section: String
    let title: String
    let anchor: String
    let keywords: [String]
    let macOnly: Bool

    init(
      _ category: String, _ section: String, _ title: String, _ anchor: String,
      _ keywords: [String] = [], macOnly: Bool = false
    ) {
      self.category = category
      self.section = section
      self.title = title
      self.anchor = anchor
      self.keywords = keywords
      self.macOnly = macOnly
    }
  }

  static let rows: [Row] = [
    Row(
      "General", "Composer", "Send with Command-Return", "settings.submit-with-command-return",
      ["return", "enter", "newline", "submit"]),
    Row("General", "Composer", "Always steer", "settings.always-steer", ["queue", "follow-up"]),
    Row(
      "General", "Projects", "Kanban board views", "settings.project-kanban-board",
      ["board", "project"]),
    Row(
      "General", "Sessions", "Automatically name new sessions",
      "settings.background-session-titles", ["title", "rename"]),
    Row(
      "General", "Links and Sub-agents", "Open links in the in-app browser",
      "settings.open-links-in-app", ["browser", "url"]),
    Row(
      "General", "Links and Sub-agents", "Open sub-agents in a new window",
      "settings.open-subagents-in-panel", ["subagent", "window"]),
    Row(
      "General", "Browser", "Browser engine", "settings.browserEngine", ["chromium", "webkit"],
      macOnly: true),
    Row(
      "General", "Browsing", "Search engine", "settings.browser.searchEngine", ["google"],
      macOnly: true),
    Row(
      "Notifications", "Notifications", "Play sound", "settings.notifications.play-sound",
      ["sound", "alert"], macOnly: true),
    Row(
      "Local Server", "Menu Bar", "Show Omnigent in the menu bar",
      "settings.local-server.menu-bar", ["status item"], macOnly: true),
    Row("Appearance", "Theme", "Mode", "settings.appearance", ["dark", "light", "system"]),
    Row("Appearance", "Theme", "Terminal theme", "settings.terminal-theme", ["dark", "light"]),
    Row("Appearance", "Theme", "Theme palette", "settings.theme", ["color", "colour"]),
    Row(
      "Appearance", "Theme", "Use system accent", "settings.system-accent", ["color", "accent"]),
    Row(
      "Appearance", "Transcript", "Transcript style", "settings.transcript-style", ["chat", "cli"]),
    Row("Appearance", "Transcript", "Output rendering", "settings.output-rendering", ["markdown"]),
    Row(
      "Appearance", "Transcript", "Content width", "settings.content-width", ["wide", "narrow"]),
    Row(
      "Appearance", "Chat defaults", "Hide unconfigured harnesses",
      "settings.hide-unconfigured-harnesses", ["picker", "agents"]),
    Row(
      "Appearance", "Chat defaults", "Default transcript view",
      "settings.default-transcript-view", ["terminal", "chat"]),
    Row(
      "Appearance", "Session list", "Harness icons", "settings.harness-icon", ["sidebar", "icon"]),
    Row(
      "Appearance", "Session list", "Show Pin and Archive buttons on session rows",
      "settings.session-row-quick-actions", ["sidebar", "pin", "archive"], macOnly: true),
    Row(
      "Appearance", "Tabs", "Use tiling manager", "settings.tab-tiling",
      ["split", "panes", "side by side", "layout"]),
    Row(
      "Appearance", "Workspace", "Workspace panel", "settings.workspace-panel",
      ["right panel", "inspector"]),
    Row(
      "Appearance", "Workspace", "Widen the window when opening the workspace panel",
      "settings.widen-workspace-window", ["right panel", "inspector", "resize"], macOnly: true),
    Row(
      "Appearance", "Workspace", "Default tab", "settings.workspace-tab",
      ["right panel", "files"]),
    Row(
      "Appearance", "Code typography", "Code font size", "settings.code-font-size",
      ["monospace", "text size"]),
    Row(
      "Appearance", "Code typography", "Code font family", "settings.code-font-family",
      ["monospace", "typeface"]),
    Row(
      "Appearance", "Code typography", "Heavier code font", "settings.code-font-weight",
      ["bold", "weight"]),
    Row(
      "Appearance", "Settings data", "Export settings", "settings.data.export",
      ["backup", "file"]),
    Row(
      "Appearance", "Settings data", "Import settings", "settings.data.import",
      ["restore", "file"]),
    Row("Appearance", "Settings data", "Reset to defaults", "settings.data.reset", ["restore"]),
    Row(
      "Terminal", "Appearance", "Terminal preset", "settings.terminal-preset",
      ["palette", "colors", "iTerm2", "Nord", "Ghostty"]),
    Row(
      "Terminal", "Font", "Terminal font size", "settings.terminal-font-size",
      ["text", "points", "zoom"]),
    Row(
      "Terminal", "Font", "Terminal font family", "settings.terminal-font-family",
      ["monospace", "typeface"]),
    Row(
      "Terminal", "Behavior", "Copying from terminals", "settings.terminal-clipboard",
      ["clipboard", "copy"]),
  ]

  struct PaneRow {
    let pane: ServerSettingsPane
    let title: String
    let anchor: String
    let keywords: [String]
  }

  static let paneRows: [PaneRow] = [
    PaneRow(
      pane: .sessions, title: "Session title instructions",
      anchor: "settings.session-title-instructions", keywords: ["title"]),
    PaneRow(
      pane: .advisor, title: "Omni Advisor", anchor: "settings.advisor-switch",
      keywords: ["proactive", "suggestions"]),
    PaneRow(
      pane: .archived, title: "Mark as expired after", anchor: "settings.archived.retention",
      keywords: ["retention", "delete"]),
    PaneRow(
      pane: .importSessions, title: "Import", anchor: "settings.import.mode",
      keywords: ["claude", "codex", "history"]),
  ]

  /// Builds searchable entries for all categories, server panes, rows, and shortcuts in `scope`.
  public static func entries(_ scope: SettingsSearchScope) -> [SettingsSearchEntry] {
    let categories = Set(scope.categories)
    var entries = scope.categories.map { category in
      SettingsSearchEntry(
        id: "category:\(category)", title: category, location: "Settings",
        target: .category(category))
    }
    for row in rows where categories.contains(row.category) && (scope.isMac || !row.macOnly) {
      entries.append(
        SettingsSearchEntry(
          id: row.anchor, title: row.title, location: "\(row.category) › \(row.section)",
          keywords: row.keywords, target: .category(row.category), anchor: row.anchor))
    }
    let paneParent = scope.serversCategory.map { "\($0) › " } ?? ""
    for pane in scope.serverPanes {
      entries.append(
        SettingsSearchEntry(
          id: "pane:\(pane.rawValue)", title: pane.title,
          location: scope.serversCategory ?? "Server", target: .serverPane(pane)))
      for row in paneRows where row.pane == pane {
        entries.append(
          SettingsSearchEntry(
            id: row.anchor, title: row.title, location: "\(paneParent)\(pane.title)",
            keywords: row.keywords, target: .serverPane(pane), anchor: row.anchor))
      }
    }
    let groups = ShortcutGuide.groups(
      submitWithCommandReturn: ComposerPreferences.commandReturnSends, isMac: scope.isMac)
    for group in groups {
      for row in group.rows {
        entries.append(
          SettingsSearchEntry(
            id: "shortcut:\(group.title):\(row.title)", title: row.title,
            location: "Keyboard Shortcuts › \(group.title)", keywords: ["shortcut", "keys"],
            keys: row.keys, target: .shortcut))
      }
    }
    return entries
  }

  /// Ranks matching entries for `query` (supporting shortcut chords and text prefixes).
  public static func results(_ query: String, in entries: [SettingsSearchEntry])
    -> [SettingsSearchEntry]
  {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    if let chord = SettingsSearchChord(query: trimmed) {
      let bound = entries.filter { entry in
        entry.keys.map(SettingsSearchChord.chords(in:))?.contains(chord) == true
      }
      if !bound.isEmpty { return bound }
    }
    let words = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    var ranked: [[SettingsSearchEntry]] = Array(repeating: [], count: 4)
    for entry in entries {
      if let rank = rank(entry, words: words, phrase: trimmed.lowercased()) {
        ranked[rank].append(entry)
      }
    }
    return ranked.flatMap(\.self)
  }

  private static func rank(_ entry: SettingsSearchEntry, words: [String], phrase: String) -> Int? {
    let title = entry.title.lowercased()
    if title.hasPrefix(phrase) { return 0 }
    if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: {
      $0.hasPrefix(phrase)
    }) {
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
    var tokens: [String] = []
    for part in query.lowercased().split(whereSeparator: { $0 == " " || $0 == "+" }) {
      var rest = Substring(part)
      while let first = rest.first, Self.order.contains(first) {
        tokens.append(String(first))
        rest = rest.dropFirst()
      }
      if !rest.isEmpty { tokens.append(String(rest)) }
    }
    var modifiers = Set<Character>()
    var keys: [String] = []
    for token in tokens {
      if let modifier = Self.modifierWords[token] {
        modifiers.insert(modifier)
      } else {
        keys.append(token)
      }
    }
    guard !modifiers.isEmpty, keys.count == 1, let key = keys.first,
      let normalized = Self.key(key)
    else { return nil }
    self.modifiers = String(Self.order.filter(modifiers.contains))
    self.key = normalized
  }

  private init(modifiers: String, key: String) {
    self.modifiers = modifiers
    self.key = key
  }

  private static func key(_ token: String) -> String? {
    if let word = keyWords[token] { return word }
    return token.count == 1 ? token.uppercased() : nil
  }

  static func chords(in keys: String) -> [Self] {
    var parts = [keys]
    for separator in [" / ", " or ", "–"] {
      parts = parts.flatMap { $0.components(separatedBy: separator) }
    }
    return parts.compactMap { part in
      let text = part.trimmingCharacters(in: .whitespaces)
      let modifiers = String(text.prefix { order.contains($0) })
      let key = String(text.dropFirst(modifiers.count))
      guard !modifiers.isEmpty, let normalized = Self.key(key.lowercased()) else { return nil }
      return Self(modifiers: String(order.filter(modifiers.contains)), key: normalized)
    }
  }
}

// MARK: - SettingsSearchViews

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
    focusRequest: NativeValue<Bool>,
    loadServerPanes: @escaping @MainActor () async -> Void = {},
    openServerPane: @escaping @MainActor (ServerSettingsPane) -> Void
  ) {
    readEntries = entries
    self.focusRequest = focusRequest
    self.loadServerPanes = loadServerPanes
    self.openServerPane = openServerPane
  }
}

/// Settings search row reveal request.
public typealias SettingsReveal = SettingsRowRequest

extension NativeViewContext {
  /// Pending search reveal request forwarded to pushed settings panes.
  public var settingsRevealRequest: NativeValue<SettingsReveal?>? {
    get { self[SettingsRevealRequestOption.self] }
    set { self[SettingsRevealRequestOption.self] = newValue }
  }

  private enum SettingsRevealRequestOption: NativeContextKey {
    static let defaultValue: NativeValue<SettingsReveal?>? = nil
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
      { request.value },
      update: { [weak self] next in
        guard let self, pending != next else { return }
        changed?()
      })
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
    context.requestedSettingsRow = next
    context.markedSettingsRow = marked
    context.settingsRevealRequest = request
    context.foundSettingsRow = NativeValue(
      get: { [weak self] in self?.marked },
      set: { [weak self] pick in if let pick { self?.found(pick) } })
  }

  private func found(_ pick: SettingsReveal) {
    guard request.value == pick else { return }
    marked = pick
    request.value = nil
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
        let row = find(pick.anchor, in: root)
      else { return }
      #if os(macOS)
        guard let window = unsafe row.window else { return }
        root.layoutSubtreeIfNeeded()
        row.scrollToVisible(row.bounds)
        if let control = row as? NSControl, control.isEnabled { window.makeFirstResponder(control) }
      #else
        guard row.isAttachedToWindow else { return }
        root.layoutIfNeeded()
        var ancestor = row.superview
        while let view = ancestor {
          if let scroll = view as? UIScrollView {
            unsafe scroll.scrollRectToVisible(
              row.convert(row.bounds, to: scroll).insetBy(dx: 0, dy: -12),
              animated: !UIAccessibility.isReduceMotionEnabled)
          }
          ancestor = view.superview
        }
        if row is UITextField || row is UITextView { row.becomeFirstResponder() }
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: row)
      #endif
      found(pick)
    }
  }

  private func find(_ anchor: String, in view: NativeView) -> NativeView? {
    guard !view.isHidden else { return nil }
    #if os(macOS)
      if view.accessibilityIdentifier() == anchor { return view }
    #else
      if view.accessibilityIdentifier == anchor { return view }
    #endif
    for child in view.subviews {
      if let row = find(anchor, in: child) { return row }
    }
    return nil
  }
}
