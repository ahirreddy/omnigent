public import Foundation
public import OmnigentPlatform

extension NativeValue {
  init?(keepingLast base: NativeValue<Value?>) {
    guard let current = base.wrappedValue else { return nil }
    self.init(get: { base.wrappedValue ?? current }, set: { base.wrappedValue = $0 })
  }
}

// MARK: - CommandReturnPreference

extension ComposerPreferences {
  @MainActor static var commandReturnSends: Bool {
    UserDefaults.standard.bool(forKey: submitWithCommandReturnKey)
  }
}

// MARK: - InterfacePreferences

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

  /// Reads a Boolean preference, defaulting to `false` when unset.
  public static func read(_ key: String, defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: key)
  }
}

/// Whether chats open with the workspace panel shown (`open`) or hidden (`collapsed`).
nonisolated public enum WorkspacePanelDefault: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// Shown by default.
  case open
  /// Hidden by default.
  case collapsed

  /// Stable identity.
  public var id: Self { self }

  /// Display title.
  public var title: String {
    switch self {
    case .open: "Open"
    case .collapsed: "Collapsed"
    }
  }

  /// Stored preference value, defaulting to `.collapsed`.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: InterfacePreferences.workspacePanelKey).flatMap(Self.init) ?? .collapsed
  }

  /// Returns true when the panel should open automatically in non-sheet layouts.
  public func showsPanel(isSheet: Bool) -> Bool { self == .open && !isSheet }
}

/// First tab displayed in the workspace right panel.
nonisolated public enum DefaultWorkspaceTab: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// Files tab.
  case files
  /// Changes tab.
  case changes
  /// Pull requests tab.
  case github
  /// Agents tab.
  case subagents

  /// Stable identity.
  public var id: Self { self }

  /// Matching inspector tab.
  public var inspectorTab: InspectorTab {
    switch self {
    case .files: .files
    case .changes: .changes
    case .github: .pullRequests
    case .subagents: .agents
    }
  }

  /// Display title.
  public var title: String { inspectorTab.title }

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
  /// Chat transcript view.
  case chat
  /// Agent terminal view.
  case terminal

  /// `UserDefaults` storage key.
  public static let key = "omnigent:default-transcript-view"

  /// Stable identity.
  public var id: Self { self }

  /// Display title.
  public var title: String {
    switch self {
    case .chat: "Chat"
    case .terminal: "Terminal"
    }
  }

  /// Stored preference value, defaulting to `.chat`.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: key).flatMap(Self.init) ?? .chat
  }
}

// MARK: - SettingsPortability

/// Export, import, and reset of device-local preferences in web-compatible JSON format.
nonisolated public enum SettingsPortability {
  /// Exportable web-compatible preference keys.
  public static let exportableKeys: [String] = [
    "omnigent:ui-font-size", "omnigent:ui-font-family", "omnigent:code-font-size",
    "omnigent:code-font-family", "omnigent:code-font-weight", "omnigent:terminal-theme",
    "omnigent:ui-theme-palette", "omnigent:custom-theme", "omnigent:default-workspace-panel",
    "omnigent:default-workspace-tab", "omnigent:pinned-workspace-tabs",
    "omnigent:default-transcript-view", "omnigent:hide-unconfigured-harnesses",
    "omnigent:fold-assistant-narration", "omnigent:session-row-quick-actions",
    "omnigent:hidden-picker-agents", "omnigent:default-base-branch",
    "omnigent:always-use-worktree", "omnigent:delete-worktrees-on-archive",
    "omnigent:composer-submit-with-mod-enter", "web-theme",
  ]

  /// Appearance keys cleared by "Reset to defaults".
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

  static let textBooleanKeys: Set<String> = ["omnigent:delete-worktrees-on-archive"]
  static let version = 1

  /// Suggested filename for exported settings.
  public static let fileName = "omnigent-settings.json"

  /// Validation errors surfaced while importing a settings file.
  public enum ImportError: Error, Equatable, CustomStringConvertible {
    /// File is not valid JSON.
    case invalidJSON
    /// File is not a valid Omnigent settings export.
    case notSettings

    /// Human-readable error message.
    public var description: String {
      switch self {
      case .invalidJSON: "The file contains invalid JSON."
      case .notSettings: "The file doesn't contain valid Omnigent settings."
      }
    }
  }

  /// Encodes set exportable preferences as pretty-printed JSON.
  public static func export(_ defaults: UserDefaults = .standard) throws -> Data {
    var settings: [String: String] = [:]
    for key in exportableKeys {
      if let value = text(defaults.object(forKey: key)) { settings[key] = value }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(File(version: version, settings: settings))
  }

  /// Parses and validates an exported settings file.
  public static func settings(in data: Data) throws(ImportError) -> [String: String] {
    let object: Any
    do {
      object = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw .invalidJSON
    }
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
    let numericKeys = Set(
      exportableKeys.filter { key in
        guard let stored = defaults.object(forKey: key), stored is Double else { return false }
        return !isBoolean(stored)
      })
    for key in exportableKeys where settings[key] == nil { defaults.removeObject(forKey: key) }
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
    return number.rounded() == number && abs(number) < 1e15
      ? String(Int64(number)) : String(number)
  }

  private static func isBoolean(_ value: Any) -> Bool {
    CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
  }

  private struct File: Encodable {
    let version: Int
    let settings: [String: String]
  }
}

// MARK: - NotificationSettingsAction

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

/// Presenter handling notification settings navigation for a scene.
@MainActor
public final class NotificationSettingsPresenter {
  /// Handler invoked to open notification settings.
  public var open: (@MainActor () -> Void)?

  /// Creates a notification settings presenter.
  public init() {}
}

extension NativeViewContext {
  /// Opens Settings › Notifications when non-nil.
  public var openNotificationSettings: OpenNotificationSettingsAction? {
    get { self[OpenNotificationSettingsOption.self] }
    set { self[OpenNotificationSettingsOption.self] = newValue }
  }

  private enum OpenNotificationSettingsOption: NativeContextKey {
    static let defaultValue: OpenNotificationSettingsAction? = nil
  }
}

// MARK: - SettingsScreenAction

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

/// Presenter handling Settings navigation for a scene.
@MainActor
public final class SettingsScreenPresenter {
  /// Handler invoked to open Settings.
  public var open: (@MainActor () -> Void)?

  /// Creates a Settings presenter.
  public init() {}
}

extension NativeViewContext {
  /// Opens the Settings screen when non-nil.
  public var openSettingsScreen: OpenSettingsScreenAction? {
    get { self[OpenSettingsScreenOption.self] }
    set { self[OpenSettingsScreenOption.self] = newValue }
  }

  private enum OpenSettingsScreenOption: NativeContextKey {
    static let defaultValue: OpenSettingsScreenAction? = nil
  }

  #if os(macOS)
    /// Opens the window's Settings page when non-nil.
    public var openSettingsPage: OpenSettingsScreenAction? {
      get { self[OpenSettingsPageOption.self] }
      set { self[OpenSettingsPageOption.self] = newValue }
    }

    private enum OpenSettingsPageOption: NativeContextKey {
      static let defaultValue: OpenSettingsScreenAction? = nil
    }
  #endif
}

/// Native section that can be embedded in Settings or presented standalone.
@MainActor public protocol SettingsContent {
  /// Builds the section's native view in `context`.
  func makeView(in context: NativeViewContext) -> NativeView
}

extension NativeViewContext {
  private enum SettingsDefaults: NativeContextKey {
    static var defaultValue: UserDefaults { .standard }
  }

  /// `UserDefaults` store shared by settings controls in this window.
  public var settingsDefaults: UserDefaults {
    get { self[SettingsDefaults.self] }
    set { self[SettingsDefaults.self] = newValue }
  }
}

enum SettingsDevice {
  static let name: String = {
    #if os(macOS)
      "Mac"
    #else
      "device"
    #endif
  }()
}

// MARK: - PickerVisibility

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
    guard !names.isEmpty, let data = try? JSONEncoder().encode(names.sorted()),
      let text = String(data: data, encoding: .utf8)
    else { return nil }
    return text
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
    guard !hidden.isEmpty else { return entries }
    return entries.filter { !hidden.contains(name($0)) || id($0) == selectedID }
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
    /// Coding harnesses.
    case harnesses = "Harnesses"
    /// Built-in and custom agents.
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
    self.name = name
    self.title = title
    self.group = group
  }
}

/// Result of loading a server's picker visibility entries.
public enum PickerVisibilityLoad: Sendable {
  /// Loaded picker entries.
  case loaded([PickerVisibilityEntry])
  /// Failure description.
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
  {
    self.server = server
    self.load = load
  }

  /// Equal when targeting the same server.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.server == rhs.server }
}

extension NativeViewContext {
  /// Server picker visibility source; `nil` hides the setting.
  public var pickerVisibilitySource: PickerVisibilitySource? {
    get { self[PickerVisibilitySourceOption.self] }
    set { self[PickerVisibilitySourceOption.self] = newValue }
  }

  private enum PickerVisibilitySourceOption: NativeContextKey {
    static let defaultValue: PickerVisibilitySource? = nil
  }
}
