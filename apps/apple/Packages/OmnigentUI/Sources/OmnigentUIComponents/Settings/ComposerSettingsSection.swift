public import OmnigentPlatform

/// Settings > General > Composer: the send shortcut and Always steer, read by every composer
/// through ``ComposerPreferences``.
public struct ComposerSettingsSection: SettingsContent {

  /// Creates the section.
  public init() {}

  /// The section.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.composer], in: context)
  }
}

/// Settings > General > Sessions: automatic session titles. The connection applies it to the
/// requests that start a session's turns (`SessionPreferences` in OmnigentStores, same key).
public struct SessionSettingsSection: SettingsContent {
  /// The web's key; on unless turned off.
  public static let backgroundTitlesKey = "omnigent:background-session-titles"

  /// Creates the section.
  public init() {}

  /// The section.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.sessions], in: context)
  }
}

/// Settings > General > Projects: whether a project opens its board of sessions (the web's
/// Kanban board views), where the server offers boards.
public struct ProjectBoardSettingsSection: SettingsContent {

  /// Creates the section.
  public init() {}

  /// The section.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SwitchGroupsView([.projects], in: context)
  }
}
