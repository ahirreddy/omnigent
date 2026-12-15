public import OmnigentPlatform

/// The key window's controls, shared by the View and session title menus.
public final class TranscriptWindowControls: Equatable {
  /// The window's style.
  public let style: TranscriptStyle
  /// The device preferences (output rendering, width).
  public let preferences: TranscriptPreferences
  let window: TranscriptWindowStyleStore
  let hasHinge: Bool

  /// Creates the controls.
  /// - Parameters:
  ///   - style: The window's style.
  ///   - preferences: The device preferences.
  ///   - window: The window's style store.
  ///   - hasHinge: Whether the device has a hinge.
  init(
    style: TranscriptStyle, preferences: TranscriptPreferences, window: TranscriptWindowStyleStore,
    hasHinge: Bool = false
  ) {
    self.style = style
    self.preferences = preferences
    self.window = window
    self.hasHinge = hasHinge
  }

  /// Changes the active transcript style by the requested number of points.
  func adjustTextSize(by delta: Double) {
    if style == .cli {
      let range = TranscriptAppearance.fontSizes
      preferences.fontSize = min(
        max(preferences.fontSize + delta, range.lowerBound), range.upperBound)
    } else {
      let range = TranscriptAppearance.chatFontSizes
      preferences.chatFontSize = min(
        max(preferences.chatFontSize + delta, range.lowerBound), range.upperBound)
    }
  }

  /// Restores the default size for this window's active transcript style.
  public func resetTextSize() {
    if style == .cli {
      preferences.fontSize = TranscriptAppearance.defaultFontSize
    } else {
      preferences.chatFontSize = TranscriptAppearance.defaultChatFontSize
    }
  }

  /// Sets the window's style without changing the device default.
  /// - Parameter style: The style.
  @MainActor public func setStyle(_ style: TranscriptStyle) {
    window.setStyle(style == preferences.style ? "" : style.rawValue)
  }

  /// Equal when they show the same style for the same window and preferences.
  public static func == (lhs: TranscriptWindowControls, rhs: TranscriptWindowControls) -> Bool {
    lhs.style == rhs.style && lhs.preferences === rhs.preferences && lhs.window === rhs.window
      && lhs.hasHinge == rhs.hasHinge
  }
}

/// Opens Settings › Appearance: a sheet on iPhone and iPad, the window's Settings page on the Mac.
/// Like ``TranscriptWindowControls`` it holds no closure, so it stays equal across updates.
public struct OpenAppearanceSettingsAction: Equatable {
  let presenter: AppearanceSettingsPresenter

  /// Creates the action, for a host that shows Appearance in its own Settings screen.
  /// - Parameter presenter: The host's presenter.
  public init(presenter: AppearanceSettingsPresenter) {
    self.presenter = presenter
  }

  /// Opens the settings.
  @MainActor public func callAsFunction() { presenter.open?() }

  /// Equal for the same scene's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}

/// Presents a scene's Appearance settings; the host refreshes ``open`` on each update.
@MainActor
public final class AppearanceSettingsPresenter {
  /// Shows the settings.
  public var open: (@MainActor () -> Void)?

  /// Creates a presenter.
  public init() {}
}

extension NativeViewContext {
  /// Opens Settings › Appearance. Supplied by the window, `nil`
  /// hides the menu items.
  public var openAppearanceSettings: OpenAppearanceSettingsAction? {
    get { self[OpenAppearanceSettingsOption.self] }
    set { self[OpenAppearanceSettingsOption.self] = newValue }
  }

  private enum OpenAppearanceSettingsOption: NativeContextKey {
    static let defaultValue: OpenAppearanceSettingsAction? = nil
  }
  /// The current device preferences used by the Settings screen.
  public var themePreferences: ThemePreferences? {
    get { self[ThemePreferencesOption.self] }
    set { self[ThemePreferencesOption.self] = newValue }
  }

  private enum ThemePreferencesOption: NativeContextKey {
    static let defaultValue: ThemePreferences? = nil
  }
}

extension NativeViewContext {
  /// Applies this window's transcript settings and connects its Appearance command.
  public mutating func appearanceSettings(_ preferences: ThemePreferences) {
    transcriptAppearance(from: preferences.transcript)
    themePreferences = preferences
    let presenter = openAppearanceSettings?.presenter ?? AppearanceSettingsPresenter()
    #if os(macOS)
      presenter.open = { [openSettingsPage] in openSettingsPage?() }
    #else
      var context = self
      context.openAppearanceSettings = nil
      presenter.open = {
        context.presentSheet("Appearance") { sheet in
          AppearanceSettingsView(preferences: preferences).makeView(in: sheet)
        }
      }
    #endif
    openAppearanceSettings = OpenAppearanceSettingsAction(presenter: presenter)
  }
}

/// Transcript actions for the session title menu.
struct TranscriptTitleMenu: Equatable {
  let window: TranscriptWindowControls?
  let openAppearance: OpenAppearanceSettingsAction?
}

@MainActor
func transcriptTitleMenuItems(_ menu: TranscriptTitleMenu) -> [TabMenuEntry] {
  var entries: [TabMenuEntry] = []
  if let window = menu.window {
    let next = window.style.toggled
    entries.append(
      .action(
        .init(
          title: next == .cli ? "Use CLI Style" : "Use Chat Style",
          symbol: next == .cli ? "apple.terminal" : "bubble.left.and.text.bubble.right",
          identifier: "title-menu-transcript-style", run: { window.setStyle(next) })))
  }
  if let openAppearance = menu.openAppearance {
    entries.append(
      .action(
        .init(
          title: "Appearance…", symbol: "paintpalette",
          identifier: "title-menu-appearance", run: { openAppearance() })))
  }
  return entries
}
