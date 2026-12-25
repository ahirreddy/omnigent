public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension ComposerPreferences {
  @MainActor static var commandReturnSends: Bool {
    UserDefaults.standard.bool(forKey: submitWithCommandReturnKey)
  }
}
/// Device preferences for links, sub-agents, pickers, and the workspace panel under web keys.
nonisolated public enum InterfacePreferences {
  /// Open web links from chat in an in-app browser tab.
  public static let openLinksInAppKey = "omnigent:open-links-in-app"
  /// Open sub-agents in a separate window instead of a side tab.
  public static let openSubagentsInPanelKey = "omnigent:open-subagents-in-panel"
  /// Hide unconfigured harnesses in the new-session picker.
  public static let hideUnconfiguredHarnessesKey = "omnigent:hide-unconfigured-harnesses"
  /// Default open/collapsed state of the workspace right panel.
  public static let workspacePanelKey = "omnigent:default-workspace-panel"
  /// Enable recursive tiling for workspace tabs.
  public static let tabTilingKey = "omnigent:tab-tiling"
  /// Widen the Mac window when opening the workspace panel.
  public static let widenWindowForInspectorKey = "widen_window_for_right_sidebar"
  /// Initial tab selected in the workspace panel.
  public static let defaultWorkspaceTabKey = "omnigent:default-workspace-tab"
  /// Harness icon rendering style in session rows and pickers.
  public static let harnessIconKey = "omnigent:harness-icon"
  /// Open projects in Kanban board view when available.
  public static let projectBoardKey = "omnigent:project-kanban-board"
  /// Show Pin and Archive quick actions on hovered session rows.
  public static let sessionRowQuickActionsKey = "omnigent:session-row-quick-actions"
  /// Smooth pixel-level terminal scrolling (shared with Settings › Terminal).
  public static let terminalSmoothScrollingKey = "omnigent.terminal.smoothScrolling"
  /// Reads a Boolean preference, defaulting to `false` when unset.
  public static func read(_ key: String, defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: key)
  }
  /// Returns whether web links open in the in-app browser, defaulting to `true` when unset.
  public static func openLinksInApp(in defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: openLinksInAppKey) as? Bool ?? true
  }
}
/// Whether chats open with the workspace panel shown (`open`) or hidden (`collapsed`).
nonisolated public enum WorkspacePanelDefault: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  case open, collapsed
  /// Stable identity.
  public var id: Self { self }
  /// Display title.
  public var title: String { self == .open ? "Open" : "Collapsed" }
  /// Stored preference value, defaulting to `.collapsed`.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: InterfacePreferences.workspacePanelKey).flatMap(Self.init) ?? .collapsed
  }
  /// Returns true when the panel should open automatically in non-sheet layouts.
  public func showsPanel(isSheet: Bool) -> Bool { self == .open && !isSheet }
}
/// First tab displayed in the workspace right panel.
nonisolated public enum DefaultWorkspaceTab: String, Hashable, Sendable, CaseIterable, Identifiable
{
  case files, changes, github, subagents
  /// Stable identity.
  public var id: Self { self }
  /// Display title.
  public var title: String { inspectorTab.title }
  /// Matching inspector tab.
  public var inspectorTab: InspectorTab {
    switch self {
    case .files: .files
    case .changes: .changes
    case .github: .pullRequests
    case .subagents: .agents
    }
  }
  /// Stored preference value, defaulting to `.files`.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: InterfacePreferences.defaultWorkspaceTabKey).flatMap(Self.init)
      ?? .files
  }
}
/// Initial view opened for terminal-backed chats (`omnigent:default-transcript-view`).
nonisolated public enum TranscriptViewDefault: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  case chat, terminal
  /// `UserDefaults` storage key.
  public static let key = "omnigent:default-transcript-view"
  /// Stable identity.
  public var id: Self { self }
  /// Display title.
  public var title: String { self == .chat ? "Chat" : "Terminal" }
  /// Stored preference value, defaulting to `.chat`.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: key).flatMap(Self.init) ?? .chat
  }
}
/// Export, import, and reset of device-local preferences in web-compatible JSON format.
nonisolated public enum SettingsPortability {
  private static let sharedKeys = [
    "omnigent:ui-font-size", "omnigent:ui-font-family", "omnigent:code-font-size",
    "omnigent:code-font-family", "omnigent:code-font-weight", "omnigent:terminal-theme",
    "omnigent:ui-theme-palette", "omnigent:custom-theme", "omnigent:default-workspace-panel",
    "omnigent:default-workspace-tab", "omnigent:pinned-workspace-tabs",
    "omnigent:default-transcript-view", "omnigent:hide-unconfigured-harnesses",
    "omnigent:fold-assistant-narration", "omnigent:session-row-quick-actions",
    "omnigent:hidden-picker-agents",
  ]
  /// Exportable web-compatible preference keys.
  public static let exportableKeys: [String] =
    sharedKeys + [
      "omnigent:default-base-branch", "omnigent:always-use-worktree",
      "omnigent:delete-worktrees-on-archive", "omnigent:composer-submit-with-mod-enter",
      "web-theme",
    ]
  /// Appearance keys cleared by "Reset to defaults".
  public static let appearanceKeys: [String] =
    sharedKeys + ["web-theme", "omnigent:use-system-accent", InterfacePreferences.tabTilingKey]
  static let textBooleanKeys: Set<String> = ["omnigent:delete-worktrees-on-archive"]
  static let version = 1
  /// Suggested filename for exported settings.
  public static let fileName = "omnigent-settings.json"
  /// Validation errors surfaced while importing a settings file.
  public enum ImportError: Error, Equatable, CustomStringConvertible {
    case invalidJSON, notSettings
    /// Human-readable error message.
    public var description: String {
      self == .invalidJSON
        ? "The file contains invalid JSON." : "The file doesn't contain valid Omnigent settings."
    }
  }
  /// Encodes set exportable preferences as pretty-printed JSON.
  public static func export(_ defaults: UserDefaults = .standard) throws -> Data {
    let settings = Dictionary(
      uniqueKeysWithValues: exportableKeys.compactMap { key in
        text(defaults.object(forKey: key)).map { (key, $0) }
      })
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(File(version: version, settings: settings))
  }
  /// Parses and validates an exported settings file.
  public static func settings(in data: Data) throws(ImportError) -> [String: String] {
    let object: Any
    do { object = try JSONSerialization.jsonObject(with: data) } catch { throw .invalidJSON }
    guard let file = object as? [String: Any], let rawVersion = file["version"],
      !isBoolean(rawVersion), let version = rawVersion as? Double, version >= 1,
      let settings = file["settings"] as? [String: Any]
    else { throw .notSettings }
    let allowed = Set(exportableKeys)
    var values: [String: String] = [:]
    for (key, value) in settings {
      guard allowed.contains(key), let text = value as? String else { throw .notSettings }
      values[key] = text
    }
    return values
  }
  /// Replaces exportable preferences with `settings` and returns the number written.
  @discardableResult
  public static func apply(_ settings: [String: String], to defaults: UserDefaults = .standard)
    -> Int
  {
    let numeric = Set(
      exportableKeys.filter {
        defaults.object(forKey: $0).map { $0 is Double && !isBoolean($0) } == true
      })
    var count = 0
    for key in exportableKeys {
      guard let value = settings[key] else {
        defaults.removeObject(forKey: key)
        continue
      }
      if !textBooleanKeys.contains(key), let flag = Bool(value) {
        defaults.set(flag, forKey: key)
      } else if numeric.contains(key), let number = Double(value) {
        defaults.set(number, forKey: key)
      } else {
        defaults.set(value, forKey: key)
      }
      count += 1
    }
    return count
  }
  /// Removes all appearance preferences from `defaults`.
  public static func resetAppearance(_ defaults: UserDefaults = .standard) {
    for key in appearanceKeys where defaults.object(forKey: key) != nil {
      defaults.removeObject(forKey: key)
    }
  }
  static func text(_ value: Any?) -> String? {
    guard let value else { return nil }
    if let text = value as? String { return text }
    if isBoolean(value), let flag = value as? Bool { return flag ? "true" : "false" }
    guard let number = value as? Double else { return nil }
    return number.rounded() == number && abs(number) < 1e15 ? String(Int64(number)) : String(number)
  }
  private static func isBoolean(_ value: Any) -> Bool {
    CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
  }
  private struct File: Encodable {
    let version: Int
    let settings: [String: String]
  }
}
/// Value-equatable action opening notification settings on iPhone and iPad.
public struct OpenNotificationSettingsAction: Equatable {
  private let presenter: NotificationSettingsPresenter
  /// Creates the action backed by `presenter`.
  public init(presenter: NotificationSettingsPresenter) { self.presenter = presenter }
  /// Opens notification settings.
  @MainActor public func callAsFunction() { presenter.open?() }
  /// Equal when targeting the same presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}
/// Presenter handle for opening notification settings.
@MainActor public final class NotificationSettingsPresenter {
  /// Handler invoked to open notification settings.
  public var open: (@MainActor () -> Void)?
  /// Creates a notification settings presenter.
  public init() {}
}
/// Value-equatable action opening the Settings screen or page.
public struct OpenSettingsScreenAction: Equatable {
  private let presenter: SettingsScreenPresenter
  /// Creates the action backed by `presenter`.
  public init(presenter: SettingsScreenPresenter) { self.presenter = presenter }
  /// Opens the Settings screen.
  @MainActor public func callAsFunction() { presenter.open?() }
  /// Equal when targeting the same presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}
/// Presenter handle for opening the Settings screen.
@MainActor public final class SettingsScreenPresenter {
  /// Handler invoked to open Settings.
  public var open: (@MainActor () -> Void)?
  /// Creates a Settings presenter.
  public init() {}
}
/// View model that builds and updates a native Settings view.
@MainActor public protocol SettingsContent {
  func makeView(in context: NativeViewContext) -> NativeView
}
private enum NilOption<Tag, Value>: NativeContextKey { static var defaultValue: Value? { nil } }
private enum DefaultsOption: NativeContextKey {
  static var defaultValue: UserDefaults { .standard }
}
extension NativeViewContext {
  private enum NotifTag {}
  private enum ScreenTag {}
  private enum PageTag {}
  private enum PickerTag {}
  private enum RevealTag {}
  /// Opens Settings › Notifications when non-nil.
  public var openNotificationSettings: OpenNotificationSettingsAction? {
    get { self[NilOption<NotifTag, OpenNotificationSettingsAction>.self] }
    set { self[NilOption<NotifTag, OpenNotificationSettingsAction>.self] = newValue }
  }
  /// Opens the Settings screen when non-nil.
  public var openSettingsScreen: OpenSettingsScreenAction? {
    get { self[NilOption<ScreenTag, OpenSettingsScreenAction>.self] }
    set { self[NilOption<ScreenTag, OpenSettingsScreenAction>.self] = newValue }
  }
  #if os(macOS)
    /// Opens the window's Settings page when non-nil.
    public var openSettingsPage: OpenSettingsScreenAction? {
      get { self[NilOption<PageTag, OpenSettingsScreenAction>.self] }
      set { self[NilOption<PageTag, OpenSettingsScreenAction>.self] = newValue }
    }
  #endif
  /// `UserDefaults` store shared by settings controls in this window.
  public var settingsDefaults: UserDefaults {
    get { self[DefaultsOption.self] }
    set { self[DefaultsOption.self] = newValue }
  }
  /// Server picker visibility source; `nil` hides the setting.
  public var pickerVisibilitySource: PickerVisibilitySource? {
    get { self[NilOption<PickerTag, PickerVisibilitySource>.self] }
    set { self[NilOption<PickerTag, PickerVisibilitySource>.self] = newValue }
  }
  /// Pending search reveal request forwarded to pushed settings panes.
  public var settingsRevealRequest: NativeValue<SettingsReveal?>? {
    get { self[NilOption<RevealTag, NativeValue<SettingsReveal?>>.self] }
    set { self[NilOption<RevealTag, NativeValue<SettingsReveal?>>.self] = newValue }
  }
}
enum SettingsDevice { static let name = platformValue(mac: "Mac", ios: "device") }
/// Stores and formats harnesses and agents hidden from agent pickers (`omnigent:hidden-picker-agents`).
nonisolated public enum PickerVisibility {
  /// `UserDefaults` key storing the JSON array of hidden agent names.
  public static let key = "omnigent:hidden-picker-agents"
  /// Decodes hidden agent names from raw JSON; returns empty on nil or invalid input.
  public static func hiddenNames(_ raw: String?) -> Set<String> {
    guard let data = raw?.data(using: .utf8),
      let names = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return Set(names)
  }
  /// Encodes `names` as sorted JSON, or `nil` when empty.
  public static func stored(_ names: Set<String>) -> String? {
    guard !names.isEmpty, let data = try? JSONEncoder().encode(names.sorted()) else { return nil }
    return String(data: data, encoding: .utf8)
  }
  /// Returns hidden agent names stored in `defaults`.
  public static func hidden(in defaults: UserDefaults = .standard) -> Set<String> {
    hiddenNames(defaults.string(forKey: key))
  }
  /// Filters out hidden picker entries while always retaining the currently selected entry.
  public static func shown<Entry>(
    _ entries: [Entry], name: (Entry) -> String, id: (Entry) -> String, selectedID: String?,
    hidden: Set<String>
  ) -> [Entry] {
    hidden.isEmpty ? entries : entries.filter { !hidden.contains(name($0)) || id($0) == selectedID }
  }
  /// Formats the summary line showing visible count and up to three hidden names.
  public static func summary(_ entries: [PickerVisibilityEntry], hidden: Set<String>) -> String {
    let hiddenTitles = entries.filter { hidden.contains($0.name) }.map(\.title)
    if hiddenTitles.isEmpty { return "Showing all \(entries.count)." }
    let named = Array(hiddenTitles.prefix(3))
    let overflow = hiddenTitles.count - named.count
    let listed = (overflow > 0 ? named + ["\(overflow) more"] : named)
      .formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    return "Showing \(entries.count - hiddenTitles.count) of \(entries.count). Hidden: \(listed)."
  }
}
/// One harness or agent offered in agent pickers.
nonisolated public struct PickerVisibilityEntry: Hashable, Sendable, Identifiable {
  /// Grouping category in the picker visibility editor.
  public enum Group: String, Hashable, Sendable, CaseIterable {
    case harnesses = "Harnesses"
    case agents = "Agents"
  }
  /// Stable agent name stored when hidden.
  public var name: String
  /// Display label.
  public var title: String
  /// Group containing this entry.
  public var group: Group
  /// Stable identifier matching ``name``.
  public var id: String { name }
  /// Creates a picker visibility entry.
  public init(name: String, title: String, group: Group) {
    (self.name, self.title, self.group) = (name, title, group)
  }
}
/// Result of loading a server's picker visibility entries.
public enum PickerVisibilityLoad: Sendable {
  case loaded([PickerVisibilityEntry])
  case failed(String)
}
/// Loads a server's harnesses and agents for picker visibility settings; equal per server.
public struct PickerVisibilitySource: Equatable {
  /// Server identifier (URL).
  public let server: String
  /// Async loader returning picker entries or a failure message.
  public let load: @MainActor @Sendable () async -> PickerVisibilityLoad
  /// Creates a picker visibility loader for `server`.
  public init(server: String, load: @escaping @MainActor @Sendable () async -> PickerVisibilityLoad)
  { (self.server, self.load) = (server, load) }
  /// Equal when targeting the same server.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.server == rhs.server }
}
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
    (self.categories, self.serverPanes) = (categories, serverPanes)
    (self.serversCategory, self.isMac) = (serversCategory, isMac)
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
    Smooth terminal scrolling|appearance-terminal-smooth-scrolling|scroll,pixel,trackpad,smooth,terminal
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
    #Terminal|Behavior
    Smooth scrolling|terminal-smooth-scrolling|scroll,pixel,trackpad,smooth
    Copying from terminals|terminal-clipboard|clipboard,copy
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
    func make(_ parts: ArraySlice<Substring>, location: String, target: SettingsSearchTarget)
      -> SettingsSearchEntry
    {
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
    if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: {
      $0.hasPrefix(phrase)
    }) {
      return 1
    }
    if title.contains(phrase) { return 2 }
    let haystack = ([entry.title, entry.location, entry.keys ?? ""] + entry.keywords).joined(
      separator: " "
    ).lowercased()
    return words.allSatisfy(haystack.contains) ? 3 : nil
  }
}
nonisolated private struct SettingsSearchChord: Hashable {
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
    guard !modifiers.isEmpty, keys.count == 1, let key = keys.first, let normalized = Self.key(key)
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
/// Coordinates scrolling to and briefly highlighting a matched Settings search row.
public final class NativeSettingsReveal {
  private let request: NativeValue<SettingsReveal?>
  private let observer = NativeObservation()
  private var (pending, marked): (SettingsReveal?, SettingsReveal?) = (nil, nil)
  private var (clear, lookup): (Task<Void, Never>?, Task<Void, Never>?) = (nil, nil)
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
    (context.requestedSettingsRow, context.markedSettingsRow) = (next, marked)
    context.settingsRevealRequest = request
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
