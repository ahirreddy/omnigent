public import Foundation
public import OmnigentPlatform

extension NativeValue {
  /// Unwraps `base`, or `nil` when it holds nothing. Unlike `NativeValue($optional)`, this survives
  /// `base` clearing while views bound to it are still up: `NativeValue($optional)` crashes them on
  /// their last read.
  init?(keepingLast base: NativeValue<Value?>) {
    guard let current = base.wrappedValue else { return nil }
    self.init(get: { base.wrappedValue ?? current }, set: { base.wrappedValue = $0 })
  }
}

// MARK: - CommandReturnPreference

extension ComposerPreferences {
  /// Whether Command-Return sends, for a view's first render.
  @MainActor static var commandReturnSends: Bool {
    UserDefaults.standard.bool(forKey: submitWithCommandReturnKey)
  }
}

// MARK: - InterfacePreferences

/// Device preferences for links, sub-agents, the new-session picker and the right panel, under
/// the web's keys. Settings writes them; the consumers read them with `@AppStorage` or
/// ``read(_:)``.
nonisolated public enum InterfacePreferences {
  /// `omnigent:open-links-in-app`: web links from chat open in an in-app browser tab.
  public static let openLinksInAppKey = "omnigent:open-links-in-app"
  /// `omnigent:open-subagents-in-panel` (the web's key): a sub-agent opens in a new window.
  public static let openSubagentsInPanelKey = "omnigent:open-subagents-in-panel"
  /// `omnigent:hide-unconfigured-harnesses`: the new-session picker hides harnesses that are
  /// not set up on the selected host.
  public static let hideUnconfiguredHarnessesKey = "omnigent:hide-unconfigured-harnesses"
  /// `omnigent:default-workspace-panel`: whether a chat opens with the right panel shown.
  public static let workspacePanelKey = "omnigent:default-workspace-panel"
  /// Enables recursive tiling for workspace tabs on this device.
  public static let tabTilingKey = "omnigent:tab-tiling"
  /// Whether opening the workspace panel grows its Mac window.
  public static let widenWindowForInspectorKey = "widen_window_for_right_sidebar"
  /// `omnigent:default-workspace-tab`: the right panel's first tab.
  public static let defaultWorkspaceTabKey = "omnigent:default-workspace-tab"
  /// `omnigent:harness-icon`: how a session row and the new-session agent menu draw the harness's
  /// mark (``HarnessIconStyle``).
  public static let harnessIconKey = "omnigent:harness-icon"
  /// `omnigent:project-kanban-board` (the web's key): a project opens its board, where the server
  /// offers one. On unless turned off.
  public static let projectBoardKey = "omnigent:project-kanban-board"
  /// `omnigent:session-row-quick-actions` (the web's key): hovering a session row shows its Pin
  /// and Archive buttons beside More. On unless turned off.
  public static let sessionRowQuickActionsKey = "omnigent:session-row-quick-actions"

  /// A Boolean preference; unset reads as `false`, as on the web.
  /// - Parameters:
  ///   - key: The key.
  ///   - defaults: The store.
  /// - Returns: The value.
  public static func read(_ key: String, defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: key)
  }
}

/// Whether a chat opens with the right panel shown (`open`) or hidden (`collapsed`, the web's
/// default).
nonisolated public enum WorkspacePanelDefault: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// Shown.
  case open
  /// Hidden.
  case collapsed

  /// The value itself.
  public var id: Self { self }

  /// The label.
  public var title: String {
    switch self {
    case .open: "Open"
    case .collapsed: "Collapsed"
    }
  }

  /// The stored value, or the default for a missing or unknown one.
  /// - Parameter defaults: The store.
  /// - Returns: The value.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: InterfacePreferences.workspacePanelKey).flatMap(Self.init) ?? .collapsed
  }

  /// Whether a chat that has not shown or hidden the panel itself shows it. Where the panel is a
  /// sheet (compact width) it would cover the chat and its composer, so it stays closed there.
  /// - Parameter isSheet: The panel shows as a sheet rather than a column.
  /// - Returns: Whether the panel shows.
  public func showsPanel(isSheet: Bool) -> Bool {
    self == .open && !isSheet
  }
}

/// The right panel's first tab, under the web's values (`files`, `changes`, `github`,
/// `subagents`).
nonisolated public enum DefaultWorkspaceTab: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// Files.
  case files
  /// Changes.
  case changes
  /// Pull requests.
  case github
  /// Agents.
  case subagents

  /// The value itself.
  public var id: Self { self }

  /// The inspector tab it opens.
  public var inspectorTab: InspectorTab {
    switch self {
    case .files: .files
    case .changes: .changes
    case .github: .pullRequests
    case .subagents: .agents
    }
  }

  /// The label.
  public var title: String { inspectorTab.title }

  /// The stored value, or Files for a missing or unknown one.
  /// - Parameter defaults: The store.
  /// - Returns: The value.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: InterfacePreferences.defaultWorkspaceTabKey).flatMap(Self.init)
      ?? .files
  }
}

/// Which view a terminal-backed chat opens in (`omnigent:default-transcript-view`): its chat, or
/// the agent's terminal. A view chosen in a window stays as its tab.
nonisolated public enum TranscriptViewDefault: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// The chat transcript (the web's default).
  case chat
  /// The agent's terminal.
  case terminal

  /// The `UserDefaults` key.
  public static let key = "omnigent:default-transcript-view"

  /// The value itself.
  public var id: Self { self }

  /// The label.
  public var title: String {
    switch self {
    case .chat: "Chat"
    case .terminal: "Terminal"
    }
  }

  /// The stored value, or Chat for a missing or unknown one.
  /// - Parameter defaults: The store.
  /// - Returns: The value.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: key).flatMap(Self.init) ?? .chat
  }
}

// MARK: - SettingsPortability

/// Export, import and reset of device-local preferences, in the web's settings file format
/// (`web/src/lib/settingsPortability.ts`): `{"version": 1, "settings": {key: text}}` over the
/// web's keys, so a file moves between the Mac app and the web unchanged.
nonisolated public enum SettingsPortability {
  /// The web's exportable `localStorage` keys; a file with any other key is rejected, as on the
  /// web.
  public static let exportableKeys: [String] = [
    "omnigent:ui-font-size", "omnigent:ui-font-family", "omnigent:code-font-size",
    "omnigent:code-font-family", "omnigent:code-font-weight", "omnigent:terminal-theme",
    "omnigent:ui-theme-palette", "omnigent:custom-theme", "omnigent:default-workspace-panel",
    "omnigent:default-workspace-tab", "omnigent:pinned-workspace-tabs",
    "omnigent:default-transcript-view", "omnigent:hide-unconfigured-harnesses",
    "omnigent:fold-assistant-narration", "omnigent:session-row-quick-actions",
    "omnigent:hidden-picker-agents", "omnigent:default-base-branch",
    "omnigent:always-use-worktree",
    "omnigent:delete-worktrees-on-archive", "omnigent:composer-submit-with-mod-enter",
    "web-theme",
  ]

  /// The appearance keys "Reset to defaults" clears, as the web's Appearance reset, and the
  /// app's own Use system accent.
  public static let appearanceKeys: [String] = [
    "omnigent:ui-font-size", "omnigent:ui-font-family", "omnigent:code-font-size",
    "omnigent:code-font-family", "omnigent:code-font-weight", "omnigent:terminal-theme",
    "omnigent:ui-theme-palette", "omnigent:custom-theme", "omnigent:default-transcript-view",
    "omnigent:default-workspace-panel", "omnigent:default-workspace-tab",
    "omnigent:pinned-workspace-tabs", "omnigent:hide-unconfigured-harnesses",
    "omnigent:fold-assistant-narration", "omnigent:session-row-quick-actions",
    "omnigent:hidden-picker-agents", "web-theme", "omnigent:use-system-accent",
    InterfacePreferences.tabTilingKey,
  ]

  /// Keys whose `"true"`/`"false"` text is kept as text (a tri-state the app stores as text);
  /// every other `"true"`/`"false"` value is stored as a Boolean.
  static let textBooleanKeys: Set<String> = ["omnigent:delete-worktrees-on-archive"]

  /// The file's version.
  static let version = 1

  /// The suggested file name.
  public static let fileName = "omnigent-settings.json"

  /// Why a settings file was not imported.
  public enum ImportError: Error, Equatable, CustomStringConvertible {
    /// Not JSON.
    case invalidJSON
    /// JSON, but not an Omnigent settings file.
    case notSettings

    /// The message the web shows.
    public var description: String {
      switch self {
      case .invalidJSON: "The file contains invalid JSON."
      case .notSettings: "The file doesn't contain valid Omnigent settings."
      }
    }
  }

  /// The stored preferences as a settings file, defaults included only when set.
  /// - Parameter defaults: Where the preferences live.
  /// - Returns: The file's JSON.
  /// - Throws: An encoding error (not expected for text values).
  public static func export(_ defaults: UserDefaults = .standard) throws -> Data {
    var settings: [String: String] = [:]
    for key in exportableKeys {
      if let value = text(defaults.object(forKey: key)) { settings[key] = value }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(File(version: version, settings: settings))
  }

  /// Reads and validates a settings file.
  /// - Parameter data: The file.
  /// - Returns: Its settings.
  /// - Throws: ``ImportError``.
  public static func settings(in data: Data) throws(ImportError) -> [String: String] {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw .invalidJSON
    }
    // Any JSON number from 1 up, as on the web; `true` also bridges to a number but isn't one.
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

  /// Replaces every exportable preference with `settings` (keys it omits return to their
  /// defaults), as the web's import. A key the app stores as a number keeps a number.
  /// - Parameters:
  ///   - settings: Validated settings (``settings(in:)``).
  ///   - defaults: Where the preferences live.
  /// - Returns: How many values were written.
  @discardableResult
  public static func apply(_ settings: [String: String], to defaults: UserDefaults = .standard)
    -> Int
  {
    let numericKeys = Set(
      exportableKeys.filter { key in
        guard let stored = defaults.object(forKey: key), stored is Double else { return false }
        return !isBoolean(stored)
      })
    for key in exportableKeys where settings[key] == nil {
      defaults.removeObject(forKey: key)
    }
    var count = 0
    for key in exportableKeys {
      guard let value = settings[key] else { continue }
      if !textBooleanKeys.contains(key), let flag = Bool(value) {
        defaults.set(flag, forKey: key)
      } else if numericKeys.contains(key), let number = Double(value) {
        defaults.set(number, forKey: key)
      } else {
        defaults.set(value, forKey: key)
      }
      count += 1
    }
    return count
  }

  /// Clears the appearance preferences, as the web's "Reset to defaults".
  /// - Parameter defaults: Where the preferences live.
  public static func resetAppearance(_ defaults: UserDefaults = .standard) {
    for key in appearanceKeys where defaults.object(forKey: key) != nil {
      defaults.removeObject(forKey: key)
    }
  }

  /// A stored value as the web's text: Booleans as `true`/`false`, numbers in decimal.
  static func text(_ value: Any?) -> String? {
    guard let value else { return nil }
    if let text = value as? String { return text }
    if isBoolean(value), let flag = value as? Bool { return flag ? "true" : "false" }
    guard let number = value as? Double else { return nil }
    return number.rounded() == number && abs(number) < 1e15
      ? String(Int64(number)) : String(number)
  }

  /// A stored number that is a Boolean (`UserDefaults` bridges both to one number type).
  private static func isBoolean(_ value: Any) -> Bool {
    CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
  }

  private struct File: Encodable {
    let version: Int
    let settings: [String: String]
  }
}

// MARK: - NotificationSettingsAction

/// Opens Settings › Notifications on iPhone and iPad (the Mac has its Settings window). Like
/// ``OpenAppearanceSettingsAction`` it holds no closure, so it stays equal across updates.
public struct OpenNotificationSettingsAction: Equatable {
  private let presenter: NotificationSettingsPresenter

  /// Creates the action.
  /// - Parameter presenter: The scene's presenter.
  public init(presenter: NotificationSettingsPresenter) {
    self.presenter = presenter
  }

  /// Opens the settings.
  @MainActor public func callAsFunction() { presenter.open?() }

  /// Equal for the same scene's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}

/// Presents a scene's notification settings; the host refreshes ``open`` on each update.
@MainActor
public final class NotificationSettingsPresenter {
  /// Shows the settings.
  public var open: (@MainActor () -> Void)?

  /// Creates a presenter.
  public init() {}
}

extension NativeViewContext {
  /// Opens Settings › Notifications; `nil` hides the menu item.
  public var openNotificationSettings: OpenNotificationSettingsAction? {
    get { self[OpenNotificationSettingsOption.self] }
    set { self[OpenNotificationSettingsOption.self] = newValue }
  }

  private enum OpenNotificationSettingsOption: NativeContextKey {
    static let defaultValue: OpenNotificationSettingsAction? = nil
  }
}

// MARK: - SettingsScreenAction

/// Opens the Settings screen on iPhone and iPad, and the window's Settings page on the Mac. Like
/// ``OpenNotificationSettingsAction`` it holds no closure, so it stays equal across updates.
public struct OpenSettingsScreenAction: Equatable {
  private let presenter: SettingsScreenPresenter

  /// Creates the action.
  /// - Parameter presenter: The scene's presenter.
  public init(presenter: SettingsScreenPresenter) {
    self.presenter = presenter
  }

  /// Opens the settings.
  @MainActor public func callAsFunction() { presenter.open?() }

  /// Equal for the same scene's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}

/// Presents a scene's Settings screen; the host sets ``open``.
@MainActor
public final class SettingsScreenPresenter {
  /// Shows the settings.
  public var open: (@MainActor () -> Void)?

  /// Creates a presenter.
  public init() {}
}

extension NativeViewContext {
  /// Opens the Settings screen; `nil` keeps the server menu's separate Appearance and
  /// Notifications items.
  public var openSettingsScreen: OpenSettingsScreenAction? {
    get { self[OpenSettingsScreenOption.self] }
    set { self[OpenSettingsScreenOption.self] = newValue }
  }

  private enum OpenSettingsScreenOption: NativeContextKey {
    static let defaultValue: OpenSettingsScreenAction? = nil
  }
  #if os(macOS)
    /// Opens the window's Settings page; `nil` hides the sidebar's Settings button.
    public var openSettingsPage: OpenSettingsScreenAction? {
      get { self[OpenSettingsPageOption.self] }
      set { self[OpenSettingsPageOption.self] = newValue }
    }

    private enum OpenSettingsPageOption: NativeContextKey {
      static let defaultValue: OpenSettingsScreenAction? = nil
    }
  #endif
}

/// A native section that can be embedded in Settings or presented on its own.
@MainActor public protocol SettingsContent {
  /// Creates the section's controls for the current window.
  func makeView(in context: NativeViewContext) -> NativeView
}

extension NativeViewContext {
  private enum SettingsDefaults: NativeContextKey {
    static var defaultValue: UserDefaults { .standard }
  }

  /// The preferences shared by settings controls in this window.
  public var settingsDefaults: UserDefaults {
    get { self[SettingsDefaults.self] }
    set { self[SettingsDefaults.self] = newValue }
  }
}

/// Where device-local settings are kept, for footers ("Saved on this Mac.").
enum SettingsDevice {
  /// "Mac" on the Mac, "device" on iPhone and iPad.
  static let name: String = {
    #if os(macOS)
      "Mac"
    #else
      "device"
    #endif
  }()
}

// MARK: - PickerVisibility

/// The harnesses and agents the user hid from the agent pickers, under the web's key
/// (`omnigent:hidden-picker-agents`, a JSON array of agent names). Keyed by name, not id, so a
/// re-registered agent stays hidden.
nonisolated public enum PickerVisibility {
  /// The `UserDefaults` key.
  public static let key = "omnigent:hidden-picker-agents"

  /// The hidden names in a stored value; a missing or corrupt value hides nothing.
  /// - Parameter raw: The stored JSON text.
  /// - Returns: The names.
  public static func hiddenNames(_ raw: String?) -> Set<String> {
    guard let data = raw?.data(using: .utf8),
      let names = try? JSONDecoder().decode([String].self, from: data)
    else { return [] }
    return Set(names)
  }

  /// The stored value for `names`: sorted JSON, or `nil` (no key) when nothing is hidden.
  /// - Parameter names: The hidden names.
  /// - Returns: The JSON text.
  public static func stored(_ names: Set<String>) -> String? {
    guard !names.isEmpty,
      let data = try? JSONEncoder().encode(names.sorted()),
      let text = String(data: data, encoding: .utf8)
    else { return nil }
    return text
  }

  /// The hidden names on this device.
  /// - Parameter defaults: The store.
  /// - Returns: The names.
  public static func hidden(in defaults: UserDefaults = .standard) -> Set<String> {
    hiddenNames(defaults.string(forKey: key))
  }

  /// The entries a picker shows: the hidden ones dropped, except the selected entry.
  /// - Parameters:
  ///   - entries: The picker's entries.
  ///   - name: An entry's agent name.
  ///   - id: An entry's id.
  ///   - selectedID: The selected entry, which always stays.
  ///   - hidden: The hidden names.
  /// - Returns: The shown entries.
  public static func shown<Entry>(
    _ entries: [Entry], name: (Entry) -> String, id: (Entry) -> String, selectedID: String?,
    hidden: Set<String>
  ) -> [Entry] {
    guard !hidden.isEmpty else { return entries }
    return entries.filter { !hidden.contains(name($0)) || id($0) == selectedID }
  }

  /// "Showing 15 of 17. Hidden: Debby and Codex.", as the web's summary.
  /// - Parameters:
  ///   - entries: Every entry the pickers can offer.
  ///   - hidden: The hidden names; names no longer offered are ignored.
  /// - Returns: The summary.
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

/// One harness or agent the pickers can offer.
nonisolated public struct PickerVisibilityEntry: Hashable, Sendable, Identifiable {
  /// Which list it is under.
  public enum Group: String, Hashable, Sendable, CaseIterable {
    /// Harnesses.
    case harnesses = "Harnesses"
    /// Agents, built-in and custom.
    case agents = "Agents"
  }

  /// The agent's name, the key it is hidden under.
  public var name: String
  /// The label.
  public var title: String
  /// Its list.
  public var group: Group

  /// The name.
  public var id: String { name }

  /// Creates an entry.
  /// - Parameters:
  ///   - name: Agent name.
  ///   - title: Label.
  ///   - group: List.
  public init(name: String, title: String, group: Group) {
    self.name = name
    self.title = title
    self.group = group
  }
}

/// The server's picker entries, or why they could not be read.
public enum PickerVisibilityLoad: Sendable {
  /// The entries.
  case loaded([PickerVisibilityEntry])
  /// The failure message.
  case failed(String)
}

/// Reads a server's harnesses and agents for Settings › Show in agent pickers. Equal for the
/// same server, so the environment does not change on every update.
public struct PickerVisibilitySource: Equatable {
  /// The server it reads.
  public let server: String
  /// Reads the entries.
  public let load: @MainActor @Sendable () async -> PickerVisibilityLoad

  /// Creates a source.
  /// - Parameters:
  ///   - server: The server's id (its URL).
  ///   - load: Reads the entries.
  public init(server: String, load: @escaping @MainActor @Sendable () async -> PickerVisibilityLoad)
  {
    self.server = server
    self.load = load
  }

  /// Equal for the same server.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.server == rhs.server }
}

extension NativeViewContext {
  /// The entries for Settings › Show in agent pickers; `nil` hides the setting.
  public var pickerVisibilitySource: PickerVisibilitySource? {
    get { self[PickerVisibilitySourceOption.self] }
    set { self[PickerVisibilitySourceOption.self] = newValue }
  }

  private enum PickerVisibilitySourceOption: NativeContextKey {
    static let defaultValue: PickerVisibilitySource? = nil
  }
}
