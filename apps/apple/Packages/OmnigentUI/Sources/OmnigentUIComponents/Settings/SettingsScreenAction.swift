public import Foundation
public import OmnigentPlatform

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
